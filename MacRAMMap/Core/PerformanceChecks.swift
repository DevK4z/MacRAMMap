//
//  PerformanceChecks.swift
//  MacRAMMap
//
//  "Kiểm tra nhanh": the usual reasons a Mac feels slow, each checked
//  against live data and turned into one line with a verdict and, where
//  there is one, the action that fixes it.
//
//  Pure: everything comes in through PerformanceInputs, so the checks run
//  on the main actor in microseconds and are easy to reason about.
//

import Foundation

enum CheckLevel: Int, Comparable, Sendable {
    case good, info, warning, critical
    static func < (a: CheckLevel, b: CheckLevel) -> Bool { a.rawValue < b.rawValue }
}

enum PerformanceAction: Equatable, Sendable {
    /// Quit this app (the view checks whether it may be quit).
    case quit(ProcessMemoryInfo)
    case showApps
    case openStorageSettings
    case openBatterySettings
}

struct PerformanceCheck: Identifiable, Equatable, Sendable {
    let id: String
    let systemImage: String
    let title: String
    /// One or two words: "Đủ dùng", "Nóng".
    let status: String
    let detail: String
    let level: CheckLevel
    var action: PerformanceAction? = nil
    var actionTitle: String? = nil
}

struct PerformanceInputs {
    let snapshot: SystemMemorySnapshot?
    let pressure: MemoryPressureLevel
    let cpuLoad: CPULoad?
    let activeCPUs: Int
    let hogs: [CPUHog]
    let leaks: [LeakSuspect]
    let suggestions: [QuitSuggestion]
    let thermalState: ProcessInfo.ThermalState
    let isLowPowerMode: Bool
    let disk: DiskStatus?
    let bootTime: Date?
    /// Swap growth over the last 10 minutes, from the history.
    let swapGrowth: UInt64
}

enum PerformanceChecker {

    /// Problems first, then notes, then what is fine.
    static func evaluate(_ input: PerformanceInputs, now: Date = Date()) -> [PerformanceCheck] {
        var checks = [
            memory(input),
            cpu(input),
            swap(input),
            thermal(input),
            leaks(input),
            power(input),
        ]
        if let disk = disk(input) { checks.append(disk) }
        if let uptime = uptime(input, now: now) { checks.append(uptime) }
        // Stable sort: same-level checks keep their order.
        return checks.enumerated()
            .sorted { $0.element.level != $1.element.level ? $0.element.level > $1.element.level : $0.offset < $1.offset }
            .map(\.element)
    }

    // MARK: - Checks

    private static func memory(_ i: PerformanceInputs) -> PerformanceCheck {
        let used = i.snapshot.map { String(localized: "\(ByteFormatter.format($0.usedBytes)) / \(ByteFormatter.format($0.totalPhysicalMemory, style: .gib)) đang dùng.") } ?? ""
        let fix: (PerformanceAction, String) = i.suggestions.first.map {
            (.quit($0.group), String(localized: "Thoát \($0.group.displayName) (\(ByteFormatter.format($0.group.physicalFootprint)))"))
        } ?? (.showApps, String(localized: "Xem ứng dụng"))

        switch i.pressure {
        case .critical:
            return PerformanceCheck(
                id: "memory", systemImage: "memorychip", title: String(localized: "Bộ nhớ (RAM)"), status: String(localized: "Thiếu nghiêm trọng"),
                detail: String(localized: "macOS phải nén và ghi RAM ra ổ đĩa liên tục nên máy chậm rõ. Thoát bớt ứng dụng để lấy lại RAM. \(used)"),
                level: .critical, action: fix.0, actionTitle: fix.1)
        case .warning:
            return PerformanceCheck(
                id: "memory", systemImage: "memorychip", title: String(localized: "Bộ nhớ (RAM)"), status: String(localized: "Sắp hết"),
                detail: String(localized: "RAM sắp hết, macOS đang nén dữ liệu để xoay xở. Thoát một ứng dụng không dùng sẽ giải phóng RAM ngay. \(used)"),
                level: .warning, action: fix.0, actionTitle: fix.1)
        default:
            return PerformanceCheck(
                id: "memory", systemImage: "memorychip", title: String(localized: "Bộ nhớ (RAM)"), status: String(localized: "Đủ dùng"),
                detail: String(localized: "Áp lực bộ nhớ Bình thường: các ứng dụng có đủ RAM. \(used)"),
                level: .good)
        }
    }

