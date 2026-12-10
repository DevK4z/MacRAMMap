//
//  AppNotifications.swift
//  MacRAMMap
//
//  Notification names used by menu commands to reach the view model.
//

import Foundation

extension Notification.Name {
    /// Re-fetch memory data.
    static let memoryDataShouldRefresh = Notification.Name("com.macrammap.refresh")

    /// Clean actions (see MemoryCleanAction).
    static let actionCleanAllRAM = Notification.Name("com.macrammap.action.cleanAll")
    static let actionPurgeFileCache = Notification.Name("com.macrammap.action.purge")
    static let actionSimulatePressure = Notification.Name("com.macrammap.action.pressure")
    static let actionSimulateCriticalPressure = Notification.Name("com.macrammap.action.pressureCritical")
}
