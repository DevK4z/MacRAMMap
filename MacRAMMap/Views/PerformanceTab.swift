//
//  PerformanceTab.swift
//  MacRAMMap
//
//  "Hiệu năng" — why the Mac may feel slow and what to do about it:
//    1. Kiểm tra nhanh: RAM, CPU, swap, heat, leaks, Low Power Mode, disk
//    2. CPU now, and the apps using the most of it
//    3. The last hours or days of RAM, swap, pressure and CPU, with a verdict
//
//  Every card is its own view reading only its own data, like Overview.
//

import SwiftUI
import Charts
import AppKit

struct PerformanceTab: View {
    let viewModel: MemoryMonitorViewModel
    var onShowApps: () -> Void = {}

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                PerformanceChecksCard(viewModel: viewModel, onShowApps: onShowApps)

                WeightedRow(weights: [1, 1.2]) {
                    CPUStatusCard(viewModel: viewModel)
                    TopCPUAppsCard(viewModel: viewModel)
                }

                HistoryCard(viewModel: viewModel)
            }
            .page()
        }
        .background(Theme.page)
        .onAppear { viewModel.isPerformanceTabVisible = true }
        .onDisappear { viewModel.isPerformanceTabVisible = false }
    }
}

// MARK: - Checks

private struct PerformanceChecksCard: View {
    let viewModel: MemoryMonitorViewModel
    let onShowApps: () -> Void

    var body: some View {
        let checks = viewModel.performanceChecks()
        let problems = checks.filter { $0.level >= .warning }.count
        let notes = checks.filter { $0.level == .info }.count

        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(
                title: String(localized: "Kiểm tra nhanh"),
                subtitle: String(localized: "Những thứ thường làm Mac chậm, kiểm tra trên số liệu thật")
            ) {
                summaryPill(problems: problems, notes: notes)
            }

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12, alignment: .top),
                                GridItem(.flexible(), spacing: 12, alignment: .top)],
                      alignment: .leading, spacing: 12) {
                ForEach(checks) { check in
                    CheckTile(check: check, viewModel: viewModel, onShowApps: onShowApps)
                }
            }
        }
        .card()
    }

    @ViewBuilder
    private func summaryPill(problems: Int, notes: Int) -> some View {
        if problems > 0 {
            StatusPill(text: String(localized: "\(problems) vấn đề làm chậm máy"), systemImage: "exclamationmark.triangle.fill", color: .orange)
        } else if notes > 0 {
            StatusPill(text: String(localized: "Ổn, \(notes) điểm cần lưu ý"), systemImage: "info.circle.fill", color: .blue)
        } else {
            StatusPill(text: String(localized: "Mọi thứ đều ổn"), systemImage: "checkmark.circle.fill", color: MemoryColors.good)
        }
    }
}

private struct CheckTile: View {
    let check: PerformanceCheck
    let viewModel: MemoryMonitorViewModel
    let onShowApps: () -> Void

    var body: some View {
        let color = check.level.color
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: check.systemImage)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(color)
                .frame(width: 30, height: 30)
                .background(color.opacity(0.13), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(verbatim: check.title)
                        .font(.subheadline.weight(.semibold))
                    Spacer(minLength: 4)
                    Text(verbatim: check.status)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(color)
                        .lineLimit(1)
                }
                Text(verbatim: check.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    // Inside the page's ScrollView, so growing is safe here.
                    .fixedSize(horizontal: false, vertical: true)
                if let action = check.action, let title = check.actionTitle {
                    actionButton(action, title: title)
                        .padding(.top, 2)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(check.level >= .warning ? color.opacity(0.09) : Color.primary.opacity(0.04), in: Theme.innerShape)
    }

    @ViewBuilder
    private func actionButton(_ action: PerformanceAction, title: String) -> some View {
        switch action {
        case .quit(let app):
            if let blocked = viewModel.terminationBlockReason(for: app) {
                Label("Không thoát được từ đây", systemImage: "lock.fill")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .help(blocked)
            } else {
                Button(title) { viewModel.terminateProcess(app, force: false) }
                    .controlSize(.small)
                    .help("Thoát \(app.displayName) bình thường. Ứng dụng có thể hỏi lưu tệp trước.")
            }
        case .showApps:
            Button(title, action: onShowApps).controlSize(.small)
        case .openStorageSettings:
            Button(title) { Self.openSettings("com.apple.settings.Storage") }.controlSize(.small)
        case .openBatterySettings:
            Button(title) { Self.openSettings("com.apple.Battery-Settings.extension") }.controlSize(.small)
        }
    }

    private static func openSettings(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:\(pane)") {
            NSWorkspace.shared.open(url)
        }
    }
}

