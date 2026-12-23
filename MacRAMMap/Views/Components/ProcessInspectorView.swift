//
//  ProcessInspectorView.swift
//  MacRAMMap
//
//  Right-hand panel for the selected app or process: what it uses, how big
//  that is relative to total RAM, how that changed over the last hour, the
//  processes inside an app (each with its own Thoát), its command line,
//  process tree and ports (ProcessDeepDiveCards), and the actions
//  (Thoát / Buộc thoát / Khởi động lại / Hiện trong Finder).
//

import SwiftUI
import Charts
import AppKit

struct ProcessInspectorView: View {
    let process: ProcessMemoryInfo
    let totalPhysicalMemory: UInt64
    var isLeakSuspect: Bool = false
    /// Memory over the last ~75 minutes, newest last (current value included).
    var history: [FootprintPoint] = []
    let onClose: () -> Void
    /// Non-nil when this process must not be quit (shown as the reason).
    var terminationBlockReason: String? = nil
    var onTerminate: ((_ force: Bool) -> Void)? = nil
    /// The app is being restarted (waiting for it to quit and open again).
    var isRestarting = false
    /// nil when this row cannot be restarted (not an app, or protected).
    var onRestart: (() -> Void)? = nil
    /// The processes inside an app row, biggest first (empty for a single
    /// process, or while listing every process).
    var children: [ProcessMemoryInfo] = []
    var childBlockReason: (ProcessMemoryInfo) -> String? = { _ in nil }
    /// nil hides the per-process Thoát buttons.
    var onTerminateChild: ((ProcessMemoryInfo) -> Void)? = nil
    /// Every process, for the process tree.
    var allProcesses: [ProcessMemoryInfo] = []
    /// The app's own RAM limit in GB (nil = the general one applies).
    var limitGB: Double? = nil
    /// nil when the row has no stable identity to remember a limit for.
    var onSetLimit: ((Double?) -> Void)? = nil

    @State private var pendingForceQuit: Bool?
    @State private var confirmRestart = false
    @State private var showAllChildren = false
    @State private var pendingChild: ProcessMemoryInfo?

    /// Rows shown before "Hiện tất cả".
    private let childPreviewCount = 8

