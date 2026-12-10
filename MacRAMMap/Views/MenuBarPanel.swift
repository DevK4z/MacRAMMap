//
//  MenuBarPanel.swift
//  MacRAMMap
//
//  The menu bar popover: live RAM in use + pressure, a quick clean button,
//  biggest apps with a Thoát button, idle-app suggestions (Thoát tất cả)
//  and leak warnings (Khởi động lại). Works with the main window closed.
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
            Image(systemName: status.isUnderPressure ? "exclamationmark.triangle.fill" : "memorychip")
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
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            QuickCleanButton(viewModel: viewModel)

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

            Divider()
            footer
        }
        .padding(16)
        .frame(width: 360)
        // Live data only flows to the panel while it is open.
        .background(WindowVisibilityReader { viewModel.isMenuPanelVisible = $0 })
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

    private func appRow(_ app: ProcessMemoryInfo, detail: String?) -> some View {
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

    // MARK: Footer

    private var footer: some View {
        HStack {
            Button {
                // Rebuild the window's pages before it is shown, not after.
                viewModel.setMainWindowOpen(true)
                openWindow(id: "main")
                NSApp.activate(ignoringOtherApps: true)
            } label: {
                Label("Mở MacRAMMap", systemImage: "macwindow")
            }
            Spacer()
            Toggle("Thông báo", isOn: $viewModel.notificationsEnabled)
                .toggleStyle(.switch)
                .controlSize(.mini)
                .help("Báo khi RAM sắp hết, swap tăng nhanh, ứng dụng dùng RAM tăng mãi hoặc ngốn CPU, ổ đĩa sắp đầy")
            Button {
                NSApp.activate(ignoringOtherApps: true)
                openSettings()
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