extension CheckLevel {
    var color: Color {
        switch self {
        case .good:     MemoryColors.good
        case .info:     .blue
        case .warning:  .orange
        case .critical: .red
        }
    }
}

// MARK: - CPU Now

private struct CPUStatusCard: View {
    let viewModel: MemoryMonitorViewModel

    var body: some View {
        let load = viewModel.liveCPULoad
        let total = load?.total ?? 0
        let color: Color = total >= 0.85 ? .orange : (total >= 0.6 ? .yellow : MemoryColors.cpu)

        VStack(alignment: .leading, spacing: 14) {
            SectionHeader(title: "CPU", subtitle: String(localized: "\(viewModel.activeCPUs) nhân · 100% = mọi nhân đều bận"))

            HStack(spacing: 22) {
                RingGauge(fraction: total, color: color, lineWidth: 12) {
                    VStack(spacing: 0) {
                        Text(verbatim: load.map { "\(Int(($0.total * 100).rounded()))%" } ?? "…")
                            .font(.system(size: 26, weight: .bold, design: .rounded).monospacedDigit())
                        Text("đang dùng")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(width: 112, height: 112)
                .help("Phần công suất CPU cả máy đang dùng, đo giữa hai lần cập nhật")

                VStack(alignment: .leading, spacing: 7) {
                    shareRow(String(localized: "Ứng dụng"), value: load?.user, color: MemoryColors.cpu,
                             help: String(localized: "Thời gian CPU chạy mã của ứng dụng (user)."))
                    shareRow(String(localized: "Hệ thống"), value: load?.system, color: MemoryColors.cpuSystem,
                             help: String(localized: "Thời gian CPU chạy nhân macOS và driver (kernel)."))
                    shareRow(String(localized: "Rảnh"), value: load?.idle, color: Color.primary.opacity(0.15),
                             help: String(localized: "Công suất chưa dùng tới."))
                    Divider().padding(.vertical, 2)
                    thermalRow
                    powerRow
                }
            }
        }
        .card(fillHeight: true)
    }

    private func shareRow(_ title: String, value: Double?, color: Color, help: String) -> some View {
        HStack(spacing: 7) {
            RoundedRectangle(cornerRadius: 2.5).fill(color).frame(width: 9, height: 9)
            Text(verbatim: title).font(.caption).foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Text(verbatim: value.map { ByteFormatter.formatPercent($0 * 100) } ?? "—")
                .font(.caption.weight(.semibold).monospacedDigit())
        }
        .help(help)
    }

    private var thermalRow: some View {
        let state = viewModel.thermalState
        let (text, color): (String, Color) = switch state {
        case .critical: (String(localized: "Rất nóng: đang giảm tốc mạnh"), .red)
        case .serious:  (String(localized: "Nóng: đang giảm tốc"), .orange)
        case .fair:     (String(localized: "Hơi ấm"), .yellow)
        default:        (String(localized: "Nhiệt độ bình thường"), MemoryColors.good)
        }
        return Label(text, systemImage: "thermometer.medium")
            .font(.caption)
            .foregroundStyle(color)
            .help("Khi máy nóng, macOS giảm tốc CPU để hạ nhiệt, nên máy chậm hơn.")
    }

    private var powerRow: some View {
        let low = viewModel.isLowPowerMode
        return Label(low ? String(localized: "Đang tiết kiệm pin (chậm hơn)") : String(localized: "Hiệu năng đầy đủ"),
                     systemImage: low ? "battery.25percent" : "bolt.fill")
            .font(.caption)
            .foregroundStyle(low ? .blue : .secondary)
            .help("Chế độ nguồn điện thấp giảm tốc độ máy để tiết kiệm pin.")
    }
}

// MARK: - Top CPU Apps

private struct TopCPUAppsCard: View {
    let viewModel: MemoryMonitorViewModel

    var body: some View {
        let apps = viewModel.topCPUApps
        let hogs = Set(viewModel.cpuHogs.map(\.id))
        let maxPercent = max(apps.first?.cpuPercent ?? 1, 1)

        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: String(localized: "Dùng nhiều CPU nhất"), subtitle: String(localized: "100% = một nhân chạy hết công suất"))

            if viewModel.topApps.isEmpty {
                InlineEmptyState(systemImage: "hourglass", title: String(localized: "Đang đo mức dùng CPU…"),
                                 message: String(localized: "Cần hai lần đọc danh sách tiến trình, khoảng 10 giây."))
            } else if apps.isEmpty {
                InlineEmptyState(systemImage: "leaf.fill", title: String(localized: "Máy đang rảnh"),
                                 message: String(localized: "Không có ứng dụng nào dùng CPU đáng kể."), tint: MemoryColors.good)
            } else {
                VStack(spacing: 3) {
                    ForEach(apps) { app in
                        row(app, maxPercent: maxPercent, isHog: hogs.contains(app.pid))
                    }
                }
            }
        }
        .card(fillHeight: true)
    }

