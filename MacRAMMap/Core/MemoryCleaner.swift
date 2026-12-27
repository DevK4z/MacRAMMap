//
//  MemoryCleaner.swift
//  MacRAMMap
//
//  Implements RAMMap-style "Empty" memory reclamation actions tailored to
//  macOS XNU:
//    • Empty File Cache & Inactive Memory (/usr/sbin/purge)
//    • Simulate Memory Pressure Warning / Critical (/usr/bin/memory_pressure -S)
//    • Smart Clean All (Pressure Warning + Purge + malloc_zone_pressure_relief)
//
//  All of them need root: see CleanPermission for how they get it, with a
//  password each time or, once the user allows it, without.
//

import Foundation
import Darwin

// MARK: - Clean Actions

enum MemoryCleanAction: String, CaseIterable, Identifiable, Sendable {
    case cleanAll                 = "cleanAll"
    case purgeFileCache           = "purgeFileCache"
    case simulatePressureWarning  = "simulatePressureWarning"
    case simulatePressureCritical = "simulatePressureCritical"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .cleanAll:                 String(localized: "Dọn RAM nhanh")
        case .purgeFileCache:           String(localized: "Xoá bộ nhớ đệm tệp")
        case .simulatePressureWarning:  String(localized: "Yêu cầu ứng dụng nhả bộ nhớ đệm")
        case .simulatePressureCritical: String(localized: "Ép tất cả ứng dụng nhả bộ nhớ đệm")
        }
    }

    var subtitle: String {
        switch self {
        case .cleanAll:
            String(localized: "Yêu cầu các ứng dụng nhả bộ nhớ đệm rồi xoá bộ nhớ đệm tệp. Ứng dụng có thể chậm một chút khi đọc lại tệp; macOS sẽ nạp lại bộ nhớ đệm sau vài giây.")
        case .purgeFileCache:
            String(localized: "Chạy lệnh purge để xoá bộ nhớ đệm ổ đĩa. RAM chỉ trống được trong chốc lát vì tệp sẽ được đọc lại.")
        case .simulatePressureWarning:
            String(localized: "Báo cho các ứng dụng bỏ phần bộ nhớ đệm có thể huỷ, không đóng ứng dụng nào.")
        case .simulatePressureCritical:
            String(localized: "Buộc mọi ứng dụng bỏ bộ nhớ đệm mạnh tay. Chủ yếu để thử nghiệm; máy sẽ chậm một lúc khi bộ nhớ đệm được tạo lại.")
        }
    }

    /// Shown before cleaning when RAM is not under pressure.
    static let notNeededWarning =
        String(localized: "RAM đang không thiếu nên không có gì cần giải phóng. Xoá bộ nhớ đệm chỉ khiến ứng dụng phải đọc lại tệp từ ổ đĩa (chậm hơn một chút), và macOS sẽ nạp lại nó sau vài giây.\n\nMuốn giải phóng RAM thật sự, hãy thoát một ứng dụng bạn không dùng.")

    var systemImage: String {
        switch self {
        case .cleanAll:                 "sparkles"
        case .purgeFileCache:           "externaldrive.badge.minus"
        case .simulatePressureWarning:  "exclamationmark.triangle"
        case .simulatePressureCritical: "flame"
        }
    }

    /// What it runs as root, in this order.
    var commands: [RootCommand] {
        switch self {
        case .cleanAll:                 [.warnApps, .purge]
        case .purgeFileCache:           [.purge]
        case .simulatePressureWarning:  [.warnApps]
        case .simulatePressureCritical: [.pressApps]
        }
    }

    /// macOS reports a shortage of RAM while it runs that is not real.
    var simulatesPressure: Bool { commands != [.purge] }
}

// MARK: - Clean Result

struct MemoryCleanResult: Identifiable, Sendable {
    let id = UUID()
    let action: MemoryCleanAction
    let timestamp: Date
    let duration: TimeInterval
    let before: SystemMemorySnapshot
    let after: SystemMemorySnapshot

    /// Positive means more free RAM after cleaning.
    var freeGainBytes: Int64 {
        Int64(after.freeBytes) &- Int64(before.freeBytes)
    }

    /// Positive means total used RAM dropped.
    var usedReducedBytes: Int64 {
        Int64(before.usedBytes) &- Int64(after.usedBytes)
    }

    /// Positive means file-backed page cache shrank.
    var fileCacheFreedBytes: Int64 {
        Int64(before.externalBytes) &- Int64(after.externalBytes)
    }

    /// Positive means inactive pages dropped.
    var inactiveFreedBytes: Int64 {
        Int64(before.inactiveBytes) &- Int64(after.inactiveBytes)
    }

    /// Positive means purgeable memory dropped.
    var purgeableFreedBytes: Int64 {
        Int64(before.purgeableBytes) &- Int64(after.purgeableBytes)
    }
}

// MARK: - Errors

enum MemoryCleanError: LocalizedError, Equatable {
    case cancelledByUser
    case executionFailed(Int32, String)
    /// The password was right, but macOS does not use the saved rule.
    case permissionNotSaved

    var errorDescription: String? {
        switch self {
        case .cancelledByUser:
            String(localized: "Đã huỷ xác thực, bộ nhớ không thay đổi.")
        case .executionFailed(let status, let stderr):
            stderr.isEmpty
                ? String(localized: "Dọn RAM thất bại (mã lỗi \(status)).")
                : String(localized: "Dọn RAM thất bại (mã lỗi \(status)): \(stderr)")
        case .permissionNotSaved:
            String(localized: "macOS không lưu được quyền này nên lần dọn sau vẫn cần mật khẩu.")
        }
    }
}

// MARK: - Cleaner Actor

actor MemoryCleaner {

    /// Execute the requested memory clean action off the main thread,
    /// capturing before/after snapshots to report exact reclaimed bytes.
    static func execute(_ action: MemoryCleanAction, access: CleanPermission.Access) async throws -> MemoryCleanResult {
        try await Task.detached(priority: .userInitiated) {
            let start = Date()
            let before = try SystemMemoryCollector.captureSnapshot()

            // Release MacRAMMap's own malloc zone pressure first (no root needed)
            malloc_zone_pressure_relief(nil, 0)

            try CleanPermission.system.run(action.commands, access: access)

            // Give the kernel a short beat to finish accounting purged pages
            try await Task.sleep(for: .milliseconds(350))
            let after = try SystemMemoryCollector.captureSnapshot()

            return MemoryCleanResult(
                action: action,
                timestamp: Date(),
                duration: Date().timeIntervalSince(start),
                before: before,
                after: after
            )
        }.value
    }

    /// Cài đặt → "Dọn RAM không cần nhập mật khẩu".
    static func setPermission(_ allowed: Bool) async throws {
        try await Task.detached(priority: .userInitiated) {
            if allowed { try CleanPermission.system.grant() } else { try CleanPermission.system.revoke() }
        }.value
    }
}
