//
//  OverviewTab.swift
//  MacRAMMap
//
//  "Tổng quan" — the landing screen. Answers, in order:
//    1. How much RAM is in use and is that a problem?        (hero card)
//    2. What should I do about it?                           (suggestions)
//    3. Who is using it?                                     (top apps)
//    4. The numbers                                          (stat cards)
//    5. Technical breakdown for power users                  (collapsible)
//
//  Uses the background monitor's live snapshot (refreshed every 5 s), so the
//  page stays current even in manual refresh mode.
//

import SwiftUI
import Charts

struct OverviewTab: View {
    let viewModel: MemoryMonitorViewModel
    var onShowApps: () -> Void = {}

    // Each card is its own view reading only its own data. A new snapshot
    // every 5 s then redraws the hero and the stats, not the app lists
    // (which change every 30 s) or the collapsed technical section.
    var body: some View {
        ScrollView {
            if viewModel.hasSnapshot {
                VStack(alignment: .leading, spacing: 16) {
                    OverviewHeroCard(viewModel: viewModel)

                    // Side by side with equal heights (the window's minimum
                    // width always leaves room for two columns).
                    HStack(alignment: .top, spacing: 16) {
                        OverviewSuggestionsCard(viewModel: viewModel)
                        OverviewTopAppsCard(viewModel: viewModel, onShowApps: onShowApps)
                    }
                    .fixedSize(horizontal: false, vertical: true)

                    OverviewStatsGrid(viewModel: viewModel)
                    OverviewTechnicalCard(viewModel: viewModel)
                }
                .padding(20)
                .frame(maxWidth: 1200)
                .frame(maxWidth: .infinity)
            } else {
                ProgressView("Đang đọc dữ liệu bộ nhớ…")
                    .frame(maxWidth: .infinity, minHeight: 420)
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

}

// MARK: - Hero

private struct OverviewHeroCard: View {
    let viewModel: MemoryMonitorViewModel

    var body: some View {
        if let s = viewModel.liveSnapshot ?? viewModel.snapshot {
            heroCard(s)
        }
    }

    private func heroCard(_ s: SystemMemorySnapshot) -> some View {
        let fraction = s.totalPhysicalMemory > 0 ? Double(s.usedBytes) / Double(s.totalPhysicalMemory) : 0
        let level = s.pressureLevel == .unknown ? viewModel.livePressureLevel : s.pressureLevel
        let slices = MemoryComposition.slices(for: s)

        return HStack(alignment: .center, spacing: 28) {
            RingGauge(fraction: fraction, color: level.color, lineWidth: 16) {
                VStack(spacing: 0) {
                    Text(verbatim: ByteFormatter.formatPercentRounded(part: s.usedBytes, whole: s.totalPhysicalMemory))
                        .font(.system(size: 38, weight: .bold, design: .rounded).monospacedDigit())
                        .contentTransition(.numericText())
                    Text("đang dùng")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: 156, height: 156)
            .help("Bộ nhớ đã dùng = Ứng dụng + Cố định + Đã nén, giống Activity Monitor. Bộ nhớ đệm không được tính vì macOS tự giải phóng khi cần.")

            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text("Bộ nhớ đang dùng")
                        .font(.title3.weight(.semibold))
                    level.pill
                        .help("Áp lực bộ nhớ do macOS đánh giá. Đây là chỉ số chính xác nhất cho biết máy có thiếu RAM hay không.")
                    Spacer()
                }

                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(verbatim: ByteFormatter.format(s.usedBytes))
                        .font(.system(size: 30, weight: .semibold, design: .rounded).monospacedDigit())
                    Text(verbatim: "/ \(ByteFormatter.format(s.totalPhysicalMemory, style: .gib))")
                        .font(.title3.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                Text(verbatim: level.explanation)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                CompositionBar(slices: slices, total: s.totalPhysicalMemory)
                    .padding(.top, 4)

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 10, alignment: .leading)],
                          alignment: .leading, spacing: 6) {
                    ForEach(slices) { slice in
                        legendItem(slice, total: s.totalPhysicalMemory)
                    }
                }
            }
        }
        .card(padding: 22)
    }

