//
//  ProcessInspectorView.swift
//  MacRAMMap
//
//  The card for the selected app or process. What can be done comes first
//  (Thoát, Khởi động lại, and a menu for the rest), then three tabs:
//    • Tổng quan  — RAM over the last hour, CPU, the app's own RAM limit
//    • Tiến trình — the processes inside an app, and the process tree
//    • Nâng cao   — memory figures, command line, ports, VM map
//

import SwiftUI
import Charts
import AppKit

struct ProcessInspectorView: View {
    let viewModel: MemoryMonitorViewModel
    let process: ProcessMemoryInfo
    var width: CGFloat = 340
    let onClose: () -> Void

    enum Tab: Hashable { case summary, processes, advanced }

    @State private var tab = Tab.summary
    @State private var pendingForceQuit: Bool?
    @State private var confirmRestart = false
    @State private var showAllChildren = false
    @State private var pendingChild: ProcessMemoryInfo?
    /// Command line, ancestors and ports: read once a tab needs them.
    @State private var details: ProcessDetails?
    @State private var showsVMMap = false

    /// Rows shown before "Hiện tất cả".
    private let childPreviewCount = 8

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            actions
            Picker("Phần chi tiết", selection: $tab) {
                Text("Tổng quan").tag(Tab.summary)
                Text("Tiến trình").tag(Tab.processes)
                Text("Nâng cao").tag(Tab.advanced)
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    switch tab {
                    case .summary:   summaryTab
                    case .processes: processesTab
                    case .advanced:  advancedTab
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, 4)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .card(fillHeight: true)
        .frame(width: width)
        .padding(.trailing, 20)
        .padding(.bottom, 20)
        .padding(.leading, 8)
        .task(id: tab == .summary ? 0 : process.pid) {
            details = nil
            guard tab != .summary else { return }
            let pid = process.pid, members = process.memberPIDs
            let read = await Task.detached(priority: .userInitiated) { ProcessDetails.read(pid: pid, members: members) }.value
            if !Task.isCancelled { details = read }
        }
        .onChange(of: process.pid) { showAllChildren = false }
        .sheet(isPresented: $showsVMMap) {
            VMMapSheet(process: process) { showsVMMap = false }
        }
    }

