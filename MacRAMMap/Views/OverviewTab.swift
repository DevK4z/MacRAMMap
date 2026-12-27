//
//  OverviewTab.swift
//  MacRAMMap
//
//  "Tổng quan" — the landing screen. Answers, in order:
//    1. Is there enough RAM, and where is it?     (verdict and RAM map)
//    2. What can I get back, and from whom?       (idle apps, biggest apps)
//    3. How was the last day?                     (24-hour chart, figures)
//    4. Technical breakdown for power users       (collapsible)
//
//  Uses the background monitor's live snapshot (refreshed every 5 s), so the
//  page stays current even in manual refresh mode.
//

import SwiftUI

struct OverviewTab: View {
    let viewModel: MemoryMonitorViewModel
    var onShowApps: () -> Void = {}

    // Each part is its own view reading only its own data. A new snapshot
    // every 5 s then redraws the map and the figures, not the app lists
    // (which change every 30 s) or the collapsed technical section.
    var body: some View {
        ScrollView {
            if viewModel.hasSnapshot {
                VStack(alignment: .leading, spacing: 24) {
                    OverviewMemorySection(viewModel: viewModel)
                    OverviewAppCards(viewModel: viewModel, onShowApps: onShowApps)
                    HStack(alignment: .top, spacing: 32) {
                        HistoryStrip(viewModel: viewModel)
                        OverviewFigures(viewModel: viewModel)
                            .frame(width: 230)
                    }
                    OverviewTechnicalCard(viewModel: viewModel)
                }
                .page()
            } else {
                ProgressView("Đang đọc dữ liệu bộ nhớ…")
                    .frame(maxWidth: .infinity, minHeight: 420)
            }
        }
        .background(Theme.page)
    }
}

// MARK: - Verdict and Map

private struct OverviewMemorySection: View {
    let viewModel: MemoryMonitorViewModel

    var body: some View {
        if let s = viewModel.liveSnapshot ?? viewModel.snapshot {
            let level = s.pressureLevel == .unknown ? viewModel.livePressureLevel : s.pressureLevel
            let verdict = MemoryVerdict(level: level, swapUsed: s.swapUsed)

            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .bottom, spacing: 24) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 11) {
                            StatusIcon(level: level, size: 27)
                            Text(verbatim: verdict.title)
                                .font(.system(size: 32, weight: .bold))
                                .tracking(-0.3)
                                .accessibilityAddTraits(.isHeader)
                        }
                        Text(verbatim: verdict.detail)
                            .font(.system(size: 15))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .help("Áp lực bộ nhớ do macOS đánh giá. Đây là chỉ số chính xác nhất cho biết máy có thiếu RAM hay không.")
                    Spacer(minLength: 0)
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        Text(verbatim: ByteFormatter.format(s.usedBytes))
                            .font(.system(size: 32, weight: .bold).monospacedDigit())
                            .tracking(-0.3)
                        Text(verbatim: String(localized: "trong \(ByteFormatter.format(s.totalPhysicalMemory, style: .gib))"))
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    .fixedSize()
                    .help("Bộ nhớ đã dùng = Ứng dụng + Cố định + Đã nén, giống Activity Monitor. Bộ nhớ đệm không được tính vì macOS tự giải phóng khi cần.")
                }

                MemoryMapSection(slices: MemoryComposition.slices(for: s), total: s.totalPhysicalMemory)
            }
        }
    }
}

// MARK: - App Cards

/// What can be got back next to who uses the most. With nothing to suggest,
/// the first shrinks to one line so it does not take half the width to say so.
private struct OverviewAppCards: View {
    let viewModel: MemoryMonitorViewModel
    let onShowApps: () -> Void

    var body: some View {
        if viewModel.quitSuggestions.isEmpty && viewModel.leakSuspects.isEmpty && viewModel.cpuHogs.isEmpty {
            VStack(spacing: 16) {
                nothingToQuit
                OverviewTopAppsCard(viewModel: viewModel, onShowApps: onShowApps)
            }
        } else {
            WeightedRow(weights: [1, 1.35]) {
                OverviewAdviceCard(viewModel: viewModel)
                OverviewTopAppsCard(viewModel: viewModel, onShowApps: onShowApps)
            }
        }
    }