    private struct Slice: Identifiable {
        let id: String
        let name: String
        let bytes: UInt64
        let color: Color
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                usageCard
                if isLeakSuspect { leakBanner }
                historyCard
                if process.isGroup && !children.isEmpty { childrenCard }
                // Without task_for_pid only "wired" is known, and a chart with
                // that one bar would misrepresent what the memory is made of.
                if !process.isRestricted && !slices.isEmpty { compositionCard }
                detailsCard
                ProcessDeepDiveCards(process: process, allProcesses: allProcesses)
                if onTerminate != nil { actions }
            }
            .padding(16)
        }
        .frame(width: 330)
        .background(Color(nsColor: .windowBackgroundColor))
        .confirmationDialog("Khởi động lại “\(process.displayName)”?", isPresented: $confirmRestart) {
            Button("Khởi động lại") { onRestart?() }
            Button("Huỷ", role: .cancel) {}
        } message: {
            Text(verbatim: String(localized: "Ứng dụng sẽ thoát bình thường (có thể hỏi lưu tệp) rồi tự mở lại. Cửa sổ và tab chỉ được mở lại nếu ứng dụng hỗ trợ khôi phục."))
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            AppIconView(process: process, size: 44)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: process.displayName)
                    .font(.title3.weight(.semibold))
                    .lineLimit(2)
                Text(verbatim: process.isGroup
                     ? String(localized: "\(process.memberCount) tiến trình · PID chính \(String(process.pid))")
                     : "PID \(process.pid)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                Text(verbatim: String(localized: "Tài khoản: \(process.user)"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            Button(action: onClose) {
                Image(systemName: "xmark.circle.fill")
                    .font(.title3)
                    .foregroundStyle(.tertiary)
            }
            .buttonStyle(.plain)
            .help("Đóng bảng chi tiết")
        }
    }

    // MARK: - Usage

    private var usageCard: some View {
        let share = totalPhysicalMemory > 0 ? Double(process.physicalFootprint) / Double(totalPhysicalMemory) : 0
        return VStack(alignment: .leading, spacing: 8) {
            Text("Bộ nhớ đang dùng")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: ByteFormatter.format(process.physicalFootprint))
                    .font(.system(size: 28, weight: .semibold, design: .rounded).monospacedDigit())
                Spacer()
                Text(verbatim: "\(ByteFormatter.formatPercent(part: process.physicalFootprint, whole: totalPhysicalMemory)) RAM")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            ProgressView(value: min(share, 1))
                .tint(share > 0.15 ? .orange : MemoryColors.appMemory)
            Text(verbatim: onTerminate != nil && terminationBlockReason == nil
                 ? String(localized: "Thoát ứng dụng này sẽ giải phóng khoảng \(ByteFormatter.format(process.physicalFootprint)).")
                 : String(localized: "Con số giống cột Bộ nhớ trong Activity Monitor."))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .card(padding: 14)
        .help(ByteFormatter.tooltip(process.physicalFootprint))
    }

    // MARK: - Banners

    private var leakBanner: some View {
        banner(
            icon: "chart.line.uptrend.xyaxis",
            color: .orange,
            title: String(localized: "RAM tăng liên tục"),
            message: String(localized: "Tiến trình này dùng RAM ngày càng nhiều mà không giảm, có thể bị rò rỉ bộ nhớ. Khởi động lại sẽ lấy lại phần RAM đó."),
            showsRestart: onRestart != nil
        )
    }

    private func banner(icon: String, color: Color, title: String, message: String, showsRestart: Bool = false) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .foregroundStyle(color)
                .font(.subheadline)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: title)
                    .font(.caption.weight(.semibold))
                Text(verbatim: message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if showsRestart && !isRestarting {
                    Button("Khởi động lại ngay") { confirmRestart = true }
                        .controlSize(.small)
                        .padding(.top, 4)
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(color.opacity(0.10), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    // MARK: - History

    /// Memory over the last ~75 minutes: one sample a minute, plus now.
    private var historyCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("RAM theo thời gian")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if let first = history.first, let last = history.last, history.count >= 3 {
                    Text(verbatim: String(localized: "\(MemoryInsightsEngine.formatDuration(last.time.timeIntervalSince(first.time))) qua"))
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
            if history.count >= 3 {
                historyChart
                Text(verbatim: historySummary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Đang ghi lại, mỗi phút một điểm. Biểu đồ có sau vài phút.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .card(padding: 14)
    }

    private var historyChart: some View {
        let color = isLeakSuspect ? Color.orange : MemoryColors.appMemory
        let scale = HistoryAxis(history: history)
        // From zero: a zoomed axis would make small changes look dramatic.
        return Chart(history) { point in
            AreaMark(x: .value(String(localized: "Giờ"), point.time), y: .value("RAM", scale.units(point.bytes)))
                .foregroundStyle(color.opacity(0.18))
                .interpolationMethod(.monotone)
            LineMark(x: .value(String(localized: "Giờ"), point.time), y: .value("RAM", scale.units(point.bytes)))
                .foregroundStyle(color)
                .lineStyle(StrokeStyle(lineWidth: 1.5))
                .interpolationMethod(.monotone)
        }
        .chartYScale(domain: 0...scale.top)
        .chartXScale(domain: scale.start...scale.end)
        .chartYAxis {
            AxisMarks(position: .trailing, values: scale.valueTicks) { value in
                AxisGridLine()
                AxisValueLabel {
                    if let units = value.as(Double.self) {
                        Text(verbatim: scale.label(units))
                    }
                }
            }
        }
        .chartXAxis {
            AxisMarks(values: scale.timeTicks) { _ in
                AxisGridLine()
                AxisValueLabel(format: .dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
            }
        }
        .frame(height: 96)
    }

    /// "Tăng 1,2 GB trong 40 phút qua (thấp nhất …, cao nhất …)."
    private var historySummary: String {
        guard let first = history.first, let last = history.last else { return "" }
        let values = history.map(\.bytes)
        let low = values.min() ?? 0
        let high = values.max() ?? 0
        let span = MemoryInsightsEngine.formatDuration(last.time.timeIntervalSince(first.time))
        let range = String(localized: "thấp nhất \(ByteFormatter.format(low)), cao nhất \(ByteFormatter.format(high))")
        let change = Int64(clamping: last.bytes) - Int64(clamping: first.bytes)
        // Changes under 20 MB or 5% of the peak are noise.
        let noise = max(Int64(20 * 1_048_576), Int64(Double(high) * 0.05))
        if change.magnitude < noise.magnitude {
            return String(localized: "Ổn định trong \(span) qua (\(range)).")
        }
        let amount = ByteFormatter.format(change.magnitude)
        return change > 0
            ? String(localized: "Tăng \(amount) trong \(span) qua (\(range)).")
            : String(localized: "Giảm \(amount) trong \(span) qua (\(range)).")
    }

    // MARK: - Child Processes

    private var childrenCard: some View {
        let shown = showAllChildren ? children : Array(children.prefix(childPreviewCount))
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: String(localized: "Tiến trình con (\(children.count))"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("RAM · CPU")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            ForEach(shown) { child in
                childRow(child)
            }
            if children.count > childPreviewCount {
                Button(showAllChildren ? String(localized: "Thu gọn") : String(localized: "Hiện tất cả \(children.count) tiến trình")) {
                    showAllChildren.toggle()
                }
                .buttonStyle(.link)
                .font(.caption)
            }
        }
        .card(padding: 14)
        .onChange(of: process.pid) { showAllChildren = false }
        .confirmationDialog(
            "Thoát “\(pendingChild?.name ?? "")”?",
            isPresented: Binding(get: { pendingChild != nil }, set: { if !$0 { pendingChild = nil } }),
            presenting: pendingChild
        ) { child in
            Button("Thoát") { onTerminateChild?(child) }
            Button("Huỷ", role: .cancel) {}
        } message: { child in
            Text(verbatim: child.pid == process.pid
                 ? String(localized: "Đây là tiến trình chính: thoát nó sẽ thoát cả \(process.displayName) (có thể hỏi lưu tệp).")
                 : String(localized: "Chỉ thoát tiến trình này (PID \(String(child.pid))). Ứng dụng có thể mở lại nó khi cần, ví dụ tải lại một tab."))
        }
    }

    private func childRow(_ child: ProcessMemoryInfo) -> some View {
        let blocked = childBlockReason(child)
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: child.name)
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(verbatim: child.pid == process.pid ? String(localized: "PID \(String(child.pid)) · tiến trình chính") : "PID \(child.pid)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .help(child.executablePath ?? child.name)
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 1) {
                Text(verbatim: ByteFormatter.format(child.physicalFootprint))
                    .font(.caption.monospacedDigit())
                Text(verbatim: ByteFormatter.formatPercent(child.cpuPercent))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            if onTerminateChild != nil {
                Group {
                    if let blocked {
                        Image(systemName: "lock.fill")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                            .help(blocked)
                    } else {
                        Button {
                            pendingChild = child
                        } label: {
                            Image(systemName: "xmark.circle")
                        }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                        .help("Thoát riêng tiến trình \(child.name)")
                    }
                }
                .frame(width: 18)
            }
        }
    }

    // MARK: - Composition

    private var slices: [Slice] {
        [
            Slice(id: "private", name: String(localized: "Riêng"), bytes: process.privateSize, color: MemoryColors.private),
            Slice(id: "compressed", name: String(localized: "Đã nén"), bytes: process.compressedSize, color: MemoryColors.compressed),
            Slice(id: "wired", name: String(localized: "Cố định"), bytes: process.wiredSize, color: MemoryColors.wired),
            Slice(id: "shared", name: String(localized: "Dùng chung"), bytes: process.sharedSize, color: MemoryColors.shared),
            Slice(id: "purgeable", name: String(localized: "Có thể huỷ"), bytes: process.purgeableSize, color: MemoryColors.purgeable),
        ].filter { $0.bytes > 0 }
    }

    private var compositionCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Thành phần bộ nhớ")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Chart(slices) { slice in
                BarMark(
                    x: .value("MB", Double(slice.bytes) / 1_048_576.0),
                    y: .value(String(localized: "Loại"), slice.name)
                )
                .foregroundStyle(slice.color)
                .annotation(position: .trailing) {
                    Text(verbatim: ByteFormatter.format(slice.bytes, style: .compact))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .chartXAxis(.hidden)
            .frame(height: CGFloat(max(60, slices.count * 26)))
        }
        .card(padding: 14)
    }

    // MARK: - Details

    private var detailsCard: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("Chi tiết")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            row(String(localized: "Bộ nhớ (footprint)"), bytes: process.physicalFootprint, bold: true)
            Divider().opacity(0.4)
            row(String(localized: "Thường trú (RSS)"), bytes: process.residentSize)
            if process.wiredSize > 0 {
                row(String(localized: "Cố định"), bytes: process.wiredSize)
            }
            textRow(String(localized: "CPU hiện tại"), ByteFormatter.formatPercent(process.cpuPercent))
            if process.cpuTimeNanos > 0 {
                textRow(String(localized: "Thời gian CPU"), Self.formatCPUTime(process.cpuTimeNanos))
            }
            if process.isRestricted {
                // Only rows we can actually read; one note instead of four
                // "Không đọc được" lines.
                Label("macOS (SIP) không cho xem phần riêng / nén / dùng chung. Các số trên vẫn chính xác.", systemImage: "lock.shield")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 4)
            } else {
                row(String(localized: "Riêng"), bytes: process.privateSize)
                row(String(localized: "Đã nén"), bytes: process.compressedSize)
                row(String(localized: "Dùng chung"), bytes: process.sharedSize)
                row(String(localized: "Có thể huỷ"), bytes: process.purgeableSize)
            }
        }
        .card(padding: 14)
    }

    private func row(_ label: String, bytes: UInt64, bold: Bool = false) -> some View {
        HStack {
            Text(verbatim: label)
                .font(.caption)
                .foregroundStyle(bold ? .primary : .secondary)
            Spacer()
            Text(verbatim: ByteFormatter.format(bytes))
                .font(.system(size: 12).monospacedDigit())
                .fontWeight(bold ? .semibold : .regular)
                .help(ByteFormatter.tooltip(bytes))
        }
    }

    private func textRow(_ label: String, _ value: String) -> some View {
        HStack {
            Text(verbatim: label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Text(verbatim: value)
                .font(.system(size: 12).monospacedDigit())
        }
    }

    /// Total CPU time used since launch: "8,4 giây", "3 phút 12 giây", "2 giờ 5 phút".
    static func formatCPUTime(_ nanos: UInt64) -> String {
        let seconds = Double(nanos) / 1_000_000_000
        if seconds < 60 {
            return String(localized: "\(ByteFormatter.number(seconds, decimals: 1)) giây")
        }
        let total = Int(seconds)
        let hours = total / 3600, minutes = (total % 3600) / 60
        if hours > 0 {
            return String(localized: "\(hours) giờ \(minutes) phút")
        }
        return String(localized: "\(minutes) phút \(total % 60) giây")
    }

    // MARK: - Actions

    private var revealURL: URL? {
        ProcessTableView.Coordinator.revealURL(for: process)
    }

    private var actions: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    pendingForceQuit = false
                } label: {
                    Label("Thoát", systemImage: "xmark.circle")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .help(process.isGroup
                      ? String(localized: "Thoát \(process.displayName) cùng \(process.memberCount) tiến trình của nó. Ứng dụng có thể hỏi lưu tệp trước.")
                      : String(localized: "Thoát \(process.name). Ứng dụng có thể hỏi lưu tệp trước."))

                Button(role: .destructive) {
                    pendingForceQuit = true
                } label: {
                    Label("Buộc thoát", systemImage: "bolt.circle")
                        .frame(maxWidth: .infinity)
                }
                .help("Đóng ngay lập tức. Dữ liệu chưa lưu sẽ bị mất.")
            }
            .controlSize(.large)
            .disabled(terminationBlockReason != nil)

            if onRestart != nil {
                Button {
                    confirmRestart = true
                } label: {
                    if isRestarting {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("Đang khởi động lại…")
                        }
                        .frame(maxWidth: .infinity)
                    } else {
                        Label("Khởi động lại", systemImage: "arrow.clockwise.circle")
                            .frame(maxWidth: .infinity)
                    }
                }
                .controlSize(.large)
                .disabled(isRestarting)
                .help("Thoát \(process.displayName) bình thường rồi tự mở lại: lấy lại phần RAM ứng dụng tích tụ khi chạy lâu.")
            }

            if let reason = terminationBlockReason {
                Label(reason, systemImage: "lock.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if let onSetLimit {
                AppLimitMenu(limitGB: limitGB, onChange: onSetLimit)
            }

            if let url = revealURL {
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                } label: {
                    Label("Hiện trong Finder", systemImage: "folder")
                        .frame(maxWidth: .infinity)
                }
                .controlSize(.regular)
            }
        }
        .confirmationDialog(
            pendingForceQuit == true ? String(localized: "Buộc thoát “\(process.displayName)”?") : String(localized: "Thoát “\(process.displayName)”?"),
            isPresented: Binding(
                get: { pendingForceQuit != nil },
                set: { if !$0 { pendingForceQuit = nil } }
            )
        ) {
            if let force = pendingForceQuit {
                Button(force ? String(localized: "Buộc thoát") : String(localized: "Thoát"), role: force ? .destructive : nil) {
                    onTerminate?(force)
                    pendingForceQuit = nil
                }
            }
            Button("Huỷ", role: .cancel) { pendingForceQuit = nil }
        } message: {
            Text(verbatim: pendingForceQuit == true
                 ? String(localized: "Ứng dụng bị đóng ngay lập tức. Mọi dữ liệu chưa lưu sẽ bị mất.")
                 : String(localized: "Ứng dụng sẽ đóng bình thường và có thể hỏi bạn lưu tệp."))
        }
    }
}