    private static func cpu(_ i: PerformanceInputs) -> PerformanceCheck {
        if let hog = i.hogs.first {
            let others = i.hogs.count > 1 ? String(localized: " Còn \(i.hogs.count - 1) ứng dụng khác cũng đang ngốn CPU.") : ""
            let note = hog.isFrontmost ? String(localized: " Đây là ứng dụng bạn đang dùng, có thể nó đang làm việc nặng.") : ""
            return PerformanceCheck(
                id: "cpu", systemImage: "cpu", title: "CPU", status: String(localized: "Có ứng dụng ngốn CPU"),
                detail: String(localized: "\(hog.group.displayName): \(hog.summary). Máy sẽ nóng, quạt kêu và hao pin.\(note)\(others)"),
                level: .warning, action: .quit(hog.group), actionTitle: String(localized: "Thoát \(hog.group.displayName)"))
        }
        guard let load = i.cpuLoad else {
            return PerformanceCheck(id: "cpu", systemImage: "cpu", title: "CPU", status: String(localized: "Đang đo"),
                                    detail: String(localized: "Cần thêm vài giây để đo mức dùng CPU."), level: .good)
        }
        let percent = ByteFormatter.formatPercent(load.total * 100)
        if load.total >= 0.85 {
            return PerformanceCheck(
                id: "cpu", systemImage: "cpu", title: "CPU", status: String(localized: "Đang bận"),
                detail: String(localized: "CPU đang dùng \(percent) công suất của cả \(i.activeCPUs) nhân. Nếu kéo dài, xem ứng dụng nào dùng nhiều CPU nhất ở thẻ bên dưới."),
                level: .info)
        }
        return PerformanceCheck(
            id: "cpu", systemImage: "cpu", title: "CPU", status: String(localized: "Rảnh"),
            detail: String(localized: "CPU đang dùng \(percent) công suất của cả \(i.activeCPUs) nhân, không có ứng dụng nào ngốn CPU kéo dài."),
            level: .good)
    }

    private static func swap(_ i: PerformanceInputs) -> PerformanceCheck {
        guard let s = i.snapshot else {
            return PerformanceCheck(id: "swap", systemImage: "externaldrive", title: "Swap", status: String(localized: "Đang đo"),
                                    detail: String(localized: "Chưa có số liệu."), level: .good)
        }
        if i.swapGrowth >= 1 << 30 {
            return PerformanceCheck(
                id: "swap", systemImage: "externaldrive", title: "Swap", status: String(localized: "Đang tăng nhanh"),
                detail: String(localized: "Swap tăng \(ByteFormatter.format(i.swapGrowth)) trong 10 phút qua: máy đang dùng ổ đĩa thay cho RAM nên chậm hơn. Thoát bớt ứng dụng lớn."),
                level: .warning, action: .showApps, actionTitle: String(localized: "Xem ứng dụng"))
        }
        let large = max(UInt64(4) << 30, s.totalPhysicalMemory / 4)
        if s.swapUsed >= large {
            return PerformanceCheck(
                id: "swap", systemImage: "externaldrive", title: "Swap", status: String(localized: "Dùng nhiều"),
                detail: String(localized: "Đang có \(ByteFormatter.format(s.swapUsed)) dữ liệu cũ, ít dùng nằm trên ổ đĩa. Không đáng lo khi không tăng thêm; nó giảm khi ứng dụng thoát và hết hẳn khi khởi động lại máy."),
                level: .info)
        }
        return PerformanceCheck(
            id: "swap", systemImage: "externaldrive", title: "Swap",
            status: s.swapUsed == 0 ? String(localized: "Không dùng") : String(localized: "Ít"),
            detail: s.swapUsed == 0
                ? String(localized: "Máy không phải dùng ổ đĩa thay cho RAM.")
                : String(localized: "Swap \(ByteFormatter.format(s.swapUsed)) và không tăng: máy hầu như không phải dùng ổ đĩa thay cho RAM."),
            level: .good)
    }

    private static func thermal(_ i: PerformanceInputs) -> PerformanceCheck {
        switch i.thermalState {
        case .critical:
            return PerformanceCheck(
                id: "thermal", systemImage: "thermometer.high", title: String(localized: "Nhiệt độ"), status: String(localized: "Rất nóng"),
                detail: String(localized: "macOS đang giảm tốc mạnh để bảo vệ máy. Thoát ứng dụng nặng, để máy nơi thoáng, tránh kê trên chăn gối."),
                level: .critical)
        case .serious:
            return PerformanceCheck(
                id: "thermal", systemImage: "thermometer.high", title: String(localized: "Nhiệt độ"), status: String(localized: "Nóng"),
                detail: String(localized: "macOS đang giảm tốc CPU để hạ nhiệt nên máy chậm hơn. Thoát ứng dụng ngốn CPU và để máy nơi thoáng."),
                level: .warning)
        case .fair:
            return PerformanceCheck(
                id: "thermal", systemImage: "thermometer.medium", title: String(localized: "Nhiệt độ"), status: String(localized: "Hơi ấm"),
                detail: String(localized: "Máy hơi ấm nhưng chưa bị giảm tốc."), level: .info)
        default:
            return PerformanceCheck(
                id: "thermal", systemImage: "thermometer.low", title: String(localized: "Nhiệt độ"), status: String(localized: "Bình thường"),
                detail: String(localized: "Máy không nóng, chạy hết tốc độ."), level: .good)
        }
    }

