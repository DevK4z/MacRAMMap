//
//  MemorySnapshotFile.swift
//  MacRAMMap
//
//  Snapshots (.macrammap): the system counters and every process at one
//  moment, saved as LZFSE-compressed JSON (UTType com.macrammap.snapshot,
//  declared in Info.plist). Two snapshots — or one and now — are compared
//  in total and app by app. Also the CSV export of the process list.
//  Everything here is pure logic, independent of the UI.
//

import Foundation
import UniformTypeIdentifiers
#if SWIFT_PACKAGE
import MachHelpers
#endif

extension UTType {
    /// A MacRAMMap snapshot file (.macrammap).
    static let macRAMMapSnapshot = UTType(exportedAs: "com.macrammap.snapshot", conformingTo: .data)
}

// MARK: - File

enum SnapshotFileError: LocalizedError {
    case unreadable
    case newerVersion(Int)

    var errorDescription: String? {
        switch self {
        case .unreadable:
            String(localized: "Tệp không phải snapshot MacRAMMap hoặc đã bị hỏng.")
        case .newerVersion(let version):
            String(localized: "Tệp được tạo bởi phiên bản MacRAMMap mới hơn (định dạng \(version)). Hãy cập nhật MacRAMMap.")
        }
    }
}

struct MemorySnapshotFile: Codable, Sendable {
    static let currentVersion = 1

    var version: Int = MemorySnapshotFile.currentVersion
    let createdAt: Date
    let machineModel: String
    let appVersion: String
    let system: SystemMemorySnapshot
    /// Every process, one row each (not grouped by app).
    let processes: [ProcessMemoryInfo]

    /// LZFSE-compressed JSON: ~350 processes take about 30 KB.
    func encoded() throws -> Data {
        let json = try JSONEncoder().encode(self)
        return try (json as NSData).compressed(using: .lzfse) as Data
    }

    /// Reads a compressed file, or plain JSON.
    static func decode(_ data: Data) throws -> MemorySnapshotFile {
        let json: Data
        if data.first == UInt8(ascii: "{") {
            json = data
        } else {
            guard let unpacked = try? (data as NSData).decompressed(using: .lzfse) as Data else {
                throw SnapshotFileError.unreadable
            }
            json = unpacked
        }
        let file: MemorySnapshotFile
        do {
            file = try JSONDecoder().decode(MemorySnapshotFile.self, from: json)
        } catch {
            throw SnapshotFileError.unreadable
        }
        guard file.version <= currentVersion else { throw SnapshotFileError.newerVersion(file.version) }
        return file
    }

    /// "MacRAMMap 2026-12-10 09.30.macrammap" without allocating a DateFormatter.
    static func suggestedFileName(for date: Date, extension ext: String = "macrammap", prefix: String = "MacRAMMap") -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        @inline(__always) func pad2(_ v: Int) -> String { v < 10 ? "0\(v)" : "\(v)" }
        let y = c.year ?? 2000
        return "\(prefix) \(y)-\(pad2(c.month ?? 1))-\(pad2(c.day ?? 1)) \(pad2(c.hour ?? 0)).\(pad2(c.minute ?? 0)).\(ext)"
    }
}

// MARK: - Comparison

/// What changed between two moments: in total and app by app.
struct SnapshotComparison: Identifiable, Sendable {
    struct Side: Sendable {
        /// "Bây giờ", or the file name.
        let label: String
        let system: SystemMemorySnapshot
        let processes: [ProcessMemoryInfo]

        var date: Date { system.timestamp }
    }

    struct Metric: Identifiable, Sendable {
        var id: String { name }
        let name: String
        let before: UInt64
        let after: UInt64
        /// false for free RAM, where more is better.
        var higherIsWorse = true
        var change: Int64 { Int64(clamping: after) &- Int64(clamping: before) }
    }

    struct AppDelta: Identifiable, Sendable {
        /// `MemoryInsightsEngine.historyKey` of the app row.
        let id: String
        let name: String
        let appBundlePath: String?
        /// nil: not running at that moment.
        let before: UInt64?
        let after: UInt64?
        let processCountBefore: Int
        let processCountAfter: Int

