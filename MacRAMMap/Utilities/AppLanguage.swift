//
//  AppLanguage.swift
//  MacRAMMap
//
//  The interface language: macOS picks Tiếng Việt or English from the
//  system languages, and Cài đặt → Ngôn ngữ can pin one for this app only
//  (the app's own AppleLanguages default; applies after a relaunch).
//

import Foundation
import AppKit

enum AppLanguage: String, CaseIterable, Identifiable, Sendable {
    case system, vi, en

    var id: String { rawValue }

    /// Shown in its own language, whatever the interface language is.
    var nativeName: String {
        switch self {
        case .system: String(localized: "Theo hệ thống")
        case .vi:     "Tiếng Việt"
        case .en:     "English"
        }
    }

    private static let appleLanguagesKey = "AppleLanguages"

    /// The choice saved for this app (not the system-wide setting).
    static var saved: AppLanguage {
        guard let id = Bundle.main.bundleIdentifier,
              let languages = UserDefaults.standard.persistentDomain(forName: id)?[appleLanguagesKey] as? [String],
              let first = languages.first
        else { return .system }
        if first.hasPrefix("vi") { return .vi }
        if first.hasPrefix("en") { return .en }
        return .system
    }

    static func save(_ language: AppLanguage) {
        switch language {
        case .system: UserDefaults.standard.removeObject(forKey: appleLanguagesKey)
        case .vi, .en: UserDefaults.standard.set([language.rawValue], forKey: appleLanguagesKey)
        }
    }

    /// The language the interface is shown in right now (cached once; changing
    /// language requires a relaunch).
    static let current: AppLanguage = {
        Bundle.main.preferredLocalizations.first?.hasPrefix("vi") == true ? .vi : .en
    }()

    static let isVietnamese: Bool = current == .vi

    /// Number formatting that matches the interface: "12,7 GB" in Vietnamese,
    /// "12.7 GB" in English.
    static let numberLocale: Locale = {
        isVietnamese ? Locale(identifier: "vi_VN") : Locale(identifier: "en_US")
    }()

    /// Quits and opens the app again (a new language needs a fresh start).
    @MainActor
    static func relaunch() {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", "sleep 1; /usr/bin/open \"$0\"", Bundle.main.bundlePath]
        try? task.run()
        NSApp.terminate(nil)
    }
}
