//
//  AppFeatureTests.swift
//  MacRAMMapTests
//
//  Per-app RAM limits, the menu bar item, "Thoát ứng dụng nền" and the
//  global shortcut.
//

import AppKit
import Testing
@testable import MacRAMMapCore

private let chrome = "/Applications/Google Chrome.app"
private let slack = "/Applications/Slack.app"

@Suite("AppLimits")
struct AppLimitsTests {
    private let apps = [
        process(pid: 1, footprint: 5 * GiB, bundle: chrome),
        process(pid: 2, footprint: 1 * GiB, bundle: slack),
        process(pid: 3, name: "node", footprint: 3 * GiB, exe: "/usr/local/bin/node"),
    ]

    private func over(general: Double = 0, _ limits: [String: Double] = [:], ignored: Set<String> = [], front: Int32? = nil) -> [Int32] {
        AppLimits.exceeded(in: apps, generalGB: general,
                           limits: limits.map { AppMemoryLimit(key: $0.key, name: "", gb: $0.value) },
                           ignoredKeys: ignored, frontPID: front).map(\.app.pid)
    }

    @Test func nothingIsReportedWithoutLimits() {
        #expect(over() == [])
    }

    @Test func anAppsOwnLimitReplacesTheGeneralOne() {
        #expect(over(general: 2) == [1, 3])
        #expect(over(general: 2, [chrome: 8]) == [3])             // higher
        #expect(over(general: 2, [slack: 0.5]) == [1, 2, 3])      // lower
        #expect(over([slack: 0.5]) == [2])                        // no general limit
        #expect(over(["exe:/usr/local/bin/node": 3]) == [3])      // reached = reported
    }

    @Test func ignoredAndFrontAppsAreLeftAlone() {
        #expect(over(general: 2, ignored: [chrome]) == [3])
        #expect(over(general: 2, front: 3) == [1])
    }

    @Test func savedInDefaults() throws {
        let defaults = MemoryDefaults()
        #expect(AppLimits.load(from: defaults) == [])
        let limits = [AppMemoryLimit(key: chrome, name: "Google Chrome", gb: 1.5)]
        AppLimits.save(limits, to: defaults)
        #expect(AppLimits.load(from: defaults) == limits)
        AppLimits.save([], to: defaults)
        #expect(defaults.object(forKey: AppLimits.defaultsKey) == nil)
        defaults.set(Data("broken".utf8), forKey: AppLimits.defaultsKey)
        #expect(AppLimits.load(from: defaults) == [])
    }

    @Test func titles() {
        #expect(AppLimits.title(gb: 0.5) == "512 MB")
        #expect(AppLimits.title(gb: 2) == "2 GB")
        #expect(AppLimits.title(gb: 1.5) == localized("1.5 GB"))
        #expect(AppLimits.bytes(gb: 2) == 2 * GiB)
        #expect(AppLimits.bytes(gb: .nan) == 0 && AppLimits.bytes(gb: -1) == 0)
    }
}

@Suite("MenuBarStatus")
struct MenuBarStatusTests {
    // 9 of 16 GB used.
    private func status(_ style: MenuBarStyle, swap: Bool = false, pressure: MemoryPressureLevel = .normal, cpu: Double? = 0.15) -> MenuBarStatus {
        .make(snapshot: snapshot(swap: 1536 * MiB), pressure: pressure, cpuLoad: cpu, style: style, showsSwap: swap)
    }