/// Axis values for the memory history chart: round steps in one unit
/// ("20 MB, 40 MB, 60 MB") and clock times that are not cut off at the edges.
private struct HistoryAxis {
    let start: Date
    let end: Date
    let top: Double
    let valueTicks: [Double]
    let timeTicks: [Date]
    private let divisor: Double
    private let unit: String
    private let decimals: Int

    init(history: [FootprintPoint]) {
        let peak = Double(history.map(\.bytes).max() ?? 0)
        let gib = 1_073_741_824.0
        let mib = 1_048_576.0
        divisor = peak >= gib ? gib : mib
        unit = peak >= gib ? "GB" : "MB"

        // Headroom so the peak never touches the top edge.
        top = max(peak / divisor * 1.15, 0.1)
        let step = Self.niceStep(top / 3)
        valueTicks = Array(stride(from: 0, through: top, by: step))
        decimals = (0...3).first { d in
            let scaled = step * pow(10, Double(d))
            return abs(scaled - scaled.rounded()) < 1e-6
        } ?? 2

        start = history.first?.time ?? Date()
        end = max(history.last?.time ?? start, start.addingTimeInterval(60))
        timeTicks = Self.clockTicks(from: start, to: end)
    }

    func units(_ bytes: UInt64) -> Double {
        Double(bytes) / divisor
    }

