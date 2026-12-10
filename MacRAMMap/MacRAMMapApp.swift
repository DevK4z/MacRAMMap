//
//  MacRAMMapApp.swift
//  MacRAMMap
//
//  Application entry point: the main window, menu commands and the menu bar
//  icon, all sharing one MemoryMonitorViewModel.
//

import SwiftUI

@main
struct MacRAMMapApp: App {

    /// One shared model for the main window and the menu bar icon, so the
    /// background monitor keeps running after the window is closed.
    @State private var viewModel = MemoryMonitorViewModel()

    var body: some Scene {
        Window("MacRAMMap", id: "main") {
            ContentView(viewModel: viewModel)
                .frame(minWidth: 960, minHeight: 640)
        }
        .defaultSize(width: 1280, height: 820)
        .commands {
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
