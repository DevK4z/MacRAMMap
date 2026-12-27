//
//  MemoryPressureTab.swift
//  MacRAMMap
//
//  "Áp lực bộ nhớ" — the kernel's own verdict on whether RAM is short, plus
//  per-second paging / compression / swap activity and their history.
//

import SwiftUI

struct MemoryPressureTab: View {
    let viewModel: MemoryMonitorViewModel

    /// One line of the charts: a counter's rate over the live samples.
    private struct RateSeries {
        let name: String
        let color: Color
        let value: KeyPath<VMActivitySample, Double> & Sendable
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                status
                rates
                GPUMemoryCard(viewModel: viewModel)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 420), spacing: 16, alignment: .top)], spacing: 16) {
                    pagingChart
                    compressionChart
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 420), spacing: 16, alignment: .top)], spacing: 16) {
                    countersCard
                    eventsCard
                }
            }
            .page()
        }
        .background(Theme.page)
    }

    // MARK: - Status

    private var status: some View {
        // livePressureLevel, not the snapshot: it changes only when the level
        // does, so this tab is not redrawn by every 5-second snapshot.
        let level = viewModel.livePressureLevel
        let isLive = viewModel.pollingInterval != .manual

        return HStack(alignment: .bottom, spacing: 20) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 11) {
                    StatusIcon(level: level, size: 27)
                    Text(verbatim: String(localized: "Áp lực: \(level.label)"))
                        .font(.system(size: 32, weight: .bold))
                        .tracking(-0.3)
                        .accessibilityAddTraits(.isHeader)
                }
                Text(verbatim: level.explanation)
                    .font(.system(size: 15))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text("Cách đọc: nếu “Swap ra” và “Ghi trang ra đĩa” tăng liên tục, máy đang thiếu RAM thật sự.")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            if isLive {
                Button("Xoá lịch sử") { viewModel.clearActivityHistory() }
                    .themedButtonShape()
                    .controlSize(.large)
                    .fixedSize()
            } else {
                Button("Theo dõi trực tiếp") {
                    viewModel.pollingInterval = .twoSeconds
                    viewModel.refreshAll()
                }
                .buttonStyle(.borderedProminent)
                .themedButtonShape()
                .controlSize(.large)
                .fixedSize()
                .help("Tự làm mới mỗi 2 giây để vẽ biểu đồ hoạt động")
            }
        }
    }

    // MARK: - Rates

    /// One card with a figure per counter, in the colors of the charts below.
    private var rates: some View {
        let r = viewModel.rates
        let s = viewModel.snapshot
        let isLive = viewModel.pollingInterval != .manual
        return VStack(alignment: .leading, spacing: 16) {
            SectionHeader(
                title: String(localized: "Hoạt động bộ nhớ"),
                subtitle: isLive ? String(localized: "Số trang mỗi giây, đo mỗi \(viewModel.pollingInterval.title)")
                    : String(localized: "Số trang mỗi giây, giữa hai lần làm mới")
            )
            Grid(horizontalSpacing: 20, verticalSpacing: 16) {
                GridRow {
                    rate(String(localized: "Đọc trang từ đĩa"), rate: r.pageinsPerSecond, total: s?.pageins, color: MemoryColors.pageins,
                         help: String(localized: "Page-in: macOS đọc dữ liệu từ ổ đĩa vào RAM, ví dụ khi mở tệp hoặc ứng dụng."))
                    rate(String(localized: "Ghi trang ra đĩa"), rate: r.pageoutsPerSecond, total: s?.pageouts, color: MemoryColors.pageouts,
                         help: String(localized: "Page-out: macOS đẩy dữ liệu từ RAM ra ổ đĩa để lấy chỗ. Tăng liên tục là dấu hiệu thiếu RAM."))
                    rate(String(localized: "Nén trang"), rate: r.compressionsPerSecond, total: s?.compressions, color: MemoryColors.compress,
                         help: String(localized: "Số trang bộ nhớ được nén mỗi giây để tiết kiệm RAM."))
                    rate(String(localized: "Giải nén trang"), rate: r.decompressionsPerSecond, total: s?.decompressions, color: MemoryColors.decompress,
                         help: String(localized: "Số trang được giải nén khi ứng dụng cần dùng lại."))
                }
                GridRow {
                    rate(String(localized: "Swap vào"), rate: r.swapinsPerSecond, total: s?.swapins, color: MemoryColors.swapins,
                         help: String(localized: "Swap-in: dữ liệu được đọc lại từ tệp swap trên ổ đĩa."))
                    rate(String(localized: "Swap ra"), rate: r.swapoutsPerSecond, total: s?.swapouts, color: MemoryColors.swapouts,
                         help: String(localized: "Swap-out: dữ liệu bị ghi ra tệp swap. Đây là dấu hiệu rõ nhất của việc thiếu RAM."))
                    rate(String(localized: "Cấp phát trang mới"), rate: r.zeroFillsPerSecond, total: s?.zeroFills, color: MemoryColors.zeroFills,
                         help: String(localized: "Zero-fill: trang bộ nhớ mới, trống được cấp cho ứng dụng."))
                    rate(String(localized: "Lỗi trang"), rate: r.faultsPerSecond, total: s?.faults, color: .secondary,
                         help: String(localized: "Page fault: số lần ứng dụng truy cập một trang chưa sẵn trong bộ nhớ. Số lớn là bình thường."))
                }
            }
        }
        .card()
    }

    private func rate(_ title: String, rate: Double, total: UInt64?, color: Color, help: String) -> some View {
        let sinceBoot = total.map { String(localized: "Từ lúc khởi động: \(ByteFormatter.integer($0))") }
        return Figure(title: title, value: ByteFormatter.formatRate(rate),
                      help: [help, sinceBoot].compactMap(\.self).joined(separator: "\n"), color: color)
    }

    // MARK: - Charts

    private var pagingChart: some View {
        chartCard(title: String(localized: "Phân trang & swap"), series: [
            RateSeries(name: String(localized: "Đọc trang"), color: MemoryColors.pageins, value: \.pageinsPerSecond),
            RateSeries(name: String(localized: "Ghi trang"), color: MemoryColors.pageouts, value: \.pageoutsPerSecond),
            RateSeries(name: String(localized: "Swap vào"), color: MemoryColors.swapins, value: \.swapinsPerSecond),
            RateSeries(name: String(localized: "Swap ra"), color: MemoryColors.swapouts, value: \.swapoutsPerSecond),
        ])
    }

    private var compressionChart: some View {
        chartCard(title: String(localized: "Nén & cấp phát bộ nhớ"), series: [
            RateSeries(name: String(localized: "Nén"), color: MemoryColors.compress, value: \.compressionsPerSecond),
            RateSeries(name: String(localized: "Giải nén"), color: MemoryColors.decompress, value: \.decompressionsPerSecond),
            RateSeries(name: String(localized: "Cấp phát mới"), color: MemoryColors.zeroFills, value: \.zeroFillsPerSecond),
        ])
    }

    private func chartCard(title: String, series: [RateSeries]) -> some View {
        let samples = viewModel.activityHistory
        return VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: title, subtitle: String(localized: "Số trang mỗi giây"))

            if samples.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "waveform.path.ecg")
                        .font(.title)
                        .foregroundStyle(.quaternary)
                    Text("Bật theo dõi trực tiếp (hoặc làm mới hai lần) để vẽ biểu đồ")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 190)
            } else {
                plot(title: title, series: series, samples: samples)
                HStack(spacing: 14) {
                    ForEach(series, id: \.name) { line in PlotLegend(title: line.name, color: line.color) }
                }
            }
        }
        .card()
    }

    private func plot(title: String, series: [RateSeries], samples: [VMActivitySample]) -> some View {
        let start = samples.first?.timestamp ?? .now
        let domain = start...max(samples.last?.timestamp ?? start, start.addingTimeInterval(1))
        let peak = series.map { line in samples.map { $0[keyPath: line.value] }.max() ?? 0 }.max() ?? 0
        // Headroom so the peak never touches the top edge.
        let top = max(peak * 1.08, 4)
        return PlotView(
            title: title,
            lines: series.map { line in
                PlotLine(id: line.name, color: line.color, runs: [samples.map {
                    CGPoint(x: domain.position(of: $0.timestamp), y: $0[keyPath: line.value] / top)
                }])
            },
            xTicks: [0.02, 0.5, 0.98].map {
                PlotTick(position: $0, label: DisplayFormat.time(start.addingTimeInterval(
                    domain.upperBound.timeIntervalSince(start) * $0)))
            },
            yTicks: PlotScale.ticks(upTo: top, count: 4).map {
                PlotTick(position: $0 / top, label: ByteFormatter.integer(UInt64($0.rounded())))
            },
            height: 160
        )
    }

    // MARK: - Counters & Events

    private var countersCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: String(localized: "Bộ đếm từ lúc khởi động"))
            if let s = viewModel.snapshot {
                statRow(String(localized: "Lỗi trang"), ByteFormatter.integer(s.faults))
                statRow(String(localized: "Lỗi copy-on-write"), ByteFormatter.integer(s.cowFaults))
                statRow(String(localized: "Cấp phát trang mới"), ByteFormatter.integer(s.zeroFills))
                statRow(String(localized: "Đọc trang từ đĩa"), ByteFormatter.integer(s.pageins))
                statRow(String(localized: "Ghi trang ra đĩa"), ByteFormatter.integer(s.pageouts))
                statRow(String(localized: "Nén trang"), ByteFormatter.integer(s.compressions))
                statRow(String(localized: "Giải nén trang"), ByteFormatter.integer(s.decompressions))
                statRow(String(localized: "Swap vào / ra"), "\(ByteFormatter.integer(s.swapins)) / \(ByteFormatter.integer(s.swapouts))")
            } else {
                Text("Chưa có dữ liệu")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
        .card()
    }

    private var eventsCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: String(localized: "Lịch sử thay đổi áp lực"))
            if viewModel.pressureEvents.isEmpty {
                InlineEmptyState(
                    systemImage: "checkmark.circle",
                    title: String(localized: "Chưa có thay đổi nào"),
                    message: String(localized: "Mỗi khi macOS chuyển giữa Bình thường, Cảnh báo và Nghiêm trọng, thời điểm đó sẽ được ghi lại ở đây."),
                    tint: MemoryColors.good
                )
            } else {
                ForEach(viewModel.pressureEvents.prefix(8)) { evt in
                    HStack {
                        Image(systemName: evt.level.systemImage)
                            .foregroundStyle(evt.level.color)
                        Text(verbatim: evt.level.label)
                            .font(.caption.weight(.medium))
                        Spacer()
                        Text(verbatim: DisplayFormat.time(evt.timestamp))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Divider().opacity(0.3)
                }
            }
        }
        .card()
    }

    private func statRow(_ label: String, _ value: String) -> some View {
        HStack {
            Text(verbatim: label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Text(verbatim: value)
                .font(.system(size: 12).monospacedDigit())
        }
    }
}
