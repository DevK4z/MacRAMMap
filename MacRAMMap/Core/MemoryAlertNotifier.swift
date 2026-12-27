//
//  MemoryAlertNotifier.swift
//  MacRAMMap
//
//  macOS notifications for situations where the user should act:
//    • Memory pressure rises to Warning / Critical
//    • Swap usage grows fast (≥ 1 GB in 10 min)
//    • A new leak suspect is detected
//    • An app keeps the CPU busy for minutes (not the one in front)
//    • The startup disk is nearly full
//    • An app uses more RAM than its limit, general or its own (off by default)
//
//  Each kind can be turned off in Settings (see AlertKind). Alerts about
//  an app carry Khởi động lại / Thoát buttons; clicking one opens the app
//  in MacRAMMap's Apps screen.
//
//  Each kind has a cooldown so the user is never spammed.
//

import Foundation
import AppKit
import UserNotifications

/// What an alert's buttons act on: the app row of the process it is about.
struct AlertTarget: Sendable {
    let pid: Int32
    let bundlePath: String?
    let canRestart: Bool
    let canQuit: Bool
}

/// A click on a notification, or on one of its buttons.
struct AlertResponse: Sendable {
    enum Action: Sendable { case open, restart, quit }

    static let restartActionID = "restart"
    static let quitActionID = "quit"

    let action: Action
    let kind: AlertKind?
    let pid: Int32?
    let bundlePath: String?
}

final class NotificationPresenter: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    /// Set once by MemoryAlertNotifier, before any notification is sent.
    var onResponse: (@MainActor @Sendable (AlertResponse) -> Void)?

    // Show banners even while MacRAMMap is the frontmost app.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound, .list])
    }

    // Clicks and button presses. The framework picks the queue: read what is
    // needed here, then hop to the main actor for the handler.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let info = response.notification.request.content.userInfo
        let action: AlertResponse.Action = switch response.actionIdentifier {
        case AlertResponse.restartActionID: .restart
        case AlertResponse.quitActionID:    .quit
        default:                            .open   // the notification itself
        }
        let reply = AlertResponse(
            action: action,
            kind: (info["kind"] as? String).flatMap(AlertKind.init(rawValue:)),
            pid: (info["pid"] as? Int).map { Int32(truncatingIfNeeded: $0) },
            bundlePath: info["bundlePath"] as? String
        )
        if let handler = onResponse {
            Task { @MainActor in handler(reply) }
        }
        completionHandler()
    }
}

/// The kinds of notification, each with its own on/off switch in Settings.
enum AlertKind: String, CaseIterable, Identifiable, Sendable {
    case pressure, swap, leak, cpu, disk, appLimit

    var id: String { rawValue }
    var defaultsKey: String { "notify.\(rawValue)" }

    var title: String {
        switch self {
        case .pressure: String(localized: "RAM sắp hết")
        case .swap:     String(localized: "Swap tăng nhanh")
        case .leak:     String(localized: "Ứng dụng dùng RAM tăng mãi")
        case .cpu:      String(localized: "Ứng dụng ngốn CPU")
        case .disk:     String(localized: "Ổ đĩa khởi động sắp đầy")
        case .appLimit: String(localized: "Ứng dụng vượt ngưỡng RAM")
        }
    }

    var isEnabled: Bool { UserDefaults.standard.object(forKey: defaultsKey) as? Bool ?? true }
}

@MainActor
final class MemoryAlertNotifier {

    static let enabledKey = "notificationsEnabled"
    /// UserDefaults key: GB of RAM above which an app is reported (0 = off).
    static let appLimitKey = "appMemoryLimitGB"

    /// Asked for each process an alert is about: its app row and which
    /// buttons the alert can offer. Set by the view model.
    var resolveTarget: (@MainActor (Int32) -> AlertTarget?)?
    /// Called when a notification or one of its buttons is clicked.
    var onResponse: (@MainActor @Sendable (AlertResponse) -> Void)? {
        get { presenter.onResponse }
        set { presenter.onResponse = newValue }
    }