    @Test func texts() {
        #expect(status(.percent).text == "56%")
        #expect(status(.used).text == localized("9.0 GB"))
        #expect(status(.available).text == localized("7.0 GB"))
        #expect(status(.percentAndCPU).text == "56% · CPU 15%")
        #expect(status(.percentAndCPU, cpu: nil).text == "56% · CPU –")
        for style in [MenuBarStyle.iconOnly, .dot, .bar] { #expect(status(style).text == nil) }
    }

    @Test func swapIsAddedToAnyStyle() {
        #expect(status(.percent, swap: true).text == "56% · Swap " + localized("1.5 GB"))
        #expect(status(.bar, swap: true).text == "Swap " + localized("1.5 GB"))
    }

    @Test func glyphs() {
        #expect(status(.percent).glyph == .symbol(warning: false))
        #expect(status(.percent, pressure: .critical).glyph == .symbol(warning: true))
        #expect(status(.dot, pressure: .warning).glyph == .dot(.warning))
        #expect(status(.bar).glyph == .bar(.normal, steps: 11))       // 56% of 20
    }

    @Test func beforeTheFirstReading() {
        let status = MenuBarStatus.make(snapshot: nil, pressure: .normal, cpuLoad: nil, style: .percent, showsSwap: true)
        #expect(status == .empty)
    }

    @Test @MainActor func images() throws {
        #expect(MenuBarGlyphImage.image(for: .symbol(warning: true)) == nil)
        let bar = try #require(MenuBarGlyphImage.image(for: .bar(.normal, steps: 5)))
        #expect(!bar.isTemplate)
        #expect(MenuBarGlyphImage.image(for: .bar(.normal, steps: 5)) === bar)
        #expect(MenuBarGlyphImage.image(for: .dot(.critical)) !== bar)
    }
}

@Suite("BackgroundApps")
struct BackgroundAppsTests {
    @Test func onlyOpenAppsThatMayBeQuit() {
        var grouped = process(pid: 10, footprint: 2 * GiB, bundle: chrome)
        grouped.memberPIDs = [10, 11]
        let groups = [
            process(pid: 20, footprint: 1 * GiB, bundle: slack),
            grouped,
            process(pid: 30, footprint: 9 * GiB, bundle: "/Applications/Agent.app"),   // no Dock icon
            process(pid: 40, footprint: 1 * GiB, bundle: "/Applications/Front.app"),
            process(pid: 50, footprint: 1 * GiB, bundle: "/Applications/Kept.app"),
            process(pid: 60, footprint: 1 * GiB, bundle: "/System/Library/CoreServices/Finder.app"),
        ]
        let found = BackgroundApps.candidates(
            in: groups, dockAppPIDs: [10, 20, 40, 50, 60], inUsePID: 40,
            ignoredKeys: ["/Applications/Kept.app"], blockReason: { $0.pid == 60 ? "macOS" : nil })
        #expect(found.map(\.pid) == [10, 20])

        // The app in use may be one of a row's helpers.
        let helperInUse = BackgroundApps.candidates(
            in: groups, dockAppPIDs: [10, 20], inUsePID: 11, ignoredKeys: [], blockReason: { _ in nil })
        #expect(helperInUse.map(\.pid) == [20])
    }
}

@Suite("HotkeyShortcut")
struct HotkeyShortcutTests {
    @Test func standardShortcut() {
        #expect(HotkeyShortcut.standard.title == "⌥⌘M")
        #expect(HotkeyShortcut(keyCode: 46, flags: [.command, .option], characters: "m") == .standard)
    }

    @Test func recordedKeys() {
        #expect(HotkeyShortcut(keyCode: 46, flags: [.command, .shift, .control, .option], characters: "M")?.title == "⌃⌥⇧⌘M")
        #expect(HotkeyShortcut(keyCode: 49, flags: [.control], characters: " ")?.title == "⌃Space")
        #expect(HotkeyShortcut(keyCode: 96, flags: [], characters: "\u{F708}")?.title == "F5")
    }

    @Test func keysThatTypeAreRefused() {
        #expect(HotkeyShortcut(keyCode: 46, flags: [], characters: "m") == nil)
        #expect(HotkeyShortcut(keyCode: 46, flags: [.shift], characters: "M") == nil)
        #expect(HotkeyShortcut(keyCode: 49, flags: [], characters: " ") == nil)
        #expect(HotkeyShortcut(keyCode: 114, flags: [.command], characters: "\u{F746}") == nil)   // no name for it
    }

    @Test func savedInDefaults() throws {
        let defaults = MemoryDefaults()
        #expect(HotkeyShortcut.load(from: defaults) == .standard)
        let other = try #require(HotkeyShortcut(keyCode: 15, flags: [.control], characters: "r"))
        other.save(to: defaults)
        #expect(HotkeyShortcut.load(from: defaults) == other)
    }
}
