//
//  ContentView.swift
//  MacRAMMap
//
//  Main window: the sidebar (Tổng quan / Ứng dụng / Hiệu năng / Áp lực bộ nhớ),
//  the toolbar (Thoát ứng dụng nền, Dọn RAM, and a menu for the rest), the
//  selected screen, and what just happened as a short notice at the bottom.
//

import SwiftUI

struct ContentView: View {

    enum Screen: String, CaseIterable, Identifiable, Hashable {
        case overview, apps, performance, pressure

        var id: String { rawValue }

        var title: String {
            switch self {
            case .overview: String(localized: "Tổng quan")
            case .apps:     String(localized: "Ứng dụng")
            case .performance: String(localized: "Hiệu năng")
            case .pressure: String(localized: "Áp lực bộ nhớ")
            }
        }

        var icon: String {
            switch self {
            case .overview: "square.grid.2x2"
            case .apps:     "list.bullet"
            case .performance: "chart.xyaxis.line"
            case .pressure: "gauge.with.needle"
            }
        }
    }

    @Bindable var viewModel: MemoryMonitorViewModel
    @State private var screen: Screen

    init(viewModel: MemoryMonitorViewModel, initialScreen: Screen = .overview) {
        self.viewModel = viewModel
        _screen = State(initialValue: initialScreen)
    }

    var body: some View {
        ZStack {
            if viewModel.isMainWindowOpen {
                splitView
            } else {
                // Closed: SwiftUI would keep every view, layer and table row
                // of a closed window alive. Rebuilt when it is shown again;
                // `screen` lives here, so it reopens on the same page.
                Color.clear
            }
        }
        .background(WindowVisibilityReader(
            onChange: { viewModel.isMainWindowVisible = $0 },
            onOpenChange: { viewModel.setMainWindowOpen($0) }
        ))
        .onAppear { viewModel.refreshAll() }
        // No tearDown on disappear: the menu bar icon and alerts keep running
        // after the window is closed.
        .onChange(of: screen) {
            viewModel.currentScreen = screen
            // Give back the memory of the page just left.
            viewModel.scheduleMemoryTrim()
        }
        // `initial`: the click may be what opens the window.
        .onChange(of: viewModel.requestedScreen, initial: true) {
            // A notification was clicked: show the screen it is about.
            if let requested = viewModel.requestedScreen {
                screen = requested
                viewModel.requestedScreen = nil
            }
        }
    }

