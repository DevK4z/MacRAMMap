//
//  HistoryStrip.swift
//  MacRAMMap
//
//  RAM in use over the last 24 hours as one small area chart, on Tổng quan.
//  The detailed charts are on Hiệu năng.
//

import SwiftUI

struct HistoryStrip: View {
    let viewModel: MemoryMonitorViewModel
    /// Position of the pointer over the chart, 0…1 of its width.
    @State private var pointer: Double?

    private let height: CGFloat = 90

    var body: some View {
        // Redrawn once a minute, when a new sample arrives.
        let (_, bins, domain) = viewModel.historyView(.day)
        let total = viewModel.totalPhysicalMemory
        let pointed = pointer.flatMap { Self.bin(at: $0, in: bins, domain: domain) }

        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("24 giờ qua")
                    .font(.system(size: 13, weight: .semibold))
                Text(verbatim: caption(bins, pointed: pointed))
                    .font(.system(size: 13).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            HStack(alignment: .top, spacing: 8) {
                VStack(spacing: 5) {
                    chart(bins, domain: domain, total: total, pointed: pointed)
                    timeLabels(domain)
                }
                valueLabels(total)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: String(localized: "24 giờ qua")))
        .accessibilityValue(Text(verbatim: caption(bins, pointed: nil)))
    }

    private func caption(_ bins: [HistoryBin], pointed: HistoryBin?) -> String {
        if let pointed {
            return String(localized: "\(ByteFormatter.format(pointed.usedBytes)) lúc \(DisplayFormat.hourMinute(pointed.middle))")
        }
        guard bins.count >= 2, let peak = bins.max(by: { $0.usedBytes < $1.usedBytes }) else {
            return String(localized: "Đang ghi lại, mỗi phút một điểm.")
        }
        return String(localized: "RAM đang dùng, cao nhất \(ByteFormatter.format(peak.usedBytes)) lúc \(DisplayFormat.hourMinute(peak.middle))")
    }

    // MARK: Chart

    private func chart(_ bins: [HistoryBin], domain: ClosedRange<Date>, total: UInt64, pointed: HistoryBin?) -> some View {
        func level(_ bin: HistoryBin) -> Double { min(Double(bin.usedBytes) / Double(max(total, 1)), 1) }

        return GeometryReader { geo in
            ZStack {
                PlotGrid(rows: [0, 0.5, 1]).stroke(Theme.hairline, lineWidth: 1)
                PlotLineView(line: PlotLine(id: "ram", color: MemoryColors.appMemory,
                                            runs: bins.plotRuns(in: domain, value: level), fillOpacity: 0.16))
                if let pointed {
                    let x = domain.position(of: pointed.middle) * geo.size.width
                    Rectangle()
                        .fill(Color.primary.opacity(0.35))
                        .frame(width: 1)
                        .position(x: x, y: geo.size.height / 2)
                    Circle()
                        .fill(MemoryColors.appMemory)
                        .frame(width: 8, height: 8)
                        .background(Circle().fill(Theme.page).padding(-2))
                        .position(x: x, y: (1 - level(pointed)) * geo.size.height)
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let location): pointer = location.x / max(geo.size.width, 1)
                case .ended: pointer = nil
                }
            }
        }
        .frame(height: height)
    }

    private func timeLabels(_ domain: ClosedRange<Date>) -> some View {
        HStack(spacing: 0) {
            ForEach(0..<4, id: \.self) { step in
                Text(verbatim: DisplayFormat.hourMinute(domain.lowerBound.addingTimeInterval(Double(step) * 6 * 3_600)))
                Spacer(minLength: 0)
            }
            Text("Bây giờ")
        }
        .font(.system(size: 11).monospacedDigit())
        .foregroundStyle(.secondary)
    }

    private func valueLabels(_ total: UInt64) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: ByteFormatter.format(total, style: .gib))
            Spacer(minLength: 0)
            Text(verbatim: ByteFormatter.format(total / 2, style: .gib))
            Spacer(minLength: 0)
            Text(verbatim: "0")
        }
        .font(.system(size: 11).monospacedDigit())
        .foregroundStyle(.secondary)
        .frame(height: height + 6)
        .offset(y: -3)
        .fixedSize(horizontal: true, vertical: false)
    }

    /// The slot nearest to the pointer, within a quarter of an hour.
    private static func bin(at fraction: Double, in bins: [HistoryBin], domain: ClosedRange<Date>) -> HistoryBin? {
        let time = domain.lowerBound.addingTimeInterval(domain.upperBound.timeIntervalSince(domain.lowerBound) * fraction)
        let nearest = bins.min { abs($0.middle.timeIntervalSince(time)) < abs($1.middle.timeIntervalSince(time)) }
        return nearest.flatMap { abs($0.middle.timeIntervalSince(time)) < 15 * 60 ? $0 : nil }
    }
}
