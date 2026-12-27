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

    /// Snapshot / export menu items.
    static let actionSaveSnapshot = Notification.Name("com.macrammap.action.saveSnapshot")
    static let actionOpenSnapshot = Notification.Name("com.macrammap.action.openSnapshot")
    static let actionExportCSV = Notification.Name("com.macrammap.action.exportCSV")
    static let actionQuitBackgroundApps = Notification.Name("com.macrammap.action.quitBackgroundApps")
    static let actionShowMainWindow = Notification.Name("com.macrammap.action.showMainWindow")
    static let actionCheckForUpdates = Notification.Name("com.macrammap.action.checkForUpdates")
    /// .macrammap files opened from Finder; userInfo["urls"]: [URL].
    static let openSnapshotFiles = Notification.Name("com.macrammap.openSnapshotFiles")
}
