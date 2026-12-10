// swift-tools-version: 6.0
//
// Unit tests for MacRAMMap's pure logic (`swift test`). The app itself is
// built by build.sh; this package only compiles the model / core files that
// do not depend on the UI, plus the C helpers.

import PackageDescription

let package = Package(
    name: "MacRAMMap",
    platforms: [.macOS(.v14)],
    targets: [
        .target(
            name: "MachHelpers",
            path: "MacRAMMap/MachHelpers"
        ),
        .target(
            name: "MacRAMMapCore",
            dependencies: ["MachHelpers"],
            path: "MacRAMMap",
            exclude: [
                "Info.plist",
                "MacRAMMap.entitlements",
                "MacRAMMap-Bridging-Header.h",
                "MacRAMMapApp.swift",
                "ContentView.swift",
                "MachHelpers",
                "Resources",
                "Views",
                "Core/MemoryMonitorViewModel.swift",
                "Core/MemoryAlertNotifier.swift",
                "Core/MemoryCleaner.swift",
                "Utilities/AppNotifications.swift",
            ],
            sources: [
                "Models",
                "Core",
                "Utilities",
            ],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "MacRAMMapTests",
            dependencies: ["MacRAMMapCore"],
            path: "Tests/MacRAMMapTests",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
    ]
)
