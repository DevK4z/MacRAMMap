//
//  MemoryColors.swift
//  MacRAMMap
//
//  Consistent color palette for XNU memory states, categories, and tags
//  across Swift Charts, matrices, and inspectors.
//

import SwiftUI

enum MemoryColors {
    // ── Physical Memory States ─────────────────────────────────────────────
    static let wired       = Color(red: 0.90, green: 0.30, blue: 0.28) // Red-Coral
    static let active      = Color(red: 0.22, green: 0.55, blue: 0.95) // Blue
    static let inactive    = Color(red: 0.45, green: 0.72, blue: 0.96) // Light Blue
    static let compressed  = Color(red: 0.95, green: 0.62, blue: 0.18) // Amber
    static let speculative = Color(red: 0.68, green: 0.45, blue: 0.90) // Purple
    static let purgeable   = Color(red: 0.20, green: 0.75, blue: 0.72) // Teal
    static let free        = Color(red: 0.30, green: 0.78, blue: 0.42) // Green

    // ── Categories ─────────────────────────────────────────────────────────
    static let appMemory   = Color(red: 0.22, green: 0.55, blue: 0.95) // Blue
    static let fileCache   = Color(red: 0.20, green: 0.75, blue: 0.72) // Teal
    static let swap        = Color(red: 0.78, green: 0.32, blue: 0.78) // Magenta

    // ── CPU ────────────────────────────────────────────────────────────────
    static let cpu         = Color(red: 0.42, green: 0.40, blue: 0.92) // Indigo
    static let cpuSystem   = Color(red: 0.66, green: 0.62, blue: 0.98) // Light indigo

    // ── GPU ────────────────────────────────────────────────────────────────
    static let gpu         = Color(red: 0.88, green: 0.36, blue: 0.56) // Rose

    // ── Process Breakdown ──────────────────────────────────────────────────
    static let `private`   = Color(red: 0.22, green: 0.55, blue: 0.95)
    static let shared      = Color(red: 0.45, green: 0.72, blue: 0.96)

    // ── VM Activity Charts ─────────────────────────────────────────────────
    static let pageins     = Color.blue
    static let pageouts    = Color.orange
    static let compress    = Color.purple
    static let decompress  = Color.teal
    static let swapins     = Color(red: 0.78, green: 0.32, blue: 0.78) // Magenta, distinct from swap-out red
    static let swapouts    = Color.red
    static let zeroFills   = Color.green
}
