//
//  MemoryHistory.swift
//  MacRAMMap
//
//  The last 24 hours of RAM, swap, memory pressure and CPU, one sample a
//  minute, recorded by the background monitor whether or not a window is
//  open, and kept on disk so it survives quitting the app.
//
//  From it: a summary that answers "is this Mac short of RAM?", and the
//  binned series the history charts draw.
//

import Foundation

// MARK: - Sample

/// One minute of history.
struct HistorySample: Codable, Sendable, Equatable {
    let time: Date
    /// Activity Monitor's "Memory Used": app + wired + compressed.
    let usedBytes: UInt64
    let appBytes: UInt64
    let wiredBytes: UInt64
    let compressedBytes: UInt64
    let cachedBytes: UInt64
    let swapBytes: UInt64
    /// MemoryPressureLevel raw value.
    let pressure: Int
    /// Whole-machine CPU load since the previous sample, 0…1; -1 if unknown.
    let cpuLoad: Double

    var pressureLevel: MemoryPressureLevel { MemoryPressureLevel(rawValue: pressure) ?? .unknown }

    // Short keys: 1 440 samples a day.
    private enum CodingKeys: String, CodingKey {
        case time = "t", usedBytes = "u", appBytes = "a", wiredBytes = "w"
        case compressedBytes = "c", cachedBytes = "f", swapBytes = "s"
        case pressure = "p", cpuLoad = "l"
    }
}

// MARK: - Store

@MainActor
final class MemoryHistoryStore {
    static let keepDuration: TimeInterval = 24 * 3600
    private let spacing: TimeInterval = 60
    private let saveInterval: TimeInterval = 10 * 60

    private(set) var samples: [HistorySample] = []
    /// Bumped on every change, so readers can tell when to copy `samples`.
    private(set) var version = 0

    private var lastTicks: CPUTicks?
    private var isDirty = false
    private var lastSave = Date()
    private let fileURL: URL?

    init() {
        fileURL = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            // Per bundle ID, as usual on macOS ("com.macrammap.app").
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "MacRAMMap", isDirectory: true)
            .appendingPathComponent("history.json")
        load()
    }

    /// Adds a sample if a minute has passed since the last one. Cheap to call
    /// on every snapshot.
    func record(_ s: SystemMemorySnapshot, pressure: MemoryPressureLevel) {
        if let last = samples.last, s.timestamp.timeIntervalSince(last.time) < spacing - 2 { return }
        let load = lastTicks.flatMap { CPULoad.between($0, s.cpuTicks) }
        lastTicks = s.cpuTicks
        samples.append(HistorySample(
            time: s.timestamp,
            usedBytes: s.usedBytes,
            appBytes: s.appMemoryBytes,
            wiredBytes: s.wiredBytes,
            compressedBytes: s.compressorBytes,
            cachedBytes: s.cachedFilesBytes,
            swapBytes: s.swapUsed,
            pressure: pressure.rawValue,
            cpuLoad: load?.total ?? -1
        ))
        prune(now: s.timestamp)
        version &+= 1
        isDirty = true
        if s.timestamp.timeIntervalSince(lastSave) >= saveInterval { save() }
    }

    func clear() {
        samples.removeAll()
        version &+= 1
        isDirty = true
        save()
    }

    /// Writes in the background if anything changed.
    func save() {
        guard isDirty, let fileURL else { return }
        isDirty = false
        lastSave = Date()
        let samples = self.samples
        Task.detached(priority: .utility) {
            Self.write(samples, to: fileURL)
        }
    }

    /// Writes before returning: used when the app quits.
    func saveNow() {
        guard isDirty, let fileURL else { return }
        isDirty = false
        Self.write(samples, to: fileURL)
    }

    nonisolated private static func write(_ samples: [HistorySample], to url: URL) {
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(samples).write(to: url, options: .atomic)
        } catch {
            // History is a convenience: losing a save is not worth a dialog.
        }
    }

    private func load() {
        guard let fileURL,
              let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([HistorySample].self, from: data)
        else { return }
        samples = decoded.sorted { $0.time < $1.time }
        prune(now: Date())
    }

    private func prune(now: Date) {
        let cutoff = now.addingTimeInterval(-Self.keepDuration)
        guard let firstKept = samples.firstIndex(where: { $0.time >= cutoff }) else {
            samples.removeAll()
            return
        }
        if firstKept > 0 { samples.removeFirst(firstKept) }
    }
}