    private static func leaks(_ i: PerformanceInputs) -> PerformanceCheck {
        guard let leak = i.leaks.first else {
            return PerformanceCheck(
                id: "leaks", systemImage: "chart.line.uptrend.xyaxis", title: String(localized: "Rò rỉ bộ nhớ"), status: String(localized: "Không có"),
                detail: String(localized: "Không có ứng dụng nào dùng RAM tăng mãi không giảm."), level: .good)
        }
        let others = i.leaks.count > 1 ? String(localized: " Có thêm \(i.leaks.count - 1) tiến trình khác tương tự.") : ""
        return PerformanceCheck(
            id: "leaks", systemImage: "chart.line.uptrend.xyaxis", title: String(localized: "Rò rỉ bộ nhớ"), status: String(localized: "Nghi bị rò rỉ"),
            detail: String(localized: "\(leak.displayName): \(leak.summary) và chưa giảm. Khởi động lại ứng dụng sẽ lấy lại phần RAM này.\(others)"),
            level: .warning, action: .showApps, actionTitle: String(localized: "Xem ứng dụng"))
    }

    private static func power(_ i: PerformanceInputs) -> PerformanceCheck {
        i.isLowPowerMode
            ? PerformanceCheck(
                id: "power", systemImage: "battery.25percent", title: String(localized: "Chế độ năng lượng"), status: String(localized: "Tiết kiệm pin"),
                detail: String(localized: "Chế độ nguồn điện thấp đang bật: macOS giảm tốc độ để tiết kiệm pin. Tắt nó khi cần máy chạy nhanh."),
                level: .info, action: .openBatterySettings, actionTitle: String(localized: "Mở cài đặt Pin"))
            : PerformanceCheck(
                id: "power", systemImage: "bolt.fill", title: String(localized: "Chế độ năng lượng"), status: String(localized: "Đầy đủ"),
                detail: String(localized: "Chế độ nguồn điện thấp đang tắt, máy chạy hết hiệu năng."), level: .good)
    }

    private static func disk(_ i: PerformanceInputs) -> PerformanceCheck? {
        guard let d = i.disk else { return nil }
        let free = ByteFormatter.format(d.availableBytes)
        let total = ByteFormatter.format(d.totalBytes)
        switch d.level {
        case .critical:
            return PerformanceCheck(
                id: "disk", systemImage: "internaldrive", title: String(localized: "Ổ đĩa khởi động"), status: String(localized: "Gần đầy"),
                detail: String(localized: "Chỉ còn \(free) trống trên \(total). Không đủ chỗ cho swap, máy sẽ chậm hẳn hoặc báo hết bộ nhớ khi thiếu RAM."),
                level: .critical, action: .openStorageSettings, actionTitle: String(localized: "Quản lý dung lượng"))
        case .low:
            return PerformanceCheck(
                id: "disk", systemImage: "internaldrive", title: String(localized: "Ổ đĩa khởi động"), status: String(localized: "Sắp đầy"),
                detail: String(localized: "Còn \(free) trống trên \(total). macOS cần chỗ cho swap, bộ nhớ đệm và bản cập nhật; nên giữ trống trên 20 GB."),
                level: .warning, action: .openStorageSettings, actionTitle: String(localized: "Quản lý dung lượng"))
        case .ok:
            return PerformanceCheck(
                id: "disk", systemImage: "internaldrive", title: String(localized: "Ổ đĩa khởi động"), status: String(localized: "Còn trống"),
                detail: String(localized: "Còn \(free) trống trên \(total), đủ chỗ cho swap và bộ nhớ đệm."), level: .good)
        }
    }

    private static func uptime(_ i: PerformanceInputs, now: Date) -> PerformanceCheck? {
        guard let boot = i.bootTime else { return nil }
        let seconds = now.timeIntervalSince(boot)
        let days = Int(seconds / 86_400)
        let since = days >= 1 ? String(localized: "\(days) ngày") : MemoryInsightsEngine.formatDuration(seconds)
        if days >= 14 {
            return PerformanceCheck(
                id: "uptime", systemImage: "clock", title: String(localized: "Thời gian chạy liên tục"), status: String(localized: "\(days) ngày"),
                detail: String(localized: "Máy chưa khởi động lại \(since). Thỉnh thoảng khởi động lại giúp xoá swap và dọn các tiến trình bị kẹt."),
                level: .info)
        }
        return PerformanceCheck(
            id: "uptime", systemImage: "clock", title: String(localized: "Thời gian chạy liên tục"), status: since,
            detail: String(localized: "Khởi động lần cuối cách đây \(since)."), level: .good)
    }
}