    func label(_ units: Double) -> String {
        units <= 0 ? "0" : "\(ByteFormatter.number(units, decimals: decimals)) \(unit)"
    }

    /// The smallest of 1, 2, 2.5, 5 × 10ⁿ that is at least `raw`.
    private static func niceStep(_ raw: Double) -> Double {
        guard raw > 0 else { return 1 }
        let magnitude = pow(10, floor(log10(raw)))
        let normalized = raw / magnitude
        let nice = [1, 2, 2.5, 5, 10].first { $0 >= normalized - 1e-9 } ?? 10
        return nice * magnitude
    }

    /// Whole-minute marks (every 1, 2, 5 … 60 minutes) at most ~3 across, kept
    /// away from both edges where their labels would be clipped.
    private static func clockTicks(from start: Date, to end: Date) -> [Date] {
        let span = end.timeIntervalSince(start)
        let minutes = [1.0, 2, 5, 10, 15, 30, 60].first { span / ($0 * 60) <= 3 } ?? 60
        let step = minutes * 60
        let margin = span * 0.1
        // Align to the local clock, so marks fall on :00, :15, :30 …
        let offset = Double(TimeZone.current.secondsFromGMT(for: start))
        let localStart = start.timeIntervalSince1970 + offset + margin
        let localEnd = end.timeIntervalSince1970 + offset - margin
        var ticks: [Date] = []
        var t = (localStart / step).rounded(.up) * step
        while t <= localEnd {
            ticks.append(Date(timeIntervalSince1970: t - offset))
            t += step
        }
        return ticks
    }
}
