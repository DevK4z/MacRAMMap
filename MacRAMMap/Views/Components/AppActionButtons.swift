//
//  AppActionButtons.swift
//  MacRAMMap
//
//  Buttons shared by the Overview, the Apps screen and the menu bar panel:
//    • Khởi động lại — for the app a leaking process belongs to
//    • Thoát tất cả  — for the idle-app suggestions, confirmed first
//    • Bỏ qua        — put an app on the ignore list
//    • Dọn RAM nhanh — the menu bar panel's clean button
//

import SwiftUI

/// "Khởi động lại" for the app a process belongs to (a leak is often found
/// in one of its helpers). Shows nothing when that app cannot be restarted,
/// and a spinner while it is restarting.
struct RestartAppButton: View {
    let viewModel: MemoryMonitorViewModel
    let pid: Int32

    var body: some View {
        if let app = viewModel.appRow(containing: pid), viewModel.restartBlockReason(for: app) == nil {
            if viewModel.restartingPIDs.contains(app.pid) {
                ProgressView()
                    .controlSize(.small)
                    .help("Đang khởi động lại \(app.displayName)…")
            } else {
                Button("Khởi động lại") { viewModel.restartApp(app) }
                    .controlSize(.small)
                    .help("Thoát \(app.displayName) bình thường (có thể hỏi lưu tệp) rồi tự mở lại, để lấy lại phần RAM này.")
            }
        }
    }
}

/// "Thoát tất cả" for the idle-app suggestions, with a confirmation that
/// names them. Hidden with fewer than two suggestions (each row has its own
/// Thoát button).
struct QuitAllSuggestionsButton: View {
    let viewModel: MemoryMonitorViewModel
    @State private var confirming = false

    var body: some View {
        let apps = viewModel.quitSuggestions.map(\.group)
        if apps.count >= 2 {
            Button("Thoát tất cả") { confirming = true }
                .controlSize(.small)
                .help("Thoát cả \(apps.count) ứng dụng đang không dùng")
                .confirmationDialog("Thoát \(apps.count) ứng dụng?", isPresented: $confirming) {
                    Button("Thoát \(apps.count) ứng dụng") {
                        viewModel.quitApps(viewModel.quitSuggestions.map(\.group))
                    }
                    Button("Huỷ", role: .cancel) {}
                } message: {
                    Text(verbatim: Self.message(for: apps))
                }
        }
    }

    static func message(for apps: [ProcessMemoryInfo]) -> String {
        let names = apps.map(\.displayName).joined(separator: ", ")
        let total = apps.reduce(UInt64(0)) { $0 &+ $1.physicalFootprint }
        return String(localized: "\(names) sẽ đóng bình thường và có thể hỏi lưu tệp. Giải phóng khoảng \(ByteFormatter.format(total)).")
    }
}

/// The menu bar panel's "Thoát tất cả": a dialog would close the panel, so
/// the first click arms the button and a second click within 4 s quits.
struct QuitAllInlineButton: View {
    let viewModel: MemoryMonitorViewModel
    @State private var armed = false

    var body: some View {
        let apps = viewModel.quitSuggestions.map(\.group)
        if apps.count >= 2 {
            Button(armed ? String(localized: "Bấm lần nữa để thoát \(apps.count) ứng dụng") : String(localized: "Thoát tất cả")) {
                if armed {
                    armed = false
                    viewModel.quitApps(apps)
                } else {
                    armed = true
                    Task {
                        try? await Task.sleep(for: .seconds(4))
                        armed = false
                    }
                }
            }
            .controlSize(.small)
            .tint(armed ? .red : nil)
            .help(QuitAllSuggestionsButton.message(for: apps))
        }
    }
}

/// "Bỏ qua" (an eye with a slash) for an app: no more quit suggestions or
/// warnings about it. Managed in Cài đặt → Danh sách bỏ qua. Shows nothing
/// for rows without a stable identity.
struct IgnoreAppButton: View {
    let viewModel: MemoryMonitorViewModel
    let row: ProcessMemoryInfo

    var body: some View {
        if viewModel.ignoreKey(for: row) != nil {
            let name = IgnoreListStore.name(for: viewModel.appRow(containing: row.pid) ?? row)
            Button {
                viewModel.ignore(row)
            } label: {
                Image(systemName: "eye.slash")
            }
            .buttonStyle(.borderless)
            .controlSize(.small)
            .foregroundStyle(.secondary)
            .help("Bỏ qua \(name): không gợi ý thoát hay cảnh báo về ứng dụng này nữa. Bỏ khỏi danh sách trong Cài đặt.")
        }
    }
}

/// "Dọn RAM nhanh" for the menu bar panel. The main window's confirmation
/// alert is not available there (the window may be closed), so while RAM
/// is not short the first click explains and arms the button instead.
struct QuickCleanButton: View {
    let viewModel: MemoryMonitorViewModel
    @State private var armed = false
    @State private var disarmTask: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                if viewModel.isCleaning {
                    ProgressView()
                        .controlSize(.small)
                    Text("Đang dọn RAM…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Button {
                        clicked()
                    } label: {
                        Label(armed ? String(localized: "Bấm lần nữa để dọn") : String(localized: "Dọn RAM nhanh"), systemImage: "sparkles")
                    }
                    .controlSize(.small)
                    .tint(armed ? .orange : .accentColor)
                    .help(MemoryCleanAction.cleanAll.title)
                    if let result = recentResult {
                        Text(verbatim: String(localized: "Lần trước: RAM trống \(ByteFormatter.formatDelta(result.freeGainBytes))"))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            if armed && !viewModel.isCleaning {
                Text("RAM đang đủ. Dọn bây giờ chủ yếu xoá bộ nhớ đệm, macOS sẽ nạp lại sau vài giây.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// The last clean, if it was within the last 10 minutes.
    private var recentResult: MemoryCleanResult? {
        guard let result = viewModel.lastCleanResult,
              Date().timeIntervalSince(result.timestamp) < 600 else { return nil }
        return result
    }

    private func clicked() {
        disarmTask?.cancel()
        if armed {
            armed = false
            viewModel.cleanMemory(.cleanAll)
        } else if viewModel.cleanNeedsConfirmation {
            armed = true
            disarmTask = Task { @MainActor in
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled else { return }
                armed = false
            }
        } else {
            // RAM is short: no need to ask.
            viewModel.requestClean(.cleanAll)
        }
    }
}
