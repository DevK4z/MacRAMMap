//
//  PerformanceCheckerTests.swift
//  MacRAMMapTests
//

import Foundation
import Testing
@testable import MacRAMMapCore

private func inputs(
    pressure: MemoryPressureLevel = .normal,
    thermal: ProcessInfo.ThermalState = .nominal,
    swapGrowth: UInt64 = 0
) -> PerformanceInputs {
    PerformanceInputs(
        snapshot: snapshot(pressure: pressure), pressure: pressure, cpuLoad: nil, activeCPUs: 8,
        hogs: [], leaks: [], suggestions: [], thermalState: thermal, isLowPowerMode: false,
        disk: nil, bootTime: nil, swapGrowth: swapGrowth
    )
}

private func check(_ id: String, in checks: [PerformanceCheck]) -> PerformanceCheck? {
    checks.first { $0.id == id }
}

@Suite("PerformanceChecker")
struct PerformanceCheckerTests {
    @Test func criticalPressureComesFirst() {
        let checks = PerformanceChecker.evaluate(inputs(pressure: .critical))
        #expect(checks.first?.id == "memory")
        #expect(checks.first?.level == .critical)
    }

    @Test func normalPressureIsGood() {
        let checks = PerformanceChecker.evaluate(inputs())
        #expect(check("memory", in: checks)?.level == .good)
    }

    @Test func problemsAreSortedFirst() {
        let checks = PerformanceChecker.evaluate(inputs(pressure: .warning, thermal: .serious))
        let levels = checks.map(\.level.rawValue)
        #expect(levels == levels.sorted(by: >))
    }

    @Test func fastSwapGrowthIsAWarning() {
        let checks = PerformanceChecker.evaluate(inputs(swapGrowth: 2 * GiB))
        #expect(check("swap", in: checks)?.level == .warning)
        #expect(check("swap", in: checks)?.action == .showApps)
    }

    @Test(arguments: [
        (ProcessInfo.ThermalState.nominal, CheckLevel.good),
        (.fair, .info),
        (.serious, .warning),
        (.critical, .critical),
    ])
    func thermalLevels(state: ProcessInfo.ThermalState, level: CheckLevel) {
        #expect(check("thermal", in: PerformanceChecker.evaluate(inputs(thermal: state)))?.level == level)
    }

    @Test func idsAreUnique() {
        let ids = PerformanceChecker.evaluate(inputs()).map(\.id)
        #expect(Set(ids).count == ids.count)
    }
}