    private func row(_ app: ProcessMemoryInfo, maxPercent: Double, isHog: Bool) -> some View {
        HStack(spacing: 10) {
            AppIconView(process: app, size: 20)
            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: app.displayName)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                if isHog {
                    Text("ngốn CPU liên tục")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.attention)
                        .lineLimit(1)
                }
            }
            .frame(width: 132, alignment: .leading)
            GeometryReader { geo in
                UsageBar(color: MemoryColors.cpu)
                    .frame(width: max(3, geo.size.width * min(1, app.cpuPercent / maxPercent)))
            }
            .frame(height: 8)
            .accessibilityHidden(true)
            Text(verbatim: ByteFormatter.formatPercent(app.cpuPercent))
                .font(.system(size: 13).monospacedDigit())
                .frame(width: 62, alignment: .trailing)
            QuitRowButton(viewModel: viewModel, app: app)
        }
        .frame(minHeight: 32)
    }
}

// MARK: - History

private struct HistoryCard: View {
    let viewModel: MemoryMonitorViewModel
    @AppStorage(HistoryRange.defaultsKey) private var range: HistoryRange = .day

    var body: some View {
        // Changes once a minute (one sample a minute), so this card is
        // redrawn once a minute, not with every snapshot.
        let (summary, bins, domain) = viewModel.historyView(range)

        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                SectionHeader(
                    title: String(localized: "\(range.title) qua"),
                    subtitle: String(localized: "Ghi mỗi phút, cả khi cửa sổ đóng. Không ghi khi máy ngủ hoặc MacRAMMap không chạy.")
                )
                Spacer(minLength: 12)
                Picker("Khung thời gian", selection: $range) {
                    ForEach(HistoryRange.allCases) { option in
                        Text(verbatim: option.title).tag(option)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .help("Khung thời gian của biểu đồ và các số liệu bên dưới")
            }

            verdict(summary)

            if summary.coverage > 0 {
                HStack(alignment: .top, spacing: 16) {
                    figure(String(localized: "RAM dùng cao nhất"), ByteFormatter.format(summary.peakUsed))
                    figure(String(localized: "RAM dùng trung bình"), ByteFormatter.format(summary.averageUsed))
                    figure(String(localized: "Swap cao nhất"), ByteFormatter.format(summary.peakSwap))
                    figure(String(localized: "Lúc thiếu RAM"), summary.pressuredTime < 60 ? String(localized: "Không có")
                         : MemoryInsightsEngine.formatDuration(summary.pressuredTime))
                    figure(String(localized: "CPU trung bình"), summary.averageCPU.map { ByteFormatter.formatPercent($0 * 100) } ?? "—")
                }

                ramChart(bins, domain: domain)
                cpuChart(bins, domain: domain)
            }
        }
        .card()
    }

