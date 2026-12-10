//
//  SettingsView.swift
//  MacRAMMap
//
//  Cài đặt (⌘,): open at login, what the menu bar shows, which
//  notifications to send (including a per-app RAM limit), when an app
//  counts as hogging the CPU, and the 24-hour history.
//

import SwiftUI
import ServiceManagement

struct SettingsView: View {
    @Bindable var viewModel: MemoryMonitorViewModel

    @State private var loginStatus = SMAppService.mainApp.status
    @State private var loginError: String?
    @State private var confirmClearHistory = false

    @AppStorage(AlertKind.pressure.defaultsKey) private var notifyPressure = true
    @AppStorage(AlertKind.swap.defaultsKey) private var notifySwap = true
    @AppStorage(AlertKind.leak.defaultsKey) private var notifyLeak = true
    @AppStorage(AlertKind.cpu.defaultsKey) private var notifyCPU = true
    @AppStorage(AlertKind.disk.defaultsKey) private var notifyDisk = true
    @AppStorage(MemoryAlertNotifier.appLimitKey) private var appLimitGB = 0.0
    @AppStorage(MemoryInsightsEngine.cpuHogThresholdKey)
    private var cpuHogThreshold = MemoryInsightsEngine.defaultCPUHogThreshold

    var body: some View {
        Form {
            Section {
                Toggle("Mở MacRAMMap khi đăng nhập", isOn: Binding(
                    get: { loginStatus == .enabled || loginStatus == .requiresApproval },
                    // A closure, not the method itself: passing the method
                    // crashes the Swift 6.2 compiler (isolated(any) thunk).
                    set: { setOpenAtLogin($0) }
                ))
                if loginStatus == .requiresApproval {
                    HStack {
                        Text("macOS cần bạn cho phép trong Cài đặt hệ thống.")
                            .font(.caption)
                            .foregroundStyle(.orange)
                        Spacer()
                        Button("Mở Mục đăng nhập") { SMAppService.openSystemSettingsLoginItems() }
                            .controlSize(.small)
                    }
                }
                if let loginError {
                    Text(verbatim: loginError)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            } header: {
                Text("Chung")
            } footer: {
                Text("Để biểu tượng trên thanh menu, lịch sử 24 giờ và thông báo luôn hoạt động.")
            }

            Section {
                Picker("Hiện cạnh biểu tượng", selection: $viewModel.menuBarStyle) {
                    ForEach(MenuBarStyle.allCases) { style in
                        Text(verbatim: style.title).tag(style)
                    }
                }
            } header: {
                Text("Thanh menu")
            } footer: {
                Text("CPU là mức dùng của cả máy, mọi nhân gộp lại (0–100%). Biểu tượng đổi thành dấu cảnh báo khi RAM thiếu.")
            }

            Section {
                Toggle("Bật thông báo", isOn: $viewModel.notificationsEnabled)
                Group {
                    Toggle(AlertKind.pressure.title, isOn: $notifyPressure)
                    Toggle(AlertKind.swap.title, isOn: $notifySwap)
                    Toggle(AlertKind.leak.title, isOn: $notifyLeak)
                    Toggle(AlertKind.cpu.title, isOn: $notifyCPU)
                    Toggle(AlertKind.disk.title, isOn: $notifyDisk)
                    Picker("Báo khi một ứng dụng dùng quá", selection: $appLimitGB) {
                        Text("Không báo").tag(0.0)
                        Text("1 GB").tag(1.0)
                        Text("2 GB").tag(2.0)
                        Text("4 GB").tag(4.0)
                        Text("8 GB").tag(8.0)
                    }
                }
                .disabled(!viewModel.notificationsEnabled)
            } header: {
                Text("Thông báo")
            } footer: {
                Text("Thông báo về một ứng dụng có nút Khởi động lại và Thoát; bấm vào thông báo để xem ứng dụng đó. Không báo ngốn CPU hay vượt ngưỡng cho ứng dụng bạn đang dùng.")
            }

            Section {
                Picker("Coi là ngốn CPU khi dùng liên tục từ", selection: $cpuHogThreshold) {
                    Text("50% (nhạy)").tag(50.0)
                    Text("80%").tag(80.0)
                    Text("100% (một nhân)").tag(100.0)
                    Text("200% (hai nhân)").tag(200.0)
                }
            } header: {
                Text("Ứng dụng ngốn CPU")
            } footer: {
                Text(verbatim: "100% là một nhân chạy hết công suất (máy có \(viewModel.activeCPUs) nhân, tối đa \(viewModel.activeCPUs * 100)%). Phải vượt ngưỡng liên tục khoảng 2 phút.")
            }

            Section {
                Button("Xoá lịch sử 24 giờ…", role: .destructive) { confirmClearHistory = true }
            } header: {
                Text("Lịch sử")
            } footer: {
                Text("Ghi mỗi phút vào thư mục Application Support, chỉ giữ 24 giờ gần nhất.")
            }
        }
        .formStyle(.grouped)
        .frame(width: 520, height: 760)
        .onAppear { loginStatus = SMAppService.mainApp.status }
        .confirmationDialog("Xoá lịch sử 24 giờ?", isPresented: $confirmClearHistory) {
            Button("Xoá", role: .destructive) { viewModel.clearHistory() }
            Button("Huỷ", role: .cancel) {}
        } message: {
            Text("Biểu đồ và đánh giá ở màn hình Hiệu năng sẽ bắt đầu lại từ đầu.")
        }
    }

    private func setOpenAtLogin(_ enabled: Bool) {
        loginError = nil
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            loginError = "Không đổi được: \(error.localizedDescription)"
        }
        loginStatus = SMAppService.mainApp.status
    }
}
