//
//  HotkeyRecorder.swift
//  MacRAMMap
//
//  The button in Cài đặt → Phím tắt that records a new shortcut: click,
//  press the keys. Esc cancels.
//

import SwiftUI
import AppKit

struct HotkeyRecorder: View {
    let viewModel: MemoryMonitorViewModel
    @State private var isRecording = false
    @State private var monitor: Any?

    var body: some View {
        Button {
            isRecording ? stop() : start()
        } label: {
            Text(verbatim: isRecording ? String(localized: "Bấm tổ hợp phím…") : viewModel.hotkeyShortcut.title)
                .monospacedDigit()
                .frame(minWidth: 110)
        }
        .help("Bấm rồi gõ tổ hợp phím mới, có ít nhất ⌘, ⌥ hoặc ⌃. Esc để huỷ.")
        .onDisappear { stop() }
    }

    private func start() {
        guard monitor == nil else { return }
        isRecording = true
        viewModel.setHotkeyPaused(true)
        // Only while recording, and only keys typed into this app's windows.
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53, event.modifierFlags.isDisjoint(with: [.command, .option, .control]) {
                stop()
            } else if let shortcut = HotkeyShortcut(keyCode: event.keyCode, flags: event.modifierFlags,
                                                    characters: event.charactersIgnoringModifiers) {
                viewModel.hotkeyShortcut = shortcut
                stop()
            } else {
                NSSound.beep()
            }
            return nil
        }
    }

    private func stop() {
        guard let monitor else { return }
        NSEvent.removeMonitor(monitor)
        self.monitor = nil
        isRecording = false
        viewModel.setHotkeyPaused(false)
    }
}
