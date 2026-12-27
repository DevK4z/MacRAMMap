//
//  WindowVisibilityReader.swift
//  MacRAMMap
//
//  Tells the view model whether the window holding a view can be seen.
//  SwiftUI keeps updating and laying out windows that are covered,
//  minimised or even closed, so live data is only pushed to visible ones.
//  It can also report when the window is closed and shown again, so the
//  main window drops its pages (and their memory) while closed.
//  Every window holding one is also left out of AppKit's window pictures.
//

import SwiftUI
import AppKit

/// Reports `true` while the enclosing window is on screen and at least partly
/// visible: open, not minimised, app not hidden, on the current Space and not
/// fully covered by other windows. Use as `.background(...)`.
struct WindowVisibilityReader: NSViewRepresentable {
    let onChange: @MainActor (Bool) -> Void
    /// Optional: `false` when the window is closed, `true` as soon as it is
    /// shown again (when it becomes key, before its first frame if possible).
    var onOpenChange: (@MainActor (Bool) -> Void)? = nil

    func makeNSView(context: Context) -> VisibilityView {
        VisibilityView(onChange: onChange, onOpenChange: onOpenChange)
    }

    func updateNSView(_ nsView: VisibilityView, context: Context) {
        nsView.onChange = onChange
        nsView.onOpenChange = onOpenChange
    }

    final class VisibilityView: NSView {
        var onChange: @MainActor (Bool) -> Void
        var onOpenChange: (@MainActor (Bool) -> Void)?
        private var lastReported: Bool?
        private var lastReportedOpen: Bool?
        nonisolated(unsafe) private var observers: [NSObjectProtocol] = []

        init(onChange: @escaping @MainActor (Bool) -> Void, onOpenChange: (@MainActor (Bool) -> Void)?) {
            self.onChange = onChange
            self.onOpenChange = onOpenChange
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        deinit {
            observers.forEach(NotificationCenter.default.removeObserver)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers.removeAll()

            guard let window else {
                report(false)
                return
            }
            // AppKit takes a picture of the whole window, for when the Mac
            // restarts, and keeps it: 16 MB for the main window. Without it
            // the window still comes back where it was.
            window.disableSnapshotRestoration()
            let names: [Notification.Name] = [
                NSWindow.didChangeOcclusionStateNotification,
                NSWindow.didMiniaturizeNotification,
                NSWindow.didDeminiaturizeNotification,
                NSWindow.didBecomeKeyNotification,
                NSWindow.willCloseNotification,
            ]
            for name in names {
                // Delivered on the main queue; the closure is written in a
                // main-actor class, so assert that instead of hopping.
                observers.append(NotificationCenter.default.addObserver(
                    forName: name, object: window, queue: .main
                ) { [weak self] note in
                    let closing = note.name == NSWindow.willCloseNotification
                    MainActor.assumeIsolated { self?.update(closing: closing, fromNotification: true) }
                })
            }
            update(closing: false, fromNotification: false)
        }

        private func update(closing: Bool, fromNotification: Bool) {
            guard let window, !closing else {
                report(false)
                reportOpen(false, immediately: false)
                return
            }
            if window.isVisible {
                reportOpen(true, immediately: fromNotification)
            }
            report(window.isVisible && window.occlusionState.contains(.visible))
        }

        private func reportOpen(_ open: Bool, immediately: Bool) {
            guard open != lastReportedOpen, let onOpenChange else { return }
            lastReportedOpen = open
            if immediately {
                // A window notification, not a SwiftUI update: safe to
                // change state now, so the window's pages are rebuilt in
                // the same pass that puts it on screen.
                onOpenChange(open)
            } else {
                Task { @MainActor in onOpenChange(open) }
            }
        }

        private func report(_ visible: Bool) {
            guard visible != lastReported else { return }
            lastReported = visible
            // Not during SwiftUI's own view update (viewDidMoveToWindow can be
            // called from one): changing observed state there is not allowed.
            let onChange = onChange
            Task { @MainActor in onChange(visible) }
        }
    }
}
