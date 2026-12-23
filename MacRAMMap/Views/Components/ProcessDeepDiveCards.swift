//
//  ProcessDeepDiveCards.swift
//  MacRAMMap
//
//  The inspector's cards for developers: the full command line, the process
//  tree, listening ports, and the button for the VM map. Read when a process
//  is selected, off the main thread, and dropped with the panel.
//

import SwiftUI
import AppKit

struct ProcessDeepDiveCards: View {
    let process: ProcessMemoryInfo
    /// Every process, for the names and sizes in the tree.
    let allProcesses: [ProcessMemoryInfo]

    @State private var details: ProcessDetails?
    @State private var didCopy = false
    @State private var showsVMMap = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let details {
                commandCard(details)
                treeCard(details)
                portsCard(details)
            }
            Button {
                showsVMMap = true
            } label: {
                Label("Bản đồ vùng nhớ (VM Map)…", systemImage: "square.grid.3x3.square")
                    .frame(maxWidth: .infinity)
            }
            .help("Bộ nhớ ảo của tiến trình chia theo mục đích: MALLOC, STACK, IOSURFACE, thư viện…")
        }
        .task(id: process.pid) {
            details = nil
            didCopy = false
            let pid = process.pid, members = process.memberPIDs
            let read = await Task.detached(priority: .userInitiated) { ProcessDetails.read(pid: pid, members: members) }.value
            if !Task.isCancelled { details = read }
        }
        .sheet(isPresented: $showsVMMap) {
            VMMapSheet(process: process) { showsVMMap = false }
        }
    }

    private func title(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
    }

    private func note(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - Command Line

    private func commandCard(_ details: ProcessDetails) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                title(String(localized: "Lệnh khởi chạy"))
                Spacer()
                if let command = details.commandLine {
                    Button(didCopy ? String(localized: "Đã sao chép") : String(localized: "Sao chép")) {
                        NSPasteboard.general.clearContents()
                        didCopy = NSPasteboard.general.setString(command, forType: .string)
                    }
                    .controlSize(.small)
                }
            }
            if let command = details.commandLine {
                // Some apps have kilobytes of arguments; Sao chép gives them all.
                Text(verbatim: command.count > 1_500 ? command.prefix(1_500) + "…" : command)
                    .font(.system(size: 11, design: .monospaced))
                    .lineLimit(8)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                note(String(localized: "macOS không cho đọc lệnh của tiến trình này."))
            }
        }
        .card(padding: 14)
    }

    // MARK: - Tree

    private func treeCard(_ details: ProcessDetails) -> some View {
        let tree = ProcessTree.rows(for: process, ancestors: details.ancestors, processes: allProcesses)
        return VStack(alignment: .leading, spacing: 5) {
            title(String(localized: "Cây tiến trình"))
                .padding(.bottom, 2)
            ForEach(tree.rows) { row in
                HStack(spacing: 5) {
                    if row.depth > 0 {
                        Image(systemName: "arrow.turn.down.right")
                            .font(.system(size: 8))
                            .foregroundStyle(.tertiary)
                    }
                    Text(verbatim: row.name)
                        .fontWeight(row.isSelected ? .semibold : .regular)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .layoutPriority(1)
                    Text(verbatim: String(row.pid))
                        .foregroundStyle(.tertiary)
                    Spacer(minLength: 4)
                    if let footprint = row.footprint {
                        Text(verbatim: ByteFormatter.format(footprint))
                            .foregroundStyle(.secondary)
                            .fixedSize()
                    }
                }
                .font(.caption.monospacedDigit())
                .padding(.leading, CGFloat(min(row.depth, 8)) * 9)
                .help(Text(verbatim: "\(row.name) · PID \(row.pid)"))
            }
            if tree.hidden > 0 {
                note(String(localized: "và \(tree.hidden) tiến trình khác"))
            }
        }
        .card(padding: 14)
    }

    // MARK: - Ports

    private func portsCard(_ details: ProcessDetails) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            title(String(localized: "Cổng mạng đang lắng nghe"))
                .padding(.bottom, 2)
            if let ports = details.ports {
                if ports.isEmpty {
                    note(String(localized: "Không có cổng nào."))
                }
                ForEach(ports.prefix(20)) { port in
                    HStack(spacing: 6) {
                        Text(verbatim: port.isTCP ? "TCP" : "UDP")
                            .foregroundStyle(.secondary)
                            .frame(width: 28, alignment: .leading)
                        Text(verbatim: "\(port.address.contains(":") ? "[\(port.address)]" : port.address):\(port.port)")
                            .fontWeight(.medium)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                        Spacer(minLength: 4)
                        if process.isGroup {
                            Text(verbatim: "PID \(port.pid)").foregroundStyle(.tertiary)
                        }
                    }
                    .font(.caption.monospacedDigit())
                    .help(port.isLocalOnly
                          ? String(localized: "Chỉ nhận kết nối từ chính máy này.")
                          : String(localized: "Máy khác trong mạng có thể kết nối tới cổng này (nếu tường lửa cho phép)."))
                }
                if ports.count > 20 {
                    note(String(localized: "và \(ports.count - 20) cổng khác"))
                }
            } else {
                note(String(localized: "macOS không cho đọc cổng mạng của tiến trình này."))
            }
        }
        .card(padding: 14)
    }
}

// MARK: - VM Map

struct VMMapSheet: View {
    let process: ProcessMemoryInfo
    let onClose: () -> Void