        var change: Int64 { Int64(clamping: after ?? 0) &- Int64(clamping: before ?? 0) }
        var isNew: Bool { before == nil }
        var isGone: Bool { after == nil }
    }

    let id = UUID()
    let before: Side
    let after: Side
    let metrics: [Metric]
    /// Biggest change (either way) first.
    let apps: [AppDelta]

    init(before: Side, after: Side) {
        // Older on the left, whatever order the files were picked in.
        let (a, b) = before.date <= after.date ? (before, after) : (after, before)
        self.before = a
        self.after = b
        self.metrics = Self.metrics(a.system, b.system)
        self.apps = Self.appDeltas(a.processes, b.processes)
    }

    var timeBetween: TimeInterval { after.date.timeIntervalSince(before.date) }

    var usedChange: Int64 {
        Int64(clamping: after.system.usedBytes) &- Int64(clamping: before.system.usedBytes)
    }

    private static func metrics(_ a: SystemMemorySnapshot, _ b: SystemMemorySnapshot) -> [Metric] {
        [
            Metric(name: String(localized: "RAM đang dùng"), before: a.usedBytes, after: b.usedBytes),
            Metric(name: String(localized: "Bộ nhớ ứng dụng"), before: a.appMemoryBytes, after: b.appMemoryBytes),
            Metric(name: String(localized: "Đã nén"), before: a.compressorBytes, after: b.compressorBytes),
            Metric(name: String(localized: "Cố định (wired)"), before: a.wiredBytes, after: b.wiredBytes),
            Metric(name: String(localized: "Bộ nhớ đệm tệp"), before: a.cachedFilesBytes, after: b.cachedFilesBytes),
            Metric(name: "Swap", before: a.swapUsed, after: b.swapUsed),
            Metric(name: String(localized: "Trống"), before: a.freeBytes, after: b.freeBytes, higherIsWorse: false),
        ]
    }

    static func appDeltas(_ before: [ProcessMemoryInfo], _ after: [ProcessMemoryInfo]) -> [AppDelta] {
        func rows(_ processes: [ProcessMemoryInfo]) -> [String: ProcessMemoryInfo] {
            var result: [String: ProcessMemoryInfo] = [:]
            for row in ProcessMemoryCollector.groupByApp(processes) {
                result[MemoryInsightsEngine.historyKey(for: row)] = row
            }
            return result
        }
        let a = rows(before)
        let b = rows(after)
        var deltas: [AppDelta] = []
        for key in Set(a.keys).union(b.keys) {
            let old = a[key]
            let new = b[key]
            guard let any = new ?? old else { continue }
            deltas.append(AppDelta(
                id: key,
                name: any.displayName,
                appBundlePath: any.appBundlePath,
                before: old?.physicalFootprint,
                after: new?.physicalFootprint,
                processCountBefore: old?.memberCount ?? 0,
                processCountAfter: new?.memberCount ?? 0
            ))
        }
        return deltas.sorted {
            let l = $0.change.magnitude, r = $1.change.magnitude
            return l != r ? l > r : $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }
}

// MARK: - CSV

/// The process list as CSV (RFC 4180): comma separated, quoted where
/// needed, CRLF line ends, UTF-8 with a BOM so Excel reads Vietnamese.
/// Numbers use a dot for decimals, as spreadsheets expect in CSV.
enum ProcessCSVExporter {
    static let header = [
        String(localized: "Tên"), String(localized: "Ứng dụng"), "PID", String(localized: "Tài khoản"),
        String(localized: "Bộ nhớ (byte)"), String(localized: "Bộ nhớ (MB)"), String(localized: "Thường trú (MB)"), String(localized: "Đã nén (MB)"),
        "% CPU", String(localized: "Thời gian CPU (giây)"), String(localized: "Đường dẫn"),
    ]

    private static let encodedHeaderLine: [UInt8] = Array(
        header.map { escape($0) }.joined(separator: ",").utf8
    )

    static func csv(for processes: [ProcessMemoryInfo]) -> String {
        let bytes = exportBytes(for: processes, includeBOM: false)
        return String(decoding: bytes, as: UTF8.self)
    }

