//
//  AppLimits.swift
//  MacRAMMap
//
//  RAM limits set for single apps (Cài đặt → Ngưỡng RAM riêng). An app's own
//  limit replaces the general one. Saved in UserDefaults as JSON.
//

import Foundation

struct AppMemoryLimit: Codable, Identifiable, Hashable, Sendable {
    /// Same key as the ignore list: the .app path, or "exe:" + the path.
    let key: String
    let name: String
    var gb: Double

    var id: String { key }
    var bytes: UInt64 { AppLimits.bytes(gb: gb) }
}

enum AppLimits {
    static let defaultsKey = "appMemoryLimits"
    /// Offered in the menus, in GB.
    static let choices: [Double] = [0.5, 1, 2, 3, 4, 6, 8, 12, 16]

    static func load(from defaults: UserDefaults = .standard) -> [AppMemoryLimit] {
        guard let data = defaults.data(forKey: defaultsKey),
              let limits = try? JSONDecoder().decode([AppMemoryLimit].self, from: data)
        else { return [] }
        return limits.filter { $0.gb.isFinite && $0.gb > 0 }
    }

    static func save(_ limits: [AppMemoryLimit], to defaults: UserDefaults = .standard) {
        if limits.isEmpty {
            defaults.removeObject(forKey: defaultsKey)
        } else if let data = try? JSONEncoder().encode(limits) {
            defaults.set(data, forKey: defaultsKey)
        }
    }

    static func bytes(gb: Double) -> UInt64 {
        guard gb.isFinite, gb > 0 else { return 0 }
        return UInt64(min(gb, 1_048_576) * 1_073_741_824)
    }

    /// "512 MB", "2 GB", "1,5 GB".
    static func title(gb: Double) -> String {
        if gb < 1 { return "\(Int((gb * 1024).rounded())) MB" }
        return "\(ByteFormatter.number(gb, decimals: gb == gb.rounded() ? 0 : 1)) GB"
    }

    /// Apps above their limit: their own if they have one, else the general
    /// one (0 = none). Never the app in front or an ignored one.
    static func exceeded(
        in apps: [ProcessMemoryInfo],
        generalGB: Double,
        limits: [AppMemoryLimit],
        ignoredKeys: Set<String>,
        frontPID: Int32?
    ) -> [(app: ProcessMemoryInfo, key: String, limitGB: Double)] {
        guard generalGB > 0 || !limits.isEmpty else { return [] }
        return apps.compactMap { app in
            guard app.pid != frontPID else { return nil }
            let key = MemoryInsightsEngine.historyKey(for: app)
            let limit = limits.first { $0.key == key }?.gb ?? generalGB
            guard limit > 0, app.physicalFootprint >= bytes(gb: limit), !ignoredKeys.contains(key) else { return nil }
            return (app, key, limit)
        }
    }
}
