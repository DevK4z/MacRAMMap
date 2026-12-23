//
//  AppActionButtons.swift
//  MacRAMMap
//
//  Buttons shared by the screens and the menu bar panel:
//    • Thoát              — at the end of an app's row
//    • Khởi động lại      — for the app a leaking process belongs to
//    • Thoát N ứng dụng   — for the idle-app suggestions, confirmed first
//    • Bỏ qua             — put an app on the ignore list
//    • Dọn RAM            — the menu bar panel's clean button
//

import SwiftUI

/// "Thoát" at the end of an app's row, or a lock saying why it cannot be quit.
struct QuitRowButton: View {
    let viewModel: MemoryMonitorViewModel
    let app: ProcessMemoryInfo

    var body: some View {
        Group {
            if let reason = viewModel.terminationBlockReason(for: app) {
                Image(systemName: "lock.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                    .help(reason)
                    .accessibilityLabel(Text(verbatim: reason))
            } else {
                Button("Thoát") { viewModel.terminateProcess(app, force: false) }
                    .buttonStyle(RowButtonStyle())
                    .help("Thoát \(app.displayName) bình thường. Ứng dụng có thể hỏi lưu tệp trước khi đóng.")
                    .accessibilityLabel(Text("Thoát \(app.displayName)"))
            }
        }
        .frame(minWidth: 48, alignment: .trailing)
    }
}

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

/// "Thoát N ứng dụng" for the idle-app suggestions. With two or more it asks
/// first and names them; a single one is quit like from its own row.
struct QuitSuggestionsButton: View {
    let viewModel: MemoryMonitorViewModel
    @State private var confirming = false

    var body: some View {
        let apps = viewModel.quitSuggestions.map(\.group)
        Button(Self.title(for: apps)) {
            if apps.count >= 2 { confirming = true } else { viewModel.quitApps(apps) }
        }
        .buttonStyle(.borderedProminent)
        .themedButtonShape()
        .controlSize(.large)
        .disabled(apps.isEmpty)
        .help(Self.message(for: apps))
        .confirmationDialog("Thoát \(apps.count) ứng dụng?", isPresented: $confirming) {
            Button("Thoát \(apps.count) ứng dụng") {
                viewModel.quitApps(viewModel.quitSuggestions.map(\.group))
            }
            Button("Huỷ", role: .cancel) {}
        } message: {
            Text(verbatim: Self.message(for: apps))
        }
    }

    static func title(for apps: [ProcessMemoryInfo]) -> String {
        guard apps.count == 1, let app = apps.first else { return String(localized: "Thoát \(apps.count) ứng dụng") }
        return String(localized: "Thoát \(app.displayName)")
    }

    static func message(for apps: [ProcessMemoryInfo]) -> String {
        let names = apps.map(\.displayName).joined(separator: ", ")
        let total = apps.reduce(UInt64(0)) { $0 &+ $1.physicalFootprint }
        return String(localized: "\(names) sẽ đóng bình thường và có thể hỏi lưu tệp. Giải phóng khoảng \(ByteFormatter.format(total)).")
    }
}

/// The same in the menu bar panel: a dialog would close the panel, so with
/// two or more apps the first click arms the button and a second click
/// within 4 s quits.
struct QuitSuggestionsInlineButton: View {
    let viewModel: MemoryMonitorViewModel
    @State private var armed = false

    var body: some View {
        let apps = viewModel.quitSuggestions.map(\.group)
        Button(title(apps.count)) {
            if armed || apps.count < 2 {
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
        .buttonStyle(.borderedProminent)
        .themedButtonShape()
        .controlSize(.large)
        .tint(armed ? .red : nil)
        .help(QuitSuggestionsButton.message(for: apps))
    }

    private func title(_ count: Int) -> String {
        if armed { return String(localized: "Bấm lần nữa để thoát") }
        return switch count {
        case 1:  String(localized: "Thoát")
        case 2:  String(localized: "Thoát cả hai")
        default: String(localized: "Thoát \(count) ứng dụng")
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

/// "Dọn RAM" for the menu bar panel. The main window's confirmation alert is
/// not available there (the window may be closed), so while RAM is not short
/// the first click arms the button and `isArmed` lets the panel explain why.
struct QuickCleanButton: View {
    let viewModel: MemoryMonitorViewModel
    @Binding var isArmed: Bool
    @State private var disarmTask: Task<Void, Never>?

    var body: some View {
        Button(action: clicked) {
            if viewModel.isCleaning {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Đang dọn…")
                }
            } else {
                Text(isArmed ? String(localized: "Bấm lần nữa để dọn") : String(localized: "Dọn RAM"))
            }
        }
        .disabled(viewModel.isCleaning)
        .help(MemoryCleanAction.cleanAll.title)
    }

    private func clicked() {
        disarmTask?.cancel()
        if isArmed {
            isArmed = false
            viewModel.cleanMemory(.cleanAll)
        } else if viewModel.cleanNeedsConfirmation {
            isArmed = true
            disarmTask = Task { @MainActor in
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled else { return }
                isArmed = false
            }
        } else {
            // RAM is short: no need to ask.
            viewModel.requestClean(.cleanAll)
        }
    }
}