    /// The file's bytes: BOM + CSV.
    static func data(for processes: [ProcessMemoryInfo]) -> Data {
        exportBytes(for: processes, includeBOM: true)
    }

    /// Packs process text fields into a single scratch buffer and delegates
    /// sorting, RFC 4180 escaping, formula defusing, and formatting to Rust.
    private static func exportBytes(for processes: [ProcessMemoryInfo], includeBOM: Bool) -> Data {
        let count = processes.count
        var scratch: [UInt8] = []
        scratch.reserveCapacity(count * 96 + 1)

        struct SliceRef { let off: Int; let len: Int }
        var nameRefs: [SliceRef] = []; nameRefs.reserveCapacity(count)
        var appRefs:  [SliceRef] = []; appRefs.reserveCapacity(count)
        var userRefs: [SliceRef] = []; userRefs.reserveCapacity(count)
        var exeRefs:  [SliceRef] = []; exeRefs.reserveCapacity(count)

        @inline(__always)
        func pack(_ s: String?) -> SliceRef {
            guard let s, !s.isEmpty else { return SliceRef(off: 0, len: 0) }
            let start = scratch.count
            scratch.append(contentsOf: s.utf8)
            return SliceRef(off: start, len: scratch.count - start)
        }

        for p in processes {
            nameRefs.append(pack(p.name))
            appRefs.append(pack(p.appName))
            userRefs.append(pack(p.user))
            exeRefs.append(pack(p.executablePath))
        }
        // Guarantee a non-null base pointer even when `processes` is empty.
        if scratch.isEmpty { scratch.append(0) }

        return scratch.withUnsafeBufferPointer { strBuf in
            let base = UnsafeRawPointer(strBuf.baseAddress!).assumingMemoryBound(to: CChar.self)
            return encodedHeaderLine.withUnsafeBufferPointer { hdrBuf in
                withUnsafeTemporaryAllocation(of: MrmCsvProcessInput.self, capacity: max(count, 1)) { rows in
                    for i in 0..<count {
                        let p = processes[i]
                        let nr = nameRefs[i], ar = appRefs[i], ur = userRefs[i], er = exeRefs[i]
                        rows[i] = MrmCsvProcessInput(
                            pid:                p.pid,
                            name:               nr.len > 0 ? base.advanced(by: nr.off) : nil,
                            name_len:           nr.len,
                            app_name:           ar.len > 0 ? base.advanced(by: ar.off) : nil,
                            app_name_len:       ar.len,
                            user:               ur.len > 0 ? base.advanced(by: ur.off) : nil,
                            user_len:           ur.len,
                            exe_path:           er.len > 0 ? base.advanced(by: er.off) : nil,
                            exe_path_len:       er.len,
                            physical_footprint: p.physicalFootprint,
                            resident_size:      p.residentSize,
                            compressed_size:    p.compressedSize,
                            cpu_percent:        p.cpuPercent,
                            cpu_time_nanos:     p.cpuTimeNanos
                        )
                    }
                    let out = mrm_rs_export_csv(
                        rows.baseAddress,
                        count,
                        hdrBuf.baseAddress,
                        hdrBuf.count,
                        includeBOM
                    )
                    defer { mrm_rs_free_bytes(out) }
                    guard out.len > 0, let ptr = out.data else { return Data() }
                    return Data(bytes: ptr, count: Int(out.len))
                }
            }
        }
    }

    /// A text field: like `escape`, and a value starting with = + - @ gets a
    /// leading apostrophe so a spreadsheet never runs it as a formula
    /// (login shells are named "-zsh").
    static func escape(text: String) -> String {
        guard let first = text.first, "=+-@".contains(first) else { return escape(text) }
        return escape("'" + text)
    }

    /// Quotes a field containing a comma, quote or line break.
    static func escape(_ field: String) -> String {
        // isNewline: "\r\n" is a single Character in Swift.
        guard field.contains(where: { $0 == "," || $0 == "\"" || $0.isNewline }) else { return field }
        return "\"" + field.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}
