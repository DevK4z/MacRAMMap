//
//  MemoryPressureTab.swift
//  MacRAMMap
//
//  "Áp lực bộ nhớ" — the kernel's own verdict on whether RAM is short, plus
//  per-second paging / compression / swap activity and their history.
//

import SwiftUI
import Charts

struct MemoryPressureTab: View {
    let viewModel: MemoryMonitorViewModel

    private struct RatePoint: Identifiable {
        let id: Int64
        let timestamp: Date
        let series: String
        let value: Double

        init(timestamp: Date, seriesIndex: Int, series: String, value: Double) {
            // Deterministic ID lets Swift Charts diff marks in-place instead of
            // tearing down and reallocating the chart tree every poll.
            self.id = (Int64(timestamp.timeIntervalSinceReferenceDate * 1000) << 3) | Int64(seriesIndex & 7)
            self.timestamp = timestamp
            self.series = series
            self.value = value
        }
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
        let sRead = String(localized: "Đọc trang")
        let sWrite = String(localized: "Ghi trang")
        let sSwapIn = String(localized: "Swap vào")
        let sSwapOut = String(localized: "Swap ra")
        var points: [RatePoint] = []
        points.reserveCapacity(viewModel.activityHistory.count * 4)
        for sample in viewModel.activityHistory {
            points.append(RatePoint(timestamp: sample.timestamp, seriesIndex: 0, series: sRead, value: sample.pageinsPerSecond))
            points.append(RatePoint(timestamp: sample.timestamp, seriesIndex: 1, series: sWrite, value: sample.pageoutsPerSecond))
            points.append(RatePoint(timestamp: sample.timestamp, seriesIndex: 2, series: sSwapIn, value: sample.swapinsPerSecond))
            points.append(RatePoint(timestamp: sample.timestamp, seriesIndex: 3, series: sSwapOut, value: sample.swapoutsPerSecond))
        }
        return chartCard(
            title: String(localized: "Phân trang & swap"),
            points: points,
            colors: [
                sRead: MemoryColors.pageins,
                sWrite: MemoryColors.pageouts,
                sSwapIn: MemoryColors.swapins,
                sSwapOut: MemoryColors.swapouts,
            ]
        )
    }

    private var compressionChart: some View {
        let sComp = String(localized: "Nén")
        let sDecomp = String(localized: "Giải nén")
        let sZero = String(localized: "Cấp phát mới")
        var points: [RatePoint] = []
        points.reserveCapacity(viewModel.activityHistory.count * 3)
        for sample in viewModel.activityHistory {
            points.append(RatePoint(timestamp: sample.timestamp, seriesIndex: 4, series: sComp, value: sample.compressionsPerSecond))
            points.append(RatePoint(timestamp: sample.timestamp, seriesIndex: 5, series: sDecomp, value: sample.decompressionsPerSecond))
            points.append(RatePoint(timestamp: sample.timestamp, seriesIndex: 6, series: sZero, value: sample.zeroFillsPerSecond))
        }
        return chartCard(
            title: String(localized: "Nén & cấp phát bộ nhớ"),
            points: points,
            colors: [
                sComp: MemoryColors.compress,
                sDecomp: MemoryColors.decompress,
                sZero: MemoryColors.zeroFills,
            ]
        )
    }

    private func chartCard(title: String, points: [RatePoint], colors: KeyValuePairs<String, Color>) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: title, subtitle: String(localized: "Số trang mỗi giây"))

            if points.isEmpty {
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
                Chart(points) { pt in
                    LineMark(
                        x: .value(String(localized: "Thời gian"), pt.timestamp),
                        y: .value(String(localized: "Trang/giây"), pt.value)
                    )
                    .foregroundStyle(by: .value(String(localized: "Loại"), pt.series))
                    .interpolationMethod(.monotone)
                }
                .chartForegroundStyleScale(colors)
                .chartLegend(position: .bottom, alignment: .leading)
                .frame(height: 190)
            }
        }
        .card()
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
