//
//  SettingsView.swift
//  MacRAMMap
//
//  Cài đặt (⌘,): open at login, what the menu bar shows and whether the
//  Dock icon stays, the global shortcut, which notifications to send, RAM
//  limits for all or single apps, the apps to leave alone, when an app
//  counts as hogging the CPU, the 7-day history and updates.
//

import SwiftUI
import ServiceManagement
import UniformTypeIdentifiers

struct SettingsView: View {
    @Bindable var viewModel: MemoryMonitorViewModel

    @State private var loginStatus = SMAppService.mainApp.status
    @State private var loginError: String?
    @State private var confirmClearHistory = false
    @State private var language = AppLanguage.saved
    /// The language the app started with: a change shows the relaunch button.
    @State private var launchLanguage = AppLanguage.saved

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
                Picker("Ngôn ngữ", selection: $language) {
                    ForEach(AppLanguage.allCases) { option in
                        Text(verbatim: option.nativeName).tag(option)
                    }
                }
                .onChange(of: language) { AppLanguage.save(language) }
                if language != launchLanguage {
                    HStack {
                        Text("Ngôn ngữ mới có hiệu lực sau khi mở lại MacRAMMap.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Mở lại ngay") { AppLanguage.relaunch() }
                            .controlSize(.small)
                    }
                }
            } header: {
                Text("Chung")
            } footer: {
                Text("Để biểu tượng trên thanh menu, lịch sử và thông báo luôn hoạt động.")
            }

            Section {
                Picker("Hiện cạnh biểu tượng", selection: $viewModel.menuBarStyle) {
                    ForEach(MenuBarStyle.allCases) { style in
                        Text(verbatim: style.title).tag(style)
                    }
                }
                Toggle("Hiện thêm swap đang dùng", isOn: $viewModel.menuBarShowsSwap)
                Toggle("Ẩn khỏi Dock khi đóng cửa sổ chính", isOn: $viewModel.hidesDockIconWhenClosed)
            } header: {
                Text("Thanh menu")
            } footer: {
                Text("CPU là mức dùng của cả máy, mọi nhân gộp lại (0–100%). Biểu tượng đổi thành dấu cảnh báo khi RAM thiếu; chấm và thanh mini đổi từ xanh sang cam rồi đỏ. Khi ẩn khỏi Dock, mở lại cửa sổ bằng biểu tượng trên thanh menu.")
            }

            Section {
                Toggle("Bật phím tắt toàn cục", isOn: $viewModel.isHotkeyEnabled)
                Group {
                    LabeledContent("Tổ hợp phím") { HotkeyRecorder(viewModel: viewModel) }
                    Picker("Khi bấm", selection: $viewModel.hotkeyAction) {
                        ForEach(HotkeyAction.allCases) { action in
                            Text(verbatim: action.title).tag(action)
                        }
                    }
                }
                .disabled(!viewModel.isHotkeyEnabled)
                if viewModel.isHotkeyTaken {
                    Text("macOS không nhận tổ hợp này, có thể ứng dụng khác đang dùng. Hãy chọn tổ hợp khác.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            } header: {
                Text("Phím tắt")
            } footer: {
                Text("Dùng được trong mọi ứng dụng. MacRAMMap chỉ nhận đúng tổ hợp này, không đọc các phím khác.")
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
                if viewModel.appLimits.isEmpty {
                    Text("Chưa có ứng dụng nào.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(viewModel.appLimits) { limit in
                        appLimitRow(limit)
                    }
                }
                Button("Thêm ứng dụng…") {
                    for url in pickApps(title: String(localized: "Chọn ứng dụng để đặt ngưỡng RAM"), prompt: String(localized: "Thêm")) {
                        viewModel.addAppLimit(forAppAt: url)
                    }
                }
            } header: {
                Text("Ngưỡng RAM riêng")
            } footer: {
                Text("Thay cho ngưỡng chung với từng ứng dụng, kể cả khi ngưỡng chung đang tắt. Đặt nhanh bằng menu chuột phải ở màn hình Ứng dụng.")
            }
            .disabled(!viewModel.notificationsEnabled)

            Section {
                if viewModel.ignoredApps.isEmpty {
                    Text("Chưa có ứng dụng nào.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(viewModel.ignoredApps) { app in
                        ignoredAppRow(app)
                    }
                }
                Button("Thêm ứng dụng…") {
                    for url in pickApps(title: String(localized: "Chọn ứng dụng để bỏ qua"), prompt: String(localized: "Bỏ qua")) {
                        viewModel.ignoreApp(at: url)
                    }
                }
            } header: {
                Text("Danh sách bỏ qua")
            } footer: {
                Text("Không gợi ý thoát, không báo RAM tăng liên tục, ngốn CPU hay vượt ngưỡng cho các ứng dụng này. Thêm nhanh bằng nút con mắt gạch chéo ở màn hình Ứng dụng.")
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
                Text(verbatim: String(localized: "100% là một nhân chạy hết công suất (máy có \(viewModel.activeCPUs) nhân, tối đa \(viewModel.activeCPUs * 100)%). Phải vượt ngưỡng liên tục khoảng 2 phút."))
            }

            Section {
                Button("Xoá lịch sử…", role: .destructive) { confirmClearHistory = true }
            } header: {
                Text("Lịch sử")
            } footer: {
                Text("Ghi mỗi phút vào thư mục Application Support, giữ 7 ngày gần nhất (khoảng 240 KB).")
            }

            updateSection
        }
        .formStyle(.grouped)
        .frame(width: 520, height: 760)
        .onAppear { loginStatus = SMAppService.mainApp.status }
        .confirmationDialog("Xoá lịch sử 7 ngày?", isPresented: $confirmClearHistory) {
            Button("Xoá", role: .destructive) { viewModel.clearHistory() }
            Button("Huỷ", role: .cancel) {}
        } message: {
            Text("Biểu đồ và đánh giá ở màn hình Hiệu năng sẽ bắt đầu lại từ đầu.")
        }
    }

    // MARK: - Updates

    @ViewBuilder
    private var updateSection: some View {
        @Bindable var updates = viewModel.updates
        Section {
            Toggle("Tự kiểm tra mỗi ngày", isOn: $updates.isAutomatic)
            HStack {
                updateStatus
                Spacer()
                Button("Kiểm tra cập nhật…") {
                    Task {
                        await updates.checkNow()
                        // The changelog is a sheet of the main window.
                        if updates.isSheetShown { viewModel.showMainWindow() }
                    }
                }
                .disabled(updates.status == .checking)
            }
        } header: {
            Text("Cập nhật")
        } footer: {
            Text("Hỏi GitHub về bản phát hành mới nhất, nhiều nhất 24 giờ một lần. Không gửi dữ liệu nào về máy của bạn và không tự cài.")
        }
    }

    private var updateStatus: some View {
        let updates = viewModel.updates
        return Group {
            switch updates.status {
            case .checking:
                Text("Đang kiểm tra cập nhật…")
            case .upToDate:
                Text(verbatim: String(localized: "Bạn đang dùng bản mới nhất (\(updates.currentVersion))."))
            case .failed(let reason):
                Text(verbatim: reason).foregroundStyle(.orange)
            case .idle:
                Text(verbatim: updates.release.map { String(localized: "Có bản mới: MacRAMMap \($0.version)") }
                     ?? String(localized: "Phiên bản \(updates.currentVersion)"))
            }
        }
        .font(.callout)
        .foregroundStyle(.secondary)
    }

    // MARK: - App Rows

    private func appLimitRow(_ limit: AppMemoryLimit) -> some View {
        HStack(spacing: 8) {
            appIdentity(name: limit.name, app: IgnoredApp(key: limit.key, name: limit.name))
            Spacer()
            AppLimitMenu(limitGB: limit.gb) { viewModel.setAppLimit($0, key: limit.key, name: limit.name) }
                .fixedSize()
            Button {
                viewModel.setAppLimit(nil, key: limit.key, name: limit.name)
            } label: {
                Image(systemName: "minus.circle.fill")
                    .foregroundStyle(.red)
            }
            .buttonStyle(.borderless)
            .help("Bỏ ngưỡng riêng: ứng dụng này theo ngưỡng chung")
        }
    }

    private func ignoredAppRow(_ app: IgnoredApp) -> some View {
        HStack(spacing: 8) {
            appIdentity(name: app.name, app: app)
            Spacer()
            Button {
                viewModel.unignore(key: app.key)
            } label: {
                Image(systemName: "minus.circle.fill")
                    .foregroundStyle(.red)
            }
            .buttonStyle(.borderless)
            .help("Bỏ khỏi danh sách: MacRAMMap sẽ lại gợi ý và cảnh báo về ứng dụng này")
        }
    }

    /// Icon, name and path of an app on one of the lists.
    private func appIdentity(name: String, app: IgnoredApp) -> some View {
        HStack(spacing: 8) {
            if app.isAppBundle, let icon = AppIconCache.icon(forPath: app.path, size: 18) {
                Image(nsImage: icon)
                    .resizable()
                    .frame(width: 18, height: 18)
            } else {
                Image(systemName: "gearshape")
                    .foregroundStyle(.tertiary)
                    .frame(width: 18, height: 18)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: name)
                Text(verbatim: app.path)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
    }

    private func pickApps(title: String, prompt: String) -> [URL] {
        let panel = NSOpenPanel()
        panel.title = title
        panel.prompt = prompt
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        return panel.runModal() == .OK ? panel.urls : []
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
            loginError = String(localized: "Không đổi được: \(error.localizedDescription)")
        }
        loginStatus = SMAppService.mainApp.status
    }
}
