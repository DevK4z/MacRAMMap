//
//  PlotView.swift
//  MacRAMMap
//
//  The charts: lines with an optional fill, grid lines and labels.
//
//  Made of plain shapes, which Core Animation draws outside this process.
//  Canvas and Swift Charts draw through the GPU inside it: two Canvases on
//  Tổng quan kept ~18 MB, and took ~90 MB more for a second each time the
//  figures changed. A shape is also only drawn again when its values change.
//

import SwiftUI

/// One line of a chart. Points are 0…1 both ways, y counted from the bottom.
struct PlotLine: Identifiable {
    let id: String
    let color: Color
    /// Stretches without a gap (sleep, app not running): nothing is drawn
    /// from one to the next.
    let runs: [[CGPoint]]
    var fillOpacity = 0.0
    var width: CGFloat = 2
}

/// A stretch of time to point out behind the lines, 0…1 of the width.
struct PlotBand: Identifiable {
    let id: Int
    let start: Double
    let end: Double
    let color: Color
}

/// A grid line with its label, at 0…1 of the axis.
struct PlotTick: Identifiable {
    var id: Double { position }
    let position: Double
    let label: String
}

struct PlotView: View {
    let title: String
    let lines: [PlotLine]
    var bands: [PlotBand] = []
    let xTicks: [PlotTick]
    let yTicks: [PlotTick]
    let height: CGFloat
    /// Room for the labels on the right. Set it for charts above each other,
    /// so their time axes line up.
    var labelWidth: CGFloat?

    var body: some View {
        HStack(alignment: .top, spacing: 7) {
            VStack(spacing: 4) {
                ZStack {
                    PlotGrid(columns: xTicks.map(\.position), rows: yTicks.map(\.position))
                        .stroke(Theme.hairline, lineWidth: 1)
                    ForEach(bands) { band in
                        PlotSpan(start: band.start, end: band.end).fill(band.color)
                    }
                    ForEach(lines) { line in PlotLineView(line: line) }
                }
                .frame(height: height)
                PlotLabelRow {
                    ForEach(xTicks) { tick in
                        Text(verbatim: tick.label).layoutValue(key: PlotPosition.self, value: tick.position)
                    }
                }
            }
            ZStack(alignment: .topLeading) {
                ForEach(yTicks) { tick in
                    Text(verbatim: tick.label)
                        .fixedSize()
                        .frame(height: 14)
                        .offset(y: (1 - tick.position) * height - 7)
                }
            }
            .frame(width: labelWidth, alignment: .leading)
        }
        .font(.system(size: 11).monospacedDigit())
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: title))
    }
}

struct PlotLineView: View {
    let line: PlotLine

    var body: some View {
        if line.fillOpacity > 0 {
            PlotPath(runs: line.runs, isArea: true).fill(line.color.opacity(line.fillOpacity))
        }
        PlotPath(runs: line.runs, isArea: false)
            .stroke(line.color, style: StrokeStyle(lineWidth: line.width, lineCap: .round, lineJoin: .round))
    }
}

struct PlotLegend: View {
    let title: String
    let color: Color

    var body: some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 2.5).fill(color).frame(width: 9, height: 9)
            Text(verbatim: title).font(.caption2).foregroundStyle(.secondary)
        }
    }
}

// MARK: - Shapes

/// The line itself, or the area between it and the bottom edge.
struct PlotPath: Shape {
    let runs: [[CGPoint]]
    let isArea: Bool

    func path(in rect: CGRect) -> Path {
        var path = Path()
        for run in runs {
            guard let first = run.first, let last = run.last else { continue }
            func place(_ point: CGPoint) -> CGPoint {
                CGPoint(x: rect.minX + point.x * rect.width, y: rect.maxY - point.y * rect.height)
            }
            if run.count == 1 {
                // A lone sample: a dot (a line of no length with round ends).
                guard !isArea else { continue }
                path.move(to: place(first))
                path.addLine(to: place(first))
                continue
            }
            path.addLines(run.map(place))
            if isArea {
                path.addLine(to: CGPoint(x: place(last).x, y: rect.maxY))
                path.addLine(to: CGPoint(x: place(first).x, y: rect.maxY))
                path.closeSubpath()
            }
        }
        return path
    }
}

struct PlotGrid: Shape {
    var columns: [Double] = []
    let rows: [Double]

    func path(in rect: CGRect) -> Path {
        var path = Path()
        for column in columns {
            let x = rect.minX + column * rect.width
            path.move(to: CGPoint(x: x, y: rect.minY))
            path.addLine(to: CGPoint(x: x, y: rect.maxY))
        }
        for row in rows {
            let y = rect.maxY - row * rect.height
            path.move(to: CGPoint(x: rect.minX, y: y))
            path.addLine(to: CGPoint(x: rect.maxX, y: y))
        }
        return path
    }
}

private struct PlotSpan: Shape {
    let start: Double
    let end: Double

    func path(in rect: CGRect) -> Path {
        let left = max(start, 0), right = min(end, 1)
        guard right > left else { return Path() }
        return Path(CGRect(x: rect.minX + left * rect.width, y: rect.minY,
                           width: (right - left) * rect.width, height: rect.height))
    }
}

// MARK: - Labels

struct PlotPosition: LayoutValueKey {
    static let defaultValue = 0.0
}

/// Labels centred on their `PlotPosition`, moved in where one would stick out.
struct PlotLabelRow: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        CGSize(width: proposal.replacingUnspecifiedDimensions().width,
               height: subviews.map { $0.sizeThatFits(.unspecified).height }.max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for subview in subviews {
            let width = subview.sizeThatFits(.unspecified).width
            let centre = bounds.width * subview[PlotPosition.self]
            let x = min(max(centre - width / 2, 0), max(bounds.width - width, 0))
            subview.place(at: CGPoint(x: bounds.minX + x, y: bounds.minY), anchor: .topLeading, proposal: .unspecified)
        }
    }
}

// MARK: - Points over Time

extension ClosedRange where Bound == Date {
    /// Where `time` falls in the range: 0 at its start, 1 at its end.
    func position(of time: Date) -> Double {
        time.timeIntervalSince(lowerBound) / Swift.max(upperBound.timeIntervalSince(lowerBound), 1)
    }
}

extension [HistoryBin] {
    /// The slots as chart points, one run per stretch without a gap. `value`
    /// is 0…1 of the height, nil for a slot to leave out.
    func plotRuns(in domain: ClosedRange<Date>, value: (HistoryBin) -> Double?) -> [[CGPoint]] {
        var runs: [[CGPoint]] = []
        var segment: Int?
        for bin in self {
            guard let y = value(bin) else { continue }
            if bin.segment != segment {
                segment = bin.segment
                runs.append([])
            }
            runs[runs.count - 1].append(CGPoint(x: domain.position(of: bin.middle),
                                                y: Swift.min(Swift.max(y, 0), 1)))
        }
        return runs
    }
}
