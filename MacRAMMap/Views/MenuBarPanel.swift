//
//  MenuBarPanel.swift
//  MacRAMMap
//
//  The menu bar popover: the verdict and a small RAM map, a search field to
//  quit or restart any app, the RAM idle apps would give back with one
//  button for it, warnings if there are any, and the biggest apps. Works
//  with the main window closed.
//

import SwiftUI
import AppKit

// MARK: - Menu Bar Label

struct MenuBarLabel: View {
    let viewModel: MemoryMonitorViewModel
    @Environment(\.openWindow) private var openWindow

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
        .onAppear { viewModel.openMainWindow = { openWindow(id: "main") } }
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
    /// Dọn RAM was clicked once while RAM is not short.
    @State private var isCleanArmed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            header
            searchField
            if !query.trimmingCharacters(in: .whitespaces).isEmpty {
                searchResults
            } else if let apps = backgroundApps {
                section(String(localized: "Thoát ứng dụng nền?")) {
                    BackgroundQuitList(apps: apps, viewModel: viewModel, maxListHeight: 240) { backgroundApps = nil }
                }
            } else {
                overview
            }

            VStack(alignment: .leading, spacing: 10) {
                Divider()
                cleanNote
                footer
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 18)
        .padding(.bottom, 12)
        .frame(width: 400)
        // Live data only flows to the panel while it is open.
        .background(WindowVisibilityReader { visible in
            viewModel.isMenuPanelVisible = visible
            if !visible {
                query = ""
                backgroundApps = nil
                isCleanArmed = false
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
        .font(.system(size: 13))
        .padding(.horizontal, 12)
        .frame(height: 34)
        .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: Theme.isGlass ? 17 : 8, style: .continuous))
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
            section(String(localized: "Kết quả")) {
                ForEach(results) { appRow($0) }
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
            .font(.system(size: 12.5))
        }

        if !viewModel.quitSuggestions.isEmpty { reclaimRow }

        if !viewModel.leakSuspects.isEmpty {
            section(String(localized: "RAM tăng liên tục")) {
                ForEach(viewModel.leakSuspects.prefix(3)) { leak in
                    leakRow(leak)
                }
            }
        }

        if !viewModel.cpuHogs.isEmpty {
            section(String(localized: "Đang ngốn CPU")) {
                ForEach(viewModel.cpuHogs.prefix(3)) { hog in
                    appRow(hog.group, detail: hog.shortReason)
                }
            }
        }

        section(String(localized: "Dùng nhiều RAM nhất")) {
            if viewModel.topApps.isEmpty {
                Text("Đang thu thập dữ liệu…")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
            } else {
                ForEach(viewModel.topApps.prefix(5)) { appRow($0) }
            }
        }
    }

