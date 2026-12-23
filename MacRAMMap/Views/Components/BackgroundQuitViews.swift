//
//  BackgroundQuitViews.swift
//  MacRAMMap
//
//  "Thoát ứng dụng nền": the list of open apps to confirm, as a sheet in the
//  main window and inside the menu bar panel.
//

import SwiftUI

/// The apps with a checkbox each, and Huỷ / Thoát N ứng dụng.
struct BackgroundQuitList: View {
    let apps: [ProcessMemoryInfo]
    let viewModel: MemoryMonitorViewModel
    var maxListHeight: CGFloat
    let onDone: () -> Void

    @State private var unchecked: Set<Int32> = []

    var body: some View {
        let chosen = apps.filter { !unchecked.contains($0.pid) }
        let total = chosen.reduce(UInt64(0)) { $0 &+ $1.physicalFootprint }

        VStack(alignment: .leading, spacing: 10) {
            if apps.isEmpty {
                InlineEmptyState(systemImage: "checkmark.circle", title: String(localized: "Không có ứng dụng nền nào để thoát."),
                                 message: String(localized: "Chỉ còn ứng dụng đang dùng và các ứng dụng trong Danh sách bỏ qua."), tint: MemoryColors.good)
                HStack {
                    Spacer()
                    Button("Đóng", action: onDone).keyboardShortcut(.cancelAction)
                }
            } else {
                ScrollView {
                    VStack(spacing: 6) {
                        ForEach(apps) { app in row(app) }
                    }
                }
                .frame(height: min(maxListHeight, CGFloat(apps.count) * 30))
                Text(verbatim: String(localized: "Giải phóng khoảng \(ByteFormatter.format(total)). Ứng dụng đóng bình thường và có thể hỏi lưu tệp."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Spacer()
                    Button("Huỷ", action: onDone).keyboardShortcut(.cancelAction)
                    Button("Thoát \(chosen.count) ứng dụng") {
                        viewModel.quitApps(chosen)
                        onDone()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(chosen.isEmpty)
                }
            }
        }
    }

    private func row(_ app: ProcessMemoryInfo) -> some View {
        Toggle(isOn: Binding(
            get: { !unchecked.contains(app.pid) },
            set: { if $0 { unchecked.remove(app.pid) } else { unchecked.insert(app.pid) } }
        )) {
            HStack(spacing: 8) {
                AppIconView(process: app, size: 20)
                Text(verbatim: app.displayName).lineLimit(1)
                Spacer(minLength: 8)
                Text(verbatim: ByteFormatter.format(app.physicalFootprint))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
        .toggleStyle(.checkbox)
        .frame(height: 24)
    }
}

struct BackgroundQuitSheet: View {
    let request: BackgroundQuitRequest
    let viewModel: MemoryMonitorViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Thoát ứng dụng nền?")
                .font(.title3.weight(.semibold))
            Text("Các ứng dụng đang mở, trừ ứng dụng bạn vừa dùng và Danh sách bỏ qua. Bỏ chọn ứng dụng muốn giữ lại.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            BackgroundQuitList(apps: request.apps, viewModel: viewModel, maxListHeight: 330) {
                viewModel.backgroundAppsToQuit = nil
            }
        }
        .padding(20)
        .frame(width: 440)
    }
}