// MARK: - Summary

/// What the history says, for the "24 giờ qua" card.
struct HistorySummary: Sendable, Equatable {
    enum Verdict: Sendable, Equatable {
        /// Less than 30 minutes recorded.
        case collecting
        /// Pressure stayed normal.
        case enough
        /// Some time under pressure.
        case tight
        /// Often under pressure, or critical at least once.
        case short
    }

    /// Time the samples cover (gaps such as sleep are not counted).
    let coverage: TimeInterval
    let peakUsed: UInt64
    let averageUsed: UInt64
    let peakSwap: UInt64
    let warningTime: TimeInterval
    let criticalTime: TimeInterval
    /// 0…1, nil without CPU data.
    let averageCPU: Double?
    let peakCPU: Double?
    let verdict: Verdict

    var pressuredTime: TimeInterval { warningTime + criticalTime }

    init(samples: [HistorySample]) {
        var coverage: TimeInterval = 0
        var peakUsed: UInt64 = 0, peakSwap: UInt64 = 0
        var usedSum = 0.0
        var warning: TimeInterval = 0, critical: TimeInterval = 0
        var cpuSum = 0.0, cpuWeight = 0.0, peakCPU: Double?

        for (i, sample) in samples.enumerated() {
            // Each sample stands for the minute after it, at most two minutes
            // when the next one is late (sleep, app not running).
            let next = i + 1 < samples.count ? samples[i + 1].time.timeIntervalSince(sample.time) : 60
            let weight = min(max(next, 0), 120)
            coverage += weight
            usedSum += Double(sample.usedBytes) * weight
            peakUsed = max(peakUsed, sample.usedBytes)
            peakSwap = max(peakSwap, sample.swapBytes)
            switch sample.pressureLevel {
            case .warning:  warning += weight
            case .critical: critical += weight
            default: break
            }
            if sample.cpuLoad >= 0 {
                cpuSum += sample.cpuLoad * weight
                cpuWeight += weight
                peakCPU = max(peakCPU ?? 0, sample.cpuLoad)
            }
        }

        self.coverage = coverage
        self.peakUsed = peakUsed
        self.averageUsed = coverage > 0 ? UInt64(usedSum / coverage) : 0
        self.peakSwap = peakSwap
        self.warningTime = warning
        self.criticalTime = critical
        self.averageCPU = cpuWeight > 0 ? cpuSum / cpuWeight : nil
        self.peakCPU = peakCPU

        if coverage < 30 * 60 {
            verdict = .collecting
        } else if critical >= 60 || warning >= max(15 * 60, coverage * 0.05) {
            verdict = .short
        } else if warning > 0 {
            verdict = .tight
        } else {
            verdict = .enough
        }
    }
}

// MARK: - Chart Bins

/// History averaged into fixed slots (10 minutes) for the charts: 144 points
/// for a day instead of 1 440.
struct HistoryBin: Identifiable, Sendable {
    var id: Date { start }
    let start: Date
    let end: Date
    let usedBytes: UInt64
    let swapBytes: UInt64
    /// 0…1, nil without CPU data in the slot.
    let cpuLoad: Double?
    /// Highest pressure seen in the slot.
    let pressure: MemoryPressureLevel
    /// Consecutive slots share a segment; a gap (sleep) starts a new one, so
    /// lines are not drawn across it.
    let segment: Int

