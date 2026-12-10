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

    /// "MacRAMMap 2026-12-10 09.30.macrammap"
    static func suggestedFileName(for date: Date, extension ext: String = "macrammap", prefix: String = "MacRAMMap") -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH.mm"
        return "\(prefix) \(formatter.string(from: date)).\(ext)"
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

    static func csv(for processes: [ProcessMemoryInfo]) -> String {
        var lines = [header.map { escape($0) }.joined(separator: ",")]
        for p in processes.sorted(by: { $0.physicalFootprint > $1.physicalFootprint }) {
            let fields = [
                escape(text: p.name),
                escape(text: p.appName ?? ""),
                String(p.pid),
                escape(text: p.user),
                String(p.physicalFootprint),
                mb(p.physicalFootprint),
                mb(p.residentSize),
                mb(p.compressedSize),
                String(format: "%.1f", p.cpuPercent),
                String(format: "%.2f", Double(p.cpuTimeNanos) / 1_000_000_000),
                escape(text: p.executablePath ?? ""),
            ]
            lines.append(fields.joined(separator: ","))
        }
        return lines.joined(separator: "\r\n") + "\r\n"
    }

    /// The file's bytes: BOM + CSV.
    static func data(for processes: [ProcessMemoryInfo]) -> Data {
        Data([0xEF, 0xBB, 0xBF]) + Data(csv(for: processes).utf8)
    }

    private static func mb(_ bytes: UInt64) -> String {
        String(format: "%.1f", Double(bytes) / 1_048_576)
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
