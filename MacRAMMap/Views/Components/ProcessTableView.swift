//
//  ProcessTableView.swift
//  MacRAMMap
//
//  AppKit NSTableView wrapped for SwiftUI. Handles hundreds of rows smoothly,
//  native sorting and keyboard navigation, plus:
//    • app icon and a note ("Nên thoát…", "Của macOS") in the name column
//    • a bar next to the memory figure
//    • right-click a row  → Thoát / Buộc thoát / Khởi động lại / Bỏ qua / Hiện trong Finder / Sao chép
//    • right-click header → show or hide columns (remembered between launches)
//

import SwiftUI
import AppKit

struct ProcessTableView: NSViewRepresentable {
    let processes: [ProcessMemoryInfo]
    @Binding var selectedPID: Int32?
    /// Rows to badge as possible memory leaks.
    var flaggedPIDs: Set<Int32> = []
    /// Processes of the apps suggested for quitting.
    var idlePIDs: Set<Int32> = []
    /// Why a row cannot be quit (nil = can be quit).
    var blockReason: (ProcessMemoryInfo) -> String? = { _ in nil }
    /// Quit (false) or Force Quit (true) a row.
    var onTerminate: (ProcessMemoryInfo, Bool) -> Void = { _, _ in }
    /// Why a row cannot be restarted (nil = it can).
    var restartBlockReason: (ProcessMemoryInfo) -> String? = { _ in "" }
    var onRestart: (ProcessMemoryInfo) -> Void = { _ in }
    /// The app a row belongs to on the ignore list and whether it is on it,
    /// or nil when the row cannot go on the list.
    var ignoreTarget: (ProcessMemoryInfo) -> (name: String, ignored: Bool)? = { _ in nil }
    var onToggleIgnore: (ProcessMemoryInfo) -> Void = { _ in }
    /// The app's own RAM limit in GB (nil = the general one applies).
    var limitGB: (ProcessMemoryInfo) -> Double? = { _ in nil }
    var onSetLimit: (ProcessMemoryInfo, Double?) -> Void = { _, _ in }
    /// One row per app, not per process.
    var groupsByApp = true

    enum ColumnID: String, CaseIterable {
        case name, footprint, cpu, compressed, resident, wired, `private`, shared, purgeable, pid, user

        var title: String {
            switch self {
            case .name:       String(localized: "Tên")
            case .footprint:  String(localized: "Bộ nhớ")
            case .cpu:        "CPU"
            case .compressed: String(localized: "Đã nén")
            case .resident:   String(localized: "Thường trú")
            case .wired:      String(localized: "Cố định")
            case .private:    String(localized: "Riêng")
            case .shared:     String(localized: "Dùng chung")
            case .purgeable:  String(localized: "Có thể huỷ")
            case .pid:        "PID"
            case .user:       String(localized: "Người dùng")
            }
        }

        var headerHelp: String {
            switch self {
            case .name:       String(localized: "Tên ứng dụng hoặc tiến trình. Số trong ngoặc là số tiến trình được gộp.")
            case .footprint:  String(localized: "Bộ nhớ thực sự thuộc về tiến trình (physical footprint), giống cột Bộ nhớ trong Activity Monitor.")
            case .cpu:        String(localized: "CPU dùng từ lần cập nhật trước, tính theo một nhân: 100% là một nhân chạy hết công suất. Giống cột % CPU trong Activity Monitor.")
            case .compressed: String(localized: "Phần bộ nhớ của tiến trình đang bị nén. Thường không đọc được do macOS chặn (SIP).")
            case .resident:   String(localized: "Số trang đang nằm trong RAM, gồm cả phần dùng chung với tiến trình khác.")
            case .wired:      String(localized: "Bộ nhớ cố định, không thể nén hay chuyển ra ổ đĩa.")
            case .private:    String(localized: "Bộ nhớ riêng của tiến trình. Thường không đọc được do macOS chặn (SIP).")
            case .shared:     String(localized: "Bộ nhớ ánh xạ từ tệp, có thể dùng chung. Thường không đọc được do macOS chặn (SIP).")
            case .purgeable:  String(localized: "Bộ nhớ đệm mà ứng dụng cho phép macOS huỷ khi cần.")
            case .pid:        String(localized: "Mã số tiến trình.")
            case .user:       String(localized: "Tài khoản chạy tiến trình.")
            }
        }

