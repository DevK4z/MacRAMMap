//
//  MemoryMapView.swift
//  MacRAMMap
//
//  The RAM map: all of physical RAM as a grid of equal cells, colored by
//  what is in them, with its legend. Used big on Tổng quan and as two thin
//  rows in the menu bar panel.
//

import SwiftUI

struct MemoryMapView: View {
    let slices: [MemorySlice]
    let layout: MemoryMapLayout
    var cellHeight: CGFloat = 26
    var gap: CGFloat = 3
    var cellRadius: CGFloat = Theme.cellRadius
    /// Id of the slice to point out; the others fade.
    var highlighted: String?
    /// The slice under the pointer, nil when it leaves the map.
    var onHover: ((String?) -> Void)?

    var body: some View {
        GeometryReader { geo in
            let column = columnWidth(in: geo.size.width)
            // One shape per kind of memory: a view for each cell would be
            // 150–200 views, and a Canvas costs far more RAM (see PlotView).
            ZStack {
                ForEach(parts) { part in
                    let cells = MemoryMapCells(cells: part.cells, rows: layout.rows, column: column,
                                               cellHeight: cellHeight, gap: gap, radius: cellRadius,
                                               inset: part.slice.isEmpty ? 0.5 : 0)
                    Group {
                        if part.slice.isEmpty {
                            cells.stroke(MemoryColors.freeOutline, lineWidth: 1)
                        } else {
                            cells.fill(part.slice.color)
                        }
                    }
                    .opacity(highlighted == nil || highlighted == part.id ? 1 : 0.22)
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                guard let onHover else { return }
                switch phase {
                case .active(let point):
                    let part = layout.part(column: Int(point.x / (column + gap)), row: Int(point.y / (cellHeight + gap)))
                    onHover(part.flatMap { $0 < slices.count ? slices[$0].id : nil })
                case .ended:
                    onHover(nil)
                }
            }
        }
        .frame(height: CGFloat(layout.rows) * (cellHeight + gap) - gap)
        .accessibilityElement()
        .accessibilityLabel(Text(verbatim: String(localized: "Bản đồ RAM")))
        .accessibilityValue(Text(verbatim: slices.map { "\($0.name) \(ByteFormatter.format($0.bytes))" }.joined(separator: ", ")))
    }

    private struct Part: Identifiable {
        var id: String { slice.id }
        let slice: MemorySlice
        let cells: Range<Int>
    }

    /// The slices that have cells, with the numbers of theirs.
    private var parts: [Part] {
        var next = 0
        return zip(slices, layout.counts).compactMap { slice, count in
            guard count > 0 else { return nil }
            defer { next += count }
            return Part(slice: slice, cells: next..<(next + count))
        }
    }

    private func columnWidth(in width: CGFloat) -> CGFloat {
        let columns = CGFloat(max(layout.columns, 1))
        return max(1, (width - gap * (columns - 1)) / columns)
    }
}

/// Some of the map's cells. They are numbered down each column, then across.
private struct MemoryMapCells: Shape {
    let cells: Range<Int>
    let rows: Int
    let column: CGFloat
    let cellHeight: CGFloat
    let gap: CGFloat
    let radius: CGFloat
    let inset: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()
        for cell in cells {
            let frame = CGRect(x: rect.minX + CGFloat(cell / rows) * (column + gap),
                               y: rect.minY + CGFloat(cell % rows) * (cellHeight + gap),
                               width: column, height: cellHeight).insetBy(dx: inset, dy: inset)
            path.addRoundedRect(in: frame, cornerSize: CGSize(width: radius, height: radius), style: .continuous)
        }
        return path
    }
}

/// The map with its legend and a line explaining the part pointed at.
struct MemoryMapSection: View {
    let slices: [MemorySlice]
    let total: UInt64

    @State private var hovered: String?
    @State private var pinned: String?

    var body: some View {
        let layout = MemoryMapLayout.make(total: total, parts: slices.map(\.bytes), rows: 4, maxCells: 192)
        let shown = hovered ?? pinned

        VStack(alignment: .leading, spacing: 12) {
            MemoryMapView(slices: slices, layout: layout, highlighted: shown) { id in
                if hovered != id { hovered = id }
            }

            FlowRow(spacing: 1) {
                ForEach(slices) { slice in legend(slice, isShown: shown == slice.id) }
            }
            .padding(.horizontal, -8)

            HStack(alignment: .firstTextBaseline, spacing: 16) {
                Text(verbatim: slices.first { $0.id == shown }?.detail
                     ?? String(localized: "Trỏ vào một loại để xem nó chiếm phần nào của RAM."))
                    .lineLimit(1)
                Spacer(minLength: 0)
                Text(verbatim: String(localized: "Mỗi ô là \(ByteFormatter.format(layout.cellBytes, style: layout.cellBytes >= 1 << 30 ? .gib : .adaptive))"))
                    .font(.system(size: 12))
                    .fixedSize()
            }
            .font(.system(size: 13))
            .foregroundStyle(.secondary)
        }
    }

    private func legend(_ slice: MemorySlice, isShown: Bool) -> some View {
        Button {
            pinned = pinned == slice.id ? nil : slice.id
        } label: {
            HStack(spacing: 6) {
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(slice.isEmpty ? .clear : slice.color)
                    .strokeBorder(slice.isEmpty ? MemoryColors.freeOutline : .clear, lineWidth: 1)
                    .frame(width: 11, height: 11)
                Text(verbatim: slice.name)
                    .foregroundStyle(.secondary)
                Text(verbatim: ByteFormatter.format(slice.bytes))
                    .fontWeight(.semibold)
                    .monospacedDigit()
            }
            .font(.system(size: 13))
            .padding(.horizontal, 8)
            .frame(height: 30)
            .background(Color.primary.opacity(isShown ? 0.1 : 0),
                        in: RoundedRectangle(cornerRadius: Theme.isGlass ? 15 : 7, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if inside { hovered = slice.id } else if hovered == slice.id { hovered = nil }
        }
        .accessibilityHint(Text(verbatim: slice.detail))
        .accessibilityAddTraits(pinned == slice.id ? .isSelected : [])
    }
}

/// Views in a row that wraps onto more lines when it runs out of width.
struct FlowRow: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let frames = frames(in: proposal.width ?? .infinity, subviews: subviews)
        return CGSize(width: frames.map(\.maxX).max() ?? 0, height: frames.map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, frame) in zip(subviews, frames(in: bounds.width, subviews: subviews)) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                          anchor: .topLeading, proposal: ProposedViewSize(frame.size))
        }
    }

    private func frames(in width: CGFloat, subviews: Subviews) -> [CGRect] {
        var origin = CGPoint.zero
        var lineHeight: CGFloat = 0
        return subviews.map { subview in
            let size = subview.sizeThatFits(.unspecified)
            if origin.x > 0, origin.x + size.width > width {
                origin = CGPoint(x: 0, y: origin.y + lineHeight + spacing)
                lineHeight = 0
            }
            defer {
                origin.x += size.width + spacing
                lineHeight = max(lineHeight, size.height)
            }
            return CGRect(origin: origin, size: size)
        }
    }
}