    private var nothingToQuit: some View {
        let isWatching = viewModel.topApps.isEmpty
        return HStack(spacing: 10) {
            Image(systemName: isWatching ? "hourglass" : "checkmark.circle")
                .foregroundStyle(isWatching ? AnyShapeStyle(.secondary) : AnyShapeStyle(MemoryColors.good))
            Text(verbatim: isWatching ? String(localized: "Đang theo dõi các ứng dụng…")
                 : String(localized: "Không có ứng dụng nào cần thoát lúc này"))
                .fontWeight(.semibold)
                .layoutPriority(1)
            Text(verbatim: isWatching ? String(localized: "Gợi ý sẽ xuất hiện sau khoảng một phút.")
                 : String(localized: "Khi có ứng dụng lớn chạy nền mà bạn không dùng, nó sẽ hiện ở đây."))
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
        .font(.system(size: 13))
        .card(padding: 14)
    }
}

/// Idle apps with one button for all of them, then apps that need a look:
/// RAM that keeps growing, CPU kept busy.
private struct OverviewAdviceCard: View {
    let viewModel: MemoryMonitorViewModel

    var body: some View {
        let idle = viewModel.quitSuggestions
        VStack(alignment: .leading, spacing: 13) {
            if idle.isEmpty {
                SectionHeader(title: String(localized: "Cần để ý"))
            } else {
                SectionHeader(title: String(localized: "Có thể lấy lại \(ByteFormatter.format(viewModel.reclaimableByQuitting))"),
                              subtitle: String(localized: "\(idle.count) ứng dụng đang mở nhưng bạn không dùng."))
                ForEach(idle) { suggestion in
                    row(suggestion.group, note: suggestion.reason) {
                        Text(verbatim: ByteFormatter.format(suggestion.group.physicalFootprint))
                            .monospacedDigit()
                    }
                    .contextMenu { menu(for: suggestion.group) }
                }
            }

            ForEach(viewModel.leakSuspects.prefix(3)) { leak in
                if let app = viewModel.appRow(containing: leak.pid) {
                    row(app, note: String(localized: "\(leak.summary), có thể bị rò rỉ bộ nhớ."), isWarning: true) {
                        RestartAppButton(viewModel: viewModel, pid: leak.pid)
                    }
                    .contextMenu { menu(for: app) }
                }
            }
            ForEach(viewModel.cpuHogs.prefix(2)) { hog in
                row(hog.group, note: String(localized: "Ngốn \(hog.shortReason)"), isWarning: true) {
                    QuitRowButton(viewModel: viewModel, app: hog.group)
                }
                .contextMenu { menu(for: hog.group) }
            }

            if !idle.isEmpty {
                Spacer(minLength: 0)
                HStack(spacing: 10) {
                    QuitSuggestionsButton(viewModel: viewModel)
                    Text("Ứng dụng vẫn hỏi lưu tệp.")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .card(fillHeight: true)
    }

    private func row<Trailing: View>(_ app: ProcessMemoryInfo, note: String, isWarning: Bool = false,
                                     @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(spacing: 11) {
            AppIconView(process: app, size: 26)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: app.displayName)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                Text(verbatim: note)
                    .font(.system(size: 12))
                    .foregroundStyle(isWarning ? AnyShapeStyle(Theme.attention) : AnyShapeStyle(.secondary))
                    .lineLimit(isWarning ? 2 : 1)
            }
            Spacer(minLength: 4)
            trailing()
                .font(.system(size: 13))
        }
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private func menu(for app: ProcessMemoryInfo) -> some View {
        Button("Xem chi tiết") { viewModel.showMainWindow(screen: .apps, selecting: app.pid) }
        if viewModel.terminationBlockReason(for: app) == nil {
            Button("Thoát “\(app.displayName)”") { viewModel.terminateProcess(app, force: false) }
        }
        if viewModel.ignoreKey(for: app) != nil {
            Button("Bỏ qua trong gợi ý") { viewModel.ignore(app) }
        }
    }
}

private struct OverviewTopAppsCard: View {
    let viewModel: MemoryMonitorViewModel
    let onShowApps: () -> Void

    var body: some View {
        let apps = Array(viewModel.topApps.prefix(5))
        let biggest = Double(max(apps.first?.physicalFootprint ?? 1, 1))

        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: String(localized: "Dùng nhiều RAM nhất")) {
                Button("Xem tất cả") { onShowApps() }
                    .buttonStyle(.link)
                    .font(.system(size: 13))
            }

            if apps.isEmpty {
                InlineEmptyState(systemImage: "hourglass", title: String(localized: "Đang thu thập dữ liệu tiến trình…"))
            } else {
                VStack(spacing: 3) {
                    ForEach(apps) { app in
                        row(app, fraction: Double(app.physicalFootprint) / biggest)
                    }
                }
            }
        }
        .card(fillHeight: true)
    }

