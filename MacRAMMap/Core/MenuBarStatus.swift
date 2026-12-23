//
//  MenuBarStatus.swift
//  MacRAMMap
//
//  What the menu bar item shows: a symbol, a coloured dot or a mini bar, and
//  the text after it.
//

import AppKit

/// What the menu bar shows (Cài đặt → Thanh menu).
enum MenuBarStyle: String, CaseIterable, Identifiable, Sendable {
    case iconOnly, percent, used, available, percentAndCPU, dot, bar

    static let defaultsKey = "menuBarStyle"
    static let showsSwapKey = "menuBarShowsSwap"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .percent:       String(localized: "Phần trăm RAM")
        case .used:          String(localized: "RAM đã dùng")
        case .available:     String(localized: "RAM còn trống")
        case .percentAndCPU: String(localized: "RAM và CPU")
        case .iconOnly:      String(localized: "Chỉ biểu tượng")
        case .dot:           String(localized: "Chấm màu")
        case .bar:           String(localized: "Thanh mini")
        }
    }

    /// What the style looks like, for the picker in Cài đặt.
    var sample: MenuBarStatus {
        let used = ByteFormatter.number(11.5, decimals: 1), left = ByteFormatter.number(4.5, decimals: 1)
        return switch self {
        case .percent:       MenuBarStatus(text: "72%", glyph: .symbol(warning: false))
        case .used:          MenuBarStatus(text: "\(used) GB", glyph: .symbol(warning: false))
        case .available:     MenuBarStatus(text: "\(left) GB", glyph: .symbol(warning: false))
        case .percentAndCPU: MenuBarStatus(text: "72% · CPU 15%", glyph: .symbol(warning: false))
        case .iconOnly:      MenuBarStatus(text: nil, glyph: .symbol(warning: false))
        case .dot:           MenuBarStatus(text: nil, glyph: .dot(.normal))
        case .bar:           MenuBarStatus(text: nil, glyph: .bar(.normal, steps: 14))
        }
    }
}

/// The picture in the menu bar.
enum MenuBarGlyph: Hashable, Sendable {
    /// The app's symbol, a warning sign while RAM is short.
    case symbol(warning: Bool)
    case dot(MemoryPressureLevel)
    /// Filled `steps` of `MenuBarGlyph.barSteps`, coloured by pressure.
    case bar(MemoryPressureLevel, steps: Int)

    static let barSteps = 20
}

/// Text (nil for the picture alone) and picture. Compared before it is
/// published, so the status item is redrawn only when it would look different.
struct MenuBarStatus: Equatable, Sendable {
    var text: String?
    var glyph: MenuBarGlyph
    var pressure: MemoryPressureLevel = .normal

    static let empty = MenuBarStatus(text: nil, glyph: .symbol(warning: false))

    static func make(
        snapshot s: SystemMemorySnapshot?,
        pressure: MemoryPressureLevel,
        cpuLoad: Double?,
        style: MenuBarStyle,
        showsSwap: Bool
    ) -> MenuBarStatus {
        let isShort = pressure == .warning || pressure == .critical
        guard let s else { return MenuBarStatus(text: nil, glyph: .symbol(warning: isShort), pressure: pressure) }

        var text: String?
        var glyph = MenuBarGlyph.symbol(warning: isShort)
        let percent = ByteFormatter.formatPercentRounded(part: s.usedBytes, whole: s.totalPhysicalMemory)
        switch style {
        case .percent:
            text = percent
        case .used:
            text = gigabytes(s.usedBytes)
        case .available:
            // What is left of installed RAM by the same measure as "used".
            text = gigabytes(s.totalPhysicalMemory > s.usedBytes ? s.totalPhysicalMemory - s.usedBytes : 0)
        case .percentAndCPU:
            // Whole-machine load, all cores together (0–100%).
            let cpu = cpuLoad.map { "\(Int(($0 * 100).rounded()))%" } ?? "–"
            text = "\(percent) · CPU \(cpu)"
        case .iconOnly:
            break
        case .dot:
            glyph = .dot(pressure)
        case .bar:
            let fraction = s.totalPhysicalMemory > 0 ? Double(s.usedBytes) / Double(s.totalPhysicalMemory) : 0
            glyph = .bar(pressure, steps: Int((min(max(fraction, 0), 1) * Double(MenuBarGlyph.barSteps)).rounded()))
        }
        if showsSwap {
            let swap = "Swap \(gigabytes(s.swapUsed))"
            text = text.map { "\($0) · \(swap)" } ?? swap
        }
        return MenuBarStatus(text: text, glyph: glyph, pressure: pressure)
    }

    /// One decimal: the menu bar has little room ("11,5 GB").
    private static func gigabytes(_ bytes: UInt64) -> String {
        "\(ByteFormatter.number(Double(bytes) / 1_073_741_824, decimals: 1)) GB"
    }
}

/// The dot and the bar, drawn in colour (a status item would tint a template
/// image). Only the one on screen is kept; Cài đặt draws its samples anew.
@MainActor
enum MenuBarGlyphImage {
    private static var last: (glyph: MenuBarGlyph, image: NSImage)?

    /// nil for the symbols, which SwiftUI draws.
    static func image(for glyph: MenuBarGlyph) -> NSImage? {
        if let last, last.glyph == glyph { return last.image }
        guard let image = draw(glyph) else { return nil }
        last = (glyph, image)
        return image
    }

    static func draw(_ glyph: MenuBarGlyph) -> NSImage? {
        let image: NSImage
        switch glyph {
        case .symbol:
            return nil
        case .dot(let level):
            image = NSImage(size: NSSize(width: 12, height: 16), flipped: false) { rect in
                color(level).setFill()
                NSBezierPath(ovalIn: NSRect(x: 1, y: rect.midY - 5, width: 10, height: 10)).fill()
                return true
            }
        case .bar(let level, let steps):
            image = NSImage(size: NSSize(width: 30, height: 16), flipped: false) { rect in
                let track = NSRect(x: 0, y: rect.midY - 4, width: 30, height: 8)
                let shape = NSBezierPath(roundedRect: track, xRadius: 4, yRadius: 4)
                // Mid grey: visible on a light and on a dark menu bar.
                NSColor.systemGray.withAlphaComponent(0.45).setFill()
                shape.fill()
                shape.addClip()
                color(level).setFill()
                NSRect(x: 0, y: track.minY, width: track.width * CGFloat(steps) / CGFloat(MenuBarGlyph.barSteps),
                       height: track.height).fill()
                return true
            }
        }
        image.isTemplate = false
        return image
    }

    nonisolated private static func color(_ level: MemoryPressureLevel) -> NSColor {
        switch level {
        case .unknown:  .systemGray
        case .normal:   .systemGreen
        case .warning:  .systemOrange
        case .critical: .systemRed
        }
    }
}
