//
//  MenuBarPanel.swift
//  MacRAMMap
//
//  The menu bar popover: live RAM in use + pressure, a quick clean button,
//  a search field to quit or restart any app, "Thoát ứng dụng nền", biggest
//  apps with a Thoát button, idle-app suggestions (Thoát tất cả) and leak
//  warnings (Khởi động lại). Works with the main window closed.
//

import SwiftUI
import AppKit

// MARK: - Menu Bar Label

struct MenuBarLabel: View {
    let viewModel: MemoryMonitorViewModel

    // Reads only menuBarStatus, which changes when the shown text or icon
    // does, so the status item is not redrawn every 5 s for the same text.
    // One image and one text: what a status item can show.
    var body: some View {
        let status = viewModel.menuBarStatus
        HStack(spacing: 3) {
            if let image = MenuBarGlyphImage.image(for: status.glyph) {
                Image(nsImage: image)
                    .accessibilityLabel(Text(verbatim: status.pressure.label))
            } else {
                Image(systemName: status.glyph == .symbol(warning: true) ? "exclamationmark.triangle.fill" : "memorychip")
            }
            if let text = status.text {
                Text(verbatim: text)
                    .monospacedDigit()
            }
        }
    }
}

// MARK: - Panel

struct MenuBarPanel: View {
    @Bindable var viewModel: MemoryMonitorViewModel
    /// Opened by the global shortcut, in a window that is not a SwiftUI
    /// scene: openWindow and openSettings do nothing there.
    var isFloating = false
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @State private var query = ""
    /// The "Thoát ứng dụng nền" list while it is being confirmed.
    @State private var backgroundApps: [ProcessMemoryInfo]?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            searchField
            if !query.trimmingCharacters(in: .whitespaces).isEmpty {
                searchResults
            } else if let apps = backgroundApps {
                section(String(localized: "Thoát ứng dụng nền?"), systemImage: "xmark.app", tint: .orange) {
                    BackgroundQuitList(apps: apps, viewModel: viewModel, maxListHeight: 240) { backgroundApps = nil }
                }
            } else {
                overview
            }