    private func verdict(_ summary: HistorySummary) -> some View {
        let recorded = MemoryInsightsEngine.formatDuration(summary.coverage)
        let (icon, color, title, message): (String, Color, String, String) = switch summary.verdict {
        case .collecting:
            ("hourglass", .secondary, String(localized: "Đang thu thập dữ liệu"),
             summary.coverage < 60
                ? String(localized: "Cần khoảng 30 phút dữ liệu để đánh giá máy có đủ RAM không.")
                : String(localized: "Đã ghi \(recorded). Cần khoảng 30 phút để đánh giá máy có đủ RAM không."))
        case .enough:
            ("checkmark.circle.fill", MemoryColors.good, String(localized: "RAM đủ cho cách bạn dùng máy"),
             String(localized: "Trong \(recorded) được ghi, áp lực bộ nhớ luôn Bình thường. Không cần dọn RAM hay nâng cấp."))
        case .tight:
            ("exclamationmark.circle.fill", .orange, String(localized: "RAM đôi khi không đủ"),
             String(localized: "Có \(MemoryInsightsEngine.formatDuration(summary.pressuredTime)) áp lực Cảnh báo trong \(recorded) được ghi. Thoát bớt ứng dụng lớn vào những lúc đó là đủ."))
        case .short:
            ("exclamationmark.triangle.fill", .red, String(localized: "Máy hay thiếu RAM"),
             String(localized: "Có \(MemoryInsightsEngine.formatDuration(summary.pressuredTime)) áp lực cao trong \(recorded) được ghi (vùng tô màu trên biểu đồ). Nếu đây là cách dùng thường ngày, máy sẽ nhanh hơn khi mở ít ứng dụng cùng lúc hơn, hoặc với máy nhiều RAM hơn."))
        }
        return HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(color)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: title).font(.subheadline.weight(.semibold))
                Text(verbatim: message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func figure(_ title: String, _ value: String) -> some View {
        Figure(title: title, value: value)
    }

    private static let gib = 1_073_741_824.0

    private func ramChart(_ bins: [HistoryBin], domain: ClosedRange<Date>) -> some View {
        let totalGB = Double(viewModel.totalPhysicalMemory) / Self.gib
        let maxSwapGB = (bins.map(\.swapBytes).max().map { Double($0) / Self.gib }) ?? 0
        let pressured = bins.filter { $0.pressure == .warning || $0.pressure == .critical }

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 14) {
                Text("RAM và swap").font(.caption.weight(.semibold))
                legend(String(localized: "RAM đang dùng"), MemoryColors.appMemory)
                legend("Swap", MemoryColors.swap)
                legend(String(localized: "Áp lực Cảnh báo / Nghiêm trọng"), .orange.opacity(0.5))
            }
            Chart {
                ForEach(pressured) { bin in
                    RectangleMark(xStart: .value(String(localized: "Từ"), bin.start), xEnd: .value(String(localized: "Đến"), bin.end))
                        .foregroundStyle((bin.pressure == .critical ? Color.red : Color.orange).opacity(0.16))
                }
                ForEach(bins) { bin in
                    AreaMark(x: .value(String(localized: "Giờ"), bin.middle),
                             y: .value("GB", Double(bin.usedBytes) / Self.gib),
                             series: .value(String(localized: "Đoạn"), "ram-\(bin.segment)"),
                             stacking: .unstacked)
                        .foregroundStyle(MemoryColors.appMemory.opacity(0.25))
                    LineMark(x: .value(String(localized: "Giờ"), bin.middle),
                             y: .value("GB", Double(bin.usedBytes) / Self.gib),
                             series: .value(String(localized: "Đoạn"), "ram-line-\(bin.segment)"))
                        .foregroundStyle(MemoryColors.appMemory)
                    LineMark(x: .value(String(localized: "Giờ"), bin.middle),
                             y: .value("GB", Double(bin.swapBytes) / Self.gib),
                             series: .value(String(localized: "Đoạn"), "swap-\(bin.segment)"))
                        .foregroundStyle(MemoryColors.swap)
                }
            }
            .chartXScale(domain: domain)
            .chartYScale(domain: 0...max(totalGB, maxSwapGB, 1))
            .chartXAxis { timeAxis(domain) }
            .chartYAxisLabel("GB")
            .frame(height: 170)
        }
    }

    private func cpuChart(_ bins: [HistoryBin], domain: ClosedRange<Date>) -> some View {
        let points = bins.filter { $0.cpuLoad != nil }
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 14) {
                Text("CPU cả máy").font(.caption.weight(.semibold))
                legend(String(localized: "Trung bình mỗi \(range.slotTitle)"), MemoryColors.cpu)
            }
            Chart(points) { bin in
                AreaMark(x: .value(String(localized: "Giờ"), bin.middle),
                         y: .value("%", (bin.cpuLoad ?? 0) * 100),
                         series: .value(String(localized: "Đoạn"), "cpu-\(bin.segment)"),
                         stacking: .unstacked)
                    .foregroundStyle(MemoryColors.cpu.opacity(0.3))
                LineMark(x: .value(String(localized: "Giờ"), bin.middle),
                         y: .value("%", (bin.cpuLoad ?? 0) * 100),
                         series: .value(String(localized: "Đoạn"), "cpu-line-\(bin.segment)"))
                    .foregroundStyle(MemoryColors.cpu)
            }
            .chartXScale(domain: domain)
            .chartYScale(domain: 0...100)
            .chartXAxis { timeAxis(domain) }
            .chartYAxisLabel("%")
            .frame(height: 110)
        }
    }

    /// A label every 15 minutes, hour, 3 hours or day depending on the range.
    private func timeAxis(_ domain: ClosedRange<Date>) -> some AxisContent {
        AxisMarks(values: range.axisMarks(in: domain)) { mark in
            AxisGridLine()
            if range == .week {
                AxisValueLabel {
                    if let date = mark.as(Date.self) { Text(verbatim: DisplayFormat.dayAndMonth(date)) }
                }
            } else {
                AxisValueLabel(format: .dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
            }
        }
    }

    private func legend(_ title: String, _ color: Color) -> some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 2.5).fill(color).frame(width: 9, height: 9)
            Text(verbatim: title).font(.caption2).foregroundStyle(.secondary)
        }
    }
}