    private func legendItem(_ slice: MemorySlice, total: UInt64) -> some View {
        HStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 3)
                .fill(slice.color)
                .frame(width: 10, height: 10)
            Text(verbatim: slice.name)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(verbatim: ByteFormatter.format(slice.bytes))
                .font(.caption.weight(.semibold).monospacedDigit())
        }
        .help("\(slice.detail) (\(ByteFormatter.formatPercent(part: slice.bytes, whole: total)) RAM)")
    }

}

// MARK: - Suggestions

private struct OverviewSuggestionsCard: View {
    let viewModel: MemoryMonitorViewModel

    var body: some View { suggestionsCard }

    private var suggestionsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: String(localized: "Gợi ý cho bạn"), systemImage: "lightbulb.fill", tint: .yellow)

            if viewModel.topApps.isEmpty {
                CenteredEmptyState(
                    systemImage: "hourglass",
                    title: String(localized: "Đang theo dõi các ứng dụng…"),
                    message: String(localized: "Gợi ý sẽ xuất hiện sau khoảng một phút, khi MacRAMMap đã đo được mức dùng CPU và RAM.")
                )
            } else if viewModel.quitSuggestions.isEmpty && viewModel.leakSuspects.isEmpty && viewModel.cpuHogs.isEmpty {
                CenteredEmptyState(
                    systemImage: "checkmark.seal.fill",
                    title: String(localized: "Không có ứng dụng nào cần tắt lúc này"),
                    message: String(localized: "MacRAMMap sẽ gợi ý khi có ứng dụng lớn chạy nền lâu không dùng, ứng dụng dùng RAM tăng mãi không giảm, hoặc ứng dụng ngốn CPU liên tục."),
                    tint: .green
                )
            } else {
                ForEach(viewModel.cpuHogs.prefix(2)) { hog in
                    AppRow(
                        app: hog.group,
                        detail: String(localized: "Ngốn \(hog.shortReason)"),
                        blockReason: viewModel.terminationBlockReason(for: hog.group),
                        onQuit: { viewModel.terminateProcess(hog.group, force: false) }
                    )
                }

                ForEach(viewModel.leakSuspects.prefix(3)) { leak in
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "chart.line.uptrend.xyaxis")
                            .foregroundStyle(.orange)
                            .frame(width: 26)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: leak.displayName)
                                .font(.subheadline.weight(.medium))
                            Text(verbatim: String(localized: "\(leak.summary). Có thể bị rò rỉ bộ nhớ; khởi động lại sẽ lấy lại phần RAM này."))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 8)
                        RestartAppButton(viewModel: viewModel, pid: leak.pid)
                    }
                }

                ForEach(viewModel.quitSuggestions) { suggestion in
                    AppRow(
                        app: suggestion.group,
                        detail: suggestion.reason,
                        blockReason: viewModel.terminationBlockReason(for: suggestion.group),
                        onQuit: { viewModel.terminateProcess(suggestion.group, force: false) }
                    )
                }

                if !viewModel.quitSuggestions.isEmpty {
                    let total = viewModel.quitSuggestions.reduce(UInt64(0)) { $0 &+ $1.group.physicalFootprint }
                    HStack {
                        Text(verbatim: String(localized: "Thoát các ứng dụng trên sẽ giải phóng khoảng \(ByteFormatter.format(total))."))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 8)
                        QuitAllSuggestionsButton(viewModel: viewModel)
                    }
                }
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .card(fillHeight: true)
    }

}

// MARK: - Top Apps

private struct OverviewTopAppsCard: View {
    let viewModel: MemoryMonitorViewModel
    let onShowApps: () -> Void

    var body: some View { topAppsCard() }

    private func topAppsCard() -> some View {
        let apps = Array(viewModel.topApps.prefix(6))
        let maxBytes = apps.first?.physicalFootprint ?? 1

        return VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: String(localized: "Dùng nhiều RAM nhất"), systemImage: "square.stack.3d.up.fill", tint: .blue) {
                Button("Xem tất cả") { onShowApps() }
                    .buttonStyle(.link)
                    .font(.caption)
            }