        var defaultWidth: CGFloat {
            switch self {
            case .name:       260
            case .footprint:  190
            case .cpu:        60
            case .user:       100
            case .pid:        62
            default:          92
            }
        }

        /// The memory figure without its bar.
        static let narrowBarsWidth: CGFloat = 84
        /// Room for most app names.
        static let roomyNameWidth: CGFloat = 200

        /// Columns that are empty for almost every process start hidden:
        /// SIP blocks task_for_pid (compressed/private/shared/purgeable), and
        /// per-process wired memory is 0 outside a few drivers. So do the
        /// ones few people read; right-click the header to show them.
        var hiddenByDefault: Bool {
            switch self {
            case .name, .footprint, .cpu, .pid: false
            default: true
            }
        }

        var isNumeric: Bool { self != .name && self != .user }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false

        let tableView = NSTableView()
        tableView.style = .inset
        tableView.backgroundColor = .clear
        tableView.gridStyleMask = .solidHorizontalGridLineMask
        tableView.gridColor = .labelColor.withAlphaComponent(0.07)
        tableView.allowsColumnReordering = true
        tableView.allowsColumnResizing = true
        tableView.allowsMultipleSelection = false
        tableView.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        tableView.rowHeight = 44
        tableView.intercellSpacing = NSSize(width: 10, height: 1)

        for colID in ColumnID.allCases {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(colID.rawValue))
            column.title = colID.title
            column.headerToolTip = colID.headerHelp
            column.width = colID.defaultWidth
            column.minWidth = colID == .name ? 130 : 56
            column.headerCell.alignment = colID.isNumeric ? .right : .left
            column.isHidden = colID.hiddenByDefault
            column.sortDescriptorPrototype = NSSortDescriptor(
                key: colID.rawValue,
                ascending: colID == .name || colID == .user || colID == .pid
            )
            tableView.addTableColumn(column)
        }

        // Default sort: memory, largest first.
        tableView.sortDescriptors = [NSSortDescriptor(key: ColumnID.footprint.rawValue, ascending: false)]

        // Remember widths, order and hidden columns between launches.
        tableView.autosaveName = "MacRAMMap.ProcessTable.v5"
        tableView.autosaveTableColumns = true

        tableView.delegate = context.coordinator
        tableView.dataSource = context.coordinator

        let rowMenu = NSMenu()
        rowMenu.delegate = context.coordinator
        tableView.menu = rowMenu

        let headerMenu = NSMenu()
        headerMenu.delegate = context.coordinator
        tableView.headerView?.menu = headerMenu

        scrollView.documentView = tableView
        context.coordinator.tableView = tableView
        context.coordinator.rowMenu = rowMenu
        context.coordinator.headerMenu = headerMenu
        context.coordinator.updateData(processes: processes, selectedPID: selectedPID)

        // Keep the name column sized to whatever width is left, so the number
        // columns never get pushed out of view (e.g. when the detail panel opens).
        scrollView.contentView.postsFrameChangedNotifications = true
        context.coordinator.frameObserver = NotificationCenter.default.addObserver(
            forName: NSView.frameDidChangeNotification,
            object: scrollView.contentView,
            queue: .main
        ) { [weak coordinator = context.coordinator] _ in
            MainActor.assumeIsolated { coordinator?.fitNameColumn() }
        }

