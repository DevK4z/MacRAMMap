//
//  FloatingMenuPanel.swift
//  MacRAMMap
//
//  The menu bar panel opened by the global shortcut. A MenuBarExtra cannot
//  be opened from code (no public call, and its button ignores
//  performClick), so the shortcut shows the same view in a small window of
//  its own under the menu bar icon. Nothing is kept once it closes.
//

import SwiftUI
import AppKit

@MainActor
final class FloatingMenuPanel: NSObject, NSWindowDelegate {
    private var panel: KeyPanel?

    /// Opens the panel, or closes it if it is open.
    func toggle(viewModel: MemoryMonitorViewModel) {
        if let panel {
            panel.close()
            return
        }
        // The panel follows the height of its content, but never from inside
        // a layout pass: AppKit stops the app when a window resizes there.
        let host = NSHostingView(
            rootView: MenuBarPanel(viewModel: viewModel, isFloating: true)
                .fixedSize()
                .onGeometryChange(for: CGSize.self) { $0.size } action: { [weak self] size in
                    Task { @MainActor in self?.resize(to: size) }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        )
        host.sizingOptions = []
        host.safeAreaRegions = []
        // Not the window's own content view: as that, a hosting view also
        // drives the window's size, from the layout pass.
        let size = host.fittingSize
        let background = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
        background.material = .popover
        background.state = .active
        host.frame = background.bounds
        host.autoresizingMask = [.width, .height]
        background.addSubview(host)

        let panel = KeyPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isReleasedWhenClosed = false
        panel.isRestorable = false
        panel.hidesOnDeactivate = false      // shown while another app is active
        panel.level = .statusBar
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .transient]
        panel.contentView = background
        panel.delegate = self
        self.panel = panel

        Self.place(panel)
        panel.makeKeyAndOrderFront(nil)
    }

    // MARK: NSWindowDelegate

    /// A click anywhere else closes it, like the menu bar panel. Its own
    /// alerts also take the keyboard: those do not count.
    func windowDidResignKey(_ notification: Notification) {
        guard let panel, panel.attachedSheet == nil else { return }
        panel.close()
    }

    func windowWillClose(_ notification: Notification) {
        panel?.delegate = nil
        let closed = panel
        panel = nil
        // Drop the views (and their memory) once this event is over.
        Task { @MainActor in closed?.contentView = nil }
    }

    // MARK: Position

    /// Keeps the top edge under the menu bar.
    private func resize(to size: CGSize) {
        guard let panel, size.height > 0, panel.frame.size != size else { return }
        panel.setFrame(NSRect(x: panel.frame.minX, y: panel.frame.maxY - size.height, width: size.width, height: size.height), display: true)
    }

    /// Under the menu bar icon on the screen with the pointer, or in that
    /// screen's top right corner when the icon is hidden.
    private static func place(_ panel: NSPanel) {
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? .main else { return }
        let area = screen.visibleFrame.insetBy(dx: 8, dy: 6)
        let icon = NSApp.windows.first {
            $0.className.contains("StatusBar") && screen.frame.contains(NSPoint(x: $0.frame.midX, y: $0.frame.midY))
        }
        let size = panel.frame.size
        let wanted = icon.map { $0.frame.midX - size.width / 2 } ?? area.maxX
        let x = min(max(wanted, area.minX), area.maxX - size.width)
        panel.setFrameTopLeftPoint(NSPoint(x: x, y: area.maxY))
    }
}

/// Takes the keyboard without activating MacRAMMap, and closes on Esc.
private final class KeyPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { close() }
}