    /// "Có thể lấy lại 2,52 GB — Dia và Preview mở nhưng không dùng [Thoát cả hai]"
    private var reclaimRow: some View {
        let names = viewModel.quitSuggestions.map(\.group.displayName)
        let who: String = switch names.count {
        case 1:  String(localized: "\(names[0]) mở nhưng không dùng")
        case 2:  String(localized: "\(names[0]) và \(names[1]) mở nhưng không dùng")
        default: String(localized: "\(names[0]) và \(names.count - 1) ứng dụng khác mở nhưng không dùng")
        }
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: String(localized: "Có thể lấy lại \(ByteFormatter.format(viewModel.reclaimableByQuitting))"))
                    .font(.system(size: 13, weight: .semibold))
                Text(verbatim: who)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
            QuitSuggestionsInlineButton(viewModel: viewModel)
                .fixedSize()
        }
        .padding(12)
        .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
    }

    // MARK: Header

    @ViewBuilder
    private var header: some View {
        if let snap = viewModel.liveSnapshot {
            let level = snap.pressureLevel == .unknown ? viewModel.livePressureLevel : snap.pressureLevel
            let verdict = MemoryVerdict(level: level, swapUsed: snap.swapUsed)
            let slices = MemoryComposition.slices(for: snap)
            VStack(alignment: .leading, spacing: 15) {
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 7) {
                            StatusIcon(level: level, size: 18)
                            Text(verbatim: verdict.title)
                                .font(.system(size: 21, weight: .bold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }
                        Text(verbatim: verdict.summary)
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(verbatim: ByteFormatter.format(snap.usedBytes))
                            .font(.system(size: 21, weight: .bold).monospacedDigit())
                        Text(verbatim: String(localized: "trong \(ByteFormatter.format(snap.totalPhysicalMemory, style: .gib))"))
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                    }
                    .fixedSize()
                }
                MemoryMapView(
                    slices: slices,
                    layout: .make(total: snap.totalPhysicalMemory, parts: slices.map(\.bytes), rows: 2, maxCells: 96),
                    cellHeight: 14, gap: 2, cellRadius: Theme.isGlass ? 3 : 2
                )
                .help(Text(verbatim: slices.map { "\($0.name): \(ByteFormatter.format($0.bytes))" }.joined(separator: "\n")))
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

    private func appRow(_ app: ProcessMemoryInfo, detail: String? = nil) -> some View {
        HStack(spacing: 8) {
            AppIconView(process: app, size: 24)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: app.displayName)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                if let detail {
                    Text(verbatim: detail)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .help(app.isGroup ? String(localized: "\(app.displayName): gộp \(app.memberCount) tiến trình") : app.displayName)
            Spacer(minLength: 4)
            Text(verbatim: ByteFormatter.format(app.physicalFootprint))
                .font(.system(size: 13).monospacedDigit())
                .foregroundStyle(.secondary)
            restartButton(app)
                .frame(width: 26)
            quitButton(app)
                .frame(width: 58, alignment: .trailing)
        }
        .frame(minHeight: 34)
    }

    @ViewBuilder
    private func quitButton(_ app: ProcessMemoryInfo) -> some View {
        if let blocked = viewModel.terminationBlockReason(for: app) {
            Image(systemName: "lock.fill")
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
                .frame(maxWidth: .infinity)
                .help(blocked)
        } else {
            Button("Thoát") { viewModel.terminateProcess(app, force: false) }
                .themedButtonShape()
                .help("Thoát \(app.displayName) bình thường. Ứng dụng có thể hỏi lưu tệp trước.")
                .accessibilityLabel(Text("Thoát \(app.displayName)"))
        }
    }

    /// As wide without the button, so the figures stay in one column.
    private func restartButton(_ app: ProcessMemoryInfo) -> some View {
        Group {
            if viewModel.restartingPIDs.contains(app.pid) {
                ProgressView().controlSize(.mini)
            } else if viewModel.restartBlockReason(for: app) == nil {
                Button { viewModel.restartApp(app) } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 12, weight: .medium))
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Khởi động lại \(app.displayName): thoát bình thường (có thể hỏi lưu tệp) rồi tự mở lại.")
                .accessibilityLabel(Text("Khởi động lại \(app.displayName)"))
            } else {
                Color.clear
            }
        }
        .frame(width: 26, height: 26)
    }

    private func leakRow(_ leak: LeakSuspect) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(Theme.attention)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: leak.displayName)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                Text(verbatim: String(localized: "\(leak.summary). Khởi động lại sẽ lấy lại phần RAM này."))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 4)
            RestartAppButton(viewModel: viewModel, pid: leak.pid)
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(verbatim: title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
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

    /// Why Dọn RAM asks for a second click, or what the last clean gave.
    @ViewBuilder
    private var cleanNote: some View {
        if isCleanArmed && !viewModel.isCleaning {
            Text("RAM đang đủ. Dọn bây giờ chủ yếu xoá bộ nhớ đệm, macOS sẽ nạp lại sau vài giây.")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } else if let result = viewModel.lastCleanResult, Date().timeIntervalSince(result.timestamp) < 600 {
            Text(verbatim: String(localized: "Vừa dọn: RAM trống \(ByteFormatter.formatDelta(result.freeGainBytes))"))
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }

    private var footer: some View {
        HStack(spacing: 6) {
            Button("Mở MacRAMMap") { openMainWindow() }
                .themedButtonShape()
            Spacer(minLength: 0)
            QuickCleanButton(viewModel: viewModel, isArmed: $isCleanArmed)
                .themedButtonShape()
            iconButton(viewModel.notificationsEnabled ? "bell" : "bell.slash",
                       viewModel.notificationsEnabled ? String(localized: "Tắt thông báo") : String(localized: "Bật thông báo"),
                       help: String(localized: "Báo khi RAM sắp hết, swap tăng nhanh, ứng dụng dùng RAM tăng mãi hoặc ngốn CPU, ổ đĩa sắp đầy")) {
                viewModel.notificationsEnabled.toggle()
            }
            iconButton("gearshape", String(localized: "Cài đặt")) {
                NSApp.activate(ignoringOtherApps: true)
                if isFloating { Self.openSettingsFromAppMenu() } else { openSettings() }
            }
            Menu {
                Button("Thoát ứng dụng nền…") {
                    query = ""
                    Task { backgroundApps = await viewModel.freshBackgroundApps() }
                }
                Divider()
                Button("Thoát MacRAMMap") { NSApp.terminate(nil) }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 14))
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Thoát ứng dụng nền, thoát MacRAMMap")
            .accessibilityLabel(Text("Thêm"))
        }
        .controlSize(.regular)
    }

    private func iconButton(_ symbol: String, _ title: String, help: String? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14))
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help.map { "\(title)\n\($0)" } ?? title)
        .accessibilityLabel(Text(verbatim: title))
    }
}
