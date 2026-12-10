//
//  Fixtures.swift
//  MacRAMMapTests
//
//  Small factories for the value types the tests feed to the logic.
//

import Foundation
@testable import MacRAMMapCore

let MiB: UInt64 = 1_048_576
let GiB: UInt64 = 1_073_741_824

/// The decimal separator ByteFormatter uses (Vietnamese "," or English ".").
var decimalSeparator: String { ByteFormatter.locale.decimalSeparator ?? "." }

/// "12.7" in English, "12,7" in Vietnamese.
func localized(_ number: String) -> String {
    number.replacingOccurrences(of: ".", with: decimalSeparator)
}

func process(
    pid: Int32,
    name: String = "proc",
    footprint: UInt64 = 100 * MiB,
    bundle: String? = nil,
    exe: String? = nil,
    user: String = "tester",
    cpuTime: UInt64 = 0,
    cpuPercent: Double = 0
) -> ProcessMemoryInfo {
    ProcessMemoryInfo(
        pid: pid,
        name: name,
        user: user,
        physicalFootprint: footprint,
        residentSize: footprint,
        compressedSize: 0,
        wiredSize: 0,
        privateSize: 0,
        sharedSize: 0,
        purgeableSize: 0,
        isRestricted: true,
        appBundlePath: bundle,
        appName: bundle.map { (($0 as NSString).lastPathComponent as NSString).deletingPathExtension },
        cpuTimeNanos: cpuTime,
        cpuPercent: cpuPercent,
        executablePath: exe ?? bundle.map { "\($0)/Contents/MacOS/\(name)" } ?? "/usr/bin/\(name)"
    )
}

func snapshot(
    at time: Date = Date(timeIntervalSince1970: 1_800_000_000),
    total: UInt64 = 16 * GiB,
    app: UInt64 = 6 * GiB,
    wired: UInt64 = 2 * GiB,
    compressed: UInt64 = 1 * GiB,
    free: UInt64 = 1 * GiB,
    cached: UInt64 = 3 * GiB,
    swap: UInt64 = 0,
    pressure: MemoryPressureLevel = .normal
) -> SystemMemorySnapshot {
    SystemMemorySnapshot(
        id: UUID(),
        timestamp: time,
        totalPhysicalMemory: total,
        pageSize: 16_384,
        wiredBytes: wired,
        activeBytes: app,
        inactiveBytes: cached,
        freeBytes: free,
        compressorBytes: compressed,
        speculativeBytes: 0,
        purgeableBytes: 0,
        externalBytes: cached,
        internalBytes: app,
        throttledBytes: 0,
        totalUncompressedInCompressor: compressed * 3,
        compressionRatio: 3,
        swapTotal: swap,
        swapUsed: swap,
        swapFree: 0,
        pageins: 0, pageouts: 0, compressions: 0, decompressions: 0,
        swapins: 0, swapouts: 0, zeroFills: 0, faults: 0, cowFaults: 0,
        pressureLevel: pressure
    )
}

func historySample(
    at time: Date,
    used: UInt64 = 8 * GiB,
    swap: UInt64 = 0,
    pressure: MemoryPressureLevel = .normal,
    cpu: Double = 0.2
) -> HistorySample {
    HistorySample(
        time: time, usedBytes: used, appBytes: used / 2, wiredBytes: used / 4,
        compressedBytes: used / 4, cachedBytes: 2 * GiB, swapBytes: swap,
        pressure: pressure.rawValue, cpuLoad: cpu
    )
}

/// One sample a minute from `start`.
func minuteSamples(_ count: Int, from start: Date, pressure: (Int) -> MemoryPressureLevel = { _ in .normal }) -> [HistorySample] {
    (0..<count).map { historySample(at: start.addingTimeInterval(Double($0) * 60), pressure: pressure($0)) }
}
