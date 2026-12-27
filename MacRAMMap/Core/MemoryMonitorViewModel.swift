//
//  MemoryMonitorViewModel.swift
//  MacRAMMap
//
//  Central state coordinator for MacRAMMap.
//  All Mach/libproc polling is executed off the main thread in a dedicated
//  background actor so the SwiftUI/AppKit UI stays at 60/120fps.
//

import Foundation
import SwiftUI
import AppKit
import Observation
import UniformTypeIdentifiers

// MARK: - Supporting Types

enum PollingInterval: String, CaseIterable, Identifiable, Sendable {
    case manual      = "Manual"
    case twoSeconds  = "2s"
    case fiveSeconds = "5s"

    static let defaultsKey = "pollingInterval"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .manual:      String(localized: "Thủ công")
        case .twoSeconds:  String(localized: "2 giây")
        case .fiveSeconds: String(localized: "5 giây")
        }
    }

    var seconds: TimeInterval? {
        switch self {
        case .manual:      nil
        case .twoSeconds:  2.0
        case .fiveSeconds: 5.0
        }
    }
}

struct VMActivitySample: Identifiable, Sendable {
    let id = UUID()
    let timestamp: Date
    let pageinsPerSecond: Double
    let pageoutsPerSecond: Double
    let compressionsPerSecond: Double
    let decompressionsPerSecond: Double
    let swapinsPerSecond: Double
    let swapoutsPerSecond: Double
    let zeroFillsPerSecond: Double
    let faultsPerSecond: Double
    let pressureLevel: MemoryPressureLevel
}

/// The apps "Thoát ứng dụng nền" offers to quit, as the sheet's item.
struct BackgroundQuitRequest: Identifiable {
    let id = UUID()
    let apps: [ProcessMemoryInfo]
}

/// A message shown for a few seconds at the bottom of the main window.
struct StatusNotice: Equatable {
    let id = UUID()
    let text: String
    let isError: Bool
}

/// Which rows the Ứng dụng screen lists.
enum AppFilter: String, CaseIterable {
    case all
    /// Open but not used: the quit suggestions.
    case idle
    /// Without macOS's own agents and daemons.
    case notMacOS
}

struct PressureEvent: Identifiable, Sendable {
    let id = UUID()
    let timestamp: Date
    let level: MemoryPressureLevel
    let source: String
}

// MARK: - Background Telemetry Actor

/// Dedicated background actor that executes blocking Mach / libproc / sysctl calls
/// off the main actor via the Rust telemetry core.
actor TelemetryCollectorActor {
    struct TelemetryPayload: Sendable {
        let snapshot: SystemMemorySnapshot
        let processes: [ProcessMemoryInfo]
        /// Running processes owned by root / system accounts, which macOS
        /// does not let a normal app read.
        let unreadableProcessCount: Int
    }

    // Owned exclusively by this actor; freed once in deinit.
    nonisolated(unsafe) private let cpuTracker: OpaquePointer? = mrm_rs_cpu_tracker_new()

    deinit {
        mrm_rs_cpu_tracker_free(cpuTracker)
    }

    func collectSystemAndProcesses(includeProcesses: Bool) throws -> TelemetryPayload {
        let snapshot = try SystemMemoryCollector.captureSnapshot()
        let collected = includeProcesses
            ? ProcessMemoryCollector.collectAllCounted(cpuTracker: cpuTracker)
            : (processes: [], unreadableCount: 0)
        return TelemetryPayload(
            snapshot: snapshot,
            processes: collected.processes,
            unreadableProcessCount: collected.unreadableCount
        )
    }

    func collectSystemOnly() throws -> SystemMemorySnapshot {
        try SystemMemoryCollector.captureSnapshot()
    }

    func collectGPUMemory() -> GPUMemoryStatus? {
        SystemMemoryCollector.gpuMemory()
    }

    func collectDiskStatus() -> DiskStatus? {
        SystemMemoryCollector.getStartupDiskStatus()
    }

    func shrink() {
        mrm_rs_cpu_tracker_shrink(cpuTracker)
    }
}

// MARK: - ViewModel

@Observable
@MainActor
final class MemoryMonitorViewModel {

    // ── Telemetry State ────────────────────────────────────────────────────
    var snapshot: SystemMemorySnapshot?
    var previousSnapshot: SystemMemorySnapshot?
    var processes: [ProcessMemoryInfo] = [] {
        didSet { groupedProcesses = ProcessMemoryCollector.groupByApp(processes) }
    }
    /// `processes` folded by .app bundle (Chrome + helpers → one row). Cached
    /// here because grouping does a few syscalls and views read it often.
    private(set) var groupedProcesses: [ProcessMemoryInfo] = []
    var rates: VMActivityRates = .zero
    var activityHistory: [VMActivitySample] = []
    var pressureEvents: [PressureEvent] = []
    var livePressureLevel: MemoryPressureLevel = .normal

    // ── UI State ───────────────────────────────────────────────────────────
    /// Auto-refresh of the main window. Saved in UserDefaults.
    var pollingInterval = PollingInterval(rawValue: UserDefaults.standard.string(forKey: PollingInterval.defaultsKey) ?? "") ?? .manual {
        didSet {
            guard pollingInterval != oldValue else { return }
            UserDefaults.standard.set(pollingInterval.rawValue, forKey: PollingInterval.defaultsKey)
            reschedulePolling()
        }
    }
    /// Re-entrancy guard only. Not shown anywhere: a refresh takes a few
    /// milliseconds, and toggling a shown flag twice per refresh made the
    /// toolbar lay itself out again every time.
    @ObservationIgnored private(set) var isRefreshing: Bool = false
    var isCleaning: Bool = false
    var lastCleanResult: MemoryCleanResult?
    var lastRefresh: Date = .now
    /// What just happened, in words. Shown for a few seconds as `notice`.
    var statusMessage = "" {
        didSet { showNotice(statusMessage) }
    }
    var lastError: String?
    private(set) var notice: StatusNotice?
    @ObservationIgnored private var noticeTask: Task<Void, Never>?