            if apps.isEmpty {
                InlineEmptyState(systemImage: "hourglass", title: String(localized: "Đang thu thập dữ liệu tiến trình…"))
            } else {
                ForEach(apps) { app in
                    AppRow(
                        app: app,
                        detail: app.isGroup ? String(localized: "\(app.memberCount) tiến trình") : nil,
                        barFraction: Double(app.physicalFootprint) / Double(max(maxBytes, 1)),
                        blockReason: viewModel.terminationBlockReason(for: app),
                        onQuit: { viewModel.terminateProcess(app, force: false) }
                    )
                }
            }
        }
        .card(fillHeight: true)
    }

}

// MARK: - Stats

private struct OverviewStatsGrid: View {
    let viewModel: MemoryMonitorViewModel

    var body: some View {
        if let s = viewModel.liveSnapshot ?? viewModel.snapshot {
            statsGrid(s)
        }
    }

    private func statsGrid(_ s: SystemMemorySnapshot) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 3), spacing: 12) {
            StatCard(
                title: String(localized: "Bộ nhớ ứng dụng"),
                value: ByteFormatter.format(s.appMemoryBytes),
                caption: "\(ByteFormatter.formatPercent(part: s.appMemoryBytes, whole: s.totalPhysicalMemory)) RAM",
                color: MemoryColors.appMemory,
                help: String(localized: "RAM mà các ứng dụng đang mở cấp phát. Thoát ứng dụng là cách duy nhất để giảm phần này.")
            )
            StatCard(
                title: String(localized: "Bộ nhớ đệm tệp"),
                value: ByteFormatter.format(s.cachedFilesBytes),
                caption: String(localized: "macOS tự giải phóng khi cần"),
                color: MemoryColors.fileCache,
                help: String(localized: "Tệp vừa dùng được giữ trong RAM để mở lại nhanh hơn. Phần này không làm máy chậm.")
            )
            StatCard(
                title: String(localized: "Cố định (wired)"),
                value: ByteFormatter.format(s.wiredBytes),
                caption: String(localized: "Nhân hệ thống và driver"),
                color: MemoryColors.wired,
                help: String(localized: "Bộ nhớ hệ thống bắt buộc phải nằm trong RAM, không thể nén hay giải phóng.")
            )
            StatCard(
                title: String(localized: "Đã nén"),
                value: ByteFormatter.format(s.compressorBytes),
                caption: s.compressionRatio > 0
                    ? String(localized: "Gốc \(ByteFormatter.format(s.totalUncompressedInCompressor)) · nén \(ByteFormatter.number(s.compressionRatio, decimals: 1))×")
                    : String(localized: "Không có dữ liệu nén"),
                color: MemoryColors.compressed,
                help: String(localized: "Khi RAM bắt đầu chật, macOS nén dữ liệu ít dùng lại thay vì ghi ra ổ đĩa.")
            )
            StatCard(
                title: "Swap",
                value: ByteFormatter.format(s.swapUsed),
                caption: s.swapTotal > 0 ? String(localized: "Trên ổ đĩa · tổng \(ByteFormatter.format(s.swapTotal))") : String(localized: "Chưa dùng"),
                color: MemoryColors.swap,
                help: String(localized: "Dữ liệu bị chuyển từ RAM ra ổ đĩa. Swap tăng nhanh nghĩa là máy đang thiếu RAM.")
            )
            StatCard(
                title: String(localized: "Trống"),
                value: ByteFormatter.format(s.freeBytes),
                caption: String(localized: "Khả dụng: \(ByteFormatter.format(s.reclaimableBytes)) (gồm bộ nhớ đệm)"),
                color: MemoryColors.free,
                help: String(localized: "RAM chưa dùng tới. Trống ít là bình thường trên Mac: macOS dùng RAM rảnh làm bộ nhớ đệm. Khả dụng = Trống + bộ nhớ đệm macOS bỏ được ngay, tức phần ứng dụng nhận được mà không phải nén hay swap.")
            )
        }
    }

}