    var isEnabled: Bool {
        get { UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.enabledKey)
            if newValue { requestAuthorization() }
        }
    }

    private let presenter = NotificationPresenter()
    private var center: UNUserNotificationCenter? {
        // UNUserNotificationCenter crashes when the binary is not inside an .app bundle.
        Bundle.main.bundleIdentifier == nil ? nil : UNUserNotificationCenter.current()
    }

    private var lastPressureLevel: MemoryPressureLevel = .normal
    private var lastPressureAlert: Date = .distantPast
    private var lastSwapAlert: Date = .distantPast
    private var swapHistory: [(time: Date, bytes: UInt64)] = []
    private var notifiedLeakPIDs: Set<Int32> = []
    private var lastHogAlert: [Int32: Date] = [:]
    private var lastDiskAlert: Date = .distantPast
    private var lastLimitAlert: [String: Date] = [:]

    private let pressureCooldown: TimeInterval = 15 * 60
    private let swapCooldown: TimeInterval = 30 * 60
    private let swapWindow: TimeInterval = 10 * 60
    private let swapGrowthThreshold: UInt64 = 1 << 30   // 1 GB
    private let hogCooldown: TimeInterval = 30 * 60
    private let diskCooldown: TimeInterval = 6 * 3600
    private let limitCooldown: TimeInterval = 2 * 3600

    private static let restartCategory = "app.restart"
    private static let quitCategory = "app.quit"

    init() {
        center?.delegate = presenter
        registerCategories()
        if isEnabled { requestAuthorization() }
    }

    /// The buttons alerts about an app can carry.
    private func registerCategories() {
        guard let center else { return }
        let restart = UNNotificationAction(identifier: AlertResponse.restartActionID, title: String(localized: "Khởi động lại"), options: [])
        let quit = UNNotificationAction(identifier: AlertResponse.quitActionID, title: String(localized: "Thoát"), options: [])
        center.setNotificationCategories([
            UNNotificationCategory(identifier: Self.restartCategory, actions: [restart, quit], intentIdentifiers: [], options: []),
            UNNotificationCategory(identifier: Self.quitCategory, actions: [quit], intentIdentifiers: [], options: []),
        ])
    }

    func requestAuthorization() {
        guard let center else { return }
        Self.requestAuthorization(on: center)
    }

    // UserNotifications calls these completion handlers on its own background
    // queue. A closure written inside this @MainActor class would be inferred
    // main-actor-isolated and Swift 6 traps when it runs off the main thread,
    // so the calls live in nonisolated helpers whose closures carry no isolation.
    nonisolated private static func requestAuthorization(on center: UNUserNotificationCenter) {
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    nonisolated private static func post(_ request: UNNotificationRequest, on center: UNUserNotificationCenter) {
        center.add(request) { _ in }
    }

    // MARK: - Hand-over (see BackgroundRelaunch)

    /// What was reported already and when, so that the copy taking over does
    /// not report it again.
    func handover() -> [String: Any] {
        func byName<Value>(_ values: [Int32: Value]) -> [String: Value] {
            Dictionary(uniqueKeysWithValues: values.map { (String($0.key), $0.value) })
        }
        return [
            "pressureLevel": lastPressureLevel.rawValue,
            "pressure": lastPressureAlert,
            "swap": lastSwapAlert,
            "swapTimes": swapHistory.map(\.time),
            "swapBytes": swapHistory.map { Int(clamping: $0.bytes) },
            "leaks": notifiedLeakPIDs.map(Int.init),
            "hogs": byName(lastHogAlert),
            "disk": lastDiskAlert,
            "limits": lastLimitAlert,
        ]
    }

    func resume(from state: [String: Any]) {
        if let level = (state["pressureLevel"] as? Int).flatMap(MemoryPressureLevel.init(rawValue:)) { lastPressureLevel = level }
        if let date = state["pressure"] as? Date { lastPressureAlert = date }
        if let date = state["swap"] as? Date { lastSwapAlert = date }
        if let times = state["swapTimes"] as? [Date], let bytes = state["swapBytes"] as? [Int] {
            swapHistory = zip(times, bytes).map { ($0, UInt64(clamping: $1)) }
        }
        if let pids = state["leaks"] as? [Int] { notifiedLeakPIDs = Set(pids.map { Int32(truncatingIfNeeded: $0) }) }
        for (pid, date) in state["hogs"] as? [String: Date] ?? [:] {
            if let pid = Int32(pid) { lastHogAlert[pid] = date }
        }
        if let date = state["disk"] as? Date { lastDiskAlert = date }
        if let dates = state["limits"] as? [String: Date] { lastLimitAlert = dates }
    }

    // MARK: - Evaluation

    func evaluate(
        snapshot: SystemMemorySnapshot,
        pressure: MemoryPressureLevel,
        apps: [ProcessMemoryInfo],
        leaks: [LeakSuspect],
        hogs: [CPUHog],
        disk: DiskStatus?,
        ignoredKeys: Set<String> = [],
        appLimits: [AppMemoryLimit] = []
    ) {
        // `apps`: every app row, biggest first.
        let now = Date()
        let topList = Self.topAppsLine(apps)

        // ── Pressure ───────────────────────────────────────────────────────
        if pressure.rawValue > lastPressureLevel.rawValue,
           pressure == .warning || pressure == .critical,
           now.timeIntervalSince(lastPressureAlert) >= pressureCooldown {
            lastPressureAlert = now
            send(
                .pressure,
                id: "pressure",
                title: pressure == .critical ? String(localized: "RAM đang thiếu nghiêm trọng") : String(localized: "RAM sắp hết"),
                body: String(localized: "Thoát một ứng dụng sẽ giải phóng RAM ngay. Dùng nhiều nhất: \(topList)")
            )
        }
        if pressure != .unknown { lastPressureLevel = pressure }

        // ── Swap growth ────────────────────────────────────────────────────
        swapHistory.append((now, snapshot.swapUsed))
        swapHistory.removeAll { now.timeIntervalSince($0.time) > swapWindow }
        if let oldest = swapHistory.first,
           snapshot.swapUsed > oldest.bytes,
           snapshot.swapUsed - oldest.bytes >= swapGrowthThreshold,
           now.timeIntervalSince(lastSwapAlert) >= swapCooldown {
            lastSwapAlert = now
            let grown = ByteFormatter.format(snapshot.swapUsed - oldest.bytes)
            send(
                .swap,
                id: "swap",
                title: String(localized: "Máy đang phải dùng ổ đĩa thay RAM"),
                body: String(localized: "Swap tăng thêm \(grown) trong 10 phút qua nên máy sẽ chậm hơn. Dùng nhiều nhất: \(topList)")
            )
        }

        // ── Leaks ──────────────────────────────────────────────────────────
        let currentLeakPIDs = Set(leaks.map(\.pid))
        for leak in leaks where !notifiedLeakPIDs.contains(leak.pid) {
            send(
                .leak,
                id: "leak-\(leak.pid)",
                title: String(localized: "\(leak.displayName) dùng RAM ngày càng nhiều"),
                body: String(localized: "\(leak.summary). Khởi động lại ứng dụng thường sẽ lấy lại phần RAM này."),
                target: resolveTarget?(leak.pid)
            )
        }
        // Forget PIDs that are no longer suspects so a later relapse alerts again.
        notifiedLeakPIDs = currentLeakPIDs

        // ── CPU hogs ───────────────────────────────────────────────────────
        // Not the app in front: the user is working in it, busy on purpose.
        lastHogAlert = lastHogAlert.filter { now.timeIntervalSince($0.value) < hogCooldown }
        for hog in hogs where !hog.isFrontmost && lastHogAlert[hog.id] == nil {
            lastHogAlert[hog.id] = now
            send(
                .cpu,
                id: "cpu-\(hog.id)",
                title: String(localized: "\(hog.group.displayName) đang ngốn CPU"),
                body: String(localized: "\(hog.summary). Máy có thể nóng, quạt kêu và hao pin. Thoát hoặc khởi động lại ứng dụng nếu bạn không cần nó chạy."),
                target: resolveTarget?(hog.group.pid)
            )
        }

        // ── Apps over the user's limit ─────────────────────────────────────
        // Every app, not only the biggest: its own limit may be small. Not
        // the app in front either; once per app every 2 hours.
        let over = AppLimits.exceeded(
            in: apps,
            generalGB: UserDefaults.standard.double(forKey: Self.appLimitKey),
            limits: appLimits,
            ignoredKeys: ignoredKeys,
            frontPID: NSWorkspace.shared.frontmostApplication?.processIdentifier
        )
        lastLimitAlert = lastLimitAlert.filter { now.timeIntervalSince($0.value) < limitCooldown }
        for (app, key, limitGB) in over where lastLimitAlert[key] == nil {
            lastLimitAlert[key] = now
            send(
                .appLimit,
                id: "limit-\(app.pid)",
                title: String(localized: "\(app.displayName) đang dùng \(ByteFormatter.format(app.physicalFootprint)) RAM"),
                body: String(localized: "Vượt ngưỡng \(AppLimits.title(gb: limitGB)) bạn đặt. Khởi động lại thường lấy lại được nhiều RAM; thoát nếu bạn không cần nó."),
                target: resolveTarget?(app.pid)
            )
        }

        // ── Startup disk ───────────────────────────────────────────────────
        if let disk, disk.level >= .low, now.timeIntervalSince(lastDiskAlert) >= diskCooldown {
            lastDiskAlert = now
            send(
                .disk,
                id: "disk",
                title: String(localized: "Ổ đĩa khởi động sắp đầy"),
                body: String(localized: "Chỉ còn \(ByteFormatter.format(disk.availableBytes)) trống. macOS cần chỗ cho swap và bộ nhớ đệm; ổ quá đầy làm máy chậm hẳn khi thiếu RAM.")
            )
        }
    }

    // MARK: - Helpers

    private func send(_ kind: AlertKind, id: String, title: String, body: String, target: AlertTarget? = nil) {
        guard isEnabled, kind.isEnabled, let center else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        var info: [String: Any] = ["kind": kind.rawValue]
        if let target {
            info["pid"] = Int(target.pid)
            if let path = target.bundlePath { info["bundlePath"] = path }
            if target.canRestart {
                content.categoryIdentifier = Self.restartCategory
            } else if target.canQuit {
                content.categoryIdentifier = Self.quitCategory
            }
        }
        content.userInfo = info
        let request = UNNotificationRequest(identifier: "\(id)-\(Date().timeIntervalSince1970)", content: content, trigger: nil)
        Self.post(request, on: center)
    }

    private static func topAppsLine(_ apps: [ProcessMemoryInfo]) -> String {
        let line = apps.prefix(3)
            .map { "\($0.displayName) \(ByteFormatter.format($0.physicalFootprint))" }
            .joined(separator: ", ")
        return line.isEmpty ? "—" : line
    }
}
