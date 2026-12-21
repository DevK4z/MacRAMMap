//
//  ProcessCollectorTests.swift
//  MacRAMMapTests
//

import Foundation
import Testing
@testable import MacRAMMapCore

@Suite("ProcessMemoryCollector")
struct ProcessCollectorTests {
    private var timebase: (numer: UInt64, denom: UInt64) {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return (UInt64(info.numer), UInt64(info.denom))
    }

    @Test func ticksToNanosMatchesTheTimebase() {
        let (numer, denom) = timebase
        #expect(ProcessMemoryCollector.machTicksToNanos(0) == 0)
        #expect(ProcessMemoryCollector.machTicksToNanos(3_000_000) == 3_000_000 * numer / denom)
    }

    @Test func largeTickCountsDoNotWrapAround() {
        // 2⁵⁸ ticks × 125 / 3 overflows 64 bits in the multiplication but
        // not in the result (Apple silicon); a plain multiply used to wrap.
        let (numer, denom) = timebase
        let ticks: UInt64 = 1 << 58
        let expected = Double(ticks) * Double(numer) / Double(denom)
        let nanos = ProcessMemoryCollector.machTicksToNanos(ticks)
        #expect(abs(Double(nanos) - expected) / expected < 1e-9)
    }

    @Test func resultsTooBigForUInt64Saturate() {
        let (numer, denom) = timebase
        guard numer > denom else { return }   // Intel: 1/1, nothing can overflow
        #expect(ProcessMemoryCollector.machTicksToNanos(.max) == .max)
    }

    @Test func userNames() {
        #expect(ProcessMemoryCollector.lookupUserName(uid: getuid()) == NSUserName())
        #expect(ProcessMemoryCollector.lookupUserName(uid: 0) == "root")
        #expect(ProcessMemoryCollector.lookupUserName(uid: 3_999_999_999) == "3999999999")
    }

    @Test func helpersAreGroupedUnderTheirApp() {
        let app = "/Applications/Browser.app"
        let rows = ProcessMemoryCollector.groupByApp([
            process(pid: 20, name: "Browser Helper", footprint: 300 * MiB, bundle: app,
                    exe: "\(app)/Contents/Frameworks/Helper.app/Contents/MacOS/Browser Helper", cpuPercent: 5),
            process(pid: 10, name: "Browser", footprint: 200 * MiB, bundle: app, cpuPercent: 1),
            process(pid: 30, name: "node", footprint: 50 * MiB),
            process(pid: 31, name: "node", footprint: 70 * MiB),
            process(pid: 40, name: "launchd", footprint: 10 * MiB, exe: "/sbin/launchd"),
        ])
        let browser = rows.first { $0.appBundlePath == app }
        #expect(browser?.pid == 10)                         // the app's own binary leads
        #expect(browser?.memberPIDs == [10, 20])
        #expect(browser?.physicalFootprint == 500 * MiB)
        #expect(browser?.cpuPercent == 6)
        #expect(browser?.displayName == "Browser")
        let node = rows.first { $0.name == "node" }
        #expect(node?.memberCount == 2)
        #expect(node?.physicalFootprint == 120 * MiB)
        #expect(rows.count == 3)
    }

    @Test func collectInfoForCurrentProcessSucceeds() throws {
        let ownPID = getpid()
        let info = try #require(ProcessMemoryCollector.collectInfo(for: ownPID))
        #expect(info.pid == ownPID)
        #expect(!info.name.isEmpty)
        #expect(info.user == NSUserName())
        #expect(!info.isRestricted)
        #expect(info.physicalFootprint > 0)
        #expect(info.executablePath != nil)
    }

    @Test func collectAllCountedPreservesMetadataAcrossCachedWalks() throws {
        let ownPID = getpid()
        let first = ProcessMemoryCollector.collectAllCounted()
        let second = ProcessMemoryCollector.collectAllCounted()
        let p1 = try #require(first.processes.first { $0.pid == ownPID })
        let p2 = try #require(second.processes.first { $0.pid == ownPID })
        #expect(p1.name == p2.name)
        #expect(p1.user == p2.user)
        #expect(p1.executablePath == p2.executablePath)
        #expect(p1.appBundlePath == p2.appBundlePath)
    }
}
