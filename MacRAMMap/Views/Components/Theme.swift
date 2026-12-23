//
//  Theme.swift
//  MacRAMMap
//
//  The look shared by every screen: surfaces, corner radii, cards, chips and
//  the row that shares its width between cards.
//
//  macOS 26 and later draw the window, sidebar, toolbar and controls in
//  Liquid Glass by themselves; the rounder corners here go with that. macOS
//  14 and 15 get the same layout with tighter corners. Content stays on
//  opaque cards in both, so text never sits on the wallpaper.
//

import SwiftUI
import AppKit

enum Theme {
    /// macOS 26 or later.
    static let isGlass: Bool = if #available(macOS 26.0, *) { true } else { false }

    static let cardRadius: CGFloat = isGlass ? 18 : 10
    static let innerRadius: CGFloat = isGlass ? 12 : 7
    static let cellRadius: CGFloat = isGlass ? 5 : 3

    /// Behind the content of every screen.
    static let page = MemoryColors.dynamic(light: 0xF3F4F6, dark: 0x1A1D22)
    /// Cards on the page.
    static let card = MemoryColors.dynamic(light: 0xFFFFFF, dark: 0x23272D)
    /// Controls and tiles on a card.
    static let inset = MemoryColors.dynamic(light: 0xF0F2F5, dark: 0x2E333A)
    static let hairline = Color.primary.opacity(0.09)
    /// Text that asks for attention (idle apps, RAM that keeps growing).
    static let attention = MemoryColors.dynamic(light: 0x96600A, dark: 0xF0C06A)

    static let cardShape = RoundedRectangle(cornerRadius: cardRadius, style: .continuous)
    static let innerShape = RoundedRectangle(cornerRadius: innerRadius, style: .continuous)
}

// MARK: - Card

struct CardModifier: ViewModifier {
    var padding: CGFloat = 18
    var fillHeight: Bool = false

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, maxHeight: fillHeight ? .infinity : nil, alignment: .topLeading)
            .background(Theme.card, in: Theme.cardShape)
            // Light cards on a light page need an edge; dark ones do not.
            .overlay(Theme.cardShape.strokeBorder(Color.primary.opacity(0.05), lineWidth: 1))
    }
}

extension View {
    func card(padding: CGFloat = 18, fillHeight: Bool = false) -> some View {
        modifier(CardModifier(padding: padding, fillHeight: fillHeight))
    }

    /// A page's ScrollView content: margins, and a width text stays readable at.
    func page(spacing: CGFloat = 24) -> some View {
        padding(spacing)
            .frame(maxWidth: 1240)
            .frame(maxWidth: .infinity)
    }

    /// Capsule buttons with Liquid Glass, the system's own corners before it.
    @ViewBuilder
    func themedButtonShape() -> some View {
        if Theme.isGlass { buttonBorderShape(.capsule) } else { self }
    }

    /// Glass for what floats above the content, a material before macOS 26.
    @ViewBuilder
    func floatingSurface(cornerRadius: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if #available(macOS 26.0, *) {
            glassEffect(.regular, in: shape)
        } else {
            background(.regularMaterial, in: shape)
                .overlay(shape.strokeBorder(Theme.hairline))
                .shadow(color: .black.opacity(0.18), radius: 12, y: 4)
        }
    }
}

// MARK: - Weighted Row

/// Views side by side sharing the width by weight, all as tall as the tallest.
struct WeightedRow: Layout {
    let weights: [CGFloat]
    var spacing: CGFloat = 16

    private func widths(in total: CGFloat, count: Int) -> [CGFloat] {
        let used = (0..<count).map { $0 < weights.count ? weights[$0] : 1 }
        let room = max(0, total - spacing * CGFloat(max(count - 1, 0)))
        let sum = max(used.reduce(0, +), 0.001)
        return used.map { room * $0 / sum }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.replacingUnspecifiedDimensions(by: CGSize(width: 900, height: 0)).width
        let widths = widths(in: width, count: subviews.count)
        let height = zip(subviews, widths).map { $0.sizeThatFits(ProposedViewSize(width: $1, height: nil)).height }.max() ?? 0
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        for (subview, width) in zip(subviews, widths(in: bounds.width, count: subviews.count)) {
            subview.place(at: CGPoint(x: x, y: bounds.minY), anchor: .topLeading,
                          proposal: ProposedViewSize(width: width, height: bounds.height))
            x += width + spacing
        }
    }
}

// MARK: - Figure

/// A number under its name, for the grids of figures.
struct Figure: View {
    let title: String
    let value: String
    var help: String = ""
    /// A dot in the color the same thing has on a chart nearby.
    var color: Color?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                if let color { Circle().fill(color).frame(width: 7, height: 7) }
                Text(verbatim: title)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Text(verbatim: value)
                .font(.system(size: 17, weight: .semibold).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .help(help)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Buttons

/// "Thoát" at the end of a row: accent text without a frame, so a list of
/// them does not outweigh the names, but with a full-size target.
struct RowButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(isEnabled ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
            .opacity(configuration.isPressed ? 0.6 : 1)
            .padding(.leading, 10)
            .frame(minWidth: 44, minHeight: 28, alignment: .trailing)
            .contentShape(Rectangle())
    }
}

/// One choice in a row of filters; the chosen one is inverted.
struct FilterChip: View {
    let title: String
    let isOn: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(verbatim: title)
                .font(.system(size: 12.5, weight: .medium).monospacedDigit())
                .foregroundStyle(isOn ? AnyShapeStyle(Theme.page) : AnyShapeStyle(.primary))
                .padding(.horizontal, 13)
                .frame(height: 28)
                .background(isOn ? AnyShapeStyle(Color.primary.opacity(0.88)) : AnyShapeStyle(Color.primary.opacity(0.08)),
                            in: RoundedRectangle(cornerRadius: Theme.isGlass ? 14 : 7, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}
