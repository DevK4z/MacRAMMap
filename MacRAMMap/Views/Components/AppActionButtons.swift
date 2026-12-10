//
//  AppActionButtons.swift
//  MacRAMMap
//
//  Buttons shared by the Overview, the Apps screen and the menu bar panel:
//    • Khởi động lại — for the app a leaking process belongs to
//    • Thoát tất cả  — for the idle-app suggestions, confirmed first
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
        return "\(names) sẽ đóng bình thường và có thể hỏi lưu tệp. Giải phóng khoảng \(ByteFormatter.format(total))."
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
            Button(armed ? "Bấm lần nữa để thoát \(apps.count) ứng dụng" : "Thoát tất cả") {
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