    // MARK: - Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 12) {
                AppIconView(process: process, size: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: process.displayName)
                        .font(.system(size: 17, weight: .semibold))
                        .lineLimit(2)
                    Text(verbatim: process.isGroup
                         ? String(localized: "\(process.memberCount) tiến trình · PID chính \(String(process.pid))")
                         : "PID \(process.pid)")
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .help(String(localized: "Tài khoản: \(process.user)"))
                Spacer(minLength: 0)
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                        .background(Color.primary.opacity(0.08), in: Circle())
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                .help("Đóng bảng chi tiết")
            }
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Text(verbatim: ByteFormatter.format(process.physicalFootprint))
                    .font(.system(size: 24, weight: .bold).monospacedDigit())
                Text(verbatim: "\(ByteFormatter.formatPercent(part: process.physicalFootprint, whole: viewModel.totalPhysicalMemory)) RAM")
                    .font(.system(size: 13).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .help(ByteFormatter.tooltip(process.physicalFootprint))
        }
    }

    // MARK: - Actions

    private var actions: some View {
        let blocked = viewModel.terminationBlockReason(for: process)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    pendingForceQuit = false
                } label: {
                    Text("Thoát").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(blocked != nil)
                .help(process.isGroup
                      ? String(localized: "Thoát \(process.displayName) cùng \(process.memberCount) tiến trình của nó. Ứng dụng có thể hỏi lưu tệp trước.")
                      : String(localized: "Thoát \(process.name). Ứng dụng có thể hỏi lưu tệp trước."))

                if viewModel.restartingPIDs.contains(process.pid) {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Đang khởi động lại…").font(.system(size: 12)).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                } else if viewModel.restartBlockReason(for: process) == nil {
                    Button {
                        confirmRestart = true
                    } label: {
                        Text("Khởi động lại").lineLimit(1).frame(maxWidth: .infinity)
                    }
                    .help("Thoát \(process.displayName) bình thường rồi tự mở lại: lấy lại phần RAM ứng dụng tích tụ khi chạy lâu.")
                }

                moreMenu(isBlocked: blocked != nil)
            }
            .controlSize(.large)
            .themedButtonShape()

            if let blocked {
                Label(blocked, systemImage: "lock.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
            }
        }
        .confirmationDialog(
            pendingForceQuit == true ? String(localized: "Buộc thoát “\(process.displayName)”?") : String(localized: "Thoát “\(process.displayName)”?"),
            isPresented: Binding(get: { pendingForceQuit != nil }, set: { if !$0 { pendingForceQuit = nil } })
        ) {
            if let force = pendingForceQuit {
                Button(force ? String(localized: "Buộc thoát") : String(localized: "Thoát"), role: force ? .destructive : nil) {
                    viewModel.terminateProcess(process, force: force)
                    pendingForceQuit = nil
                }
            }
            Button("Huỷ", role: .cancel) { pendingForceQuit = nil }
        } message: {
            Text(verbatim: pendingForceQuit == true
                 ? String(localized: "Ứng dụng bị đóng ngay lập tức. Mọi dữ liệu chưa lưu sẽ bị mất.")
                 : String(localized: "Ứng dụng sẽ đóng bình thường và có thể hỏi bạn lưu tệp."))
        }
        .background {
            // A dialog of its own: two on one view would replace each other.
            Color.clear.confirmationDialog("Khởi động lại “\(process.displayName)”?", isPresented: $confirmRestart) {
                Button("Khởi động lại") { viewModel.restartApp(process) }
                Button("Huỷ", role: .cancel) {}
            } message: {
                Text(verbatim: String(localized: "Ứng dụng sẽ thoát bình thường (có thể hỏi lưu tệp) rồi tự mở lại. Cửa sổ và tab chỉ được mở lại nếu ứng dụng hỗ trợ khôi phục."))
            }
        }
    }

    private func moreMenu(isBlocked: Bool) -> some View {
        Menu {
            Button("Buộc thoát…", role: .destructive) { pendingForceQuit = true }
                .disabled(isBlocked)
            Divider()
            if viewModel.ignoreKey(for: process) != nil {
                Toggle("Bỏ qua trong gợi ý", isOn: Binding(
                    get: { viewModel.isIgnored(process) },
                    set: { if $0 { viewModel.ignore(process) } else { viewModel.unignore(process) } }
                ))
            }
            if let url = ProcessTableView.Coordinator.revealURL(for: process) {
                Button("Hiện trong Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            }
            Button("Sao chép PID") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(String(process.pid), forType: .string)
            }
        } label: {
            // In a Text, so the button is as tall as the two next to it.
            Text(Image(systemName: "ellipsis")).accessibilityLabel("Thao tác khác")
        }
        .menuIndicator(.hidden)
        .menuStyle(.button)
        .buttonStyle(.bordered)
        .fixedSize()
        .help("Buộc thoát, bỏ qua, hiện trong Finder, sao chép PID")
    }

    // MARK: - Tổng quan

    @ViewBuilder
    private var summaryTab: some View {
        if viewModel.isLeakSuspect(process) {
            HStack(alignment: .top, spacing: 9) {
                Image(systemName: "chart.line.uptrend.xyaxis").foregroundStyle(Theme.attention)
                VStack(alignment: .leading, spacing: 2) {
                    Text("RAM tăng liên tục").fontWeight(.semibold)
                    Text("Ứng dụng dùng RAM ngày càng nhiều mà không giảm, có thể bị rò rỉ bộ nhớ. Khởi động lại sẽ lấy lại phần RAM đó.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.system(size: 12.5))
            }
        }

        let history = viewModel.memoryHistory(for: process)
        VStack(alignment: .leading, spacing: 8) {
            InspectorHeading(text: history.count >= 3
                ? String(localized: "RAM trong \(MemoryInsightsEngine.formatDuration(history.last!.time.timeIntervalSince(history.first!.time)))")
                : String(localized: "RAM theo thời gian"))
            if history.count >= 3 {
                historyChart(history)
                InspectorNote(text: historySummary(history))
            } else {
                InspectorNote(text: String(localized: "Đang ghi lại, mỗi phút một điểm. Biểu đồ có sau vài phút."))
            }
        }

        HStack(alignment: .top, spacing: 16) {
            Figure(title: String(localized: "CPU hiện tại"), value: ByteFormatter.formatPercent(process.cpuPercent),
                   help: String(localized: "Tính theo một nhân: 100% là một nhân chạy hết công suất."))
            Figure(title: String(localized: "Thường trú (RSS)"), value: ByteFormatter.format(process.residentSize),
                   help: String(localized: "Số trang đang nằm trong RAM, gồm cả phần dùng chung với tiến trình khác."))
        }

        if viewModel.ignoreKey(for: process) != nil {
            Divider()
            HStack {
                Text("Báo khi dùng quá").font(.system(size: 13))
                Spacer(minLength: 8)
                AppLimitPicker(limitGB: viewModel.appLimit(for: process)) { viewModel.setAppLimit($0, for: process) }
            }
        }
    }

    private func historyChart(_ history: [FootprintPoint]) -> some View {
        let color = viewModel.isLeakSuspect(process) ? Color.orange : MemoryColors.appMemory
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
    private func historySummary(_ history: [FootprintPoint]) -> String {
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

    // MARK: - Tiến trình

    @ViewBuilder
    private var processesTab: some View {
        let children = viewModel.groupByApp ? viewModel.memberProcesses(of: process) : []
        if process.isGroup && !children.isEmpty {
            let shown = showAllChildren ? children : Array(children.prefix(childPreviewCount))
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    InspectorHeading(text: String(localized: "Tiến trình con (\(children.count))"))
                    Spacer()
                    Text("RAM · CPU").font(.system(size: 11)).foregroundStyle(.secondary)
                        .padding(.trailing, 30) // past the ✕ of the rows
                }
                ForEach(shown) { child in
                    childRow(child)
                    Divider().opacity(0.6)
                }
                if children.count > childPreviewCount {
                    Button(showAllChildren ? String(localized: "Thu gọn") : String(localized: "Hiện tất cả \(children.count) tiến trình")) {
                        showAllChildren.toggle()
                    }
                    .buttonStyle(.link)
                    .font(.system(size: 12.5))
                }
            }
            .confirmationDialog(
                "Thoát “\(pendingChild?.name ?? "")”?",
                isPresented: Binding(get: { pendingChild != nil }, set: { if !$0 { pendingChild = nil } }),
                presenting: pendingChild
            ) { child in
                Button("Thoát") { viewModel.terminateProcess(child, force: false) }
                Button("Huỷ", role: .cancel) {}
            } message: { child in
                Text(verbatim: child.pid == process.pid
                     ? String(localized: "Đây là tiến trình chính: thoát nó sẽ thoát cả \(process.displayName) (có thể hỏi lưu tệp).")
                     : String(localized: "Chỉ thoát tiến trình này (PID \(String(child.pid))). Ứng dụng có thể mở lại nó khi cần, ví dụ tải lại một tab."))
            }
        }
        if let details {
            ProcessTreeSection(process: process, details: details, allProcesses: viewModel.processes)
        }
    }

    private func childRow(_ child: ProcessMemoryInfo) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: child.name)
                    .font(.system(size: 12.5, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(verbatim: child.pid == process.pid ? String(localized: "PID \(String(child.pid)) · tiến trình chính") : "PID \(child.pid)")
                    .font(.system(size: 11.5).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .help(child.executablePath ?? child.name)
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 1) {
                Text(verbatim: ByteFormatter.format(child.physicalFootprint))
                    .font(.system(size: 12.5).monospacedDigit())
                Text(verbatim: ByteFormatter.formatPercent(child.cpuPercent))
                    .font(.system(size: 11.5).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Group {
                if let blocked = viewModel.terminationBlockReason(for: child) {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                        .help(blocked)
                } else {
                    Button { pendingChild = child } label: {
                        Image(systemName: "xmark.circle")
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .help("Thoát riêng tiến trình \(child.name)")
                }
            }
            .frame(width: 22)
        }
    }

    // MARK: - Nâng cao

    @ViewBuilder
    private var advancedTab: some View {
        VStack(alignment: .leading, spacing: 7) {
            InspectorHeading(text: String(localized: "Bộ nhớ"))
            row(String(localized: "Đang dùng (footprint)"), bytes: process.physicalFootprint)
            row(String(localized: "Thường trú (RSS)"), bytes: process.residentSize)
            if process.wiredSize > 0 {
                row(String(localized: "Cố định"), bytes: process.wiredSize)
            }
            if process.isRestricted {
                // Only rows we can actually read; one note instead of four
                // "Không đọc được" lines.
                InspectorNote(text: String(localized: "macOS (SIP) không cho xem phần riêng / nén / dùng chung. Các số trên vẫn chính xác."))
            } else {
                row(String(localized: "Riêng"), bytes: process.privateSize)
                row(String(localized: "Đã nén"), bytes: process.compressedSize)
                row(String(localized: "Dùng chung"), bytes: process.sharedSize)
                row(String(localized: "Có thể huỷ"), bytes: process.purgeableSize)
            }
            if process.cpuTimeNanos > 0 {
                HStack {
                    Text("Thời gian CPU").foregroundStyle(.secondary)
                    Spacer()
                    Text(verbatim: Self.formatCPUTime(process.cpuTimeNanos)).monospacedDigit()
                }
                .font(.system(size: 12.5))
            }
        }
        if let details {
            ProcessCommandSection(details: details)
            ProcessPortsSection(process: process, details: details)
        }
        Button {
            showsVMMap = true
        } label: {
            Text("Bản đồ vùng nhớ (VM Map)…").frame(maxWidth: .infinity)
        }
        .controlSize(.large)
        .themedButtonShape()
        .help("Bộ nhớ ảo của tiến trình chia theo mục đích: MALLOC, STACK, IOSURFACE, thư viện…")
    }

    private func row(_ label: String, bytes: UInt64) -> some View {
        HStack {
            Text(verbatim: label).foregroundStyle(.secondary)
            Spacer()
            Text(verbatim: ByteFormatter.format(bytes))
                .monospacedDigit()
                .help(ByteFormatter.tooltip(bytes))
        }
        .font(.system(size: 12.5))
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
}

// MARK: - Text

/// A heading inside the inspector.
struct InspectorHeading: View {
    let text: String

    var body: some View {
        Text(verbatim: text)
            .font(.system(size: 13, weight: .semibold))
            .accessibilityAddTraits(.isHeader)
    }
}

struct InspectorNote: View {
    let text: String

    var body: some View {
        Text(verbatim: text)
            .font(.system(size: 12.5))
            .foregroundStyle(.secondary)
            // Inside the inspector's ScrollView, so growing is safe here.
            .fixedSize(horizontal: false, vertical: true)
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
