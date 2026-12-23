//
//  MemoryHistory.swift
//  MacRAMMap
//
//  The last 7 days of RAM, swap, memory pressure and CPU, one sample a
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

    // The JSON keys of version 1.2 and older (see `migrateLegacyFile`).
    private enum CodingKeys: String, CodingKey {
        case time = "t", usedBytes = "u", appBytes = "a", wiredBytes = "w"
        case compressedBytes = "c", cachedBytes = "f", swapBytes = "s"
        case pressure = "p", cpuLoad = "l"
    }
}

// MARK: - Store

/// Seven days of samples, kept packed in the Rust core (24 bytes each, ~240 KB
/// for a full week) and written to `history.bin` in the same form. A
/// `history.json` left by version 1.2 or older is read once and then removed.
@MainActor
final class MemoryHistoryStore {
    nonisolated static let keepDuration: TimeInterval = 7 * 24 * 3600
    nonisolated static let fileName = "history.bin"
    nonisolated static let legacyFileName = "history.json"
    private let spacing: TimeInterval = 60
    private let saveInterval: TimeInterval = 10 * 60

    /// Bumped on every change, so readers can tell when to ask again.
    private(set) var version = 0

    // Owned by this object; freed once in deinit.
    nonisolated(unsafe) private let store: OpaquePointer? = mrm_rs_history_store_new()
    private var lastTime: Date?
    private var lastTicks: CPUTicks?
    private var isDirty = false
    private var lastSave: Date
    /// One write at a time, in order: quitting waits for a write under way.
    private let writer = DispatchQueue(label: "com.macrammap.history", qos: .utility)
    private let directory: URL?
    /// The file was written by a newer version of the app: leave it alone.
    private var isReadOnly = false

    private var fileURL: URL? { directory?.appendingPathComponent(Self.fileName) }

    convenience init() {
        self.init(directory: FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            // Per bundle ID, as usual on macOS ("com.macrammap.app").
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "MacRAMMap", isDirectory: true))
    }

    init(directory: URL?, now: Date = Date()) {
        self.directory = directory
        lastSave = now
        load(now: now)
    }

    deinit {
        mrm_rs_history_store_free(store)
    }

    var count: Int { Int(mrm_rs_history_store_count(store)) }

    /// A sample as stored (sizes rounded to 64 KB), oldest first.
    func sample(at index: Int) -> HistorySample? {
        var raw = MrmHistoryRecord()
        guard index >= 0, mrm_rs_history_store_get(store, index, &raw) else { return nil }
        return HistorySample(raw)
    }

    /// Adds a sample if a minute has passed since the last one. Cheap to call
    /// on every snapshot.
    func record(_ s: SystemMemorySnapshot, pressure: MemoryPressureLevel) {
        if let lastTime {
            // Going back by more than a minute means the clock was changed.
            let elapsed = s.timestamp.timeIntervalSince(lastTime)
            if elapsed < spacing - 2, elapsed > -spacing { return }
        }
        let load = lastTicks.flatMap { CPULoad.between($0, s.cpuTicks) }
        lastTicks = s.cpuTicks
        push(HistorySample(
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
        version &+= 1
        isDirty = true
        if abs(s.timestamp.timeIntervalSince(lastSave)) >= saveInterval {
            lastSave = s.timestamp
            save()
        }
    }

    private func push(_ sample: HistorySample) {
        var raw = sample.raw
        mrm_rs_history_store_push(store, &raw)
        lastTime = sample.time
    }

    func clear() {
        mrm_rs_history_store_clear(store)
        lastTime = nil
        version &+= 1
        isDirty = true
        save()
    }

    func shrink() {
        mrm_rs_history_store_shrink(store)
    }

    // MARK: Reading

    /// The verdict and figures for the samples since `start`.
    func summary(since start: Date) -> HistorySummary {
        var raw = MrmHistorySummary()
        mrm_rs_history_store_summary(store, start.timeIntervalSinceReferenceDate, &raw)
        return HistorySummary(raw)
    }

    /// Chart slots for the samples since `start`.
    func bins(since start: Date, slot: TimeInterval) -> [HistoryBin] {
        HistoryBin.decode(mrm_rs_history_store_bins(store, start.timeIntervalSinceReferenceDate, slot))
    }

    /// Swap in use at the first sample since `start`.
    func swapBytes(since start: Date) -> UInt64? {
        var bytes: UInt64 = 0
        return mrm_rs_history_store_swap_since(store, start.timeIntervalSinceReferenceDate, &bytes) ? bytes : nil
    }

    // MARK: Files

    /// Writes in the background if anything changed.
    func save() {
        guard isDirty, !isReadOnly, let fileURL else { return }
        isDirty = false
        let data = encoded()
        writer.async { _ = Self.write(data, to: fileURL) }
    }

    /// Writes before returning: used when the app quits. false when the file
    /// could not be (or must not be) written.
    @discardableResult
    func saveNow() -> Bool {
        guard !isReadOnly, let fileURL else { return false }
        let data = isDirty ? encoded() : nil
        isDirty = false
        return writer.sync { data.map { Self.write($0, to: fileURL) } ?? true }
    }

    /// The file's contents, handed over without another copy.
    private func encoded() -> Data {
        Self.data(owning: mrm_rs_history_store_encode(store))
    }

    // nonisolated: Data frees the buffer on whichever thread drops it last,
    // and Swift 6 traps if a main-actor closure runs off the main thread.
    nonisolated private static func data(owning buffer: MrmByteBuffer) -> Data {
        guard buffer.len > 0, let bytes = buffer.data else {
            mrm_rs_free_bytes(buffer)
            return Data()
        }
        nonisolated(unsafe) let owned = buffer
        return Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: bytes), count: buffer.len,
                    deallocator: .custom { _, _ in mrm_rs_free_bytes(owned) })
    }

    nonisolated private static func write(_ data: Data, to url: URL) -> Bool {
        autoreleasepool {
            do {
                try FileManager.default.createDirectory(
                    at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: url, options: .atomic)
                return true
            } catch {
                // History is a convenience: losing a save is not worth a dialog.
                return false
            }
        }
    }

    private func load(now: Date) {
        autoreleasepool {
            if let fileURL, let data = try? Data(contentsOf: fileURL) {
                let status = data.withUnsafeBytes {
                    mrm_rs_history_store_decode(store, $0.bindMemory(to: UInt8.self).baseAddress, $0.count)
                }
                isReadOnly = status == 2
            }
            lastTime = sample(at: count - 1)?.time
            migrateLegacyFile()
            mrm_rs_history_store_expire(store, now.timeIntervalSinceReferenceDate)
            mrm_rs_history_store_shrink(store)
        }
    }

    /// Takes over the JSON file of version 1.2 and older. It is removed only
    /// once its samples are safely in the new file. Both can exist if an old
    /// version ran again in between: only the newer samples are then added.
    private func migrateLegacyFile() {
        guard !isReadOnly, let legacy = directory?.appendingPathComponent(Self.legacyFileName),
              let data = try? Data(contentsOf: legacy),
              let samples = try? JSONDecoder().decode([HistorySample].self, from: data)
        else { return }
        for sample in samples.sorted(by: { $0.time < $1.time }) {
            if let lastTime, sample.time <= lastTime { continue }
            push(sample)
        }
        isDirty = true
        if saveNow() { try? FileManager.default.removeItem(at: legacy) }
    }
}