    private func showNotice(_ text: String) {
        noticeTask?.cancel()
        guard !text.isEmpty, isMainWindowOpen else {
            if notice != nil { notice = nil }
            return
        }
        let shown = StatusNotice(text: text, isError: lastError != nil)
        notice = shown
        // A clean replaces its own message when it ends.
        guard !isCleaning else { return }
        noticeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(shown.isError ? 12 : 7))
            guard !Task.isCancelled, self?.notice == shown else { return }
            self?.notice = nil
        }
    }

    func dismissNotice() { showNotice("") }

    // ── Process Tab State ──────────────────────────────────────────────────
    var processSearchText: String = ""
    var appFilter = AppFilter.all
    /// System processes left out of the list (macOS blocks reading them).
    var unreadableProcessCount: Int = 0
    var selectedProcessPID: Int32?
    /// "Theo ứng dụng" vs "Từng tiến trình". Saved in UserDefaults.
    var groupByApp: Bool = UserDefaults.standard.object(forKey: MemoryMonitorViewModel.groupByAppKey) as? Bool ?? true {
        didSet {
            guard groupByApp != oldValue else { return }
            UserDefaults.standard.set(groupByApp, forKey: Self.groupByAppKey)
            selectedProcessPID = nil
        }
    }
    static let groupByAppKey = "groupByApp"
    /// Set by ProcessesTab while it is on screen. Per-process collection is the
    /// expensive part of a refresh, so it only runs while someone is looking.
    var isProcessesTabVisible: Bool = false {
        didSet {
            if isProcessesTabVisible && !oldValue,
               processesDate.map({ Date().timeIntervalSince($0) > 3 }) ?? true {
                refreshAll()
            }
        }
    }
    /// The last walk over all processes, by the window or the background monitor.
    @ObservationIgnored private var lastProcessCollection: Date?
    /// When `processes` was read. The background monitor does not fill it, so
    /// it can be much older than the last walk.
    @ObservationIgnored private var processesDate: Date?

    // ── Insights / Menu Bar / Alerts ───────────────────────────────────────
    /// Latest counters for the views. The background monitor reads new ones
    /// every 5 s, but they are only copied here while a window or the menu
    /// bar panel is on screen (see `isMainWindowVisible`): SwiftUI keeps
    /// laying out hidden and even closed windows whenever their data changes.
    private(set) var liveSnapshot: SystemMemorySnapshot?
    /// true once the first snapshot has arrived (the Overview shows a spinner until then).
    private(set) var hasSnapshot = false
    /// What the menu bar icon shows. Assigned only when it changes, so the
    /// status item is not redrawn every 5 s for the same number.
    private(set) var menuBarStatus = MenuBarStatus.empty
    /// What the menu bar shows next to its icon. Saved in UserDefaults.
    var menuBarStyle = MenuBarStyle(rawValue: UserDefaults.standard.string(forKey: MenuBarStyle.defaultsKey) ?? "") ?? .percent {
        didSet {
            guard menuBarStyle != oldValue else { return }
            UserDefaults.standard.set(menuBarStyle.rawValue, forKey: MenuBarStyle.defaultsKey)
            updateMenuBarStatus()
        }
    }
    /// Adds the swap in use to the menu bar text. Saved in UserDefaults.
    var menuBarShowsSwap = UserDefaults.standard.bool(forKey: MenuBarStyle.showsSwapKey) {
        didSet {
            guard menuBarShowsSwap != oldValue else { return }
            UserDefaults.standard.set(menuBarShowsSwap, forKey: MenuBarStyle.showsSwapKey)
            updateMenuBarStatus()
        }
    }
    /// Apps being restarted (their PID before the restart), for the buttons'
    /// busy state.
    private(set) var restartingPIDs: Set<Int32> = []
    /// Screen the main window should switch to (a notification was clicked).
    /// ContentView applies it and sets it back to nil.
    var requestedScreen: ContentView.Screen?
    /// The screen the main window shows, to come back to when it is built
    /// again by the copy that took over (see BackgroundRelaunch).
    @ObservationIgnored var currentScreen = ContentView.Screen.overview
    var quitSuggestions: [QuitSuggestion] = [] {
        didSet {
            idlePIDs = Set(quitSuggestions.flatMap { [$0.group.pid] + $0.group.memberPIDs })
        }
    }
    /// Every process of the suggested apps.
    @ObservationIgnored private(set) var idlePIDs: Set<Int32> = []
    /// RAM quitting all suggested apps gives back.
    var reclaimableByQuitting: UInt64 {
        quitSuggestions.reduce(0) { $0 &+ $1.group.physicalFootprint }
    }
    var leakSuspects: [LeakSuspect] = [] {
        didSet { leakSuspectPIDs = Set(leakSuspects.map(\.pid)) }
    }
    var topApps: [ProcessMemoryInfo] = []
    /// Number on the sidebar's "Ứng dụng" item.
    private(set) var appsBadgeCount = 0
    /// Cached PID set updated only when `leakSuspects` changes (avoids creating
    /// hundreds of temporary Sets per ProcessesTab render).
    @ObservationIgnored private(set) var leakSuspectPIDs: Set<Int32> = []

    /// Set by the main window while it can be seen (open, not minimised, not
    /// fully covered, on the current Space).
    @ObservationIgnored var isMainWindowVisible = false {
        didSet { if isMainWindowVisible != oldValue { uiVisibilityChanged() } }
    }
    /// false while the main window is closed. SwiftUI keeps a closed
    /// window's whole view tree, so ContentView drops its pages then and
    /// builds them again when the window is shown.
    private(set) var isMainWindowOpen = !BackgroundRelaunch.isResumed

    func setMainWindowOpen(_ open: Bool) {
        if open { windowOpened() }
        guard open != isMainWindowOpen else { return }
        isMainWindowOpen = open
        applyActivationPolicy()
        if !open {
            releaseMainWindowMemory()
        } else {
            publishLatestToUI()
        }
    }

    /// Drops state that only the main window displays, purges rasterized app
    /// icons, shrinks Rust buffers, and returns freed pages to macOS.
    private func releaseMainWindowMemory() {
        processes.removeAll(keepingCapacity: false)
        groupedProcesses.removeAll(keepingCapacity: false)
        topCPUApps.removeAll(keepingCapacity: false)
        gpuMemory = nil
        backgroundAppsToQuit = nil
        history.shrink()
        publishedMainInsightsVersion = -1
        activityHistory.removeAll(keepingCapacity: false)
        rates = .zero
        pressureEvents.removeAll(keepingCapacity: false)
        lastCleanResult = nil
        snapshotComparison = nil
        selectedProcessPID = nil
        dismissNotice()
        AppIconCache.clear()
        insights.shrink()
        mrm_rs_shrink_caches()
        Task { await collector.shrink() }
        scheduleMemoryTrim(after: 1.5)
    }

    // ── Fresh Copy ─────────────────────────────────────────────────────────
    /// Times a fresh copy may still be started. 0 until a window was open:
    /// closing it does not give back what SwiftUI and AppKit loaded for it.
    /// More than one, because the user may open something just then.
    @ObservationIgnored private var relaunchTries = BackgroundRelaunch.isResumed ? 0 : 3
    /// Ticks of the background monitor since nothing of the app is on screen.
    @ObservationIgnored private var idleTicks = 0
    private let relaunchAfterTicks = 6                      // ~30 s
    private let relaunchMinFootprint: UInt64 = 32 << 20     // a fresh copy needs about 22 MB

    /// The main window or Cài đặt was opened.
    func windowOpened() {
        relaunchTries = 3
        idleTicks = 0
    }

    /// Nothing of the app is on screen or running, and the user is in
    /// another app: nobody notices a fresh copy taking over.
    private var canBeReplaced: Bool {
        !isMainWindowOpen && !isAnyUIVisible && !NSApp.isActive
            && !isCleaning && restartingPIDs.isEmpty && updates.status != .checking
            // Windows that take the keyboard: not the menu bar icon, tooltips
            // or what the input method shows.
            && !NSApp.windows.contains { $0.isVisible && $0.canBecomeKey && !$0.className.contains("StatusBar") }
    }

    /// Hands over to a fresh copy without a window (see BackgroundRelaunch)
    /// once the window has been closed for a while.
    private func relaunchIfIdle() {
        guard #available(macOS 15.0, *), relaunchTries > 0, canBeReplaced else {
            idleTicks = 0
            return
        }
        idleTicks += 1
        guard idleTicks >= relaunchAfterTicks else { return }
        idleTicks = 0
        guard BackgroundRelaunch.ownFootprint() >= relaunchMinFootprint else {
            relaunchTries = 0
            return
        }
        relaunchTries -= 1
        BackgroundRelaunch.start(
            isIdle: { [weak self] in self?.canBeReplaced ?? false },
            state: { [weak self] in self?.handover() ?? [:] }
        )
    }

    private func handover() -> HandoverState {
        [
            "insights": insights.handover(),
            "alerts": alertNotifier.handover(),
            "updates": ["postponed": updates.isPostponed],
            "window": ["screen": currentScreen.rawValue, "filter": appFilter.rawValue, "search": processSearchText],
        ]
    }

    private func resume(from state: HandoverState) {
        if let saved = state["insights"] { insights.resume(from: saved) }
        if let saved = state["alerts"] { alertNotifier.resume(from: saved) }
        updates.isPostponed = state["updates"]?["postponed"] as? Bool ?? false
        if let window = state["window"] as? [String: String] {
            currentScreen = window["screen"].flatMap(ContentView.Screen.init(rawValue:)) ?? .overview
            appFilter = window["filter"].flatMap(AppFilter.init(rawValue:)) ?? .all
            processSearchText = window["search"] ?? ""
        }
    }

    /// Opens the main window where there is none yet. Set by the menu bar
    /// icon, the only view that is always there.
    @ObservationIgnored var openMainWindow: (() -> Void)?

    /// Cài đặt → "Ẩn khỏi Dock khi đóng cửa sổ chính": with the window
    /// closed the app lives only in the menu bar. Saved in UserDefaults.
    var hidesDockIconWhenClosed = UserDefaults.standard.bool(forKey: MemoryMonitorViewModel.hideDockIconKey) {
        didSet {
            guard hidesDockIconWhenClosed != oldValue else { return }
            UserDefaults.standard.set(hidesDockIconWhenClosed, forKey: Self.hideDockIconKey)
            applyActivationPolicy()
        }
    }
    static let hideDockIconKey = "hideDockIconWhenClosed"

    /// Dock icon (.regular) while the main window is open or the option is
    /// off; menu bar only (.accessory) while it is closed.
    private func applyActivationPolicy() {
        let policy: NSApplication.ActivationPolicy =
            hidesDockIconWhenClosed && !isMainWindowOpen ? .accessory : .regular
        guard NSApp.activationPolicy() != policy else { return }
        NSApp.setActivationPolicy(policy)
    }

    /// Set by the menu bar panel while it is open.
    @ObservationIgnored var isMenuPanelVisible = false {
        didSet { if isMenuPanelVisible != oldValue { uiVisibilityChanged() } }
    }
    private var isAnyUIVisible: Bool { isMainWindowVisible || isMenuPanelVisible }

    /// Newest snapshot, kept even while no view shows it: alerts and the
    /// menu bar icon always use it.
    @ObservationIgnored private var latestSnapshot: SystemMemorySnapshot?
    /// Insights version bumped on each ingest so the menu bar panel and the
    /// main window can each publish only the slices they display.
    @ObservationIgnored private var insightsVersion = 0
    @ObservationIgnored private var publishedMenuInsightsVersion = -1
    @ObservationIgnored private var publishedMainInsightsVersion = -1
    var notificationsEnabled: Bool {
        get { notificationsEnabledStorage }
        set { notificationsEnabledStorage = newValue; alertNotifier.isEnabled = newValue }
    }
    private var notificationsEnabledStorage: Bool

    /// A clean the user asked for while RAM is not under pressure; ContentView
    /// asks for confirmation before running it.
    var pendingCleanAction: MemoryCleanAction?

    /// true once the user allowed cleaning without a password (CleanPermission).
    private(set) var cleansWithoutPassword = CleanPermission.system.isGranted
    private(set) var isChangingCleanPermission = false
    private(set) var cleanPermissionError: String?
    @ObservationIgnored private var isOfferingCleanPermission = false
    /// UserDefaults key: the user chose to type the password every time.
    private static let cleanAsksPasswordKey = "cleanAsksPassword"

    /// The pressure level before a clean that simulates a shortage of RAM,
    /// while it runs. What macOS reports meanwhile is not real: it would put
    /// a false warning in the history and send a false alert.
    @ObservationIgnored private var levelBeforeClean: MemoryPressureLevel?

    // ── Performance ────────────────────────────────────────────────────────
    /// Whole-machine CPU load between the last two snapshots, for the views.
    private(set) var liveCPULoad: CPULoad?
    @ObservationIgnored private var latestCPULoad: CPULoad?
    private(set) var thermalState = ProcessInfo.processInfo.thermalState
    private(set) var isLowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
    /// Startup disk free space, read every 2 minutes.
    private(set) var diskStatus: DiskStatus?
    let bootTime = SystemMemoryCollector.getBootTime()
    var cpuHogs: [CPUHog] = []
    /// Apps using the most CPU at the last process walk, busiest first.
    private(set) var topCPUApps: [ProcessMemoryInfo] = []
    /// Changes when the 7-day history does (once a minute) while the main
    /// window is visible. The samples stay in the store; the history card
    /// asks for the summary and bins of the range it shows.
    private(set) var historyVersion = -1
    /// Memory in use by the GPU, read while the main window is visible.
    private(set) var gpuMemory: GPUMemoryStatus?
    /// Number on the sidebar's "Hiệu năng" item: checks that found a problem.
    private(set) var performanceIssueCount = 0
    /// Set by PerformanceTab while it is on screen: per-app CPU is then
    /// measured every 10 s instead of every 30 s.
    @ObservationIgnored var isPerformanceTabVisible = false {
        didSet {
            guard isPerformanceTabVisible, !oldValue else { return }
            if lastProcessCollection.map({ Date().timeIntervalSince($0) > 3 }) ?? true {
                refreshAll(forceProcesses: true)
            }
        }
    }
    @ObservationIgnored private let history = MemoryHistoryStore()

    // ── Updates & Shortcut ─────────────────────────────────────────────────
    let updates = UpdateController()
    @ObservationIgnored private let hotkey = GlobalHotkey()
    @ObservationIgnored private let floatingPanel = FloatingMenuPanel()
    /// Cài đặt → Phím tắt. Off by default. Saved in UserDefaults.
    var isHotkeyEnabled = UserDefaults.standard.bool(forKey: MemoryMonitorViewModel.hotkeyEnabledKey) {
        didSet {
            guard isHotkeyEnabled != oldValue else { return }
            UserDefaults.standard.set(isHotkeyEnabled, forKey: Self.hotkeyEnabledKey)
            applyHotkey()
        }
    }
    var hotkeyShortcut = HotkeyShortcut.load() {
        didSet {
            guard hotkeyShortcut != oldValue else { return }
            hotkeyShortcut.save()
            applyHotkey()
        }
    }
    var hotkeyAction = HotkeyAction(rawValue: UserDefaults.standard.string(forKey: HotkeyAction.defaultsKey) ?? "") ?? .panel {
        didSet { UserDefaults.standard.set(hotkeyAction.rawValue, forKey: HotkeyAction.defaultsKey) }
    }
    /// macOS refused the shortcut: another app has it.
    private(set) var isHotkeyTaken = false
    static let hotkeyEnabledKey = "globalHotkeyEnabled"

    // ── Quit Background Apps ───────────────────────────────────────────────
    /// The list being confirmed in the main window (nil = no sheet).
    var backgroundAppsToQuit: BackgroundQuitRequest?

    // ── Hardware Metadata (cached once) ────────────────────────────────────
    let machineModel: String
    let activeCPUs: Int
    let pageSize: UInt64
    /// Installed RAM. A constant, so views that only need it do not have to
    /// read (and be redrawn with) every new snapshot.
    let totalPhysicalMemory: UInt64

    // ── Private Infrastructure ─────────────────────────────────────────────
    private let collector = TelemetryCollectorActor()
    private var pollingTask: Task<Void, Never>?
    private var pressureSource: DispatchSourceMemoryPressure?
    private var notificationObservers: [NSObjectProtocol] = []
    private let maxHistoryCount = 60
    private let insights = MemoryInsightsEngine()
    private let alertNotifier = MemoryAlertNotifier()
    private var backgroundMonitorTask: Task<Void, Never>?

    /// Rows the Processes table shows: grouped by app or one row per process.
    var displayedProcesses: [ProcessMemoryInfo] {
        groupByApp ? groupedProcesses : processes
    }

    var selectedProcess: ProcessMemoryInfo? {
        guard let pid = selectedProcessPID else { return nil }
        return displayedProcesses.first { $0.pid == pid }
    }

    var filteredProcesses: [ProcessMemoryInfo] {
        let rows: [ProcessMemoryInfo] = switch appFilter {
        case .all:      displayedProcesses
        // quitSuggestions, not idlePIDs alone: views follow it.
        case .idle:     quitSuggestions.isEmpty ? [] : displayedProcesses.filter { idlePIDs.contains($0.pid) }
        case .notMacOS: displayedProcesses.filter { !$0.isMacOSComponent }
        }
        let query = processSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return rows }
        return rows.filter { proc in
            proc.displayName.localizedCaseInsensitiveContains(query)
                || proc.name.localizedCaseInsensitiveContains(query)
                || proc.user.localizedCaseInsensitiveContains(query)
                || String(proc.pid).contains(query)
        }
    }

    /// true when the row (or any process inside an app group) looks like a leak.
    func isLeakSuspect(_ proc: ProcessMemoryInfo) -> Bool {
        let flagged = leakSuspectPIDs
        guard !flagged.isEmpty else { return false }
        return proc.isGroup ? proc.memberPIDs.contains(where: flagged.contains) : flagged.contains(proc.pid)
    }

    // MARK: - Lifecycle

    init() {
        self.machineModel = SystemMemoryCollector.getMachineModel()
        self.activeCPUs = SystemMemoryCollector.getActiveCPUCount()
        self.pageSize = SystemMemoryCollector.getPageSize()
        self.totalPhysicalMemory = SystemMemoryCollector.getTotalPhysicalMemory()
        self.notificationsEnabledStorage =
            UserDefaults.standard.object(forKey: MemoryAlertNotifier.enabledKey) as? Bool ?? true

        setupPressureDispatchSource()
        setupNotificationObservers()
        alertNotifier.resolveTarget = { [unowned self] pid in self.alertTarget(for: pid) }
        alertNotifier.onResponse = { [weak self] response in self?.handleNotificationResponse(response) }
        ignoredKeySet = Set(ignoredApps.map(\.key))
        insights.ignoredKeys = ignoredKeySet
        resume(from: BackgroundRelaunch.takeState())
        hotkey.onPress = { [unowned self] in self.hotkeyPressed() }
        applyHotkey()
        startBackgroundMonitor()
        // A saved auto-refresh setting: didSet does not run for the initial value.
        if pollingInterval != .manual { reschedulePolling() }
    }

    func tearDown() {
        hotkey.unregister()
        backgroundMonitorTask?.cancel()
        backgroundMonitorTask = nil
        pollingTask?.cancel()
        pollingTask = nil
        pressureSource?.cancel()
        pressureSource = nil
        for observer in notificationObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        notificationObservers.removeAll()
    }

    // MARK: - Memory Cleaning

    /// Entry point for every Clean button / menu item. When RAM is not under
    /// pressure, purging mostly just forces apps to re-read files from disk, so
    /// the UI asks for confirmation first (see `pendingCleanAction`).
    func requestClean(_ action: MemoryCleanAction) {
        guard !isCleaning else { return }
        if cleanNeedsConfirmation {
            pendingCleanAction = action
        } else {
            cleanMemory(action)
        }
    }

    /// true while RAM is not short: cleaning then mostly empties caches
    /// macOS fills again, so the UI asks before running it.
    var cleanNeedsConfirmation: Bool {
        let pressure = latestSnapshot?.pressureLevel ?? snapshot?.pressureLevel ?? livePressureLevel
        return pressure == .normal || pressure == .unknown
    }

    func cleanMemory(_ action: MemoryCleanAction) {
        guard !isCleaning else { return }
        pendingCleanAction = nil
        refreshCleanPermission()
        if cleansWithoutPassword {
            run(action, access: .granted)
        } else if UserDefaults.standard.bool(forKey: Self.cleanAsksPasswordKey) {
            run(action, access: .passwordOnce)
        } else {
            offerCleanPermission(for: action)
        }
    }

    private func run(_ action: MemoryCleanAction, access: CleanPermission.Access) {
        guard !isCleaning else { return }
        isCleaning = true
        levelBeforeClean = action.simulatesPressure ? livePressureLevel : nil
        lastError = nil
        statusMessage = String(localized: "Đang chạy: \(action.title)…")

        Task {
            do {
                let result = try await MemoryCleaner.execute(action, access: access)
                self.cleanEnded()
                self.lastCleanResult = result
                if access == .passwordAndRemember, !self.cleansWithoutPassword {
                    // Do not offer again what this Mac does not take.
                    UserDefaults.standard.set(true, forKey: Self.cleanAsksPasswordKey)
                    self.statusMessage = MemoryCleanError.permissionNotSaved.localizedDescription
                } else {
                    self.statusMessage = ""   // the result banner says it all
                }
                self.refreshAll()
            } catch MemoryCleanError.cancelledByUser {
                self.cleanEnded()
                self.statusMessage = String(localized: "Đã huỷ dọn RAM")
            } catch {
                self.cleanEnded()
                self.lastError = error.localizedDescription
                self.statusMessage = error.localizedDescription
            }
        }
    }

    private func cleanEnded() {
        isCleaning = false
        levelBeforeClean = nil
        refreshCleanPermission()
    }

    /// The first clean asks once whether macOS should want the password every
    /// time. Not from inside the click: the alert it came from closes first.
    private func offerCleanPermission(for action: MemoryCleanAction) {
        guard !isOfferingCleanPermission else { return }
        isOfferingCleanPermission = true
        RunLoop.main.perform(inModes: [.common]) {
            MainActor.assumeIsolated {
                let alert = NSAlert()
                alert.messageText = String(localized: "Dọn RAM mà không cần nhập mật khẩu?")
                alert.informativeText = String(localized: "macOS chỉ cho quản trị viên dọn RAM nên lần nào cũng hỏi mật khẩu. Nếu cho phép, bạn nhập mật khẩu thêm một lần, từ lần sau MacRAMMap dọn ngay.\n\nKhi đó mọi chương trình trong tài khoản của bạn chạy được các lệnh dọn RAM của macOS mà không bị hỏi, ngoài ra không thêm quyền nào. Đổi lại lúc nào cũng được trong Cài đặt → Nâng cao.")
                alert.addButton(withTitle: String(localized: "Cho phép"))
                alert.addButton(withTitle: String(localized: "Vẫn hỏi mật khẩu"))
                alert.addButton(withTitle: String(localized: "Huỷ")).keyEquivalent = "\u{1b}"
                NSApp.activate(ignoringOtherApps: true)
                let answer = alert.runModal()
                self.isOfferingCleanPermission = false
                switch answer {
                case .alertFirstButtonReturn:
                    self.run(action, access: .passwordAndRemember)
                case .alertSecondButtonReturn:
                    UserDefaults.standard.set(true, forKey: Self.cleanAsksPasswordKey)
                    self.run(action, access: .passwordOnce)
                default:
                    break
                }
            }
        }
    }

    /// The rule is a file: it may have been removed by hand meanwhile.
    func refreshCleanPermission() {
        let isGranted = CleanPermission.system.isGranted
        if cleansWithoutPassword != isGranted { cleansWithoutPassword = isGranted }
    }

    /// Cài đặt → "Dọn RAM không cần nhập mật khẩu". Turning it on asks for the
    /// password; turning it off does not.
    func setCleansWithoutPassword(_ allowed: Bool) {
        guard !isChangingCleanPermission, !isCleaning else { return }
        isChangingCleanPermission = true
        cleanPermissionError = nil
        Task {
            do {
                try await MemoryCleaner.setPermission(allowed)
                UserDefaults.standard.set(!allowed, forKey: Self.cleanAsksPasswordKey)
            } catch MemoryCleanError.cancelledByUser {
                // Nothing changed: the switch goes back by itself.
            } catch {
                self.cleanPermissionError = error.localizedDescription
            }
            self.refreshCleanPermission()
            self.isChangingCleanPermission = false
        }
    }

    // MARK: - Process Termination

    /// Processes macOS needs to stay alive; killing them logs out or crashes the session.
    private static let protectedProcessNames: Set<String> = [
        "kernel_task", "launchd", "WindowServer", "loginwindow", "Finder",
        "Dock", "SystemUIServer", "logd", "opendirectoryd", "securityd",
        "coreservicesd", "mds", "configd", "UserEventAgent", "cfprefsd",
        "ControlCenter", "NotificationCenter"
    ]

    /// Why this process (or app group) cannot be quit from MacRAMMap, or nil if it can.
    func terminationBlockReason(for process: ProcessMemoryInfo) -> String? {
        if process.pid <= 1 { return String(localized: "Tiến trình hệ thống") }
        let ownPID = getpid()
        if process.pid == ownPID || process.memberPIDs.contains(ownPID) {
            return String(localized: "Đây là chính MacRAMMap")
        }
        if Self.protectedProcessNames.contains(process.name)
            || process.appName.map(Self.protectedProcessNames.contains) == true {
            return String(localized: "macOS cần tiến trình này. Thoát nó có thể làm máy treo hoặc đăng xuất.")
        }
        // Spotlight, WiFiAgent, sharingd…: launchd starts them again at once.
        // Apps shown in the Dock stay quittable, as they are from the Dock.
        if process.isMacOSComponent,
           NSRunningApplication(processIdentifier: process.pid)?.activationPolicy != .regular {
            return String(localized: "Thành phần của macOS: thoát xong sẽ tự chạy lại ngay, không giảm được RAM.")
        }
        if process.user != NSUserName() {
            return String(localized: "Thuộc tài khoản \(process.user). Chỉ thoát được tiến trình của bạn.")
        }
        return nil
    }

    /// Quit (graceful) or Force Quit a process or a whole app group, then refresh
    /// to show the RAM freed. GUI apps go through NSRunningApplication so they
    /// can save documents first; their helper processes exit with them.
    func terminateProcess(_ process: ProcessMemoryInfo, force: Bool) {
        guard terminationBlockReason(for: process) == nil else { return }
        let label = process.displayName
        let footprint = ByteFormatter.format(process.physicalFootprint)

        if let failure = sendQuit(process, force: force) {
            lastError = force
                ? String(localized: "Buộc thoát \(label) thất bại: \(failure)")
                : String(localized: "Thoát \(label) thất bại: \(failure)")
            statusMessage = lastError ?? ""
            return
        }

        lastError = nil
        statusMessage = force
            ? String(localized: "Đang buộc thoát \(label) (đang dùng \(footprint))…")
            : String(localized: "Đang thoát \(label) (đang dùng \(footprint))…")
        if selectedProcessPID == process.pid {
            selectedProcessPID = nil
        }
        forgetInsights(about: [process])

        // Give the process a moment to exit, then refresh twice so the
        // freed memory shows up in the counters.
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            self?.refreshAll(forceProcesses: true)
            try? await Task.sleep(for: .seconds(2))
            guard let self else { return }
            // refreshAll() is a no-op while a refresh is in flight; wait it out.
            while self.isRefreshing {
                try? await Task.sleep(for: .milliseconds(200))
            }
            self.refreshAll(forceProcesses: true)
            let stillRunning = kill(process.pid, 0) == 0
            self.statusMessage = stillRunning
                ? String(localized: "\(label) vẫn đang chạy (có thể đang hỏi lưu tệp). Thử Buộc thoát nếu cần.")
                : (force
                    ? String(localized: "Đã buộc thoát \(label), giải phóng khoảng \(footprint)")
                    : String(localized: "Đã thoát \(label), giải phóng khoảng \(footprint)"))
        }
    }

    /// Sends Quit or Force Quit. Returns why it failed, or nil once sent.
    /// GUI apps go through NSRunningApplication so they can save documents
    /// first; their helper processes exit with them.
    private func sendQuit(_ process: ProcessMemoryInfo, force: Bool) -> String? {
        let members = process.isGroup ? process.memberPIDs : [process.pid]
        if let app = NSRunningApplication(processIdentifier: process.pid) {
            let sent = force ? app.forceTerminate() : app.terminate()
            if force {
                // Helpers normally die with the app; make sure on Force Quit.
                for pid in members.dropFirst() { kill(pid, SIGKILL) }
            }
            return sent ? nil : String(localized: "ứng dụng không nhận lệnh")
        }
        var sent = false
        var failure: Int32 = 0
        for pid in members {
            if kill(pid, force ? SIGKILL : SIGTERM) == 0 { sent = true } else { failure = errno }
        }
        if sent { return nil }
        return failure == EPERM ? String(localized: "không có quyền") : String(cString: strerror(failure))
    }

    /// Drops apps that were just quit (or are restarting) from the lists on
    /// screen and from the insights engine, without waiting for the next
    /// process walk. An app row covers its helper processes too: a leak is
    /// often found in a helper.
    private func forgetInsights(about rows: [ProcessMemoryInfo]) {
        var pids = Set<Int32>()
        for row in rows {
            pids.insert(row.pid)
            pids.formUnion(row.memberPIDs)
        }
        guard !pids.isEmpty else { return }
        insights.forget(pids: pids)
        quitSuggestions.removeAll { pids.contains($0.group.pid) }
        leakSuspects.removeAll { pids.contains($0.pid) }
        cpuHogs.removeAll { pids.contains($0.group.pid) }
        topCPUApps.removeAll { pids.contains($0.pid) }
        let badge = quitSuggestions.count + leakSuspects.count
        if appsBadgeCount != badge { appsBadgeCount = badge }
    }

    /// Quits several apps normally at once (the idle-app suggestions), then
    /// says how much RAM came back and which ones are still asking to save.
    func quitApps(_ apps: [ProcessMemoryInfo]) {
        var sent: [ProcessMemoryInfo] = []
        for app in apps where terminationBlockReason(for: app) == nil {
            if sendQuit(app, force: false) == nil { sent.append(app) }
        }
        guard !sent.isEmpty else {
            statusMessage = String(localized: "Không thoát được ứng dụng nào.")
            return
        }
        let pids = Set(sent.map(\.pid))
        if let selected = selectedProcessPID, pids.contains(selected) { selectedProcessPID = nil }
        forgetInsights(about: sent)
        lastError = nil
        statusMessage = String(localized: "Đang thoát \(sent.count) ứng dụng…")

        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2.5))
            guard let self else { return }
            await self.refreshProcessesAndWait()
            let running = sent.filter { kill($0.pid, 0) == 0 }
            let exited = sent.filter { kill($0.pid, 0) != 0 }
            var parts: [String] = []
            if !exited.isEmpty {
                let freed = exited.reduce(UInt64(0)) { $0 &+ $1.physicalFootprint }
                parts.append(String(localized: "Đã thoát \(exited.count) ứng dụng, giải phóng khoảng \(ByteFormatter.format(freed))."))
            }
            if !running.isEmpty {
                let names = running.map(\.displayName).joined(separator: ", ")
                parts.append(String(localized: "\(names) vẫn đang chạy (có thể đang hỏi lưu tệp)."))
            }
            self.statusMessage = parts.joined(separator: " ")
        }
    }

    // MARK: - Restart

    /// Why MacRAMMap cannot restart this row, or nil if it can. Only apps
    /// (.app bundles macOS can open again) can be restarted.
    func restartBlockReason(for process: ProcessMemoryInfo) -> String? {
        if let reason = terminationBlockReason(for: process) { return reason }
        guard process.appBundlePath != nil,
              NSRunningApplication(processIdentifier: process.pid)?.bundleURL != nil
        else { return String(localized: "Chỉ khởi động lại được ứng dụng, không phải tiến trình nền.") }
        return nil
    }

    /// The app row (grouped as in "Theo ứng dụng") a process belongs to:
    /// a leak is often found in a helper, but it is the app that restarts.
    func appRow(containing pid: Int32) -> ProcessMemoryInfo? {
        insights.latestGroups.first { $0.pid == pid || $0.memberPIDs.contains(pid) }
    }

    /// Quits the app normally (it may ask to save documents first), waits for
    /// it to exit, opens it again without bringing it to the front, then
    /// reports the RAM it used before and after. Restarting is what frees
    /// memory an app has leaked.
    func restartApp(_ process: ProcessMemoryInfo) {
        let pid = process.pid
        guard restartBlockReason(for: process) == nil,
              !restartingPIDs.contains(pid),
              let app = NSRunningApplication(processIdentifier: pid),
              let bundleURL = app.bundleURL
        else { return }
        let label = process.displayName
        let before = process.physicalFootprint
        guard app.terminate() else {
            statusMessage = String(localized: "Không khởi động lại được \(label): ứng dụng không nhận lệnh thoát.")
            return
        }
        restartingPIDs.insert(pid)
        forgetInsights(about: [process])
        lastError = nil
        statusMessage = String(localized: "Đang khởi động lại \(label)…")

        Task { @MainActor [weak self] in
            // The app may stop to ask about unsaved documents: wait up to 2 min.
            func exited() -> Bool { app.isTerminated || kill(pid, 0) != 0 }
            let deadline = Date().addingTimeInterval(120)
            while !exited(), Date() < deadline {
                try? await Task.sleep(for: .milliseconds(300))
            }
            guard let self else { return }
            guard exited() else {
                self.restartingPIDs.remove(pid)
                self.statusMessage = String(localized: "\(label) chưa thoát (có thể đang hỏi lưu tệp) nên chưa mở lại. Trả lời hộp thoại của nó rồi thử lại.")
                return
            }
            let launch = await Self.launchInBackground(bundleURL)
            guard let newPID = launch.pid else {
                self.restartingPIDs.remove(pid)
                self.statusMessage = String(localized: "Đã thoát \(label) nhưng không mở lại được: \(launch.error ?? String(localized: "lỗi không rõ"))")
                return
            }
            // Let it start up, then measure what it uses now.
            try? await Task.sleep(for: .seconds(4))
            await self.refreshProcessesAndWait()
            self.restartingPIDs.remove(pid)
            let row = self.displayedProcesses.first { $0.pid == newPID || $0.memberPIDs.contains(newPID) }
            if self.selectedProcessPID == pid, let row { self.selectedProcessPID = row.pid }
            if let after = row?.physicalFootprint {
                self.statusMessage = String(localized: "Đã khởi động lại \(label): RAM \(ByteFormatter.format(before)) → \(ByteFormatter.format(after)) sau khi mở lại.")
            } else {
                self.statusMessage = String(localized: "Đã khởi động lại \(label).")
            }
        }
    }

    /// Opens an app without bringing it to the front; its PID, or why not.
    /// nonisolated: NSWorkspace finishes on its own queue.
    nonisolated private static func launchInBackground(_ url: URL) async -> (pid: Int32?, error: String?) {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        do {
            let app = try await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
            return (app.processIdentifier, nil)
        } catch {
            return (nil, error.localizedDescription)
        }
    }

    /// Waits for a refresh in flight, then walks the processes and waits
    /// for that walk to land in `processes`.
    private func refreshProcessesAndWait() async {
        while isRefreshing { try? await Task.sleep(for: .milliseconds(100)) }
        refreshAll(forceProcesses: true)
        while isRefreshing { try? await Task.sleep(for: .milliseconds(100)) }
    }

    // MARK: - Ignore List

    /// Apps the user chose to leave alone: no quit suggestion and no leak,
    /// CPU or over-limit warning. Sorted by name, saved in UserDefaults.
    private(set) var ignoredApps: [IgnoredApp] = IgnoreListStore.load()
    @ObservationIgnored private var ignoredKeySet: Set<String> = []

    /// A row's ignore-list key: its app's (a helper counts as its app), or
    /// nil when it has no stable identity.
    func ignoreKey(for row: ProcessMemoryInfo) -> String? {
        IgnoreListStore.key(for: appRow(containing: row.pid) ?? row)
    }

    func isIgnored(_ row: ProcessMemoryInfo) -> Bool {
        guard let key = ignoreKey(for: row) else { return false }
        return ignoredKeySet.contains(key)
    }

    func ignore(_ row: ProcessMemoryInfo) {
        let app = appRow(containing: row.pid) ?? row
        guard let key = IgnoreListStore.key(for: app),
              !ignoredKeySet.contains(key)
        else { return }
        let name = IgnoreListStore.name(for: app)
        ignoredApps.append(IgnoredApp(key: key, name: name))
        ignoredAppsChanged()
        statusMessage = String(localized: "Đã bỏ qua \(name): không gợi ý thoát hay cảnh báo về ứng dụng này nữa (Cài đặt → Danh sách bỏ qua).")
    }

    func unignore(_ row: ProcessMemoryInfo) {
        if let key = ignoreKey(for: row) { unignore(key: key) }
    }

    func unignore(key: String) {
        guard ignoredKeySet.contains(key) else { return }
        ignoredApps.removeAll { $0.key == key }
        ignoredAppsChanged()
    }

    /// Adds an .app picked in Cài đặt.
    func ignoreApp(at url: URL) {
        let key = url.standardizedFileURL.path
        guard !ignoredKeySet.contains(key) else { return }
        let name = (url.lastPathComponent as NSString).deletingPathExtension
        ignoredApps.append(IgnoredApp(key: key, name: name))
        ignoredAppsChanged()
    }

    private func ignoredAppsChanged() {
        ignoredApps.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        IgnoreListStore.save(ignoredApps)
        ignoredKeySet = Set(ignoredApps.map(\.key))
        insights.ignoredKeys = ignoredKeySet
        insightsVersion &+= 1
        publishLatestToUI()
    }

    // MARK: - Per-App RAM Limits

    /// Limits set for single apps, by name. They replace the general one
    /// (Cài đặt → Thông báo). Saved in UserDefaults.
    private(set) var appLimits: [AppMemoryLimit] = AppLimits.load()

    /// The app's own limit in GB, or nil when the general one applies.
    func appLimit(for row: ProcessMemoryInfo) -> Double? {
        guard !appLimits.isEmpty, let key = ignoreKey(for: row) else { return nil }
        return appLimits.first { $0.key == key }?.gb
    }

    /// Sets or removes (nil) the limit of the app a row belongs to.
    func setAppLimit(_ gb: Double?, for row: ProcessMemoryInfo) {
        let app = appRow(containing: row.pid) ?? row
        guard let key = IgnoreListStore.key(for: app) else { return }
        let name = IgnoreListStore.name(for: app)
        setAppLimit(gb, key: key, name: name)
        statusMessage = gb.map { String(localized: "Sẽ báo khi \(name) dùng quá \(AppLimits.title(gb: $0)) RAM.") }
            ?? String(localized: "Đã bỏ ngưỡng RAM riêng của \(name).")
    }

    func setAppLimit(_ gb: Double?, key: String, name: String) {
        appLimits.removeAll { $0.key == key }
        if let gb {
            appLimits.append(AppMemoryLimit(key: key, name: name, gb: gb))
            appLimits.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        }
        AppLimits.save(appLimits)
    }

    /// Adds an .app picked in Cài đặt, at 2 GB to start with.
    func addAppLimit(forAppAt url: URL) {
        let key = url.standardizedFileURL.path
        guard !appLimits.contains(where: { $0.key == key }) else { return }
        setAppLimit(2, key: key, name: (url.lastPathComponent as NSString).deletingPathExtension)
    }

    // MARK: - Quit Background Apps

    /// Open apps other than the one in use and the ignored ones, biggest first.
    func backgroundApps() -> [ProcessMemoryInfo] {
        let dockApps = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && !$0.isTerminated }
        return BackgroundApps.candidates(
            in: insights.latestGroups,
            dockAppPIDs: Set(dockApps.map(\.processIdentifier)),
            inUsePID: insights.inUsePID,
            ignoredKeys: ignoredKeySet,
            blockReason: { self.terminationBlockReason(for: $0) }
        )
    }

    /// Reads the processes now (the list may be 30 s old), then opens the
    /// confirmation in the main window.
    func requestQuitBackgroundApps() {
        Task { @MainActor in
            await refreshProcessesAndWait()
            backgroundAppsToQuit = BackgroundQuitRequest(apps: backgroundApps())
        }
    }

    /// Reads the processes now, for the menu bar panel's list.
    func freshBackgroundApps() async -> [ProcessMemoryInfo] {
        await refreshProcessesAndWait()
        return backgroundApps()
    }

    // MARK: - Quick Search (Menu Bar Panel)

    /// Apps whose name contains `query`, biggest first.
    func searchApps(_ query: String, limit: Int = 8) -> [ProcessMemoryInfo] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }
        let matches = insights.latestGroups.filter {
            $0.displayName.localizedStandardContains(query)
                || $0.appName?.localizedStandardContains(query) == true
                || String($0.pid) == query
        }
        // What can be quit comes before the system's own processes.
        let quittable = matches.filter { terminationBlockReason(for: $0) == nil }
        guard quittable.count < limit else { return Array(quittable.prefix(limit)) }
        let blocked = matches.filter { terminationBlockReason(for: $0) != nil }
        return Array((quittable + blocked).prefix(limit))
    }

    // MARK: - Global Shortcut

    private func applyHotkey() {
        if isHotkeyEnabled {
            let registered = hotkey.register(hotkeyShortcut)
            if isHotkeyTaken == registered { isHotkeyTaken = !registered }
        } else {
            hotkey.unregister()
            if isHotkeyTaken { isHotkeyTaken = false }
        }
    }

    /// The recorder in Cài đặt must receive the current shortcut's keys too.
    func setHotkeyPaused(_ paused: Bool) {
        if paused { hotkey.unregister() } else { applyHotkey() }
    }

    private func hotkeyPressed() {
        switch hotkeyAction {
        case .panel:
            floatingPanel.toggle(viewModel: self)
        case .window:
            showMainWindow()
        case .clean:
            // The confirmation is an alert of the main window.
            if cleanNeedsConfirmation && !isCleaning { showMainWindow() }
            requestClean(.cleanAll)
        }
    }

    // MARK: - Snapshots & Export

    /// The comparison shown as a sheet in the main window.
    var snapshotComparison: SnapshotComparison?

    /// Reads every process now and saves it with the system counters to a
    /// .macrammap file the user picks.
    func saveSnapshot() {
        Task { @MainActor in
            await refreshProcessesAndWait()
            guard let current = currentSide(label: String(localized: "Bây giờ")) else {
                statusMessage = String(localized: "Chưa có số liệu để lưu snapshot.")
                return
            }
            let panel = NSSavePanel()
            panel.title = String(localized: "Lưu snapshot bộ nhớ")
            panel.allowedContentTypes = [.macRAMMapSnapshot]
            panel.nameFieldStringValue = MemorySnapshotFile.suggestedFileName(for: current.date)
            guard panel.runModal() == .OK, let url = panel.url else { return }
            let file = MemorySnapshotFile(
                createdAt: current.date,
                machineModel: machineModel,
                appVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
                system: current.system,
                processes: current.processes
            )
            do {
                try file.encoded().write(to: url, options: .atomic)
                statusMessage = String(localized: "Đã lưu snapshot \(url.lastPathComponent) (\(current.processes.count) tiến trình).")
            } catch {
                showError(String(localized: "Không lưu được snapshot"), error)
            }
        }
    }

    /// Asks for one snapshot (compared with now) or two (compared with each other).
    func openSnapshotForComparison() {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Chọn một snapshot để so với hiện tại, hoặc hai để so với nhau")
        panel.allowedContentTypes = [.macRAMMapSnapshot]
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        openSnapshots(panel.urls)
    }

    /// Opens .macrammap files (also double-clicked in Finder) and shows the comparison.
    func openSnapshots(_ urls: [URL]) {
        let sides: [SnapshotComparison.Side]
        do {
            sides = try urls.prefix(2).map { url in
                let file = try MemorySnapshotFile.decode(Data(contentsOf: url))
                return SnapshotComparison.Side(label: url.deletingPathExtension().lastPathComponent,
                                               system: file.system, processes: file.processes)
            }
        } catch {
            showError(String(localized: "Không mở được snapshot"), error)
            return
        }
        showMainWindow()
        if sides.count == 2 {
            snapshotComparison = SnapshotComparison(before: sides[0], after: sides[1])
            return
        }
        guard let saved = sides.first else { return }
        Task { @MainActor in
            await refreshProcessesAndWait()
            guard let now = currentSide(label: String(localized: "Bây giờ")) else { return }
            snapshotComparison = SnapshotComparison(before: saved, after: now)
        }
    }

    /// Replaces the newer side of the comparison shown with another file.
    func compareWithAnotherFile() {
        guard let shown = snapshotComparison else { return }
        let panel = NSOpenPanel()
        panel.title = String(localized: "Chọn snapshot để so với “\(shown.before.label)”")
        panel.allowedContentTypes = [.macRAMMapSnapshot]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let file = try MemorySnapshotFile.decode(Data(contentsOf: url))
            let other = SnapshotComparison.Side(label: url.deletingPathExtension().lastPathComponent,
                                                system: file.system, processes: file.processes)
            snapshotComparison = SnapshotComparison(before: shown.before, after: other)
        } catch {
            showError(String(localized: "Không mở được snapshot"), error)
        }
    }

    /// Saves every process (fresh) as CSV.
    func exportProcessesCSV() {
        Task { @MainActor in
            await refreshProcessesAndWait()
            let rows = processes
            guard !rows.isEmpty else { return }
            let panel = NSSavePanel()
            panel.title = String(localized: "Xuất danh sách tiến trình")
            panel.allowedContentTypes = [.commaSeparatedText]
            panel.nameFieldStringValue = MemorySnapshotFile.suggestedFileName(
                for: Date(), extension: "csv", prefix: String(localized: "MacRAMMap tiến trình"))
            guard panel.runModal() == .OK, let url = panel.url else { return }
            do {
                try ProcessCSVExporter.data(for: rows).write(to: url, options: .atomic)
                statusMessage = String(localized: "Đã xuất \(rows.count) tiến trình ra \(url.lastPathComponent).")
            } catch {
                showError(String(localized: "Không xuất được CSV"), error)
            }
        }
    }

    private func currentSide(label: String) -> SnapshotComparison.Side? {
        guard let system = latestSnapshot ?? snapshot, !processes.isEmpty else { return nil }
        return SnapshotComparison.Side(label: label, system: system, processes: processes)
    }

    /// File errors as an alert: the main window may not be on screen.
    private func showError(_ title: String, _ error: Error) {
        lastError = error.localizedDescription
        statusMessage = "\(title): \(error.localizedDescription)"
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = error.localizedDescription
        alert.runModal()
    }

    // MARK: - Child Processes (Inspector)

    /// The processes inside an app row, biggest first.
    func memberProcesses(of row: ProcessMemoryInfo) -> [ProcessMemoryInfo] {
        guard row.isGroup else { return [] }
        let members = Set(row.memberPIDs)
        return processes
            .filter { members.contains($0.pid) }
            .sorted { $0.physicalFootprint > $1.physicalFootprint }
    }

    // MARK: - Memory History (Inspector)

    /// The selected row's memory over the last ~75 minutes, plus its current
    /// value: an app row's total while grouped by app, else the process.
    func memoryHistory(for row: ProcessMemoryInfo) -> [FootprintPoint] {
        var points = insights.footprintHistory(for: row, grouped: groupByApp)
        let now = Date()
        if points.last.map({ now.timeIntervalSince($0.time) > 5 }) ?? true {
            points.append(FootprintPoint(time: now, bytes: row.physicalFootprint))
        }
        return points
    }

    // MARK: - Notifications

    /// What a notification about this process can offer: its app row and
    /// whether the Khởi động lại / Thoát buttons apply.
    private func alertTarget(for pid: Int32) -> AlertTarget? {
        guard let row = appRow(containing: pid) else { return nil }
        return AlertTarget(
            pid: row.pid,
            bundlePath: row.appBundlePath,
            canRestart: restartBlockReason(for: row) == nil,
            canQuit: terminationBlockReason(for: row) == nil
        )
    }

    /// A notification was clicked, or one of its buttons.
    func handleNotificationResponse(_ response: AlertResponse) {
        // Find the app again: it may have restarted (new PID) since the alert.
        let target = response.bundlePath.flatMap { path in
            insights.latestGroups.first { $0.appBundlePath == path }
        } ?? response.pid.flatMap { appRow(containing: $0) }

        switch response.action {
        case .restart:
            if let target { restartApp(target) }
        case .quit:
            if let target { terminateProcess(target, force: false) }
        case .open:
            if let target {
                showMainWindow(screen: .apps, selecting: target.pid)
            } else {
                showMainWindow(screen: response.kind == .disk ? .performance : .overview)
            }
        }
    }

    /// nil until it is first opened in a copy that started without it.
    static var mainWindow: NSWindow? {
        NSApp.windows.first { $0.identifier?.rawValue.hasPrefix("main") == true }
    }

    /// Brings the main window up (opening it again if it was closed),
    /// optionally on a given screen with an app selected.
    func showMainWindow(screen: ContentView.Screen? = nil, selecting pid: Int32? = nil) {
        if let pid {
            if !groupByApp { groupByApp = true }   // clears the selection: set it after
            appFilter = .all
            processSearchText = ""
            selectedProcessPID = pid
        }
        if let screen { requestedScreen = screen }
        setMainWindowOpen(true)
        NSApp.activate(ignoringOtherApps: true)
        // SwiftUI keeps a closed window around; show that one.
        if let window = Self.mainWindow {
            window.makeKeyAndOrderFront(nil)
        } else {
            openMainWindow?()
        }
    }

    /// "Kiểm tra cập nhật…" in the app menu: shows the answer either way.
    func checkForUpdates() {
        showMainWindow()
        Task { @MainActor in
            statusMessage = String(localized: "Đang kiểm tra cập nhật…")
            await updates.checkNow()
            switch updates.status {
            case .upToDate:
                statusMessage = String(localized: "Bạn đang dùng bản mới nhất (\(updates.currentVersion)).")
            case .failed(let reason):
                statusMessage = String(localized: "Không kiểm tra được cập nhật: \(reason)")
            case .idle, .checking:
                statusMessage = updates.release.map { String(localized: "Có bản mới: MacRAMMap \($0.version)") } ?? ""
            }
        }
    }

    // MARK: - Refresh Control

    /// Refresh system counters, plus the per-process list when the Processes
    /// tab is on screen (or `forceProcesses`). Skipping the process walk when
    /// nobody looks at it is the main CPU saving of live polling.
    func refreshAll(forceProcesses: Bool = false) {
        guard !isRefreshing else { return }
        isRefreshing = true
        let includeProcesses = forceProcesses || isProcessesTabVisible || isPerformanceTabVisible || processes.isEmpty

        Task {
            do {
                let payload = try await collector.collectSystemAndProcesses(includeProcesses: includeProcesses)
                let snapshot = withRealPressure(payload.snapshot)
                applySystemSnapshot(snapshot)
                acceptLiveSnapshot(snapshot)
                self.lastRefresh = payload.snapshot.timestamp
                if self.lastError != nil { self.lastError = nil }
                if includeProcesses {
                    self.processes = payload.processes
                    self.processesDate = payload.snapshot.timestamp
                    if self.unreadableProcessCount != payload.unreadableProcessCount {
                        self.unreadableProcessCount = payload.unreadableProcessCount
                    }
                    self.lastProcessCollection = payload.snapshot.timestamp
                    self.ingestInsights(payload.processes, groups: self.groupedProcesses, at: payload.snapshot.timestamp)
                }
            } catch {
                self.lastError = error.localizedDescription
                self.statusMessage = String(localized: "Lỗi: \(error.localizedDescription)")
            }
            self.isRefreshing = false
        }
    }

    // MARK: - Background Monitor (menu bar + alerts)

    /// Runs for the app's whole lifetime, window open or not:
    ///   • every 5 s  — cheap system snapshot (menu bar, pressure/swap alerts,
    ///                  one history sample a minute)
    ///   • every 30 s — process walk for quit suggestions, leak and CPU-hog
    ///                  detection (10 s while the Hiệu năng screen is shown),
    ///                  skipped when the UI already collected processes recently.
    ///   • every 2 min — startup disk free space.
    ///   • every minute — give memory the app freed back to macOS.
    ///   • once a day — look for an update, if turned on in Settings.
    /// It also hands over to a fresh copy some time after the window closed.
    private func startBackgroundMonitor() {
        backgroundMonitorTask?.cancel()
        backgroundMonitorTask = Task { [weak self] in
            var tick = 0
            while !Task.isCancelled {
                guard let self else { return }
                let walkEvery = self.isPerformanceTabVisible && self.isMainWindowVisible ? 2 : 6
                let wantProcesses = tick % walkEvery == 0
                    && (self.lastProcessCollection.map { Date().timeIntervalSince($0) > Double(walkEvery * 5 - 2) } ?? true)
                if tick % 24 == 0, let disk = await self.collector.collectDiskStatus(), disk != self.diskStatus {
                    self.diskStatus = disk
                }
                do {
                    let snapshot: SystemMemorySnapshot
                    if !wantProcesses, let recent = self.latestSnapshot,
                       Date().timeIntervalSince(recent.timestamp) < 4 {
                        // The window's auto-refresh read the counters moments
                        // ago: reuse them instead of reading and redrawing twice.
                        snapshot = recent
                    } else {
                        let payload = try await self.collector.collectSystemAndProcesses(includeProcesses: wantProcesses)
                        snapshot = self.withRealPressure(payload.snapshot)
                        if wantProcesses {
                            autoreleasepool {
                                self.lastProcessCollection = payload.snapshot.timestamp
                                self.ingestInsights(payload.processes,
                                                    groups: ProcessMemoryCollector.groupByApp(payload.processes),
                                                    at: payload.snapshot.timestamp)
                            }
                        }
                        self.acceptLiveSnapshot(snapshot)
                    }
                    autoreleasepool {
                        self.alertNotifier.evaluate(
                            snapshot: snapshot,
                            pressure: snapshot.pressureLevel != .unknown ? snapshot.pressureLevel : self.livePressureLevel,
                            apps: self.insights.latestGroups,
                            leaks: self.insights.leakSuspects,
                            hogs: self.insights.cpuHogs,
                            disk: self.diskStatus,
                            ignoredKeys: self.insights.ignoredKeys,
                            appLimits: self.appLimits
                        )
                    }
                } catch {
                    // Transient sysctl/Mach failure — try again next tick.
                }
                await self.refreshGPUMemory()
                // Every 10 minutes, starting a minute after launch: is a day over?
                if tick % 120 == 12 { self.updates.checkIfDue() }
                if tick % 12 == 4 {
                    // 20 s after launch, then every minute (a few ms each
                    // time): malloc would otherwise keep what was freed.
                    self.scheduleMemoryTrim(after: 0)
                }
                self.relaunchIfIdle()
                tick += 1
                // The tolerance lets macOS run this together with other
                // timers instead of waking the CPU just for us.
                try? await Task.sleep(for: .seconds(5), tolerance: .seconds(1))
            }
        }
    }

    /// GPU memory is only shown in the main window.
    private func refreshGPUMemory() async {
        guard isMainWindowVisible else { return }
        let gpu = await collector.collectGPUMemory()
        if isMainWindowOpen, gpu != gpuMemory { gpuMemory = gpu }
    }

    // MARK: - Own Memory

    @ObservationIgnored private var memoryTrimTask: Task<Void, Never>?

    /// Hands memory this app has freed back to macOS, `seconds` from now
    /// (after a screen change or closing the window: once SwiftUI has let
    /// go of the old views). Until then malloc keeps the freed pages and
    /// they still count in the app's footprint, which is what Activity
    /// Monitor shows: 15–20 MB after browsing the screens. macOS does the
    /// same by itself, but only once RAM runs short.
    func scheduleMemoryTrim(after seconds: Double = 3) {
        memoryTrimTask?.cancel()
        // A few ms: off the main thread so it never delays a frame.
        memoryTrimTask = Task.detached(priority: .utility) {
            if seconds > 0 { try? await Task.sleep(for: .seconds(seconds)) }
            guard !Task.isCancelled else { return }
            mrm_rs_shrink_caches()
            _ = malloc_zone_pressure_relief(nil, 0)
        }
    }

    private func ingestInsights(_ processes: [ProcessMemoryInfo], groups: [ProcessMemoryInfo], at time: Date) {
        insights.ingest(processes, groups: groups, at: time) { [unowned self] in
            self.terminationBlockReason(for: $0)
        }
        insightsVersion &+= 1
        publishLatestToUI()
    }

    /// See `levelBeforeClean`.
    private func withRealPressure(_ snapshot: SystemMemorySnapshot) -> SystemMemorySnapshot {
        guard let levelBeforeClean else { return snapshot }
        var real = snapshot
        real.pressureLevel = levelBeforeClean
        return real
    }

    // MARK: - Publishing to the Views

    /// Every new snapshot passes through here. Alerts and the menu bar icon
    /// always get it; the views only while one of them is on screen.
    private func acceptLiveSnapshot(_ snapshot: SystemMemorySnapshot) {
        if let previous = latestSnapshot,
           snapshot.timestamp.timeIntervalSince(previous.timestamp) >= 0.5,
           let load = CPULoad.between(previous.cpuTicks, snapshot.cpuTicks) {
            latestCPULoad = load
        }
        latestSnapshot = snapshot
        if snapshot.pressureLevel != .unknown, livePressureLevel != snapshot.pressureLevel {
            livePressureLevel = snapshot.pressureLevel
        }
        history.record(snapshot, pressure: livePressureLevel)
        if !hasSnapshot { hasSnapshot = true }
        updateMenuBarStatus()
        publishLatestToUI()
    }

    /// Copies the newest data into the properties the views read. Each one is
    /// assigned only when it changed: any assignment redraws its readers.
    private func publishLatestToUI() {
        guard isAnyUIVisible else { return }
        if let latest = latestSnapshot, latest.timestamp != liveSnapshot?.timestamp {
            liveSnapshot = latest
            if liveCPULoad != latestCPULoad { liveCPULoad = latestCPULoad }
        }
        if isMainWindowVisible && historyVersion != history.version {
            historyVersion = history.version
        }
        if insightsVersion != publishedMenuInsightsVersion {
            publishedMenuInsightsVersion = insightsVersion
            if quitSuggestions != insights.suggestions { quitSuggestions = insights.suggestions }
            if leakSuspects != insights.leakSuspects { leakSuspects = insights.leakSuspects }
            if cpuHogs != insights.cpuHogs { cpuHogs = insights.cpuHogs }
            let top = Array(insights.latestGroups.prefix(8))
            if topApps != top { topApps = top }
            let badge = quitSuggestions.count + leakSuspects.count
            if appsBadgeCount != badge { appsBadgeCount = badge }
        }
        if isMainWindowVisible && insightsVersion != publishedMainInsightsVersion {
            publishedMainInsightsVersion = insightsVersion
            let busiest = Array(insights.latestGroups
                .filter { $0.cpuPercent >= 0.1 }
                .sorted { $0.cpuPercent > $1.cpuPercent }
                .prefix(6))
            if topCPUApps != busiest { topCPUApps = busiest }
        }
        updatePerformanceBadge()
    }

    // MARK: - Performance

    /// The "Kiểm tra nhanh" list, from what the views currently show.
    func performanceChecks() -> [PerformanceCheck] {
        let current = liveSnapshot ?? snapshot
        return PerformanceChecker.evaluate(PerformanceInputs(
            snapshot: current,
            pressure: livePressureLevel,
            cpuLoad: liveCPULoad,
            activeCPUs: activeCPUs,
            hogs: cpuHogs,
            leaks: leakSuspects,
            suggestions: quitSuggestions,
            thermalState: thermalState,
            isLowPowerMode: isLowPowerMode,
            disk: diskStatus,
            bootTime: bootTime,
            swapGrowth: swapGrowth(current: current)
        ))
    }

    /// The history card's data for one range, ending now. Reading
    /// `historyVersion` makes the caller follow new samples.
    func historyView(_ range: HistoryRange) -> (summary: HistorySummary, bins: [HistoryBin], domain: ClosedRange<Date>) {
        _ = historyVersion
        let now = Date()
        let start = now.addingTimeInterval(-range.duration)
        return (history.summary(since: start), history.bins(since: start, slot: range.slot), start...now)
    }

    func clearHistory() {
        history.clear()
        publishLatestToUI()
    }

    /// Swap added over the last 10 minutes, from the history.
    private func swapGrowth(current: SystemMemorySnapshot?) -> UInt64 {
        guard let current,
              let base = history.swapBytes(since: current.timestamp.addingTimeInterval(-10 * 60))
        else { return 0 }
        return current.swapUsed > base ? current.swapUsed - base : 0
    }

    private func updatePerformanceBadge() {
        guard isMainWindowVisible else { return }
        let count = performanceChecks().filter { $0.level >= .warning }.count
        if performanceIssueCount != count { performanceIssueCount = count }
    }

    private func updatePowerState() {
        let thermal = ProcessInfo.processInfo.thermalState
        if thermalState != thermal { thermalState = thermal }
        let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        if isLowPowerMode != lowPower { isLowPowerMode = lowPower }
        updatePerformanceBadge()
    }

    private func updateMenuBarStatus() {
        let status = MenuBarStatus.make(
            snapshot: latestSnapshot,
            pressure: livePressureLevel,
            cpuLoad: latestCPULoad?.total,
            style: menuBarStyle,
            showsSwap: menuBarShowsSwap
        )
        if status != menuBarStatus { menuBarStatus = status }
    }

    /// A window or the menu bar panel just appeared or disappeared.
    private func uiVisibilityChanged() {
        guard isAnyUIVisible else {
            if !isMainWindowOpen {
                // Menu bar panel just closed while main window is also closed:
                // drop cached popover icons and the process list the panel
                // may have read, and hand freed pages back to macOS.
                if !isRefreshing, !processes.isEmpty { processes = [] }
                AppIconCache.clear()
                scheduleMemoryTrim(after: 1.5)
            }
            return
        }
        publishLatestToUI()
        if isMainWindowVisible { Task { await refreshGPUMemory() } }
        // What was published may be up to 5 s old: read fresh counters now.
        if isMainWindowVisible && pollingInterval != .manual {
            refreshAll()
        } else {
            Task {
                if let fresh = try? await collector.collectSystemOnly() {
                    acceptLiveSnapshot(withRealPressure(fresh))
                }
            }
        }
    }

    func clearActivityHistory() {
        activityHistory.removeAll()
        rates = .zero
    }

    // MARK: - Private Updates

    private func applySystemSnapshot(_ newSnapshot: SystemMemorySnapshot) {
        if let prev = self.snapshot {
            self.previousSnapshot = prev
            let computedRates = VMActivityRates.between(prev, newSnapshot)
            self.rates = computedRates

            let sample = VMActivitySample(
                timestamp: newSnapshot.timestamp,
                pageinsPerSecond: computedRates.pageinsPerSecond,
                pageoutsPerSecond: computedRates.pageoutsPerSecond,
                compressionsPerSecond: computedRates.compressionsPerSecond,
                decompressionsPerSecond: computedRates.decompressionsPerSecond,
                swapinsPerSecond: computedRates.swapinsPerSecond,
                swapoutsPerSecond: computedRates.swapoutsPerSecond,
                zeroFillsPerSecond: computedRates.zeroFillsPerSecond,
                faultsPerSecond: computedRates.faultsPerSecond,
                pressureLevel: newSnapshot.pressureLevel
            )
            activityHistory.append(sample)
            if activityHistory.count > maxHistoryCount {
                activityHistory.removeFirst(activityHistory.count - maxHistoryCount)
            }
        }

        self.snapshot = newSnapshot
        // livePressureLevel is updated by acceptLiveSnapshot.
    }

    private func reschedulePolling() {
        pollingTask?.cancel()
        pollingTask = nil

        guard let seconds = pollingInterval.seconds else { return }

        pollingTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(seconds), tolerance: .seconds(seconds / 10))
                guard !Task.isCancelled, let self else { break }
                // Auto-refresh is for the window: skip it while nobody can see
                // the window. The background monitor keeps the menu bar icon
                // and the alerts current, and the window catches up as soon
                // as it is visible again.
                guard self.isMainWindowVisible else { continue }
                self.refreshAll()
            }
        }
    }

    private func setupPressureDispatchSource() {
        // Deliver on the main queue: this handler is inferred @MainActor
        // (declared inside a @MainActor class), and Swift 6 traps at runtime
        // if it fires on a background queue. The work here is trivial.
        let source = DispatchSource.makeMemoryPressureSource(
            eventMask: [.normal, .warning, .critical],
            queue: .main
        )

        source.setEventHandler { [weak self, weak source] in
            MainActor.assumeIsolated {
            guard let source else { return }
            let event = source.data
            let mapped: MemoryPressureLevel
            if event.contains(.critical) {
                mapped = .critical
            } else if event.contains(.warning) {
                mapped = .warning
            } else {
                mapped = .normal
            }

            do {
                guard let self else { return }
                // Not while a clean simulates a shortage (see levelBeforeClean).
                if self.levelBeforeClean == nil {
                    if self.livePressureLevel != mapped {
                        self.livePressureLevel = mapped
                        self.updateMenuBarStatus()
                    }
                    self.pressureEvents.insert(
                        PressureEvent(
                            timestamp: Date(),
                            level: mapped,
                            source: "DISPATCH_SOURCE_TYPE_MEMORYPRESSURE"
                        ),
                        at: 0
                    )
                    if self.pressureEvents.count > 100 {
                        self.pressureEvents.removeLast(self.pressureEvents.count - 100)
                    }
                }
                // Under system memory pressure, trim our own caches at once so
                // the monitor itself stays as small as possible.
                if mapped == .warning || mapped == .critical {
                    AppIconCache.clear()
                    self.insights.shrink()
                    Task { await self.collector.shrink() }
                    self.scheduleMemoryTrim(after: 0)
                }
            }
            }
        }

        source.resume()
        self.pressureSource = source
    }

    private func setupNotificationObservers() {
        let center = NotificationCenter.default

        let pairs: [(Notification.Name, @MainActor (MemoryMonitorViewModel) -> Void)] = [
            (.memoryDataShouldRefresh,        { $0.refreshAll() }),
            (.actionCleanAllRAM,              { $0.requestClean(.cleanAll) }),
            (.actionPurgeFileCache,           { $0.requestClean(.purgeFileCache) }),
            (.actionSimulatePressure,         { $0.requestClean(.simulatePressureWarning) }),
            (.actionSimulateCriticalPressure, { $0.requestClean(.simulatePressureCritical) }),
            (.actionSaveSnapshot,             { $0.saveSnapshot() }),
            (.actionOpenSnapshot,             { $0.openSnapshotForComparison() }),
            (.actionExportCSV,                { $0.exportProcessesCSV() }),
            (.actionQuitBackgroundApps,       { $0.showMainWindow(); $0.requestQuitBackgroundApps() }),
            (.actionShowMainWindow,           { $0.showMainWindow() }),
            (.actionCheckForUpdates,          { $0.checkForUpdates() })
        ]

        notificationObservers = pairs.map { name, handler in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    handler(self)
                }
            }
        }

        // Thermal state and Low Power Mode are posted on any thread; asked for
        // on the main queue, so assert that instead of hopping.
        for name in [ProcessInfo.thermalStateDidChangeNotification, .NSProcessInfoPowerStateDidChange] {
            notificationObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.updatePowerState() }
            })
        }
        // .macrammap files opened from Finder (AppDelegate).
        notificationObservers.append(center.addObserver(
            forName: .openSnapshotFiles, object: nil, queue: .main
        ) { [weak self] note in
            let urls = note.userInfo?["urls"] as? [URL] ?? []
            MainActor.assumeIsolated { self?.openSnapshots(urls) }
        })
        // Keep the last minutes of history when the app quits.
        notificationObservers.append(center.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { _ = self?.history.saveNow() }
        })
    }
}
