//
//  ContentView.swift
//  MacRAMMap
//
//  Main window: native macOS sidebar (Tổng quan / Ứng dụng / Hiệu năng / Áp lực bộ nhớ)
//  with a live mini-gauge, a unified toolbar (auto-refresh, Dọn RAM, Làm mới),
//  the selected screen, and a slim status bar.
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
            case .overview: "gauge.with.dots.needle.50percent"
            case .apps:     "square.stack.3d.up"
            case .performance: "speedometer"
            case .pressure: "waveform.path.ecg"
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
            // Give back the memory of the page just left.
            viewModel.scheduleMemoryTrim()
        }
        .onChange(of: viewModel.requestedScreen) {
            // A notification was clicked: show the screen it is about.
            if let requested = viewModel.requestedScreen {
                screen = requested
                viewModel.requestedScreen = nil
            }
        }
    }

    private var splitView: some View {
        // The parts that change every few seconds (sidebar gauge, status bar,
        // page content) are separate views reading only their own data, so an
        // update redraws them alone, not this body and the toolbar with it.
        NavigationSplitView {
            SidebarView(viewModel: viewModel, screen: $screen)
                .navigationSplitViewColumnWidth(min: 190, ideal: 210, max: 260)
        } detail: {
            // NSSplitView makes itself as tall as the column's minimum height,
            // which SwiftUI measures at zero width. Wrapped text that grows at
            // that width (the clean-up banner) once made the columns ~1400 pt
            // tall in an 800 pt window; centred, they lost the sidebar, the
            // hero card and the status bar. FillAvailableSpace never asks the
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
                    Divider()
                    StatusBarView(viewModel: viewModel)
                }
            }
            .navigationTitle(screen.title)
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
        ToolbarItemGroup(placement: .primaryAction) {
            Menu {
                Picker("Tự làm mới", selection: $viewModel.pollingInterval) {
                    ForEach(PollingInterval.allCases) { interval in
                        Text(verbatim: interval.title).tag(interval)
                    }
                }
                .pickerStyle(.inline)
            } label: {
                Label(
                    viewModel.pollingInterval == .manual ? String(localized: "Tự làm mới: tắt") : String(localized: "Tự làm mới: \(viewModel.pollingInterval.title)"),
                    systemImage: viewModel.pollingInterval == .manual ? "timer" : "dot.radiowaves.left.and.right"
                )
            }
            .labelStyle(.titleAndIcon)
            .help("Tần suất tự làm mới số liệu trong cửa sổ")

            Menu {
                ForEach(MemoryCleanAction.allCases) { action in
                    Button {
                        viewModel.requestClean(action)
                    } label: {
                        Label(action.title, systemImage: action.systemImage)
                    }
                    .help(action.subtitle)
                    if action == .cleanAll { Divider() }
                }
            } label: {
                Label(viewModel.isCleaning ? String(localized: "Đang dọn…") : String(localized: "Dọn RAM"), systemImage: "sparkles")
            } primaryAction: {
                viewModel.requestClean(.cleanAll)
            }
            .labelStyle(.titleAndIcon)
            .disabled(viewModel.isCleaning)
            .help("Dọn bộ nhớ đệm. Bấm mũi tên để xem các tuỳ chọn khác.")

            Button {
                viewModel.requestQuitBackgroundApps()
            } label: {
                Label("Thoát ứng dụng nền", systemImage: "xmark.app")
            }
            .help("Thoát cùng lúc các ứng dụng đang mở mà bạn không dùng, sau khi xem danh sách")

            Menu {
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
                Divider()
                Button {
                    viewModel.exportProcessesCSV()
                } label: {
                    Label("Xuất danh sách tiến trình (CSV)…", systemImage: "tablecells")
                }
            } label: {
                Label("Snapshot", systemImage: "camera.viewfinder")
            }
            .help("Lưu lại bộ nhớ lúc này để so sánh về sau, hoặc xuất danh sách tiến trình")

            Button {
                viewModel.refreshAll(forceProcesses: screen == .apps || screen == .performance)
            } label: {
                Label("Làm mới", systemImage: "arrow.clockwise")
            }
            .help("Làm mới (⌘R)")
        }
    }

    // MARK: - Clean Result Banner

    private func cleanResultBanner(_ result: MemoryCleanResult) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "checkmark.circle.fill")
                .font(.title3)
                .foregroundStyle(.green)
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
        .background(Color.green.opacity(0.08))
    }
}

// MARK: - Sidebar

/// Sidebar list with the live RAM gauge at the bottom.
private struct SidebarView: View {
    let viewModel: MemoryMonitorViewModel
    @Binding var screen: ContentView.Screen

    private func badge(for item: ContentView.Screen) -> Int {
        switch item {
        case .apps:        viewModel.appsBadgeCount
        case .performance: viewModel.performanceIssueCount
        default:           0
        }
    }

    var body: some View {
        List(selection: Binding<ContentView.Screen?>(
            get: { screen },
            set: { if let newValue = $0 { screen = newValue } }
        )) {
            Section {
                ForEach(ContentView.Screen.allCases) { item in
                    Label(item.title, systemImage: item.icon)
                        .badge(badge(for: item))
                        .tag(item)
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) {
            SidebarStatusView(viewModel: viewModel) { screen = .overview }
        }
    }
}

/// Mini gauge under the sidebar list. The only sidebar part that changes
/// every 5 s, so it is the only one redrawn then.
private struct SidebarStatusView: View {
    let viewModel: MemoryMonitorViewModel
    let onTap: () -> Void

    var body: some View {
        if let s = viewModel.liveSnapshot ?? viewModel.snapshot {
            let level = viewModel.livePressureLevel
            let fraction = s.totalPhysicalMemory > 0 ? Double(s.usedBytes) / Double(s.totalPhysicalMemory) : 0
            HStack(spacing: 10) {
                RingGauge(fraction: fraction, color: level.color, lineWidth: 5) {
                    Text(verbatim: ByteFormatter.formatPercentRounded(part: s.usedBytes, whole: s.totalPhysicalMemory))
                        .font(.system(size: 10, weight: .semibold, design: .rounded).monospacedDigit())
                }
                .frame(width: 40, height: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: "\(ByteFormatter.format(s.usedBytes)) / \(ByteFormatter.format(s.totalPhysicalMemory, style: .gib))")
                        .font(.caption.weight(.semibold).monospacedDigit())
                    Label(level.label, systemImage: level.systemImage)
                        .font(.caption2)
                        .foregroundStyle(level.color)
                }
                Spacer(minLength: 0)
            }
            .padding(12)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .padding(10)
            .help("RAM đang dùng và áp lực bộ nhớ, cập nhật mỗi 5 giây")
            .onTapGesture(perform: onTap)
        }
    }
}

// MARK: - Status Bar

private struct StatusBarView: View {
    let viewModel: MemoryMonitorViewModel

    var body: some View {
        HStack(spacing: 12) {
            if viewModel.isCleaning {
                ProgressView().controlSize(.mini)
            } else if viewModel.lastError != nil {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
            }
            Text(verbatim: viewModel.statusMessage)
                .foregroundStyle(viewModel.lastError == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.red))
                .lineLimit(1)
            Spacer()
            Text(verbatim: String(localized: "Cập nhật lúc \(DisplayFormat.time(viewModel.lastRefresh))"))
                .foregroundStyle(.tertiary)
                .monospacedDigit()
        }
        .font(.system(size: 11))
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(.bar)
    }
}

struct ContentView_Previews: PreviewProvider {
    static var previews: some View {
        ContentView(viewModel: MemoryMonitorViewModel())
            .frame(width: 1280, height: 800)
    }
}