extension HistorySample {
    init(_ raw: MrmHistoryRecord) {
        self.init(
            time: Date(timeIntervalSinceReferenceDate: raw.time_ref_secs),
            usedBytes: raw.used_bytes,
            appBytes: raw.app_bytes,
            wiredBytes: raw.wired_bytes,
            compressedBytes: raw.compressed_bytes,
            cachedBytes: raw.cached_bytes,
            swapBytes: raw.swap_bytes,
            pressure: Int(raw.pressure),
            cpuLoad: raw.cpu_load
        )
    }

    var raw: MrmHistoryRecord {
        MrmHistoryRecord(
            time_ref_secs: time.timeIntervalSinceReferenceDate,
            used_bytes: usedBytes,
            app_bytes: appBytes,
            wired_bytes: wiredBytes,
            compressed_bytes: compressedBytes,
            cached_bytes: cachedBytes,
            swap_bytes: swapBytes,
            pressure: Int32(clamping: pressure),
            cpu_load: cpuLoad
        )
    }
}

// MARK: - Summary

/// What the history says, for the "24 giờ qua" card (and its other ranges).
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
        self.init(raw)
    }

    init(_ raw: MrmHistorySummary) {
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

/// History averaged into fixed slots for the charts: 144 points for a day
/// instead of 1 440, 168 for a week instead of 10 080.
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
            return decode(mrm_rs_history_bins(buf.baseAddress, samples.count, slot))
        }
    }

    /// Copies the core's bins and frees them.
    static func decode(_ list: MrmHistoryBinList) -> [HistoryBin] {
        defer { mrm_rs_free_history_bins(list) }
        guard list.count > 0, let ptr = list.bins else { return [] }
        return UnsafeBufferPointer(start: ptr, count: Int(list.count)).map { b in
            HistoryBin(
                start: Date(timeIntervalSinceReferenceDate: b.start_ref_secs),
                end: Date(timeIntervalSinceReferenceDate: b.end_ref_secs),
                usedBytes: b.used_bytes,
                swapBytes: b.swap_bytes,
                cpuLoad: b.has_cpu != 0 ? b.cpu_load : nil,
                pressure: MemoryPressureLevel(rawValue: Int(b.pressure)) ?? .unknown,
                segment: Int(b.segment)
            )
        }
    }
}

// MARK: - Range

/// How far back the history card on Hiệu năng looks (1, 6, 24 hours or 7 days).
enum HistoryRange: String, CaseIterable, Identifiable, Sendable {
    case oneHour = "1h"
    case sixHours = "6h"
    case day = "24h"
    case week = "7d"

    static let defaultsKey = "historyRange"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .oneHour:  String(localized: "1 giờ")
        case .sixHours: String(localized: "6 giờ")
        case .day:      String(localized: "24 giờ")
        case .week:     String(localized: "7 ngày")
        }
    }

    var duration: TimeInterval {
        switch self {
        case .oneHour:  3_600
        case .sixHours: 6 * 3_600
        case .day:      24 * 3_600
        case .week:     7 * 24 * 3_600
        }
    }

    /// Chart slot: 60–168 points whatever the range.
    var slot: TimeInterval {
        switch self {
        case .oneHour:  60
        case .sixHours: 5 * 60
        case .day:      10 * 60
        case .week:     3_600
        }
    }

    var slotTitle: String {
        switch self {
        case .oneHour:  String(localized: "1 phút")
        case .sixHours: String(localized: "5 phút")
        case .day:      String(localized: "10 phút")
        case .week:     String(localized: "1 giờ")
        }
    }

    /// Spacing of the time-axis labels.
    var axisStep: TimeInterval {
        switch self {
        case .oneHour:  15 * 60
        case .sixHours: 3_600
        case .day:      3 * 3_600
        case .week:     24 * 3_600
        }
    }

    /// Axis marks on the local clock (:00, :15 … every hour, 3 hours or midnight),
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