    private func row(_ app: ProcessMemoryInfo, fraction: Double) -> some View {
        HStack(spacing: 10) {
            AppIconView(process: app, size: 20)
            Text(verbatim: app.displayName)
                .font(.system(size: 13, weight: .medium))
                .lineLimit(1)
                .frame(width: 132, alignment: .leading)
            GeometryReader { geo in
                UsageBar(color: MemoryColors.appMemory)
                    .frame(width: max(3, geo.size.width * fraction))
            }
            .frame(height: 8)
            .accessibilityHidden(true)
            Text(verbatim: ByteFormatter.format(app.physicalFootprint))
                .font(.system(size: 13).monospacedDigit())
                .frame(width: 64, alignment: .trailing)
            QuitRowButton(viewModel: viewModel, app: app)
        }
        .frame(minHeight: 32)
        .help(app.isGroup ? String(localized: "\(app.displayName): gộp \(app.memberCount) tiến trình") : app.displayName)
    }
}

// MARK: - Figures

private struct OverviewFigures: View {
    let viewModel: MemoryMonitorViewModel

    var body: some View {
        if let s = viewModel.liveSnapshot ?? viewModel.snapshot {
            Grid(horizontalSpacing: 20, verticalSpacing: 14) {
                GridRow {
                    Figure(title: "Swap", value: ByteFormatter.format(s.swapUsed),
                           help: String(localized: "Dữ liệu bị chuyển từ RAM ra ổ đĩa. Swap tăng nhanh nghĩa là máy đang thiếu RAM."))
                    Figure(title: "CPU", value: viewModel.liveCPULoad.map { "\(Int(($0.total * 100).rounded()))%" } ?? "…",
                           help: String(localized: "Phần công suất CPU cả máy đang dùng, đo giữa hai lần cập nhật"))
                }
                GridRow {
                    Figure(title: String(localized: "GPU đang dùng"),
                           value: viewModel.gpuMemory.map { ByteFormatter.format($0.inUseBytes) } ?? "—",
                           help: String(localized: "GPU dùng chung RAM với CPU: phần này đã nằm trong RAM đang dùng, không cộng thêm"))
                    Figure(title: String(localized: "Tỉ lệ nén"),
                           value: s.compressionRatio > 0 ? "\(ByteFormatter.number(s.compressionRatio, decimals: 1))×" : "—",
                           help: String(localized: "Khi RAM bắt đầu chật, macOS nén dữ liệu ít dùng lại thay vì ghi ra ổ đĩa."))
                }
            }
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
                subtitle: String(localized: "Bộ nhớ theo mục đích dùng và theo trạng thái trang của nhân XNU")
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
            GeometryReader { geo in
                HStack(spacing: 2) {
                    ForEach(slices) { slice in
                        Rectangle()
                            .fill(slice.color)
                            .frame(width: max(1, (geo.size.width - 2 * CGFloat(slices.count - 1))
                                              * Double(slice.bytes) / Double(max(total, 1))))
                    }
                }
            }
            .frame(height: 26)
            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            FlowRow(spacing: 14) {
                ForEach(slices) { slice in PlotLegend(title: slice.name, color: slice.color) }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Trạng thái trang bộ nhớ"))
        .accessibilityValue(Text(verbatim: slices.map { "\($0.name) \(ByteFormatter.format($0.bytes))" }.joined(separator: ", ")))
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

// MARK: - Usage Bar

/// A bar growing from the left edge: square where it starts, round where the
/// value ends.
struct UsageBar: View {
    let color: Color

    var body: some View {
        UnevenRoundedRectangle(bottomTrailingRadius: 4, topTrailingRadius: 4, style: .continuous)
            .fill(color)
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
