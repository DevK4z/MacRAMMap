//
//  SettingsView.swift
//  MacRAMMap
//
//  Cài đặt (⌘,), in four tabs:
//    • Chung      — open at login, Dock icon, language, shortcut, updates
//    • Thanh menu — what the menu bar shows, picked from samples
//    • Thông báo  — which ones to send, RAM limits for all or single apps
//    • Nâng cao   — cleaning without a password, apps to leave alone, CPU
//                   threshold, the 7-day history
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

    /// false while the window is closed: SwiftUI keeps it, so its content is
    /// dropped then and built again when it is shown, like the main window's.
    @State private var isOpen = true

    var body: some View {
        ZStack {
            if isOpen { tabs }
        }
        .frame(width: 620, height: 600)
        .background(WindowVisibilityReader(onChange: { _ in }, onOpenChange: { open in
            guard isOpen != open else { return }
            isOpen = open
            if open { viewModel.windowOpened() } else { viewModel.scheduleMemoryTrim(after: 1.5) }
        }))
    }

    private var tabs: some View {
        TabView {
            generalTab.tabItem { Label("Chung", systemImage: "gearshape") }
            menuBarTab.tabItem { Label("Thanh menu", systemImage: "menubar.rectangle") }
            alertsTab.tabItem { Label("Thông báo", systemImage: "bell") }
            advancedTab.tabItem { Label("Nâng cao", systemImage: "slider.horizontal.3") }
        }
        .onAppear {
            loginStatus = SMAppService.mainApp.status
            viewModel.refreshCleanPermission()
        }
    }

    // MARK: - Chung

    private var generalTab: some View {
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
                Toggle("Ẩn khỏi Dock khi đóng cửa sổ chính", isOn: $viewModel.hidesDockIconWhenClosed)
                    .help("Mở lại cửa sổ bằng biểu tượng trên thanh menu.")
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
                footnote("Dùng được trong mọi ứng dụng. MacRAMMap chỉ nhận đúng tổ hợp này, không đọc các phím khác.")
            }

            updateSection
        }
        .formStyle(.grouped)
    }

    // MARK: - Thanh menu

    private var menuBarTab: some View {
        Form {
            Section {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                    ForEach(MenuBarStyle.allCases) { styleCard($0) }
                }
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            } header: {
                Text("Kiểu hiển thị")
            } footer: {
                footnote("Biểu tượng đổi thành dấu cảnh báo khi RAM thiếu; chấm và thanh mini đổi từ xanh sang cam rồi đỏ. CPU là mức dùng của cả máy, mọi nhân gộp lại (0–100%).")
            }
            Section {
                Toggle("Hiện thêm swap đang dùng", isOn: $viewModel.menuBarShowsSwap)
            }
        }
        .formStyle(.grouped)
    }

    private func styleCard(_ style: MenuBarStyle) -> some View {
        let isOn = viewModel.menuBarStyle == style
        let sample = style.sample
        let shape = Theme.innerShape
        return Button { viewModel.menuBarStyle = style } label: {
            HStack(spacing: 9) {
                Image(systemName: isOn ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                Text(verbatim: style.title)
                    .font(.system(size: 13))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Spacer(minLength: 0)
                HStack(spacing: 4) {
                    if let image = MenuBarGlyphImage.draw(sample.glyph) {
                        Image(nsImage: image)
                    } else {
                        Image(systemName: "memorychip")
                    }
                    if let text = sample.text { Text(verbatim: text).monospacedDigit() }
                }
                .font(.system(size: 12, weight: .medium))
                .fixedSize()
                .padding(.horizontal, 8)
                .frame(height: 24)
                .background(Color.primary.opacity(0.09), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            .padding(.horizontal, 12)
            .frame(height: 50)
            .background(Color.primary.opacity(0.04), in: shape)
            .overlay(shape.strokeBorder(isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(Theme.hairline), lineWidth: isOn ? 2 : 1))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    // MARK: - Thông báo

    private var alertsTab: some View {
        Form {
            Section {
                Toggle("Bật thông báo", isOn: $viewModel.notificationsEnabled)
            }

            Section {
                Toggle(AlertKind.pressure.title, isOn: $notifyPressure)
                Toggle(AlertKind.swap.title, isOn: $notifySwap)
                Toggle(AlertKind.leak.title, isOn: $notifyLeak)
                Toggle(AlertKind.cpu.title, isOn: $notifyCPU)
                Toggle(AlertKind.disk.title, isOn: $notifyDisk)
            } header: {
                Text("Báo khi")
            } footer: {
                footnote("Thông báo về một ứng dụng có nút Khởi động lại và Thoát; bấm vào thông báo để xem ứng dụng đó. Không báo ngốn CPU hay vượt ngưỡng cho ứng dụng bạn đang dùng.")
            }
            .disabled(!viewModel.notificationsEnabled)

            Section {
                Picker("Mọi ứng dụng", selection: $appLimitGB) {
                    Text("Không báo").tag(0.0)
                    Text("1 GB").tag(1.0)
                    Text("2 GB").tag(2.0)
                    Text("4 GB").tag(4.0)
                    Text("8 GB").tag(8.0)
                }
                ForEach(viewModel.appLimits) { limit in
                    appLimitRow(limit)
                }
                Button("Thêm ứng dụng…") {
                    for url in pickApps(title: String(localized: "Chọn ứng dụng để đặt ngưỡng RAM"), prompt: String(localized: "Thêm")) {
                        viewModel.addAppLimit(forAppAt: url)
                    }
                }
            } header: {
                Text("Báo khi dùng quá")
            } footer: {
                footnote("Ngưỡng riêng của một ứng dụng thay cho ngưỡng chung, kể cả khi ngưỡng chung đang tắt.")
            }
            .disabled(!viewModel.notificationsEnabled)
        }
        .formStyle(.grouped)
    }

    // MARK: - Nâng cao

    private var advancedTab: some View {
        Form {
            Section {
                Toggle("Dọn RAM không cần nhập mật khẩu", isOn: Binding(
                    get: { viewModel.cleansWithoutPassword },
                    set: { viewModel.setCleansWithoutPassword($0) }
                ))
                .disabled(viewModel.isChangingCleanPermission || viewModel.isCleaning)
                if let error = viewModel.cleanPermissionError {
                    Text(verbatim: error)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            } header: {
                Text("Dọn RAM")
            } footer: {
                footnote("macOS chỉ cho quản trị viên dọn RAM. Bật lên thì bạn nhập mật khẩu một lần; sau đó tài khoản này chạy được đúng các lệnh dọn RAM của macOS mà không bị hỏi, không thêm quyền nào khác. Tắt đi là xoá quyền này.")
            }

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
                footnote("Ứng dụng trong danh sách không bị gợi ý thoát hay cảnh báo.")
            }

            Section {
                Picker("Coi là ngốn CPU khi dùng liên tục từ", selection: $cpuHogThreshold) {
                    Text("50% (nhạy)").tag(50.0)
                    Text("80%").tag(80.0)
                    Text("100% (một nhân)").tag(100.0)
                    Text("200% (hai nhân)").tag(200.0)
                }
            } header: {
                Text("Ngốn CPU")
            } footer: {
                footnote("100% là một nhân chạy hết công suất (máy có \(viewModel.activeCPUs) nhân, tối đa \(viewModel.activeCPUs * 100)%). Phải vượt ngưỡng liên tục khoảng 2 phút.")
            }

            Section {
                HStack {
                    Text("Giữ 7 ngày gần nhất, khoảng 240 KB")
                    Spacer()
                    Button("Xoá lịch sử…", role: .destructive) { confirmClearHistory = true }
                }
            } header: {
                Text("Lịch sử")
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("Xoá lịch sử 7 ngày?", isPresented: $confirmClearHistory) {
            Button("Xoá", role: .destructive) { viewModel.clearHistory() }
            Button("Huỷ", role: .cancel) {}
        } message: {
            Text("Biểu đồ và đánh giá ở màn hình Hiệu năng sẽ bắt đầu lại từ đầu.")
        }
    }

    /// Explains a section, under it, from the left edge.
    private func footnote(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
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
            footnote("Hỏi GitHub về bản phát hành mới nhất, nhiều nhất 24 giờ một lần. Không gửi dữ liệu nào về máy của bạn và không tự cài.")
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
            AppLimitPicker(limitGB: limit.gb) { viewModel.setAppLimit($0, key: limit.key, name: limit.name) }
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