// MARK: - Technical

private struct OverviewTechnicalCard: View {
    let viewModel: MemoryMonitorViewModel
    @State private var showTechnical = false

    var body: some View { technicalCard() }

    private func technicalCard() -> some View {
        DisclosureGroup(isExpanded: $showTechnical) {
            // Built only while expanded: a collapsed DisclosureGroup still
            // evaluates its content, and this content changes every 5 s.
            if showTechnical, let s = viewModel.liveSnapshot ?? viewModel.snapshot {
                let byState = MemoryBreakdown.byState(s)
                VStack(alignment: .leading, spacing: 16) {
                    vmStatesChart(byState, total: s.totalPhysicalMemory)
                    breakdownTables(s, byState: byState)
                    notes(s)
                }
                .padding(.top, 12)
            }
        } label: {
            SectionHeader(
                title: String(localized: "Chi tiết kỹ thuật"),
                subtitle: String(localized: "Bộ nhớ theo mục đích dùng và theo trạng thái trang của nhân XNU"),
                systemImage: "cpu",
                tint: .secondary
            )
            .contentShape(Rectangle())
            .onTapGesture { withAnimation { showTechnical.toggle() } }
        }
        .card()
    }

    private func vmStatesChart(_ slices: [MemorySlice], total: UInt64) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Trạng thái trang bộ nhớ")
                .font(.subheadline.weight(.semibold))
            Chart(slices) { slice in
                BarMark(
                    x: .value("GB", Double(slice.bytes) / 1_073_741_824.0),
                    y: .value(String(localized: "Nhóm"), "RAM")
                )
                .foregroundStyle(by: .value(String(localized: "Trạng thái"), slice.name))
            }
            .chartForegroundStyleScale(domain: slices.map(\.name), range: slices.map(\.color))
            .chartXScale(domain: 0...max(1.0, Double(total) / 1_073_741_824.0))
            .chartXAxisLabel("GB")
            .chartYAxis(.hidden)
            .chartLegend(position: .bottom, alignment: .leading, spacing: 10)
            .frame(height: 90)
        }
    }

    /// The two exact breakdowns, side by side when there is room.
    private func breakdownTables(_ s: SystemMemorySnapshot, byState: [MemorySlice]) -> some View {
        let byUsage = MemoryBreakdown.byUsage(s)
        let total = s.totalPhysicalMemory
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 16) {
                MemoryBreakdownTable(title: String(localized: "Theo mục đích dùng"), slices: byUsage, total: total)
                MemoryBreakdownTable(title: String(localized: "Theo trạng thái trang"), slices: byState, total: total)
            }
            VStack(alignment: .leading, spacing: 16) {
                MemoryBreakdownTable(title: String(localized: "Theo mục đích dùng"), slices: byUsage, total: total)
                MemoryBreakdownTable(title: String(localized: "Theo trạng thái trang"), slices: byState, total: total)
            }
        }
    }

    private func notes(_ s: SystemMemorySnapshot) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: String(localized: "Hai bảng chia cùng một lượng RAM theo hai cách: Ứng dụng + Có thể huỷ + Bộ nhớ đệm tệp = Đang hoạt động + Không hoạt động + Đọc trước = \(ByteFormatter.format(s.internalBytes &+ s.externalBytes)). macOS không cho biết hai cách chia chồng lên nhau thế nào (ví dụ bao nhiêu bộ nhớ đệm đang không hoạt động), nên không có bảng chéo."))
            Text(verbatim: String(localized: "Swap (đang dùng \(ByteFormatter.format(s.swapUsed))) nằm trên ổ đĩa, không chiếm RAM nên không có trong bảng. Rê chuột lên tên nhóm để xem giải thích, lên số để xem chính xác từng byte."))
            Text(verbatim: String(localized: "\(viewModel.machineModel) · \(viewModel.activeCPUs) nhân CPU · trang bộ nhớ \(ByteFormatter.format(viewModel.pageSize))"))
                .foregroundStyle(.tertiary)
                .padding(.top, 4)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        // Inside the page's ScrollView, so growing to fit is safe here.
        .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - App Row

