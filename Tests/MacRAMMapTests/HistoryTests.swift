//
//  HistoryTests.swift
//  MacRAMMapTests
//
//  HistorySummary (the 24-hour verdict), HistoryBin (chart slots) and
//  HistoryRange (1 / 6 / 24 hour and 7 day views), and the store:
//  7 days in a binary file, migrated from the JSON file of 1.2.
//

import Foundation
import Testing
@testable import MacRAMMapCore

private let start = Date(timeIntervalSinceReferenceDate: 600 * 1_000_000)

@Suite("HistorySummary")
struct HistorySummaryTests {
    @Test func lessThanHalfAnHourIsStillCollecting() {
        let summary = HistorySummary(samples: minuteSamples(20, from: start))
        #expect(summary.verdict == .collecting)
        #expect(summary.coverage == 20 * 60)
    }

    @Test func normalPressureMeansEnoughRAM() {
        let summary = HistorySummary(samples: minuteSamples(40, from: start))
        #expect(summary.verdict == .enough)
        #expect(summary.pressuredTime == 0)
        #expect(summary.peakUsed == 8 * GiB)
        #expect(summary.averageUsed == 8 * GiB)
    }

    @Test func someWarningIsTight() {
        let samples = minuteSamples(40, from: start) { $0 >= 10 && $0 < 15 ? .warning : .normal }
        let summary = HistorySummary(samples: samples)
        #expect(summary.warningTime == 5 * 60)
        #expect(summary.verdict == .tight)
    }

    @Test func aMinuteOfCriticalIsShort() {
        let samples = minuteSamples(40, from: start) { $0 == 7 ? .critical : .normal }
        #expect(HistorySummary(samples: samples).verdict == .short)
    }

    @Test func longWarningIsShort() {
        let samples = minuteSamples(60, from: start) { $0 < 20 ? .warning : .normal }
        #expect(HistorySummary(samples: samples).verdict == .short)
    }

    @Test func aGapCountsAtMostTwoMinutes() {
        let samples = [historySample(at: start), historySample(at: start.addingTimeInterval(600))]
        // 120 s for the first (capped), 60 s for the last.
        #expect(HistorySummary(samples: samples).coverage == 180)
    }

    @Test func cpuAverageIgnoresUnknownSamples() {
        let samples = [
            historySample(at: start, cpu: 0.5),
            historySample(at: start.addingTimeInterval(60), cpu: -1),
            historySample(at: start.addingTimeInterval(120), cpu: 0.1),
        ]
        let summary = HistorySummary(samples: samples)
        #expect(abs((summary.averageCPU ?? 0) - 0.3) < 1e-9)
        #expect(summary.peakCPU == 0.5)
    }

    @Test func emptyHistory() {
        let summary = HistorySummary(samples: [])
        #expect(summary.coverage == 0)
        #expect(summary.averageCPU == nil)
        #expect(summary.verdict == .collecting)
    }
}

@Suite("HistoryBin")
struct HistoryBinTests {
    @Test func samplesAreAveragedPerSlot() {
        let samples = [
            historySample(at: start, used: 4 * GiB, swap: 1 * GiB),
            historySample(at: start.addingTimeInterval(60), used: 6 * GiB, swap: 3 * GiB, pressure: .warning),
            historySample(at: start.addingTimeInterval(600), used: 8 * GiB),
        ]
        let bins = HistoryBin.bins(from: samples, slot: 600)
        #expect(bins.count == 2)
        #expect(bins[0].usedBytes == 5 * GiB)
        #expect(bins[0].swapBytes == 3 * GiB)       // highest in the slot
        #expect(bins[0].pressure == .warning)        // highest in the slot
        #expect(bins[0].start == start)
        #expect(bins[0].end == start.addingTimeInterval(600))
        #expect(bins[1].usedBytes == 8 * GiB)
    }

    @Test func aGapStartsANewSegment() {
        let samples = [
            historySample(at: start),
            historySample(at: start.addingTimeInterval(600)),
            historySample(at: start.addingTimeInterval(3_000)),   // slots 1 to 4 missing
        ]
        let bins = HistoryBin.bins(from: samples, slot: 600)
        #expect(bins.map(\.segment) == [0, 0, 1])
    }

