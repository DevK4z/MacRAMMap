//
//  IgnoreList.swift
//  MacRAMMap
//
//  Apps the user chose to leave alone (Cài đặt → Danh sách bỏ qua): never
//  suggested for quitting and never reported as leaking, hogging the CPU or
//  over the per-app RAM limit. Saved in UserDefaults as JSON.
//

import Foundation

struct IgnoredApp: Codable, Identifiable, Hashable, Sendable {
    /// Same key the app rows are grouped by (`MemoryInsightsEngine.historyKey`):
    /// the outermost .app path, or "exe:" + the executable path.
    let key: String
    let name: String

    var id: String { key }

    /// The .app bundle or executable on disk.
    var path: String {
        key.hasPrefix("exe:") ? String(key.dropFirst(4)) : key
    }

    var isAppBundle: Bool { !key.hasPrefix("exe:") }
}

enum IgnoreListStore {
    static let defaultsKey = "ignoredApps"

    static func load(from defaults: UserDefaults = .standard) -> [IgnoredApp] {
        guard let data = defaults.data(forKey: defaultsKey),
              let apps = try? JSONDecoder().decode([IgnoredApp].self, from: data)
        else { return [] }
        return apps
    }

    static func save(_ apps: [IgnoredApp], to defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(apps) {
            defaults.set(data, forKey: defaultsKey)
        }
    }

    /// The ignore-list key of an app row, or nil when the row has no stable
    /// identity (no executable path: only its PID, which changes).
    static func key(for app: ProcessMemoryInfo) -> String? {
        let key = MemoryInsightsEngine.historyKey(for: app)
        return key.hasPrefix("pid:") ? nil : key
    }

    /// The name shown for an app row on the list.
    static func name(for app: ProcessMemoryInfo) -> String {
        app.appName ?? app.name
    }
}
