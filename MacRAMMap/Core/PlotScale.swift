//
//  PlotScale.swift
//  MacRAMMap
//
//  Round axis values for the charts (Views/Components/PlotView.swift).
//

import Foundation

enum PlotScale {
    /// The smallest of 1, 2, 2.5, 5 × 10ⁿ that is at least `raw`.
    static func niceStep(_ raw: Double) -> Double {
        guard raw > 0, raw.isFinite else { return 1 }
        let magnitude = pow(10, floor(log10(raw)))
        let normalized = raw / magnitude
        let nice = [1, 2, 2.5, 5, 10].first { $0 >= normalized - 1e-9 } ?? 10
        return nice * magnitude
    }

    /// 0, step, 2 × step … up to `top`: at most `count` steps.
    static func ticks(upTo top: Double, count: Int) -> [Double] {
        guard top > 0, top.isFinite, count > 0 else { return [0] }
        let step = niceStep(top / Double(count))
        // Multiplied, not added up, so 3 × 0.1 is as close to 0.3 as it gets.
        return (0...Int((top / step + 1e-9).rounded(.down))).map { Double($0) * step }
    }

    /// Decimals needed to write the multiples of `step` exactly (3 at most).
    static func decimals(for step: Double) -> Int {
        (0...3).first { digits in
            let scaled = step * pow(10, Double(digits))
            return abs(scaled - scaled.rounded()) < 1e-6
        } ?? 2
    }
}
