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
#if SWIFT_PACKAGE
import MachHelpers
#endif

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
        autoreleasepool {
            do {
                try FileManager.default.createDirectory(
                    at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try JSONEncoder().encode(samples).write(to: url, options: .atomic)
            } catch {
                // History is a convenience: losing a save is not worth a dialog.
            }
        }
    }

    private func load() {
        autoreleasepool {
            guard let fileURL,
                  let data = try? Data(contentsOf: fileURL),
                  let decoded = try? JSONDecoder().decode([HistorySample].self, from: data)
            else { return }
            samples = decoded.sorted { $0.time < $1.time }
            prune(now: Date())
        }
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
        var raw = MrmHistorySummary()
        withUnsafeTemporaryAllocation(of: MrmHistorySample.self, capacity: samples.count) { buf in
            for i in samples.indices {
                let s = samples[i]
                buf[i] = MrmHistorySample(
                    time_ref_secs: s.time.timeIntervalSinceReferenceDate,
                    used_bytes:    s.usedBytes,
                    swap_bytes:    s.swapBytes,
                    pressure:      Int32(s.pressure),
                    cpu_load:      s.cpuLoad
                )
            }
            mrm_rs_history_summary(buf.baseAddress, samples.count, &raw)
        }

        self.coverage = raw.coverage
        self.peakUsed = raw.peak_used
        self.averageUsed = raw.average_used
        self.peakSwap = raw.peak_swap
        self.warningTime = raw.warning_time
        self.criticalTime = raw.critical_time
        self.averageCPU = raw.has_cpu != 0 ? raw.average_cpu : nil
        self.peakCPU = raw.has_cpu != 0 ? raw.peak_cpu : nil
        switch raw.verdict {
        case 1:  self.verdict = .enough
        case 2:  self.verdict = .tight
        case 3:  self.verdict = .short
        default: self.verdict = .collecting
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
        guard !samples.isEmpty else { return [] }
        return withUnsafeTemporaryAllocation(of: MrmHistorySample.self, capacity: samples.count) { buf in
            for i in samples.indices {
                let s = samples[i]
                buf[i] = MrmHistorySample(
                    time_ref_secs: s.time.timeIntervalSinceReferenceDate,
                    used_bytes:    s.usedBytes,
                    swap_bytes:    s.swapBytes,
                    pressure:      Int32(s.pressure),
                    cpu_load:      s.cpuLoad
                )
            }
            let list = mrm_rs_history_bins(buf.baseAddress, samples.count, slot)
            defer { mrm_rs_free_history_bins(list) }
            let count = Int(list.count)
            guard count > 0, let ptr = list.bins else { return [] }
            let rawBins = UnsafeBufferPointer(start: ptr, count: count)
            var result: [HistoryBin] = []
            result.reserveCapacity(count)
            for i in 0..<count {
                let b = rawBins[i]
                result.append(HistoryBin(
                    start: Date(timeIntervalSinceReferenceDate: b.start_ref_secs),
                    end: Date(timeIntervalSinceReferenceDate: b.end_ref_secs),
                    usedBytes: b.used_bytes,
                    swapBytes: b.swap_bytes,
                    cpuLoad: b.has_cpu != 0 ? b.cpu_load : nil,
                    pressure: MemoryPressureLevel(rawValue: Int(b.pressure)) ?? .unknown,
                    segment: Int(b.segment)
                ))
            }
            return result
        }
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
