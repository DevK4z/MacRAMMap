//
//  MemoryColors.swift
//  MacRAMMap
//
//  One color per kind of memory, the same on every screen, in a step for the
//  dark appearance and one for the light. The four kinds next to each other
//  on the RAM map (app, compressed, wired, cache, in that order) were checked
//  for color-blind separation and for contrast with both backgrounds.
//

import SwiftUI
import AppKit

enum MemoryColors {
    // ── Kinds of memory (RAM map, breakdown tables) ────────────────────────
    static let appMemory   = dynamic(light: 0x2A74D8, dark: 0x3987E5) // Blue
    static let compressed  = dynamic(light: 0xC07A10, dark: 0xD08A1E) // Amber
    static let wired       = dynamic(light: 0x8B52CF, dark: 0xA06BE0) // Purple
    static let fileCache   = dynamic(light: 0x0A8F86, dark: 0x1FA39A) // Teal
    /// Unused RAM is the absence of a color: a grey, or just an outline.
    static let free        = Color.primary.opacity(0.14)
    static let freeOutline = Color.primary.opacity(0.28)

    // ── Page states (technical section) ────────────────────────────────────
    static let active      = appMemory
    static let inactive    = dynamic(light: 0x86B4EE, dark: 0x7FB0EE) // Light blue
    static let speculative = fileCache                                // read-ahead file pages
    static let purgeable   = fileCache

    static let swap        = dynamic(light: 0xB93A9B, dark: 0xD65DB8) // Magenta

    // ── CPU ────────────────────────────────────────────────────────────────
    static let cpu         = dynamic(light: 0x5750D8, dark: 0x7D78F0) // Indigo
    static let cpuSystem   = dynamic(light: 0xA7A2F2, dark: 0xB6B2FA) // Light indigo

    // ── GPU ────────────────────────────────────────────────────────────────
    static let gpu         = dynamic(light: 0xC8436F, dark: 0xE05C8F) // Rose

    // ── Process Breakdown ──────────────────────────────────────────────────
    static let `private`   = appMemory
    static let shared      = inactive

    // ── VM Activity Charts ─────────────────────────────────────────────────
    static let pageins     = appMemory
    static let pageouts    = compressed
    static let compress    = wired
    static let decompress  = fileCache
    static let swapins     = swap
    static let swapouts    = Color.red
    static let zeroFills   = dynamic(light: 0x3E8E3A, dark: 0x5DB857) // Green

    // ── Status (always with an icon and a word) ────────────────────────────
    static let good        = dynamic(light: 0x1C8C4A, dark: 0x2FB765)

    /// A color with one step per appearance.
    static func dynamic(light: UInt32, dark: UInt32) -> Color {
        Color(nsColor: nsColor(light: light, dark: dark))
    }

    static func nsColor(light: UInt32, dark: UInt32) -> NSColor {
        NSColor(name: nil) { appearance in
            rgb(appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light)
        }
    }

    private static func rgb(_ hex: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}