    private var splitView: some View {
        // The parts that change every few seconds (subtitle, notice, page
        // content) are separate views reading only their own data, so an
        // update redraws them alone, not this body and the toolbar with it.
        NavigationSplitView {
            SidebarView(viewModel: viewModel, screen: $screen)
                .navigationSplitViewColumnWidth(min: 190, ideal: 210, max: 260)
        } detail: {
            // NSSplitView makes itself as tall as the column's minimum height,
            // which SwiftUI measures at zero width. Wrapped text that grows at
            // that width (the clean-up banner) once made the columns ~1400 pt
            // tall in an 800 pt window; centred, they lost the sidebar, the
            // hero card and the bottom edge. FillAvailableSpace never asks the
            // page for a size, which also saves re-measuring it every update.
            FillAvailableSpace {
                VStack(spacing: 0) {
                    UpdateBanner(updates: viewModel.updates)
                    if let result = viewModel.lastCleanResult {
                        cleanResultBanner(result)
                        Divider()
                    }
                    detailContent
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .background(Theme.page)
                .overlay(alignment: .bottom) { NoticeView(viewModel: viewModel) }
            }
            .navigationTitle(screen.title)
            .modifier(UpdatedSubtitle(viewModel: viewModel, screen: screen))
            .toolbar { toolbarContent }
        }
        .alert(
            "Vẫn dọn RAM?",
            isPresented: Binding(
                get: { viewModel.pendingCleanAction != nil },
                set: { if !$0 { viewModel.pendingCleanAction = nil } }
            ),
            presenting: viewModel.pendingCleanAction
        ) { action in
            Button("Xem ứng dụng nên tắt") {
                viewModel.pendingCleanAction = nil
                screen = .apps
            }
            Button("Vẫn dọn") {
                viewModel.cleanMemory(action)
            }
            Button("Huỷ", role: .cancel) {
                viewModel.pendingCleanAction = nil
            }
        } message: { _ in
            Text(verbatim: MemoryCleanAction.notNeededWarning)
        }
        .sheet(item: $viewModel.backgroundAppsToQuit) { request in
            BackgroundQuitSheet(request: request, viewModel: viewModel)
        }
        .sheet(isPresented: Bindable(viewModel.updates).isSheetShown) {
            UpdateSheet(updates: viewModel.updates)
        }
        .sheet(item: $viewModel.snapshotComparison) { comparison in
            SnapshotDiffView(
                comparison: comparison,
                onCompareWithFile: { viewModel.compareWithAnotherFile() },
                onClose: { viewModel.snapshotComparison = nil }
            )
        }
    }

    // MARK: - Detail

    @ViewBuilder
    private var detailContent: some View {
        switch screen {
        case .overview:
            OverviewTab(viewModel: viewModel, onShowApps: { screen = .apps })
        case .apps:
            ProcessesTab(viewModel: viewModel)
        case .performance:
            PerformanceTab(viewModel: viewModel, onShowApps: { screen = .apps })
        case .pressure:
            MemoryPressureTab(viewModel: viewModel)
        }
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            Button {
                viewModel.requestQuitBackgroundApps()
            } label: {
                Label("Thoát ứng dụng nền", systemImage: "xmark.app")
            }
            .labelStyle(.titleAndIcon)
            .help("Thoát cùng lúc các ứng dụng đang mở mà bạn không dùng, sau khi xem danh sách")
        }
        if #available(macOS 26.0, *) {
            ToolbarSpacer(.fixed, placement: .primaryAction)
        }
        // The search field needs the room on Ứng dụng: cleaning is in ⋯ there.
        if screen != .apps {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    cleanActions
                } label: {
                    Label(viewModel.isCleaning ? String(localized: "Đang dọn…") : String(localized: "Dọn RAM"), systemImage: "sparkles")
                } primaryAction: {
                    viewModel.requestClean(.cleanAll)
                }
                .labelStyle(.titleAndIcon)
                .fixedSize()        // the toolbar cuts the title in a small window otherwise
                .disabled(viewModel.isCleaning)
                .help("Dọn bộ nhớ đệm. Bấm mũi tên để xem các tuỳ chọn khác.")
            }
            if #available(macOS 26.0, *) {
                ToolbarSpacer(.fixed, placement: .primaryAction)
            }
        }
        ToolbarItem(placement: .primaryAction) { moreMenu }
    }

    @ViewBuilder
    private var cleanActions: some View {
        ForEach(MemoryCleanAction.allCases) { action in
            Button {
                viewModel.requestClean(action)
            } label: {
                Label(action.title, systemImage: action.systemImage)
            }
            .help(action.subtitle)
            if action == .cleanAll { Divider() }
        }
    }

    private var moreMenu: some View {
        Menu {
            Button {
                viewModel.refreshAll(forceProcesses: screen == .apps || screen == .performance)
            } label: {
                Label("Làm mới", systemImage: "arrow.clockwise")
            }
            Picker(selection: $viewModel.pollingInterval) {
                ForEach(PollingInterval.allCases) { interval in
                    Text(verbatim: interval.title).tag(interval)
                }
            } label: {
                Label("Tự làm mới", systemImage: "timer")
            }
            .pickerStyle(.menu)
            if screen == .apps {
                Menu {
                    cleanActions
                } label: {
                    Label("Dọn RAM", systemImage: "sparkles")
                }
                .disabled(viewModel.isCleaning)
            }
            Divider()
            Button {
                viewModel.saveSnapshot()
            } label: {
                Label("Lưu snapshot…", systemImage: "square.and.arrow.down")
            }
            Button {
                viewModel.openSnapshotForComparison()
            } label: {
                Label("Mở & so sánh snapshot…", systemImage: "arrow.left.arrow.right")
            }
            Button {
                viewModel.exportProcessesCSV()
            } label: {
                Label("Xuất danh sách tiến trình (CSV)…", systemImage: "tablecells")
            }
        } label: {
            Label("Thêm", systemImage: "ellipsis")
        }
        .menuIndicator(.hidden)
        .help("Làm mới, tự làm mới, snapshot và xuất CSV")
    }

    // MARK: - Clean Result Banner

    private func cleanResultBanner(_ result: MemoryCleanResult) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "checkmark.circle.fill")
                .font(.title3)
                .foregroundStyle(MemoryColors.good)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: String(localized: "\(result.action.title) xong sau \(ByteFormatter.number(result.duration, decimals: 1)) giây"))
                    .font(.callout.weight(.semibold))
                Text(verbatim: String(localized: "RAM trống \(ByteFormatter.formatDelta(result.freeGainBytes)) · bộ nhớ đệm \(ByteFormatter.formatDelta(-result.fileCacheFreedBytes)) · không hoạt động \(ByteFormatter.formatDelta(-result.inactiveFreedBytes)). macOS sẽ nạp lại bộ nhớ đệm sau vài giây, đó là bình thường."))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    // Wraps by itself; no vertical fixedSize (see the detail
                    // column's frame above for why).
                    .lineLimit(3)
            }
            Spacer()
            Button {
                withAnimation { viewModel.lastCleanResult = nil }
            } label: {
                Image(systemName: "xmark")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Đóng")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(MemoryColors.good.opacity(0.1))
    }
}