    var middle: Date { start.addingTimeInterval(end.timeIntervalSince(start) / 2) }

    static func bins(from samples: [HistorySample], slot: TimeInterval = 600) -> [HistoryBin] {
        var groups: [(key: Int, items: [HistorySample])] = []
        for sample in samples {
            let key = Int(floor(sample.time.timeIntervalSinceReferenceDate / slot))
            if groups.last?.key == key {
                groups[groups.count - 1].items.append(sample)
            } else {
                groups.append((key, [sample]))
            }
        }

        var result: [HistoryBin] = []
        var segment = 0
        var previousKey: Int?
        for group in groups {
            if let previousKey, group.key != previousKey + 1 { segment += 1 }
            previousKey = group.key
            let items = group.items
            let count = UInt64(items.count)
            let cpu = items.map(\.cpuLoad).filter { $0 >= 0 }
            let start = Date(timeIntervalSinceReferenceDate: Double(group.key) * slot)
            result.append(HistoryBin(
                start: start,
                end: start.addingTimeInterval(slot),
                usedBytes: items.reduce(0) { $0 + $1.usedBytes } / count,
                swapBytes: items.map(\.swapBytes).max() ?? 0,
                cpuLoad: cpu.isEmpty ? nil : cpu.reduce(0, +) / Double(cpu.count),
                pressure: items.map(\.pressureLevel).max { $0.rawValue < $1.rawValue } ?? .unknown,
                segment: segment
            ))
        }
        return result
    }
}

// MARK: - Range

/// How far back the history card on Hiệu năng looks (1, 6 or 24 hours).
enum HistoryRange: String, CaseIterable, Identifiable, Sendable {
    case oneHour = "1h"
    case sixHours = "6h"
    case day = "24h"

    static let defaultsKey = "historyRange"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .oneHour:  String(localized: "1 giờ")
        case .sixHours: String(localized: "6 giờ")
        case .day:      String(localized: "24 giờ")
        }
    }

    var duration: TimeInterval {
        switch self {
        case .oneHour:  3_600
        case .sixHours: 6 * 3_600
        case .day:      24 * 3_600
        }
    }

    /// Chart slot: 60–144 points whatever the range.
    var slot: TimeInterval {
        switch self {
        case .oneHour:  60
        case .sixHours: 5 * 60
        case .day:      10 * 60
        }
    }

    var slotTitle: String {
        switch self {
        case .oneHour:  String(localized: "1 phút")
        case .sixHours: String(localized: "5 phút")
        case .day:      String(localized: "10 phút")
        }
    }

    /// Spacing of the time-axis labels.
    var axisStep: TimeInterval {
        switch self {
        case .oneHour:  15 * 60
        case .sixHours: 3_600
        case .day:      3 * 3_600
        }
    }

    /// The samples within the range, ending at `now`.
    func samples(_ all: [HistorySample], endingAt now: Date) -> [HistorySample] {
        let start = now.addingTimeInterval(-duration)
        guard let first = all.firstIndex(where: { $0.time >= start }) else { return [] }
        return Array(all[first...])
    }

    /// Axis marks on the local clock (:00, :15 … or every hour / 3 hours),
    /// leaving out marks so close to either end that their label would be
    /// cut in half.
    func axisMarks(in domain: ClosedRange<Date>, timeZone: TimeZone = .current) -> [Date] {
        let span = domain.upperBound.timeIntervalSince(domain.lowerBound)
        guard span > 0 else { return [] }
        let offset = Double(timeZone.secondsFromGMT(for: domain.upperBound))
        let first = domain.lowerBound.timeIntervalSince1970 + offset + span * 0.02
        let last = domain.upperBound.timeIntervalSince1970 + offset - span * 0.03
        var marks: [Date] = []
        var t = (first / axisStep).rounded(.up) * axisStep
        while t <= last {
            marks.append(Date(timeIntervalSince1970: t - offset))
            t += axisStep
        }
        return marks
    }
}
