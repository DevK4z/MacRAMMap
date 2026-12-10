//
//  MemoryInsightsEngineTests.swift
//  MacRAMMapTests
//
//  Leak and CPU-hog detection, the ignore list and forgetting quit apps.
//

import Foundation
import Testing
@testable import MacRAMMapCore

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
private let leakyApp = "/Applications/Leaky.app"

/// Feeds the engine one walk a minute: a process whose memory grows by
/// 50 MB a minute from 400 MB, and one fully busy on a core.
@MainActor
private func feed(_ engine: MemoryInsightsEngine, minutes: Int) {
    for k in 0..<minutes {
        let leaky = process(pid: 90_001, name: "Leaky", footprint: (400 + UInt64(k) * 50) * MiB, bundle: leakyApp)
        let busy = process(pid: 90_002, name: "spin", footprint: 20 * MiB,
                           cpuTime: UInt64(k) * 60_000_000_000, cpuPercent: 100)
        let walk = [leaky, busy]
        engine.ingest(walk, groups: ProcessMemoryCollector.groupByApp(walk),
                      at: t0.addingTimeInterval(Double(k) * 60)) { _ in nil }
    }
}

@Suite("MemoryInsightsEngine")
@MainActor
struct MemoryInsightsEngineTests {
    @Test func steadyGrowthIsALeak() {
        let engine = MemoryInsightsEngine()
        feed(engine, minutes: 12)
        let leak = engine.leakSuspects.first
        #expect(leak?.pid == 90_001)
        #expect(leak?.growthBytes == 550 * MiB)
        #expect(leak?.displayName == "Leaky")        // not "Leaky (Leaky)"
    }

    @Test func tooShortAHistoryIsNotALeak() {
        let engine = MemoryInsightsEngine()
        feed(engine, minutes: 5)
        #expect(engine.leakSuspects.isEmpty)
    }

    @Test func busyProcessIsACPUHog() {
        let engine = MemoryInsightsEngine()
        feed(engine, minutes: 3)
        #expect(engine.cpuHogs.map(\.group.pid) == [90_002])
        #expect(abs((engine.cpuHogs.first?.cpuPercent ?? 0) - 100) < 0.1)
    }

    @Test func ignoredAppsAreDroppedAtOnce() {
        let engine = MemoryInsightsEngine()
        feed(engine, minutes: 12)
        #expect(!engine.leakSuspects.isEmpty)
        engine.ignoredKeys = [leakyApp, "exe:/usr/bin/spin"]
        #expect(engine.leakSuspects.isEmpty)
        #expect(engine.cpuHogs.isEmpty)
        // …and stay dropped on the next walk.
        feed(engine, minutes: 13)
        #expect(engine.leakSuspects.isEmpty)
        #expect(engine.cpuHogs.isEmpty)
    }

    @Test func forgottenProcessesLeaveTheResults() {
        let engine = MemoryInsightsEngine()
        feed(engine, minutes: 12)
        engine.forget(pids: [90_001, 90_002])
        #expect(engine.leakSuspects.isEmpty)
        #expect(engine.cpuHogs.isEmpty)
    }

    @Test func appHistoryHasOnePointAMinute() {
        let engine = MemoryInsightsEngine()
        feed(engine, minutes: 4)
        let row = process(pid: 90_001, name: "Leaky", bundle: leakyApp)
        let points = engine.footprintHistory(for: row, grouped: true)
        #expect(points.map(\.bytes) == [400, 450, 500, 550].map { $0 * MiB })
    }

    @Test func historyKeys() {
        #expect(MemoryInsightsEngine.historyKey(for: process(pid: 1, bundle: "/Applications/A.app")) == "/Applications/A.app")
        #expect(MemoryInsightsEngine.historyKey(for: process(pid: 2, name: "node")) == "exe:/usr/bin/node")
        var anonymous = process(pid: 3)
        anonymous.executablePath = nil
        #expect(MemoryInsightsEngine.historyKey(for: anonymous) == "pid:3")
        #expect(IgnoreListStore.key(for: anonymous) == nil)
    }

    @Test func durations() {
        #expect(MemoryInsightsEngine.formatDuration(0).isEmpty == false)
    }
}