// MARK: - Sidebar

private struct SidebarView: View {
    let viewModel: MemoryMonitorViewModel
    @Binding var screen: ContentView.Screen

    private func badge(for item: ContentView.Screen) -> String? {
        switch item {
        case .apps:
            let idle = viewModel.quitSuggestions.count
            if idle > 0 { return String(localized: "\(idle) nên thoát") }
            let count = viewModel.appsBadgeCount
            return count > 0 ? String(localized: "\(count) cần để ý") : nil
        case .performance:
            let count = viewModel.performanceIssueCount
            return count > 0 ? String(localized: "\(count) vấn đề") : nil
        default:
            return nil
        }
    }

    var body: some View {
        List(selection: Binding<ContentView.Screen?>(
            get: { screen },
            set: { if let newValue = $0 { screen = newValue } }
        )) {
            ForEach(ContentView.Screen.allCases) { item in
                Label(item.title, systemImage: item.icon)
                    .badge(badge(for: item).map { Text(verbatim: $0) })
                    .tag(item)
            }
        }
        .listStyle(.sidebar)
    }
}

// MARK: - Subtitle

/// Under the window title: "362 mục, tổng 11,2 GB" on Ứng dụng, else when the
/// figures were read ("Cập nhật lúc 19:01").
private struct UpdatedSubtitle: ViewModifier {
    let viewModel: MemoryMonitorViewModel
    let screen: ContentView.Screen

    func body(content: Content) -> some View {
        content.navigationSubtitle(Text(verbatim: subtitle))
    }

    private var subtitle: String {
        if screen == .apps {
            let rows = viewModel.filteredProcesses
            let total = ByteFormatter.format(rows.reduce(UInt64(0)) { $0 &+ $1.physicalFootprint })
            return viewModel.groupByApp
                ? String(localized: "\(rows.count) mục, tổng \(total)")
                : String(localized: "\(rows.count) tiến trình, tổng \(total)")
        }
        let time = viewModel.liveSnapshot?.timestamp ?? viewModel.lastRefresh
        return String(localized: "Cập nhật lúc \(DisplayFormat.hourMinute(time))")
    }
}

// MARK: - Notice

/// What just happened ("Đã thoát Dia, giải phóng khoảng 2,06 GB"), floating
/// over the bottom of the page for a few seconds.
private struct NoticeView: View {
    let viewModel: MemoryMonitorViewModel

    var body: some View {
        ZStack {
            if let notice = viewModel.notice {
                HStack(alignment: .firstTextBaseline, spacing: 9) {
                    if viewModel.isCleaning {
                        ProgressView().controlSize(.small)
                    } else if notice.isError {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
                    }
                    Text(verbatim: notice.text)
                        .font(.system(size: 13))
                        .lineLimit(3)
                        .multilineTextAlignment(.leading)
                    if !viewModel.isCleaning {
                        Button { viewModel.dismissNotice() } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(.secondary)
                                .frame(width: 20, height: 20)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("Đóng")
                    }
                }
                .padding(.leading, 16)
                .padding(.trailing, viewModel.isCleaning ? 16 : 9)
                .padding(.vertical, 9)
                .floatingSurface(cornerRadius: Theme.isGlass ? 19 : 9)
                .frame(maxWidth: 620)
                .padding(16)
                .transition(.opacity)
                .onAppear { AccessibilityNotification.Announcement(notice.text).post() }
                .id(notice.id)
            }
        }
        .animation(.easeOut(duration: 0.18), value: viewModel.notice)
    }
}

struct ContentView_Previews: PreviewProvider {
    static var previews: some View {
        ContentView(viewModel: MemoryMonitorViewModel())
            .frame(width: 1280, height: 800)
    }
}