        return scrollView
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.updateData(processes: processes, selectedPID: selectedPID)
    }

    // MARK: - Coordinator

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
        var parent: ProcessTableView
        weak var tableView: NSTableView?
        weak var rowMenu: NSMenu?
        weak var headerMenu: NSMenu?
        private var sortedProcesses: [ProcessMemoryInfo] = []
        private var isUpdatingSelectionProgrammatically = false
        private var flaggedPIDs: Set<Int32> = []
        private var idlePIDs: Set<Int32> = []
        /// The longest bar.
        private var biggest: UInt64 = 1
        /// Width of the memory column before it was made narrower to fit. The
        /// default at first: the width saved last time may be the narrow one.
        private var fullBarsWidth: CGFloat? = ColumnID.footprint.defaultWidth
        nonisolated(unsafe) var frameObserver: NSObjectProtocol?

        init(parent: ProcessTableView) {
            self.parent = parent
        }

        deinit {
            if let frameObserver { NotificationCenter.default.removeObserver(frameObserver) }
        }

        /// Name column = available width − all other visible columns. When that
        /// leaves too little, the bars next to the memory figures get shorter
        /// first, so CPU and PID stay in view.
        func fitNameColumn() {
            guard let tableView,
                  let clip = tableView.enclosingScrollView?.contentView,
                  let nameColumn = tableView.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier(ColumnID.name.rawValue))
            else { return }
            let visible = tableView.tableColumns.filter { !$0.isHidden }
            let spacing = tableView.intercellSpacing.width * CGFloat(visible.count)
            // The inset style keeps a margin on both sides of the columns.
            let first = tableView.tableColumns.firstIndex { !$0.isHidden } ?? 0
            let margins = 2 * tableView.rect(ofColumn: first).minX
            var room = floor(clip.bounds.width - spacing - margins)
            for column in visible where column !== nameColumn { room -= column.width }

            if let bars = visible.first(where: { $0.identifier.rawValue == ColumnID.footprint.rawValue }) {
                let full = max(fullBarsWidth ?? bars.width, bars.width)
                let wanted = min(full, max(ColumnID.narrowBarsWidth, room + bars.width - ColumnID.roomyNameWidth))
                if abs(bars.width - wanted) > 0.5 {
                    room += bars.width - wanted
                    bars.width = wanted
                }
                fullBarsWidth = wanted < full ? full : nil
            }

            let target = max(nameColumn.minWidth, room)
            if abs(nameColumn.width - target) > 0.5 {
                nameColumn.width = target
            }
        }

        func updateData(processes: [ProcessMemoryInfo], selectedPID: Int32?) {
            guard let tableView else { return }
            let newSorted = Self.sort(processes, using: tableView.sortDescriptors)
            let newFlags = parent.flaggedPIDs
            let newIdle = parent.idlePIDs
            let flagsChanged = newFlags != flaggedPIDs || newIdle != idlePIDs
            let previous = sortedProcesses
            sortedProcesses = newSorted
            flaggedPIDs = newFlags
            idlePIDs = newIdle
            biggest = max(newSorted.reduce(0) { max($0, $1.physicalFootprint) }, 1)

            if newSorted == previous && !flagsChanged {
                // Nothing changed (e.g. SwiftUI re-render) — skip the reload.
            } else if newSorted.count == previous.count
                        && zip(newSorted, previous).allSatisfy({ $0.pid == $1.pid }) {
                // Same rows in the same order: refresh only the visible cells.
                let visible = tableView.rows(in: tableView.visibleRect)
                if visible.length > 0 {
                    tableView.reloadData(
                        forRowIndexes: IndexSet(integersIn: visible.location..<(visible.location + visible.length)),
                        columnIndexes: IndexSet(integersIn: 0..<tableView.numberOfColumns)
                    )
                }
            } else {
                tableView.reloadData()
            }

            isUpdatingSelectionProgrammatically = true
            if let pid = selectedPID,
               let row = sortedProcesses.firstIndex(where: { $0.pid == pid }) {
                tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            } else {
                tableView.deselectAll(nil)
            }
            isUpdatingSelectionProgrammatically = false
        }

        func numberOfRows(in tableView: NSTableView) -> Int {
            sortedProcesses.count
        }

        func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
            let previousPID = parent.selectedPID
            sortedProcesses = Self.sort(sortedProcesses, using: tableView.sortDescriptors)
            tableView.reloadData()

            if let pid = previousPID,
               let row = sortedProcesses.firstIndex(where: { $0.pid == pid }) {
                isUpdatingSelectionProgrammatically = true
                tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                isUpdatingSelectionProgrammatically = false
            }
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !isUpdatingSelectionProgrammatically, let tableView else { return }
            let row = tableView.selectedRow
            let newPID: Int32? = (row >= 0 && row < sortedProcesses.count) ? sortedProcesses[row].pid : nil
            if parent.selectedPID != newPID {
                Task { @MainActor [weak self] in
                    self?.parent.selectedPID = newPID
                }
            }
        }

        // MARK: Cells

        func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
            let id = NSUserInterfaceItemIdentifier("Row")
            if let reused = tableView.makeView(withIdentifier: id, owner: self) as? ProcessRowView { return reused }
            let view = ProcessRowView()
            view.identifier = id
            return view
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard row < sortedProcesses.count,
                  let rawID = tableColumn?.identifier.rawValue,
                  let colID = ColumnID(rawValue: rawID) else { return nil }

            let proc = sortedProcesses[row]
            let cellID = NSUserInterfaceItemIdentifier("Cell_\(rawID)")
            let cell = (tableView.makeView(withIdentifier: cellID, owner: self) as? NSTableCellView)
                ?? makeCell(colID, identifier: cellID)

            configure(cell: cell, for: proc, column: colID)
            return cell
        }

        private func makeCell(_ column: ColumnID, identifier: NSUserInterfaceItemIdentifier) -> NSTableCellView {
            switch column {
            case .name:      makeNameCell(identifier: identifier)
            case .footprint: MemoryBarCell(identifier: identifier)
            default:         makeTextCell(identifier: identifier, isNumeric: column.isNumeric)
            }
        }

        private func makeTextCell(identifier: NSUserInterfaceItemIdentifier, isNumeric: Bool) -> NSTableCellView {
            let cell = NSTableCellView()
            cell.identifier = identifier
            let textField = NSTextField(labelWithString: "")
            textField.translatesAutoresizingMaskIntoConstraints = false
            textField.lineBreakMode = .byTruncatingTail
            textField.alignment = isNumeric ? .right : .left
            textField.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
            cell.addSubview(textField)
            cell.textField = textField
            NSLayoutConstraint.activate([
                textField.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
                textField.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2),
                textField.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
            return cell
        }

        private func makeNameCell(identifier: NSUserInterfaceItemIdentifier) -> NSTableCellView {
            let cell = NameCell()
            cell.identifier = identifier
            return cell
        }

        /// The line under a name: what to do about the app, or what it is.
        private func note(for proc: ProcessMemoryInfo) -> (text: String, isWarning: Bool) {
            if flaggedPIDs.contains(proc.pid) { return (String(localized: "RAM tăng liên tục"), true) }
            if idlePIDs.contains(proc.pid) { return (String(localized: "Nên thoát: mở nhưng không dùng"), true) }
            if proc.isMacOSComponent { return (String(localized: "Của macOS"), false) }
            if !parent.groupsByApp, let app = proc.appName, app != proc.name { return (app, false) }
            return (String(localized: "\(proc.memberCount) tiến trình"), false)
        }

        private func configure(cell: NSTableCellView, for proc: ProcessMemoryInfo, column: ColumnID) {
            guard let textField = cell.textField else { return }
            textField.textColor = .labelColor
            cell.toolTip = nil

            switch column {
            case .name:
                if let icon = AppIconCache.icon(for: proc, size: 18) {
                    cell.imageView?.image = icon
                    cell.imageView?.imageScaling = .scaleProportionallyUpOrDown
                    cell.imageView?.contentTintColor = nil
                } else {
                    cell.imageView?.image = AppIconCache.backgroundProcessSymbol
                    cell.imageView?.imageScaling = .scaleNone
                    cell.imageView?.contentTintColor = .tertiaryLabelColor
                }
                var tip = proc.isGroup ? String(localized: "\(proc.displayName): gộp \(proc.memberCount) tiến trình") : proc.name
                if flaggedPIDs.contains(proc.pid) {
                    tip += String(localized: "\nRAM tăng liên tục, có thể bị rò rỉ bộ nhớ.")
                }
                textField.stringValue = proc.displayName
                let note = note(for: proc)
                (cell as? NameCell)?.note.stringValue = note.text
                (cell as? NameCell)?.note.textColor = note.isWarning ? NameCell.attention : .secondaryLabelColor
                cell.toolTip = tip

            case .footprint:
                textField.stringValue = ByteFormatter.format(proc.physicalFootprint)
                (cell as? MemoryBarCell)?.bar.fraction = Double(proc.physicalFootprint) / Double(biggest)
                cell.toolTip = ByteFormatter.tooltip(proc.physicalFootprint)

            case .cpu:
                textField.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
                textField.stringValue = ByteFormatter.number(proc.cpuPercent, decimals: 1)
                textField.textColor = proc.cpuPercent >= 80 ? .systemOrange
                    : (proc.cpuPercent < 0.05 ? .tertiaryLabelColor : .labelColor)

            case .pid:
                textField.stringValue = "\(proc.pid)"
                textField.textColor = .secondaryLabelColor

            case .user:
                textField.stringValue = proc.user
                textField.textColor = .secondaryLabelColor

            case .resident:   setByteCell(textField, cell: cell, bytes: proc.residentSize)
            case .wired:      setByteCell(textField, cell: cell, bytes: proc.wiredSize)
            case .compressed: setByteCell(textField, cell: cell, bytes: proc.compressedSize, restricted: proc.isRestricted)
            case .private:    setByteCell(textField, cell: cell, bytes: proc.privateSize, restricted: proc.isRestricted)
            case .shared:     setByteCell(textField, cell: cell, bytes: proc.sharedSize, restricted: proc.isRestricted)
            case .purgeable:  setByteCell(textField, cell: cell, bytes: proc.purgeableSize, restricted: proc.isRestricted)
            }
        }

        private func setByteCell(_ textField: NSTextField, cell: NSTableCellView, bytes: UInt64, restricted: Bool = false) {
            textField.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
            if bytes == 0 {
                textField.stringValue = "—"
                textField.textColor = .tertiaryLabelColor
                cell.toolTip = restricted ? String(localized: "Không đọc được: macOS chặn (SIP)") : nil
            } else {
                textField.stringValue = ByteFormatter.format(bytes)
                cell.toolTip = ByteFormatter.tooltip(bytes)
            }
        }

        // MARK: Menus

        func menuNeedsUpdate(_ menu: NSMenu) {
            menu.removeAllItems()
            if menu === headerMenu {
                buildHeaderMenu(menu)
            } else if menu === rowMenu {
                buildRowMenu(menu)
            }
        }

        private func buildHeaderMenu(_ menu: NSMenu) {
            let title = NSMenuItem(title: String(localized: "Hiện cột"), action: nil, keyEquivalent: "")
            title.isEnabled = false
            menu.addItem(title)
            for colID in ColumnID.allCases where colID != .name {
                guard let column = tableView?.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier(colID.rawValue)) else { continue }
                let item = NSMenuItem(title: colID.title, action: #selector(toggleColumn(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = colID.rawValue
                item.state = column.isHidden ? .off : .on
                item.toolTip = colID.headerHelp
                menu.addItem(item)
            }
            menu.addItem(.separator())
            let reset = NSMenuItem(title: String(localized: "Khôi phục mặc định"), action: #selector(resetColumns), keyEquivalent: "")
            reset.target = self
            menu.addItem(reset)
        }

        @objc private func toggleColumn(_ sender: NSMenuItem) {
            guard let raw = sender.representedObject as? String,
                  let column = tableView?.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier(raw)) else { return }
            column.isHidden.toggle()
            fitNameColumn()
        }

        @objc private func resetColumns() {
            for colID in ColumnID.allCases {
                guard let column = tableView?.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier(colID.rawValue)) else { continue }
                column.isHidden = colID.hiddenByDefault
                column.width = colID.defaultWidth
            }
            fullBarsWidth = nil
            fitNameColumn()
        }

        private var clickedProcess: ProcessMemoryInfo? {
            guard let row = tableView?.clickedRow, row >= 0, row < sortedProcesses.count else { return nil }
            return sortedProcesses[row]
        }

        private func buildRowMenu(_ menu: NSMenu) {
            guard let proc = clickedProcess else { return }
            let blocked = parent.blockReason(proc)
            let name = proc.displayName

            let quit = NSMenuItem(title: String(localized: "Thoát “\(name)”"), action: #selector(quitClicked), keyEquivalent: "")
            quit.target = self
            quit.isEnabled = blocked == nil
            quit.toolTip = blocked
            menu.addItem(quit)

            let force = NSMenuItem(title: String(localized: "Buộc thoát “\(name)”…"), action: #selector(forceQuitClicked), keyEquivalent: "")
            force.target = self
            force.isEnabled = blocked == nil
            force.toolTip = blocked
            menu.addItem(force)

            if parent.restartBlockReason(proc) == nil {
                let restart = NSMenuItem(title: String(localized: "Khởi động lại “\(name)”"), action: #selector(restartClicked), keyEquivalent: "")
                restart.target = self
                restart.toolTip = String(localized: "Thoát bình thường rồi tự mở lại, để lấy lại phần RAM ứng dụng tích tụ khi chạy lâu.")
                menu.addItem(restart)
            }

            if let target = parent.ignoreTarget(proc) {
                let title = target.ignored
                    ? String(localized: "Thôi bỏ qua “\(target.name)”")
                    : String(localized: "Bỏ qua “\(target.name)” trong gợi ý và cảnh báo")
                let item = NSMenuItem(title: title, action: #selector(toggleIgnoreClicked), keyEquivalent: "")
                item.target = self
                item.toolTip = target.ignored
                    ? String(localized: "MacRAMMap sẽ lại gợi ý thoát và cảnh báo về ứng dụng này.")
                    : String(localized: "Không gợi ý thoát, không báo RAM tăng liên tục, ngốn CPU hay vượt ngưỡng cho ứng dụng này nữa.")
                menu.addItem(item)
                menu.addItem(limitItem(for: proc, name: target.name))
            }

            menu.addItem(.separator())

            if Self.revealURL(for: proc) != nil {
                let reveal = NSMenuItem(title: String(localized: "Hiện trong Finder"), action: #selector(revealClicked), keyEquivalent: "")
                reveal.target = self
                menu.addItem(reveal)
            }

            let copyName = NSMenuItem(title: String(localized: "Sao chép tên"), action: #selector(copyNameClicked), keyEquivalent: "")
            copyName.target = self
            menu.addItem(copyName)

            let copyPID = NSMenuItem(title: String(localized: "Sao chép PID"), action: #selector(copyPIDClicked), keyEquivalent: "")
            copyPID.target = self
            menu.addItem(copyPID)
        }

        /// "Báo khi … dùng quá ▸": the app's own RAM limit.
        private func limitItem(for proc: ProcessMemoryInfo, name: String) -> NSMenuItem {
            let current = parent.limitGB(proc)
            let submenu = NSMenu()
            func add(_ title: String, _ gb: Double?) {
                let item = NSMenuItem(title: title, action: #selector(limitClicked(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = gb
                item.state = current == gb ? .on : .off
                submenu.addItem(item)
            }
            add(String(localized: "Theo ngưỡng chung"), nil)
            submenu.addItem(.separator())
            for gb in AppLimits.choices { add(AppLimits.title(gb: gb), gb) }
            let item = NSMenuItem(title: String(localized: "Báo khi “\(name)” dùng quá"), action: nil, keyEquivalent: "")
            item.submenu = submenu
            return item
        }

        @objc private func limitClicked(_ sender: NSMenuItem) {
            guard let proc = clickedProcess else { return }
            parent.onSetLimit(proc, sender.representedObject as? Double)
        }

        @objc private func quitClicked() {
            guard let proc = clickedProcess else { return }
            parent.onTerminate(proc, false)
        }

        @objc private func forceQuitClicked() {
            guard let proc = clickedProcess else { return }
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = String(localized: "Buộc thoát “\(proc.displayName)”?")
            alert.informativeText = String(localized: "Ứng dụng sẽ bị đóng ngay lập tức. Mọi dữ liệu chưa lưu sẽ bị mất.")
            alert.addButton(withTitle: String(localized: "Buộc thoát"))
            alert.addButton(withTitle: String(localized: "Huỷ"))
            alert.buttons.first?.hasDestructiveAction = true
            if alert.runModal() == .alertFirstButtonReturn {
                parent.onTerminate(proc, true)
            }
        }

        @objc private func restartClicked() {
            guard let proc = clickedProcess else { return }
            parent.onRestart(proc)
        }

        @objc private func toggleIgnoreClicked() {
            guard let proc = clickedProcess else { return }
            parent.onToggleIgnore(proc)
        }

        @objc private func revealClicked() {
            guard let proc = clickedProcess, let url = Self.revealURL(for: proc) else { return }
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }

        @objc private func copyNameClicked() {
            guard let proc = clickedProcess else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(proc.displayName, forType: .string)
        }

        @objc private func copyPIDClicked() {
            guard let proc = clickedProcess else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString("\(proc.pid)", forType: .string)
        }

        static func revealURL(for proc: ProcessMemoryInfo) -> URL? {
            if let path = proc.appBundlePath { return URL(fileURLWithPath: path) }
            if let exe = ProcessMemoryCollector.executablePath(for: proc.pid) { return URL(fileURLWithPath: exe) }
            return nil
        }

        // MARK: Sorting

        private static func sort(_ items: [ProcessMemoryInfo], using descriptors: [NSSortDescriptor]) -> [ProcessMemoryInfo] {
            guard let primary = descriptors.first,
                  let key = primary.key,
                  let col = ColumnID(rawValue: key) else {
                return items.sorted { $0.physicalFootprint > $1.physicalFootprint }
            }

            let asc = primary.ascending
            return items.sorted { lhs, rhs in
                let result: Bool
                switch col {
                case .name:       result = lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName) == .orderedAscending
                case .pid:        result = lhs.pid < rhs.pid
                case .user:       result = lhs.user.localizedCaseInsensitiveCompare(rhs.user) == .orderedAscending
                case .footprint:  result = lhs.physicalFootprint < rhs.physicalFootprint
                case .cpu:        result = lhs.cpuPercent < rhs.cpuPercent
                case .resident:   result = lhs.residentSize < rhs.residentSize
                case .compressed: result = lhs.compressedSize < rhs.compressedSize
                case .wired:      result = lhs.wiredSize < rhs.wiredSize
                case .private:    result = lhs.privateSize < rhs.privateSize
                case .shared:     result = lhs.sharedSize < rhs.sharedSize
                case .purgeable:  result = lhs.purgeableSize < rhs.purgeableSize
                }
                return asc ? result : !result
            }
        }
    }
}

// MARK: - Row and Cells

/// Selected rows get a quiet blue. The system's accent blue would swallow
/// the memory bars.
private final class ProcessRowView: NSTableRowView {
    private static let selection = MemoryColors.nsColor(light: 0xD6E4F8, dark: 0x2B3B50)

    override var isEmphasized: Bool {
        get { false }
        set {}
    }

    override func drawSelection(in dirtyRect: NSRect) {
        guard selectionHighlightStyle != .none else { return }
        Self.selection.setFill()
        let radius: CGFloat = Theme.isGlass ? 10 : 6
        NSBezierPath(roundedRect: bounds.insetBy(dx: 6, dy: 1), xRadius: radius, yRadius: radius).fill()
    }
}

/// Icon, name, and a note under the name.
private final class NameCell: NSTableCellView {
    static let attention = MemoryColors.nsColor(light: 0x96600A, dark: 0xF0C06A)
    let note = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)
        let icon = NSImageView()
        icon.imageScaling = .scaleProportionallyUpOrDown
        let name = NSTextField(labelWithString: "")
        name.font = .systemFont(ofSize: 13, weight: .medium)
        note.font = .systemFont(ofSize: 11.5)
        for view in [icon, name, note] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        for label in [name, note] {
            label.lineBreakMode = .byTruncatingTail
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 10),
                label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
            ])
        }
        imageView = icon
        textField = name
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 24),
            icon.heightAnchor.constraint(equalToConstant: 24),
            name.bottomAnchor.constraint(equalTo: centerYAnchor, constant: 1),
            note.topAnchor.constraint(equalTo: centerYAnchor, constant: 2),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }
}