/// One app in a list: icon, name, optional detail and usage bar, size, Quit.
struct AppRow: View {
    let app: ProcessMemoryInfo
    var detail: String? = nil
    var barFraction: Double? = nil
    var blockReason: String? = nil
    var onQuit: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            AppIconView(process: app, size: 26)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(verbatim: app.displayName)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                        .layoutPriority(1)
                    if let detail {
                        Text(verbatim: detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                if let barFraction {
                    GeometryReader { geo in
                        Capsule()
                            .fill(MemoryColors.appMemory.opacity(0.75))
                            .frame(width: max(4, geo.size.width * barFraction))
                    }
                    .frame(height: 5)
                }
            }
            Spacer(minLength: 8)
            Text(verbatim: ByteFormatter.format(app.physicalFootprint))
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(minWidth: 70, alignment: .trailing)
            Group {
                if let blockReason {
                    Image(systemName: "lock.fill")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .help(blockReason)
                } else {
                    Button("Thoát", action: onQuit)
                        .controlSize(.small)
                        .help("Thoát \(app.displayName) bình thường. Ứng dụng có thể hỏi lưu tệp trước khi đóng.")
                }
            }
            .frame(width: 58)
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
    }
}

// MARK: - Stat Card

struct StatCard: View {
    let title: String
    let value: String
    let caption: String
    let color: Color
    var help: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Circle().fill(color).frame(width: 8, height: 8)
                Text(verbatim: title)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer()
                if !help.isEmpty {
                    Image(systemName: "info.circle")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }
            Text(verbatim: value)
                .font(.system(.title2, design: .rounded).weight(.semibold).monospacedDigit())
            Text(verbatim: caption)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .card(padding: 14)
        .help(help)
    }
}

// MARK: - Memory Breakdown Table

/// One exact breakdown of physical RAM: a row per part, then the total.
/// Hover a name for what it means, a size for the exact byte count.
struct MemoryBreakdownTable: View {
    let title: String
    let slices: [MemorySlice]
    let total: UInt64

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: title)
                .font(.subheadline.weight(.semibold))

            VStack(spacing: 0) {
                header
                Divider()
                ForEach(slices) { slice in
                    row(name: slice.name, bytes: slice.bytes, color: slice.color, help: slice.detail, isTotal: false)
                    Divider().opacity(0.4)
                }
                row(name: String(localized: "Tổng RAM vật lý"), bytes: total, color: nil,
                    help: String(localized: "Toàn bộ RAM gắn trong máy."), isTotal: true)
            }
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.primary.opacity(0.1)))
        }
        .frame(minWidth: 340, maxWidth: .infinity, alignment: .leading)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text("Nhóm")
            Spacer(minLength: 8)
            Text("Dung lượng").frame(width: 88, alignment: .trailing)
            Text(verbatim: "% RAM").frame(width: 60, alignment: .trailing)
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(Color.primary.opacity(0.04))
    }

    private func row(name: String, bytes: UInt64, color: Color?, help: String, isTotal: Bool) -> some View {
        HStack(spacing: 8) {
            HStack(spacing: 7) {
                RoundedRectangle(cornerRadius: 2.5)
                    .fill(color ?? .clear)
                    .frame(width: 9, height: 9)
                Text(verbatim: name)
                    .lineLimit(1)
            }
            .help(help)
            Spacer(minLength: 8)
            Text(verbatim: ByteFormatter.format(bytes))
                .frame(width: 88, alignment: .trailing)
                .help(ByteFormatter.tooltip(bytes))
            Text(verbatim: ByteFormatter.formatPercent(part: bytes, whole: total))
                .foregroundStyle(isTotal ? .primary : .secondary)
                .frame(width: 60, alignment: .trailing)
        }
        .font(.system(size: 12, weight: isTotal ? .semibold : .regular).monospacedDigit())
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(isTotal ? Color.accentColor.opacity(0.08) : .clear)
    }
}
