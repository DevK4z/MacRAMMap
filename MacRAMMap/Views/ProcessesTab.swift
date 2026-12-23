//
//  ProcessesTab.swift
//  MacRAMMap
//
//  "Ứng dụng" — every app (helpers folded in) or every process, sortable,
//  searchable from the window toolbar, with idle-app suggestions on top and
//  a detail panel for the selected row.
//

import SwiftUI
import AppKit

struct ProcessesTab: View {
    @Bindable var viewModel: MemoryMonitorViewModel

    var body: some View {
        let filtered = viewModel.filteredProcesses
        VStack(spacing: 0) {
            filterBar(filtered)
            Divider()

            if !viewModel.quitSuggestions.isEmpty || !viewModel.leakSuspects.isEmpty || !viewModel.cpuHogs.isEmpty {
                insightsBanner
                Divider()
            }

            HStack(spacing: 0) {
                ZStack {
                    ProcessTableView(
                        processes: filtered,
                        selectedPID: $viewModel.selectedProcessPID,
                        flaggedPIDs: Set(filtered.filter(viewModel.isLeakSuspect).map(\.pid)),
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
                        onSetLimit: { viewModel.setAppLimit($1, for: $0) }
                    )
                    if filtered.isEmpty {
                        emptyState
                    }
                }

                if let selected = viewModel.selectedProcess {
                    Divider()
                    ProcessInspectorView(
                        process: selected,
                        totalPhysicalMemory: viewModel.totalPhysicalMemory,
                        isLeakSuspect: viewModel.isLeakSuspect(selected),
                        history: viewModel.memoryHistory(for: selected),
                        onClose: { viewModel.selectedProcessPID = nil },
                        terminationBlockReason: viewModel.terminationBlockReason(for: selected),
                        onTerminate: { force in viewModel.terminateProcess(selected, force: force) },
                        isRestarting: viewModel.restartingPIDs.contains(selected.pid),
                        onRestart: viewModel.restartBlockReason(for: selected) == nil
                            ? { viewModel.restartApp(selected) } : nil,
                        children: viewModel.groupByApp ? viewModel.memberProcesses(of: selected) : [],
                        childBlockReason: { viewModel.terminationBlockReason(for: $0) },
                        onTerminateChild: { viewModel.terminateProcess($0, force: false) },
                        allProcesses: viewModel.processes,
                        limitGB: viewModel.appLimit(for: selected),
                        onSetLimit: viewModel.ignoreKey(for: selected) == nil
                            ? nil : { viewModel.setAppLimit($0, for: selected) }
                    )
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .animation(.easeInOut(duration: 0.2), value: viewModel.selectedProcessPID)
        }
        .searchable(text: $viewModel.processSearchText, placement: .toolbar, prompt: "Tìm ứng dụng, PID, tài khoản")
        .onAppear { viewModel.isProcessesTabVisible = true }
        .onDisappear { viewModel.isProcessesTabVisible = false }
    }

    // MARK: - Filter Bar

    private func filterBar(_ filtered: [ProcessMemoryInfo]) -> some View {
        let totalFootprint = filtered.reduce(UInt64(0)) { $0 &+ $1.physicalFootprint }

        return HStack(spacing: 14) {
            Picker("Hiển thị", selection: $viewModel.groupByApp) {
                Text("Theo ứng dụng").tag(true)
                Text("Từng tiến trình").tag(false)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .help("Theo ứng dụng: gộp một ứng dụng với mọi tiến trình phụ của nó (ví dụ trình duyệt và các tab) thành một dòng.")

            Spacer()

            if viewModel.unreadableProcessCount > 0 {
                Label {
                    Text(verbatim: String(localized: "Không gồm \(viewModel.unreadableProcessCount) tiến trình hệ thống"))
                } icon: {
                    Image(systemName: "lock.shield")
                }
                .font(.caption)
                .foregroundStyle(.tertiary)
                .help("macOS không cho ứng dụng thường đọc RAM của tiến trình hệ thống (root, WindowServer…), và bạn cũng không thể thoát chúng. Phần RAM đó vẫn được tính trong Tổng quan.")
            }

            Text(verbatim: String(localized: "\(filtered.count) \(viewModel.groupByApp ? String(localized: "mục") : String(localized: "tiến trình")) · tổng \(ByteFormatter.format(totalFootprint))"))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .help("Tổng có thể lớn hơn RAM đã dùng một chút vì một số vùng nhớ được nhiều tiến trình dùng chung.")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    // MARK: - Insights Banner

    private var insightsBanner: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !viewModel.quitSuggestions.isEmpty {
                let total = viewModel.quitSuggestions.reduce(UInt64(0)) { $0 &+ $1.group.physicalFootprint }
                HStack {
                    Label {
                        Text(verbatim: String(localized: "Thoát các ứng dụng đang không dùng này sẽ giải phóng khoảng \(ByteFormatter.format(total))"))
                            .font(.caption.weight(.semibold))
                    } icon: {
                        Image(systemName: "lightbulb.fill")
                            .foregroundStyle(.yellow)
                    }
                    Spacer(minLength: 8)
                    QuitAllSuggestionsButton(viewModel: viewModel)
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(viewModel.quitSuggestions) { suggestion in
                            suggestionChip(suggestion)
                        }
                    }
                    .padding(.vertical, 1)
                }
            }
            ForEach(viewModel.cpuHogs.prefix(3)) { hog in
                HStack {
                    Label {
                        Text(verbatim: String(localized: "\(hog.group.displayName): \(hog.summary). Máy sẽ nóng và hao pin; thoát nếu bạn không cần nó chạy."))
                            .font(.caption)
                    } icon: {
                        Image(systemName: "flame.fill")
                            .foregroundStyle(.orange)
                    }
                    Spacer(minLength: 8)
                    IgnoreAppButton(viewModel: viewModel, row: hog.group)
                }
            }
            ForEach(viewModel.leakSuspects.prefix(3)) { leak in
                HStack {
                    Label {
                        Text(verbatim: String(localized: "\(leak.displayName): \(leak.summary) và vẫn đang tăng. Có thể bị rò rỉ bộ nhớ, khởi động lại sẽ lấy lại phần RAM này."))
                            .font(.caption)
                    } icon: {
                        Image(systemName: "chart.line.uptrend.xyaxis")
                            .foregroundStyle(.orange)
                    }
                    Spacer(minLength: 8)
                    RestartAppButton(viewModel: viewModel, pid: leak.pid)
                    if let app = viewModel.appRow(containing: leak.pid) {
                        IgnoreAppButton(viewModel: viewModel, row: app)
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.yellow.opacity(0.06))
    }

    private func suggestionChip(_ suggestion: QuitSuggestion) -> some View {
        let app = suggestion.group
        return HStack(spacing: 8) {
            AppIconView(process: app, size: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: "\(app.displayName) · \(ByteFormatter.format(app.physicalFootprint))")
                    .font(.caption.weight(.semibold))
                Text(verbatim: suggestion.reason)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Button("Thoát") {
                viewModel.terminateProcess(app, force: false)
            }
            .controlSize(.small)
            .help("Thoát \(app.displayName) bình thường. Ứng dụng có thể hỏi lưu tệp trước.")
            IgnoreAppButton(viewModel: viewModel, row: app)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
        .contentShape(Rectangle())
        .onTapGesture {
            viewModel.groupByApp = true
            viewModel.selectedProcessPID = app.pid
        }
        .help("Bấm để xem chi tiết")
    }

    // MARK: - Empty State

    @ViewBuilder
    private var emptyState: some View {
        if viewModel.processes.isEmpty {
            ProgressView("Đang đọc danh sách tiến trình…")
        } else {
            ContentUnavailableView(
                "Không có kết quả",
                systemImage: "magnifyingglass",
                description: Text(verbatim: String(localized: "Không tìm thấy “\(viewModel.processSearchText)”. Thử tên khác hoặc số PID."))
            )
        }
    }
}
