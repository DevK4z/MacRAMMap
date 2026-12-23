//
//  BackgroundApps.swift
//  MacRAMMap
//
//  "Thoát ứng dụng nền": which open apps can go to free as much RAM as
//  possible at once. The user sees and confirms the list first.
//

import Foundation

enum BackgroundApps {
    /// Apps with a Dock icon, biggest first, leaving out the one in use, the
    /// ignore list and what MacRAMMap must not quit (macOS, itself, …).
    static func candidates(
        in groups: [ProcessMemoryInfo],
        dockAppPIDs: Set<Int32>,
        inUsePID: Int32?,
        ignoredKeys: Set<String>,
        blockReason: (ProcessMemoryInfo) -> String?
    ) -> [ProcessMemoryInfo] {
        groups.filter { app in
            let pids = app.memberPIDs.isEmpty ? [app.pid] : app.memberPIDs
            return pids.contains(where: dockAppPIDs.contains)
                && !(inUsePID.map(pids.contains) ?? false)
                && !ignoredKeys.contains(MemoryInsightsEngine.historyKey(for: app))
                && blockReason(app) == nil
        }
        .sorted { $0.physicalFootprint > $1.physicalFootprint }
    }
}
