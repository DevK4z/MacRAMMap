//
//  SnapshotDiffView.swift
//  MacRAMMap
//
//  "So sánh bộ nhớ": two moments side by side (a saved snapshot and now,
//  or two snapshots) — the totals, then every app with how much its RAM
//  went up or down, biggest change first.
//

import SwiftUI

struct SnapshotDiffView: View {
    let comparison: SnapshotComparison
    let onCompareWithFile: () -> Void
    let onClose: () -> Void

    @State private var hideSmallChanges = true
    @State private var search = ""

    /// Changes smaller than this are hidden by default.
    private let smallChange: UInt64 = 5 * 1_048_576

    private var shownApps: [SnapshotComparison.AppDelta] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return comparison.apps.filter { app in
            (!hideSmallChanges || app.change.magnitude >= smallChange)
                && (query.isEmpty || app.name.localizedCaseInsensitiveContains(query))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(20)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    summary
                    metricsGrid
                    appsSection
                }
                .padding(20)
            }
            Divider()
            HStack {
                Button("So với tệp khác…", action: onCompareWithFile)
                Spacer()
                Button("Đóng", action: onClose)
                    .keyboardShortcut(.cancelAction)
            }
            .padding(14)
        }
        .frame(width: 780, height: 660)
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: "arrow.left.arrow.right.square")
                .font(.system(size: 30))
                .foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 4) {
                Text("So sánh bộ nhớ")
                    .font(.title2.weight(.semibold))
                Text(verbatim: "\(sideText(comparison.before))  →  \(sideText(comparison.after))")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Text(verbatim: String(localized: "Cách nhau \(MemoryInsightsEngine.formatDuration(max(comparison.timeBetween, 60)))"))
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
    }

    private func sideText(_ side: SnapshotComparison.Side) -> String {
        "\(side.label) (\(side.date.formatted(date: .abbreviated, time: .shortened)))"
    }

    // MARK: - Summary

    private var summary: some View {
        let change = comparison.usedChange
        let growers = comparison.apps.filter { $0.change > 0 }.prefix(3)
        let shrinkers = comparison.apps.filter { $0.change < 0 }.prefix(3)
        var lines: [String] = []
        if change.magnitude < 20 * 1_048_576 {
            lines.append(String(localized: "RAM đang dùng gần như không đổi."))
        } else {
            let amount = ByteFormatter.format(change.magnitude)
            lines.append(change > 0
                         ? String(localized: "RAM đang dùng tăng \(amount).")
                         : String(localized: "RAM đang dùng giảm \(amount)."))
        }
        if !growers.isEmpty {
            lines.append(String(localized: "Tăng nhiều nhất: ") + growers.map { "\($0.name) \(ByteFormatter.formatDelta($0.change))" }.joined(separator: ", ") + ".")
        }
        if !shrinkers.isEmpty {
            lines.append(String(localized: "Giảm nhiều nhất: ") + shrinkers.map { "\($0.name) \(ByteFormatter.formatDelta($0.change))" }.joined(separator: ", ") + ".")
        }
        return Text(verbatim: lines.joined(separator: " "))
            .font(.callout)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - Totals

    private var metricsGrid: some View {
        Grid(alignment: .trailing, horizontalSpacing: 18, verticalSpacing: 6) {
            GridRow {
                Text("Số liệu chung").gridColumnAlignment(.leading)
                Text("Trước")
                Text("Sau")
                Text("Chênh lệch")
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            Divider()
            ForEach(comparison.metrics) { metric in
                GridRow {
                    Text(verbatim: metric.name).gridColumnAlignment(.leading)
                    Text(verbatim: ByteFormatter.format(metric.before))
                    Text(verbatim: ByteFormatter.format(metric.after))
                    changeText(metric.change, higherIsWorse: metric.higherIsWorse)
                }
                .font(.callout.monospacedDigit())
            }
        }
        .padding(14)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    // MARK: - Apps

    private var appsSection: some View {
        let apps = shownApps
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Text(verbatim: String(localized: "Theo ứng dụng (\(apps.count)/\(comparison.apps.count))"))
                    .font(.headline)
                Spacer()
                Toggle("Ẩn thay đổi dưới 5 MB", isOn: $hideSmallChanges)
                    .toggleStyle(.checkbox)
                    .font(.caption)
                TextField("Tìm ứng dụng", text: $search)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 160)
            }
            Grid(alignment: .trailing, horizontalSpacing: 18, verticalSpacing: 5) {
                GridRow {
                    Text("Ứng dụng").gridColumnAlignment(.leading)
                    Text("Trước")
                    Text("Sau")
                    Text("Chênh lệch")
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                Divider()
                ForEach(apps) { app in
                    GridRow {
                        HStack(spacing: 6) {
                            Text(verbatim: app.name)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            if app.isNew {
                                tag(String(localized: "mới mở"), .blue)
                            } else if app.isGone {
                                tag(String(localized: "đã thoát"), .secondary)
                            }
                        }
                        .frame(maxWidth: 330, alignment: .leading)
                        .gridColumnAlignment(.leading)
                        Text(verbatim: app.before.map { ByteFormatter.format($0) } ?? "—")
                        Text(verbatim: app.after.map { ByteFormatter.format($0) } ?? "—")
                        changeText(app.change, higherIsWorse: true)
                    }
                    .font(.callout.monospacedDigit())
                }
            }
            if apps.isEmpty {
                Text(hideSmallChanges ? String(localized: "Không ứng dụng nào thay đổi từ 5 MB trở lên.") : String(localized: "Không có ứng dụng nào."))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func tag(_ text: String, _ color: Color) -> some View {
        Text(verbatim: text)
            .font(.caption2.weight(.medium))
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .foregroundStyle(color)
            .background(color.opacity(0.12), in: Capsule())
    }

    /// "+1,2 GB" in orange when it grew (green for free RAM), "−300 MB" the other way.
    private func changeText(_ change: Int64, higherIsWorse: Bool) -> some View {
        let color: Color = change == 0 ? .secondary : ((change > 0) == higherIsWorse ? .orange : .green)
        return Text(verbatim: change == 0 ? "0" : ByteFormatter.formatDelta(change))
            .foregroundStyle(color)
    }
}
