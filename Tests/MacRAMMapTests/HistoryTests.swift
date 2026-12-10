//
//  HistoryTests.swift
//  MacRAMMapTests
//
//  HistorySummary (the 24-hour verdict), HistoryBin (chart slots) and
//  HistoryRange (1 / 6 / 24 hour views).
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
    @Test func keepsOnlyTheSamplesInRange() {
        let samples = minuteSamples(180, from: start)            // 3 hours
        let now = samples.last!.time
        #expect(HistoryRange.oneHour.samples(samples, endingAt: now).count == 61)
        #expect(HistoryRange.sixHours.samples(samples, endingAt: now).count == 180)
        #expect(HistoryRange.day.samples([], endingAt: now).isEmpty)
    }

    @Test func slotsGiveAtMost144Points() {
        for range in HistoryRange.allCases {
            #expect(range.duration / range.slot <= 144)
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