            Divider()
            footer
        }
        .padding(16)
        .frame(width: 400)
        // Live data only flows to the panel while it is open.
        .background(WindowVisibilityReader { visible in
            viewModel.isMenuPanelVisible = visible
            if !visible {
                query = ""
                backgroundApps = nil
            }
        })
    }

    // MARK: Search

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("Tìm ứng dụng để thoát hoặc khởi động lại", text: $query)
                .textFieldStyle(.plain)
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .help("Xoá ô tìm kiếm")
            }
        }
        .font(.system(size: 12))
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }

    @ViewBuilder
    private var searchResults: some View {
        // Reading topApps redraws the results after each process walk.
        let results = viewModel.topApps.isEmpty ? [] : viewModel.searchApps(query)
        if results.isEmpty {
            Text(verbatim: String(localized: "Không có ứng dụng nào tên “\(query)”."))
                .font(.caption)
                .foregroundStyle(.secondary)
        } else {
            VStack(alignment: .leading, spacing: 7) {
                ForEach(results) { app in
                    appRow(app, detail: app.isGroup ? String(localized: "\(app.memberCount) tiến trình") : nil, showsRestart: true)
                }
            }
        }
    }

    // MARK: Overview

    @ViewBuilder
    private var overview: some View {
        if let release = viewModel.updates.announced {
            Button {
                viewModel.updates.isSheetShown = true
                openMainWindow()
            } label: {
                Label(String(localized: "Có bản mới: MacRAMMap \(release.version)"), systemImage: "arrow.down.circle.fill")
            }
            .buttonStyle(.link)
            .font(.caption)
        }
        HStack(alignment: .top, spacing: 8) {
            QuickCleanButton(viewModel: viewModel)
            Button {
                Task { backgroundApps = await viewModel.freshBackgroundApps() }
            } label: {
                Label("Thoát ứng dụng nền", systemImage: "xmark.app")
            }
            .controlSize(.small)
            .help("Thoát cùng lúc các ứng dụng đang mở mà bạn không dùng, sau khi xem danh sách")
        }

        if !viewModel.leakSuspects.isEmpty {
            section(String(localized: "RAM tăng liên tục"), systemImage: "chart.line.uptrend.xyaxis", tint: .orange) {
                ForEach(viewModel.leakSuspects.prefix(3)) { leak in
                    leakRow(leak)
                }
            }
        }

        if !viewModel.cpuHogs.isEmpty {
            section(String(localized: "Đang ngốn CPU"), systemImage: "flame.fill", tint: .orange) {
                ForEach(viewModel.cpuHogs.prefix(3)) { hog in
                    appRow(hog.group, detail: hog.shortReason)
                }
            }
        }

        if !viewModel.quitSuggestions.isEmpty {
            section(String(localized: "Nên tắt bớt"), systemImage: "lightbulb.fill", tint: .yellow) {
                ForEach(viewModel.quitSuggestions) { suggestion in
                    appRow(suggestion.group, detail: suggestion.reason)
                }
                QuitAllInlineButton(viewModel: viewModel)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }

        section(String(localized: "Dùng nhiều RAM nhất"), systemImage: "square.stack.3d.up.fill", tint: .secondary) {
            if viewModel.topApps.isEmpty {
                Text("Đang thu thập dữ liệu…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(viewModel.topApps.prefix(6)) { app in
                    appRow(app, detail: app.isGroup ? String(localized: "\(app.memberCount) tiến trình") : nil)
                }
            }
        }
    }

    // MARK: Header

    @ViewBuilder
    private var header: some View {
        if let snap = viewModel.liveSnapshot {
            let fraction = snap.totalPhysicalMemory > 0
                ? Double(snap.usedBytes) / Double(snap.totalPhysicalMemory) : 0
            let level = snap.pressureLevel == .unknown ? viewModel.livePressureLevel : snap.pressureLevel
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 14) {
                    RingGauge(fraction: fraction, color: level.color, lineWidth: 7) {
                        Text(verbatim: ByteFormatter.formatPercentRounded(part: snap.usedBytes, whole: snap.totalPhysicalMemory))
                            .font(.system(size: 15, weight: .bold, design: .rounded).monospacedDigit())
                    }
                    .frame(width: 62, height: 62)

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Bộ nhớ đang dùng")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(verbatim: "\(ByteFormatter.format(snap.usedBytes)) / \(ByteFormatter.format(snap.totalPhysicalMemory, style: .gib))")
                            .font(.system(.title3, design: .rounded).weight(.semibold).monospacedDigit())
                        level.pill
                    }
                    Spacer(minLength: 0)
                }

                CompositionBar(slices: MemoryComposition.slices(for: snap), total: snap.totalPhysicalMemory, height: 8)

                HStack(spacing: 12) {
                    Text(verbatim: String(localized: "Bộ nhớ đệm \(ByteFormatter.format(snap.cachedFilesBytes))"))
                    Text(verbatim: String(localized: "Đã nén \(ByteFormatter.format(snap.compressorBytes))"))
                    Text(verbatim: "Swap \(ByteFormatter.format(snap.swapUsed))")
                }
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
            }
        } else {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Đang đọc dữ liệu bộ nhớ…")
                    .font(.headline)
            }
        }
    }

    // MARK: Rows

    private func appRow(_ app: ProcessMemoryInfo, detail: String?, showsRestart: Bool = false) -> some View {
        let blocked = viewModel.terminationBlockReason(for: app)
        return HStack(spacing: 8) {
            AppIconView(process: app, size: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: app.displayName)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                if let detail {
                    Text(verbatim: detail)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            Text(verbatim: ByteFormatter.format(app.physicalFootprint))
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(.secondary)
            if showsRestart {
                restartButton(app)
            }
            Group {
                if let blocked {
                    Image(systemName: "lock.fill")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .help(blocked)
                } else {
                    Button("Thoát") {
                        viewModel.terminateProcess(app, force: false)
                    }
                    .controlSize(.small)
                    .help("Thoát \(app.displayName) bình thường. Ứng dụng có thể hỏi lưu tệp trước.")
                }
            }
            .frame(width: 52)
        }
    }

    @ViewBuilder
    private func restartButton(_ app: ProcessMemoryInfo) -> some View {
        if viewModel.restartingPIDs.contains(app.pid) {
            ProgressView().controlSize(.mini)
        } else if viewModel.restartBlockReason(for: app) == nil {
            Button { viewModel.restartApp(app) } label: {
                Image(systemName: "arrow.clockwise")
            }
            .controlSize(.small)
            .help("Khởi động lại \(app.displayName): thoát bình thường (có thể hỏi lưu tệp) rồi tự mở lại.")
        }
    }

    private func leakRow(_ leak: LeakSuspect) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: leak.displayName)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                Text(verbatim: String(localized: "\(leak.summary). Khởi động lại sẽ lấy lại phần RAM này."))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 4)
            RestartAppButton(viewModel: viewModel, pid: leak.pid)
        }
    }

    private func section<Content: View>(
        _ title: String,
        systemImage: String,
        tint: Color,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Label {
                Text(verbatim: title)
            } icon: {
                Image(systemName: systemImage)
                    .foregroundStyle(tint)
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            content()
        }
    }

    private func openMainWindow() {
        if isFloating {
            viewModel.showMainWindow()
            return
        }
        // Rebuild the window's pages before it is shown, not after.
        viewModel.setMainWindowOpen(true)
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }

    /// "Cài đặt…" (⌘,) in the app menu.
    private static func openSettingsFromAppMenu() {
        guard let menu = NSApp.mainMenu?.items.first?.submenu,
              let index = menu.items.firstIndex(where: { $0.keyEquivalent == "," }) else { return }
        menu.performActionForItem(at: index)
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 6) {
            Button {
                openMainWindow()
            } label: {
                Label("Mở MacRAMMap", systemImage: "macwindow")
            }
            Spacer()
            Toggle("Thông báo", isOn: $viewModel.notificationsEnabled)
                .toggleStyle(.switch)
                .controlSize(.mini)
                .fixedSize()
                .help("Báo khi RAM sắp hết, swap tăng nhanh, ứng dụng dùng RAM tăng mãi hoặc ngốn CPU, ổ đĩa sắp đầy")
            Button {
                NSApp.activate(ignoringOtherApps: true)
                if isFloating { Self.openSettingsFromAppMenu() } else { openSettings() }
            } label: {
                Image(systemName: "gearshape")
            }
            .help("Cài đặt")
            Button {
                NSApp.terminate(nil)
            } label: {
                Image(systemName: "power")
            }
            .help("Thoát MacRAMMap")
        }
        .controlSize(.small)
    }
}
