//
//  ProcessesTab.swift
//  MacRAMMap
//
//  "Ứng dụng" — every app (helpers folded in) or every process, sortable,
//  searchable from the window toolbar, with filters on top and a card with
//  details and actions for the selected row.
//

import SwiftUI
import AppKit

struct ProcessesTab: View {
    @Bindable var viewModel: MemoryMonitorViewModel
    /// Little room next to the sidebar: the details take less of it.
    @State private var isNarrow = false

    var body: some View {
        let filtered = viewModel.filteredProcesses
        VStack(spacing: 0) {
            filterBar
            if viewModel.appFilter == .idle && !viewModel.quitSuggestions.isEmpty {
                idleBar
            }
            if viewModel.appFilter != .notMacOS && !(viewModel.leakSuspects.isEmpty && viewModel.cpuHogs.isEmpty) {
                warnings
            }

            HStack(alignment: .top, spacing: 0) {
                ZStack {
                    ProcessTableView(
                        processes: filtered,
                        selectedPID: $viewModel.selectedProcessPID,
                        flaggedPIDs: Set(filtered.filter(viewModel.isLeakSuspect).map(\.pid)),
                        idlePIDs: viewModel.quitSuggestions.isEmpty ? [] : viewModel.idlePIDs,
                        blockReason: { viewModel.terminationBlockReason(for: $0) },
                        onTerminate: { proc, force in viewModel.terminateProcess(proc, force: force) },
                        restartBlockReason: { viewModel.restartBlockReason(for: $0) },
                        onRestart: { viewModel.restartApp($0) },
                        ignoreTarget: { row in
                            guard viewModel.ignoreKey(for: row) != nil else { return nil }
                            let app = viewModel.appRow(containing: row.pid) ?? row
                            return (IgnoreListStore.name(for: app), viewModel.isIgnored(row))
                        },
                        onToggleIgnore: { row in
                            if viewModel.isIgnored(row) { viewModel.unignore(row) } else { viewModel.ignore(row) }
                        },
                        limitGB: { viewModel.appLimit(for: $0) },
                        onSetLimit: { viewModel.setAppLimit($1, for: $0) },
                        groupsByApp: viewModel.groupByApp
                    )
                    if filtered.isEmpty {
                        emptyState
                    }
                }

                if let selected = viewModel.selectedProcess {
                    ProcessInspectorView(viewModel: viewModel, process: selected, width: isNarrow ? 300 : 340) {
                        viewModel.selectedProcessPID = nil
                    }
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .animation(.easeInOut(duration: 0.2), value: viewModel.selectedProcessPID)
        }
        .onGeometryChange(for: Bool.self) { $0.size.width < 860 } action: { isNarrow = $0 }
        .background(Theme.page)
        .searchable(text: $viewModel.processSearchText, placement: .toolbar, prompt: "Tìm tên hoặc PID")
        .onAppear { viewModel.isProcessesTabVisible = true }
        .onDisappear { viewModel.isProcessesTabVisible = false }
    }

    // MARK: - Filter Bar

    private var filterBar: some View {
        let idle = viewModel.quitSuggestions.count
        return HStack(spacing: 8) {
            chip(.all, String(localized: "Tất cả"))
            chip(.idle, idle > 0 ? String(localized: "Nên thoát · \(idle)") : String(localized: "Nên thoát"))
            chip(.notMacOS, String(localized: "Ẩn của macOS"))

            Spacer(minLength: 8)

            if viewModel.unreadableProcessCount > 0 {
                Label {
                    Text(verbatim: String(localized: "Không gồm \(viewModel.unreadableProcessCount) tiến trình hệ thống"))
                } icon: {
                    Image(systemName: "lock.shield")
                }
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .help("macOS không cho ứng dụng thường đọc RAM của tiến trình hệ thống (root, WindowServer…), và bạn cũng không thể thoát chúng. Phần RAM đó vẫn được tính trong Tổng quan.")
            }

            Picker("Hiển thị", selection: $viewModel.groupByApp) {
                Text("Theo ứng dụng").tag(true)
                Text("Từng tiến trình").tag(false)
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .fixedSize()
            .help("Theo ứng dụng: gộp một ứng dụng với mọi tiến trình phụ của nó (ví dụ trình duyệt và các tab) thành một dòng.")
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    private func chip(_ filter: AppFilter, _ title: String) -> some View {
        FilterChip(title: title, isOn: viewModel.appFilter == filter) { viewModel.appFilter = filter }
    }

    // MARK: - Idle Apps and Warnings

    /// Over the list of idle apps: what quitting all of them gives back.
    private var idleBar: some View {
        HStack(spacing: 12) {
            Text(verbatim: String(localized: "Có thể lấy lại \(ByteFormatter.format(viewModel.reclaimableByQuitting))"))
                .font(.system(size: 13, weight: .semibold))
            Text("Ứng dụng vẫn hỏi lưu tệp.")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            QuitSuggestionsButton(viewModel: viewModel)
        }
        .card(padding: 12)
        .padding(.horizontal, 20)
        .padding(.bottom, 10)
    }

    private var warnings: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(viewModel.leakSuspects.prefix(3)) { leak in
                warning(icon: "chart.line.uptrend.xyaxis",
                        text: String(localized: "\(leak.displayName): \(leak.summary) và vẫn đang tăng. Có thể bị rò rỉ bộ nhớ, khởi động lại sẽ lấy lại phần RAM này.")) {
                    RestartAppButton(viewModel: viewModel, pid: leak.pid)
                    if let app = viewModel.appRow(containing: leak.pid) {
                        IgnoreAppButton(viewModel: viewModel, row: app)
                    }
                }
            }
            ForEach(viewModel.cpuHogs.prefix(3)) { hog in
                warning(icon: "flame.fill",
                        text: String(localized: "\(hog.group.displayName): \(hog.summary). Máy sẽ nóng và hao pin; thoát nếu bạn không cần nó chạy.")) {
                    IgnoreAppButton(viewModel: viewModel, row: hog.group)
                }
            }
        }
        .card(padding: 12)
        .padding(.horizontal, 20)
        .padding(.bottom, 10)
    }

    private func warning<Actions: View>(icon: String, text: String, @ViewBuilder actions: () -> Actions) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .foregroundStyle(Theme.attention)
                .frame(width: 18)
            Text(verbatim: text)
                .font(.system(size: 12.5))
                .lineLimit(2)
            Spacer(minLength: 8)
            actions()
        }
    }

    // MARK: - Empty State

    @ViewBuilder
    private var emptyState: some View {
        if viewModel.processes.isEmpty {
            ProgressView("Đang đọc danh sách tiến trình…")
        } else if !viewModel.processSearchText.isEmpty {
            ContentUnavailableView(
                "Không có kết quả",
                systemImage: "magnifyingglass",
                description: Text(verbatim: String(localized: "Không tìm thấy “\(viewModel.processSearchText)”. Thử tên khác hoặc số PID."))
            )
        } else if viewModel.appFilter == .idle {
            ContentUnavailableView(
                "Không có ứng dụng nào nên thoát",
                systemImage: "checkmark.circle",
                description: Text("Khi có ứng dụng lớn chạy nền mà bạn không dùng, nó sẽ hiện ở đây.")
            )
        }
    }
}