    @State private var map: VMMap?
    private let pageSize = SystemMemoryCollector.getPageSize()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Bản đồ vùng nhớ (VM Map)")
                        .font(.title3.weight(.semibold))
                    Text(verbatim: "\(process.isGroup ? process.name : process.displayName) · PID \(process.pid)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Đọc lại") { Task { await load() } }
                    .controlSize(.small)
            }
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            HStack {
                Spacer()
                Button("Đóng", action: onClose).keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 700, height: 560)
        .task { await load() }
    }

    private func load() async {
        let pid = process.pid
        map = await Task.detached(priority: .userInitiated) { VMMap.read(pid: pid) }.value
    }

    @ViewBuilder
    private var content: some View {
        switch map {
        case nil:
            ProgressView("Đang đọc bản đồ vùng nhớ…")
        case .denied:
            CenteredEmptyState(
                systemImage: "lock.shield",
                title: String(localized: "macOS không cho xem vùng nhớ của tiến trình này"),
                message: String(localized: "System Integrity Protection và Hardened Runtime chặn việc đọc bộ nhớ của ứng dụng khác, kể cả với quyền quản trị. Vẫn xem được chính MacRAMMap và chương trình bạn tự biên dịch có quyền get-task-allow.")
            )
        case .exited:
            CenteredEmptyState(systemImage: "questionmark.circle", title: String(localized: "Tiến trình này đã thoát."))
        case .regions(let groups, let largest):
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    groupTable(groups)
                    regionTable(largest)
                }
                .padding(.trailing, 12)
            }
        }
    }

    private func groupTable(_ groups: [VMRegionGroup]) -> some View {
        Grid(alignment: .trailing, horizontalSpacing: 14, verticalSpacing: 6) {
            GridRow {
                Text("Nhóm").gridColumnAlignment(.leading)
                Text("Số vùng")
                Text("Trong RAM").help("Phần đang nằm trong RAM (resident), kể cả trang dùng chung với tiến trình khác.")
                Text("Đã ghi").help("Trang đã bị sửa (dirty): macOS phải nén hoặc swap, không bỏ đi được.")
                Text("Nén / swap")
                Text("Địa chỉ ảo").help("Phần không gian địa chỉ đã giữ chỗ. Không phải RAM thật.")
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            Divider()
            ForEach(groups) { group in
                GridRow {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: group.name).font(.system(size: 12, weight: .medium, design: .monospaced))
                        if let text = VMUserTag.explanation(for: group.tag) {
                            Text(verbatim: text).font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Text(verbatim: String(group.regionCount))
                    Text(verbatim: ByteFormatter.format(group.residentBytes)).fontWeight(.semibold)
                    Text(verbatim: ByteFormatter.format(group.dirtyBytes))
                    Text(verbatim: ByteFormatter.format(group.swappedBytes))
                    Text(verbatim: ByteFormatter.format(group.virtualBytes)).foregroundStyle(.secondary)
                }
                .font(.system(size: 12).monospacedDigit())
            }
        }
    }

    private func regionTable(_ regions: [VMRegionInfo]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: String(localized: "\(regions.count) vùng dùng nhiều bộ nhớ nhất"))
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            ForEach(regions) { region in
                HStack(spacing: 10) {
                    Text(verbatim: "0x" + String(region.startAddress, radix: 16))
                        .foregroundStyle(.secondary)
                        .frame(width: 96, alignment: .leading)
                    Text(verbatim: region.protection.description)
                    Text(verbatim: region.userTagName)
                        .fontWeight(.medium)
                    Text(verbatim: (region.path as NSString).lastPathComponent)
                        .foregroundStyle(.secondary)
                        .truncationMode(.middle)
                    Spacer(minLength: 4)
                    Text(verbatim: ByteFormatter.format(UInt64(region.residentPages) * pageSize))
                    Text(verbatim: "/ " + ByteFormatter.format(region.virtualSize))
                        .foregroundStyle(.secondary)
                        .frame(width: 84, alignment: .trailing)
                }
                .font(.system(size: 11, design: .monospaced))
                .lineLimit(1)
                .help(Text(verbatim: region.path.isEmpty ? region.shareMode.description : "\(region.path) · \(region.shareMode)"))
            }
        }
    }
}

// MARK: - RAM Limit

/// "Báo khi dùng quá…": the app's own RAM limit.
struct AppLimitMenu: View {
    /// nil = the general limit applies.
    let limitGB: Double?
    let onChange: (Double?) -> Void

    var body: some View {
        Menu {
            Picker("Ngưỡng RAM riêng", selection: Binding(get: { limitGB }, set: { onChange($0) })) {
                Text("Theo ngưỡng chung").tag(Double?.none)
                ForEach(choices, id: \.self) { gb in
                    Text(verbatim: AppLimits.title(gb: gb)).tag(Double?.some(gb))
                }
            }
            .pickerStyle(.inline)
        } label: {
            Label(limitGB.map { String(localized: "Báo khi dùng quá \(AppLimits.title(gb: $0))") }
                  ?? String(localized: "Đặt ngưỡng RAM riêng…"), systemImage: "bell.badge")
        }
        .help("Gửi thông báo khi ứng dụng này dùng nhiều RAM hơn ngưỡng, thay cho ngưỡng chung trong Cài đặt.")
    }

    private var choices: [Double] {
        guard let limitGB, !AppLimits.choices.contains(limitGB) else { return AppLimits.choices }
        return (AppLimits.choices + [limitGB]).sorted()
    }
}