    @Test func slotWithoutCPUHasNoLoad() {
        let bins = HistoryBin.bins(from: [historySample(at: start, cpu: -1)], slot: 60)
        #expect(bins.first?.cpuLoad == nil)
    }
}

@Suite("HistoryRange")
struct HistoryRangeTests {
    @Test func slotsGiveAtMost168Points() {
        for range in HistoryRange.allCases {
            #expect(range.duration / range.slot <= 168)
            #expect(range.duration <= MemoryHistoryStore.keepDuration)
        }
    }

    @Test func weekMarksFallOnLocalMidnight() throws {
        let hanoi = try #require(TimeZone(identifier: "Asia/Ho_Chi_Minh"))
        let end = Date(timeIntervalSince1970: 1_800_000_000)
        let marks = HistoryRange.week.axisMarks(in: end.addingTimeInterval(-7 * 86_400)...end, timeZone: hanoi)
        #expect(marks.count >= 6 && marks.count <= 7)
        for mark in marks {
            #expect((mark.timeIntervalSince1970 + 7 * 3_600).truncatingRemainder(dividingBy: 86_400) == 0)
        }
    }

    @Test func axisMarksFallOnTheClockAwayFromTheEdges() throws {
        let utc = try #require(TimeZone(identifier: "UTC"))
        // 10:07 → 11:07 UTC
        let end = Date(timeIntervalSince1970: 1_800_000_000 - 1_800_000_000.truncatingRemainder(dividingBy: 3_600) + 3_600 + 420)
        let domain = end.addingTimeInterval(-3_600)...end
        let marks = HistoryRange.oneHour.axisMarks(in: domain, timeZone: utc)
        #expect(marks.count == 4)                                 // :15 :30 :45 :00
        for mark in marks {
            #expect(mark.timeIntervalSince1970.truncatingRemainder(dividingBy: 900) == 0)
            #expect(mark > domain.lowerBound.addingTimeInterval(60))
            #expect(mark < domain.upperBound.addingTimeInterval(-60))
        }
    }

    @Test func dayMarksEveryThreeHours() throws {
        let utc = try #require(TimeZone(identifier: "UTC"))
        let end = Date(timeIntervalSince1970: 1_800_000_000)
        let marks = HistoryRange.day.axisMarks(in: end.addingTimeInterval(-86_400)...end, timeZone: utc)
        #expect(marks.count >= 7 && marks.count <= 8)
        for (a, b) in zip(marks, marks.dropFirst()) {
            #expect(b.timeIntervalSince(a) == 3 * 3_600)
        }
    }
}

@Suite("MemoryHistoryStore")
@MainActor
struct MemoryHistoryStoreTests {
    private let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("macrammap-tests-\(UUID().uuidString)", isDirectory: true)
    private let now = start.addingTimeInterval(86_400)

    private var binary: URL { folder.appendingPathComponent(MemoryHistoryStore.fileName) }
    private var json: URL { folder.appendingPathComponent(MemoryHistoryStore.legacyFileName) }

    private func fill(_ store: MemoryHistoryStore, minutes: Int, from first: Date) {
        for m in 0..<minutes {
            store.record(snapshot(at: first.addingTimeInterval(Double(m) * 60), swap: UInt64(m) * MiB), pressure: .normal)
        }
    }

