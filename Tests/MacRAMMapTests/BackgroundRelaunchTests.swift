//
//  BackgroundRelaunchTests.swift
//  MacRAMMapTests
//
//  What a fresh copy of the app gets from the one it replaces.
//

import Foundation
import Testing
@testable import MacRAMMapCore

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

@Suite("BackgroundRelaunch")
@MainActor
struct BackgroundRelaunchTests {

    @Test func onlyItsOwnArgumentMeansTakingOver() {
        #expect(BackgroundRelaunch.previousPID(from: "--resume=4321") == 4321)
        for other in ["--resume=", "--resume=1", "--resume=-5", "--resume=12a", "--resume", "4321", "-psn_0_4321", "/a/b.macrammap"] {
            #expect(BackgroundRelaunch.previousPID(from: other) == nil)
        }
        #expect(!BackgroundRelaunch.isResumed)               // the tests were not started that way
        #expect(BackgroundRelaunch.takeState().isEmpty)
    }

    @Test func aDamagedStateIsRefused() throws {
        let data = try #require(BackgroundRelaunch.encode(["updates": ["postponed": true]]))
        #expect(BackgroundRelaunch.decode(data)?["updates"]?["postponed"] as? Bool == true)
        #expect(BackgroundRelaunch.decode(data.prefix(data.count / 2)) == nil)
        #expect(BackgroundRelaunch.decode(Data("not a property list".utf8)) == nil)
        #expect(BackgroundRelaunch.decode(Data()) == nil)
    }

    @Test func leakDetectionGoesOnInTheNewCopy() throws {
        func walk(_ engine: MemoryInsightsEngine, minute: Int) {
            let app = process(pid: 90_001, name: "Leaky", footprint: (400 + UInt64(minute) * 50) * MiB, bundle: "/Applications/Leaky.app")
            engine.ingest([app], groups: ProcessMemoryCollector.groupByApp([app]),
                          at: t0.addingTimeInterval(Double(minute) * 60)) { _ in nil }
        }
        let old = MemoryInsightsEngine()
        for minute in 0..<8 { walk(old, minute: minute) }
        #expect(old.leakSuspects.isEmpty)                    // too early to tell

        // Through the file, as in the app.
        let file = try #require(BackgroundRelaunch.encode(["insights": old.handover()]))
        let new = MemoryInsightsEngine()
        new.resume(from: try #require(BackgroundRelaunch.decode(file)?["insights"]))
        for minute in 8..<12 { walk(new, minute: minute) }

        // 12 minutes of growth, of which the new copy saw 4.
        #expect(new.leakSuspects.first?.pid == 90_001)
        #expect(new.leakSuspects.first?.growthBytes == 550 * MiB)
        let row = process(pid: 90_001, name: "Leaky", bundle: "/Applications/Leaky.app")
        #expect(new.footprintHistory(for: row, grouped: false).count == 12)
        #expect(new.footprintHistory(for: row, grouped: true).first?.time == t0)
    }

    @Test func unusableInsightsLeaveAWorkingEngine() {
        let engine = MemoryInsightsEngine()
        engine.resume(from: ["store": Data("MRMINS01 but nothing else".utf8), "lastActivation": ["x": "y"], "inUsePID": "z"])
        engine.resume(from: ["store": Data()])
        engine.resume(from: [:])
        let app = process(pid: 90_001)
        engine.ingest([app], groups: [app], at: t0) { _ in nil }
        #expect(engine.footprintHistory(for: app, grouped: false).count == 1)
    }

    @Test func ownFootprintIsReal() {
        let bytes = BackgroundRelaunch.ownFootprint()
        #expect(bytes > 1 * MiB && bytes < 4 * GiB)
    }
}