/// The memory figure with a bar showing it next to the biggest row's.
private final class MemoryBarCell: NSTableCellView {
    let bar = BarView()

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        let value = NSTextField(labelWithString: "")
        value.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        value.alignment = .right
        for view in [bar, value] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        textField = value
        NSLayoutConstraint.activate([
            value.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
            value.centerYAnchor.constraint(equalTo: centerYAnchor),
            value.widthAnchor.constraint(equalToConstant: 62),
            bar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            bar.trailingAnchor.constraint(equalTo: value.leadingAnchor, constant: -8),
            bar.centerYAnchor.constraint(equalTo: centerYAnchor),
            bar.heightAnchor.constraint(equalToConstant: 6),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// In a narrow column only the figure fits; a bar of a few points would
    /// look like a dot.
    override func layout() {
        super.layout()
        bar.isHidden = bounds.width < 110
    }

    final class BarView: NSView {
        private static let color = MemoryColors.nsColor(light: 0x2A74D8, dark: 0x3987E5)
        var fraction = 0.0 {
            didSet { if abs(fraction - oldValue) > 0.002 { needsDisplay = true } }
        }

        override func draw(_ dirtyRect: NSRect) {
            // Rounded where the value ends, square where the bar starts.
            let width = max(2, bounds.width * CGFloat(min(max(fraction, 0), 1)))
            let radius = min(3, width / 2)
            NSBezierPath(rect: bounds).setClip()
            Self.color.setFill()
            NSBezierPath(roundedRect: NSRect(x: -radius * 2, y: 0, width: width + radius * 2, height: bounds.height),
                         xRadius: radius, yRadius: radius).fill()
        }
    }
}