    private func writeLegacy(_ samples: [HistorySample]) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(samples).write(to: json)
    }

    @Test func survivesARestart() {
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = MemoryHistoryStore(directory: folder, now: now)
        fill(store, minutes: 90, from: start)
        #expect(store.count == 90)
        #expect(store.saveNow())

        let again = MemoryHistoryStore(directory: folder, now: now)
        #expect(again.count == 90)
        #expect(again.sample(at: 89) == store.sample(at: 89))
        #expect(again.sample(at: 90) == nil && again.sample(at: -1) == nil)
        #expect(again.summary(since: start) == store.summary(since: start))
        #expect(again.summary(since: start).averageUsed == 9 * GiB)
        #expect(again.bins(since: start, slot: 600).count == 9)
        #expect(again.swapBytes(since: start.addingTimeInterval(30 * 60)) == 30 * MiB)
        #expect(again.swapBytes(since: now) == nil)
    }

    @Test func recordsOnceAMinute() {
        let store = MemoryHistoryStore(directory: nil, now: now)
        for seconds in stride(from: 0.0, through: 180, by: 5) {
            store.record(snapshot(at: start.addingTimeInterval(seconds)), pressure: .normal)
        }
        #expect(store.count == 4)
        #expect(store.version == 4)
    }

    @Test func aClockSetBackDoesNotStopRecording() {
        let store = MemoryHistoryStore(directory: nil, now: now)
        fill(store, minutes: 60, from: start)
        store.record(snapshot(at: start.addingTimeInterval(1_800)), pressure: .normal)
        #expect(store.sample(at: store.count - 1)?.time == start.addingTimeInterval(1_800))
        store.record(snapshot(at: start.addingTimeInterval(1_860)), pressure: .normal)
        #expect(store.sample(at: store.count - 1)?.time == start.addingTimeInterval(1_860))
    }

    @Test func takesOverTheJSONFile() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try writeLegacy(minuteSamples(120, from: start) { $0 < 5 ? .warning : .normal })

        let store = MemoryHistoryStore(directory: folder, now: now)
        #expect(store.count == 120)
        #expect(store.sample(at: 0)?.pressureLevel == .warning)
        #expect(abs((store.sample(at: 7)?.cpuLoad ?? 0) - 0.2) < 1e-4)
        #expect(!FileManager.default.fileExists(atPath: json.path))
        #expect(FileManager.default.fileExists(atPath: binary.path))
        #expect(MemoryHistoryStore(directory: folder, now: now).count == 120)
    }

    @Test func onlyNewerJSONSamplesAreAdded() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = MemoryHistoryStore(directory: folder, now: now)
        fill(store, minutes: 30, from: start)
        store.saveNow()
        // 1.2 ran again: its file overlaps by 10 minutes.
        try writeLegacy(minuteSamples(30, from: start.addingTimeInterval(20 * 60)))
        #expect(MemoryHistoryStore(directory: folder, now: now).count == 50)
    }

    @Test func damagedFilesStartOver() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("not a history".utf8).write(to: binary)
        try Data("{broken".utf8).write(to: json)
        let store = MemoryHistoryStore(directory: folder, now: now)
        #expect(store.count == 0)
        // An unreadable old file is left alone, not deleted.
        #expect(FileManager.default.fileExists(atPath: json.path))
        fill(store, minutes: 3, from: start)
        #expect(store.saveNow())
        #expect(MemoryHistoryStore(directory: folder, now: now).count == 3)
    }

    @Test func aFileFromANewerVersionIsNotOverwritten() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = MemoryHistoryStore(directory: folder, now: now)
        fill(store, minutes: 3, from: start)
        store.saveNow()
        var data = try Data(contentsOf: binary)
        data[4] = 9
        try data.write(to: binary)

        let newer = MemoryHistoryStore(directory: folder, now: now)
        #expect(newer.count == 0)
        fill(newer, minutes: 2, from: start)
        #expect(!newer.saveNow())
        #expect(try Data(contentsOf: binary) == data)
    }

    @Test func aWeekIsKeptInAbout240KB() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = MemoryHistoryStore(directory: folder, now: now)
        fill(store, minutes: 8 * 1_440, from: start)
        #expect(store.count >= 10_080 && store.count < 10_080 + 62)
        store.saveNow()
        #expect(try Data(contentsOf: binary).count < 250_000)
        let end = start.addingTimeInterval(8 * 86_400)
        #expect(store.bins(since: end.addingTimeInterval(-HistoryRange.week.duration), slot: HistoryRange.week.slot).count <= 169)
        store.clear()
        #expect(store.count == 0)
    }
}
