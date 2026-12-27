//
//  MacRAMMapApp.swift
//  MacRAMMap
//
//  Application entry point: the main window, menu commands and the menu bar
//  icon, all sharing one MemoryMonitorViewModel.
//

import SwiftUI
import AppKit

/// Receives .macrammap files opened from Finder.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        // Taking over from a copy hidden from the Dock. Done already (see
        // BackgroundRelaunch.hideDockIcon), unless macOS did not allow it.
        if BackgroundRelaunch.isResumed, UserDefaults.standard.bool(forKey: MemoryMonitorViewModel.hideDockIconKey) {
            NSApp.setActivationPolicy(.accessory)
        }
    }

    /// The Dock icon was clicked, or the app opened again. SwiftUI would
    /// bring the main window back, but not in a copy that started without it.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        guard !hasVisibleWindows, MemoryMonitorViewModel.mainWindow?.isMiniaturized != true else { return true }
        NotificationCenter.default.post(name: .actionShowMainWindow, object: nil)
        return false
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        let snapshots = urls.filter { $0.pathExtension.lowercased() == "macrammap" }
        guard !snapshots.isEmpty else { return }
        NotificationCenter.default.post(name: .openSnapshotFiles, object: nil, userInfo: ["urls": snapshots])
    }
}

@main
enum Launcher {
    @MainActor
    static func main() {
        // Before anything of AppKit runs: a copy meant to take over from
        // another one waits here until that one has quit.
        let hidesDockIcon = UserDefaults.standard.bool(forKey: MemoryMonitorViewModel.hideDockIconKey)
        guard BackgroundRelaunch.takeOver(hidingDockIcon: hidesDockIcon) else { return }
        MacRAMMapApp.main()
    }
}

struct MacRAMMapApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    /// One shared model for the main window and the menu bar icon, so the
    /// background monitor keeps running after the window is closed.
    @State private var viewModel = MemoryMonitorViewModel()

    var body: some Scene {
        Window("MacRAMMap", id: "main") {
            ContentView(viewModel: viewModel, initialScreen: viewModel.currentScreen)
                .frame(minWidth: 960, minHeight: 640)
        }
        .defaultSize(width: 1280, height: 820)
        .opensAtLaunch(!BackgroundRelaunch.isResumed)
        .commands {
            // ── App menu ───────────────────────────────────────────────────
            CommandGroup(after: .appInfo) {
                Button("Kiểm tra cập nhật…") {
                    NotificationCenter.default.post(name: .actionCheckForUpdates, object: nil)
                }
            }

            // ── File menu: snapshots + CSV ─────────────────────────────────
            CommandGroup(after: .newItem) {
                Button("Lưu snapshot…") {
                    NotificationCenter.default.post(name: .actionSaveSnapshot, object: nil)
                }
                .keyboardShortcut("s", modifiers: .command)
                Button("Mở & so sánh snapshot…") {
                    NotificationCenter.default.post(name: .actionOpenSnapshot, object: nil)
                }
                .keyboardShortcut("o", modifiers: .command)
                Divider()
                Button("Xuất danh sách tiến trình (CSV)…") {
                    NotificationCenter.default.post(name: .actionExportCSV, object: nil)
                }
            }

            // ── View menu: refresh + memory clean-up ───────────────────────
            CommandGroup(after: .toolbar) {
                Button("Làm mới") {
                    NotificationCenter.default.post(name: .memoryDataShouldRefresh, object: nil)
                }
                .keyboardShortcut("r", modifiers: .command)

                Divider()

                Menu("Dọn RAM") {
                    Button(MemoryCleanAction.cleanAll.title) {
                        NotificationCenter.default.post(name: .actionCleanAllRAM, object: nil)
                    }
                    .keyboardShortcut("e", modifiers: [.command, .shift])

                    Divider()

                    Button(MemoryCleanAction.purgeFileCache.title) {
                        NotificationCenter.default.post(name: .actionPurgeFileCache, object: nil)
                    }
                    Button(MemoryCleanAction.simulatePressureWarning.title) {
                        NotificationCenter.default.post(name: .actionSimulatePressure, object: nil)
                    }
                    Button(MemoryCleanAction.simulatePressureCritical.title) {
                        NotificationCenter.default.post(name: .actionSimulateCriticalPressure, object: nil)
                    }
                }
                Button("Thoát ứng dụng nền…") {
                    NotificationCenter.default.post(name: .actionQuitBackgroundApps, object: nil)
                }
            }
        }

        // ── Cài đặt (⌘,) ───────────────────────────────────────────────────
        Settings {
            SettingsView(viewModel: viewModel)
        }

        // ── Menu bar: live usage, biggest apps, quit suggestions ───────────
        MenuBarExtra {
            MenuBarPanel(viewModel: viewModel)
        } label: {
            MenuBarLabel(viewModel: viewModel)
        }
        .menuBarExtraStyle(.window)
    }
}

private extension Scene {
    /// Before macOS 15 it always does.
    func opensAtLaunch(_ opens: Bool) -> some Scene {
        if #available(macOS 15.0, *) {
            return defaultLaunchBehavior(opens ? .automatic : .suppressed)
        } else {
            return self
        }
    }
}
