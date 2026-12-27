//
//  PlotScaleTests.swift
//  MacRAMMapTests
//
//  Axis values and points of the charts.
//

import Foundation
import Testing
@testable import MacRAMMapCore

@Suite("PlotScale")
struct PlotScaleTests {
    @Test func stepsAreRound() {
        #expect(PlotScale.niceStep(0.07) == 0.1)
        #expect(PlotScale.niceStep(1) == 1)
        #expect(PlotScale.niceStep(1.1) == 2)
        #expect(PlotScale.niceStep(2.2) == 2.5)
        #expect(PlotScale.niceStep(4.5) == 5)
        #expect(PlotScale.niceStep(6_000) == 10_000)
        #expect(PlotScale.niceStep(0) == 1)
        #expect(PlotScale.niceStep(.infinity) == 1)
    }

    @Test func ticksStayWithinTheAxis() {
        #expect(PlotScale.ticks(upTo: 18, count: 4) == [0, 5, 10, 15])
        #expect(PlotScale.ticks(upTo: 16, count: 4) == [0, 5, 10, 15])
        #expect(PlotScale.ticks(upTo: 8, count: 4) == [0, 2, 4, 6, 8])       // the top itself counts
        #expect(PlotScale.ticks(upTo: 0, count: 4) == [0])
        #expect(PlotScale.ticks(upTo: .nan, count: 4) == [0])
        for top in stride(from: 0.013, through: 90_000, by: 731.7) {
            let ticks = PlotScale.ticks(upTo: top, count: 4)
            #expect(ticks.count >= 2 && ticks.count <= 5)
            #expect(ticks.last! <= top * (1 + 1e-9))
        }
    }

    @Test func labelsShowTheStepExactly() {
        #expect(PlotScale.decimals(for: 5) == 0)
        #expect(PlotScale.decimals(for: 2.5) == 1)
        #expect(PlotScale.decimals(for: 0.25) == 2)
        #expect(PlotScale.decimals(for: 0.025) == 3)
    }
}
