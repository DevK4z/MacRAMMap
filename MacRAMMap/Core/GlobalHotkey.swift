//
//  GlobalHotkey.swift
//  MacRAMMap
//
//  One keyboard shortcut that works in every app (Cài đặt → Phím tắt). Uses
//  Carbon's hot keys: unlike an event monitor they need no Accessibility
//  permission, and MacRAMMap never sees any other key.
//

import AppKit
import Carbon.HIToolbox

struct HotkeyShortcut: Codable, Equatable, Sendable {
    /// Virtual key code (a position on the keyboard).
    let keyCode: UInt32
    /// Carbon modifier mask (cmdKey, optionKey, controlKey, shiftKey).
    let modifiers: UInt32
    /// The key as printed on it when recorded ("M", "F5", "Space").
    let key: String

    static let defaultsKey = "globalHotkey"
    static let standard = HotkeyShortcut(keyCode: UInt32(kVK_ANSI_M), modifiers: UInt32(cmdKey | optionKey), key: "M")

    /// "⌥⌘M", in the order macOS writes modifiers.
    var title: String {
        var s = ""
        if modifiers & UInt32(controlKey) != 0 { s += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { s += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { s += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { s += "⌘" }
        return s + key
    }

    init(keyCode: UInt32, modifiers: UInt32, key: String) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.key = key
    }

    /// nil when the keys make no usable shortcut: a plain or shifted letter
    /// would no longer type anything anywhere.
    init?(keyCode: UInt16, flags: NSEvent.ModifierFlags, characters: String?) {
        var mask = 0
        if flags.contains(.command) { mask |= cmdKey }
        if flags.contains(.option) { mask |= optionKey }
        if flags.contains(.control) { mask |= controlKey }
        let name = Self.specialKeys[Int(keyCode)]
        let isFunctionKey = name?.hasPrefix("F") == true
        guard mask != 0 || isFunctionKey else { return nil }
        if flags.contains(.shift) { mask |= shiftKey }

        guard let key = name ?? characters?.uppercased(),
              let first = key.unicodeScalars.first, first.value > 0x20, !(0xF700...0xF8FF).contains(first.value)
        else { return nil }
        self.init(keyCode: UInt32(keyCode), modifiers: UInt32(mask), key: key)
    }

    private static let specialKeys: [Int: String] = [
        kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥", kVK_Delete: "⌫", kVK_ForwardDelete: "⌦",
        kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
        kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟",
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6",
        kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
        kVK_F13: "F13", kVK_F14: "F14", kVK_F15: "F15", kVK_F16: "F16", kVK_F17: "F17", kVK_F18: "F18",
        kVK_F19: "F19", kVK_F20: "F20",
    ]

    static func load(from defaults: UserDefaults = .standard) -> HotkeyShortcut {
        defaults.data(forKey: defaultsKey).flatMap { try? JSONDecoder().decode(HotkeyShortcut.self, from: $0) } ?? .standard
    }

    func save(to defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.defaultsKey) }
    }
}

/// What the shortcut does.
enum HotkeyAction: String, CaseIterable, Identifiable, Sendable {
    case panel, window, clean

    static let defaultsKey = "globalHotkeyAction"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .panel:  String(localized: "Mở bảng trên thanh menu")
        case .window: String(localized: "Mở cửa sổ MacRAMMap")
        case .clean:  String(localized: "Dọn RAM nhanh")
        }
    }
}

@MainActor
final class GlobalHotkey {
    var onPress: (@MainActor () -> Void)?

    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?

    /// Registers `shortcut` in place of the current one. false when macOS
    /// refuses it, usually because another app already has it.
    func register(_ shortcut: HotkeyShortcut) -> Bool {
        unregister()
        guard installHandler() else { return false }
        let id = EventHotKeyID(signature: 0x4D52_4D50 /* MRMP */, id: 1)
        return RegisterEventHotKey(shortcut.keyCode, shortcut.modifiers, id, GetApplicationEventTarget(), 0, &hotKey) == noErr
            && hotKey != nil
    }

    func unregister() {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        hotKey = nil
    }

    /// Lives as long as the app once installed.
    private func installHandler() -> Bool {
        guard handler == nil else { return true }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        // Carbon calls this on the main thread. The view model owns this
        // object for the app's whole life, so the pointer stays valid.
        return InstallEventHandler(GetApplicationEventTarget(), { _, _, context in
            guard let context else { return OSStatus(eventNotHandledErr) }
            nonisolated(unsafe) let pointer = context
            MainActor.assumeIsolated {
                Unmanaged<GlobalHotkey>.fromOpaque(pointer).takeUnretainedValue().onPress?()
            }
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler) == noErr
    }
}
