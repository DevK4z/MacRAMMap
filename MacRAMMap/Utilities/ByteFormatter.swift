//
//  ByteFormatter.swift
//  MacRAMMap
//
//  Human-readable formatting for byte values, deltas, and per-second rates.
//
//  Values are computed in binary units (1 GB = 1024³ bytes, like Activity
//  Monitor) and written the way of the interface language: in Vietnamese
//  decimal comma, dot grouping — "12,7 GB", "1.073.741.824 byte", "62,5%";
//  in English "12.7 GB", "1,073,741,824 bytes".
//
//  Pure stack-buffer ASCII formatting avoids warming up Foundation/ICU
//  `FormatStyle` / `UNumberFormatter` tables (~1 MB of dirty heap) and
//  eliminates temporary ObjC allocations during table/menu-bar updates.
//

import Foundation

enum ByteFormatter {

    // MARK: - Byte Formatting

    enum Style {
        /// Auto-select the most readable unit (B → KB → MB → GB).
        case adaptive
        /// Always display in MB.
        case mib
        /// Always display in GB (whole number when exact, e.g. "16 GB").
        case gib
        /// Exact byte count with thousands separators.
        case exact
        /// Ultra-compact: "1,2G", "340M", "12K".
        case compact
    }

    /// Format a byte count using the specified style.
    static func format(_ bytes: UInt64, style: Style = .adaptive) -> String {
        switch style {
        case .adaptive: formatAdaptive(bytes)
        case .mib:      formatMiB(bytes)
        case .gib:      formatGiB(bytes)
        case .exact:    formatExact(bytes)
        case .compact:  formatCompact(bytes)
        }
    }

    /// Format a signed byte delta with a leading sign: "+1,23 GB" or "−340 MB".
    static func formatDelta(_ delta: Int64) -> String {
        let prefix = delta >= 0 ? "+" : "−"
        let magnitude = delta.magnitude
        return "\(prefix)\(formatAdaptive(magnitude))"
    }

    /// Full tooltip text: "1.073.741.824 byte (1,00 GB)".
    static func tooltip(_ bytes: UInt64) -> String {
        "\(formatExact(bytes)) (\(formatAdaptive(bytes)))"
    }

    // MARK: - Number Helpers (Zero-ICU Stack Formatting)

    /// Follows the interface language (see AppLanguage).
    static let locale = AppLanguage.numberLocale

    private static let decimalSep: UInt8 = AppLanguage.isVietnamese ? 0x2C /* ',' */ : 0x2E /* '.' */
    private static let groupSep: UInt8   = AppLanguage.isVietnamese ? 0x2E /* '.' */ : 0x2C /* ',' */

    /// A number with a fixed count of decimals, matching the interface locale
    /// (`12,7` in Vietnamese, `12.7` in English) using half-to-even rounding.
    static func number(_ value: Double, decimals: Int) -> String {
        guard value.isFinite else { return "0" }
        let d = max(0, min(decimals, 6))
        var scale: Double = 1
        var intScale: UInt64 = 1
        for _ in 0..<d {
            scale *= 10
            intScale *= 10
        }

        let isNeg = value < 0
        let scaled = (Swift.abs(value) * scale).rounded(.toNearestOrEven)
        guard scaled < Double(UInt64.max) else {
            return String(format: "%.*f", d, value)
        }
        let mag = UInt64(scaled)
        let intPart = d > 0 ? (mag / intScale) : mag
        let fracPart = d > 0 ? (mag % intScale) : 0

        return withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 48) { buf in
            var pos = buf.count

            // Fractional digits (written right-to-left).
            if d > 0 {
                var rem = fracPart
                for _ in 0..<d {
                    pos -= 1
                    buf[pos] = 0x30 &+ UInt8(rem % 10)
                    rem /= 10
                }
                pos -= 1
                buf[pos] = decimalSep
            }

            // Integer digits with 3-digit grouping (written right-to-left).
            var n = intPart
            var groupCount = 0
            repeat {
                if groupCount == 3 {
                    pos -= 1
                    buf[pos] = groupSep
                    groupCount = 0
                }
                pos -= 1
                buf[pos] = 0x30 &+ UInt8(n % 10)
                n /= 10
                groupCount += 1
            } while n > 0

            if isNeg && mag > 0 {
                pos -= 1
                buf[pos] = 0x2D /* '-' */
            }
            return String(decoding: UnsafeBufferPointer(rebasing: buf[pos..<buf.count]), as: UTF8.self)
        }
    }

    /// An integer with locale grouping ("1.234.567" / "1,234,567").
    static func integer<T: BinaryInteger>(_ value: T) -> String {
        let clamped = Int64(clamping: value)
        let isNeg = clamped < 0
        var n = clamped.magnitude

        return withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 32) { buf in
            var pos = buf.count
            var groupCount = 0
            repeat {
                if groupCount == 3 {
                    pos -= 1
                    buf[pos] = groupSep
                    groupCount = 0
                }
                pos -= 1
                buf[pos] = 0x30 &+ UInt8(n % 10)
                n /= 10
                groupCount += 1
            } while n > 0

            if isNeg {
                pos -= 1
                buf[pos] = 0x2D /* '-' */
            }
            return String(decoding: UnsafeBufferPointer(rebasing: buf[pos..<buf.count]), as: UTF8.self)
        }
    }

    // MARK: - Rate Formatting

    /// Format a per-second counter rate: "1.234/giây", "1,2K/giây".
    static func formatRate(_ perSecond: Double) -> String {
        switch perSecond {
        case 1_000_000...:
            return String(localized: "\(number(perSecond / 1_000_000, decimals: 1))M/giây")
        case 1_000...:
            return String(localized: "\(number(perSecond / 1_000, decimals: 1))K/giây")
        case 1...:
            return String(localized: "\(number(perSecond, decimals: 0))/giây")
        case 0.01...:
            return String(localized: "\(number(perSecond, decimals: 2))/giây")
        default:
            return String(localized: "0/giây")
        }
    }

    /// Format a per-second byte rate: "1,2 GB/giây", "340 MB/giây".
    static func formatByteRate(_ bytesPerSecond: Double) -> String {
        let sign = bytesPerSecond < 0 ? "−" : ""
        return String(localized: "\(sign)\(formatAdaptive(UInt64(Swift.abs(bytesPerSecond))))/giây")
    }

    // MARK: - Percentage

    /// Format a ratio as a percentage string: "42,1%".
    static func formatPercent(_ value: Double) -> String {
        "\(number(value, decimals: 1))%"
    }

    /// Compute and format percentage: (part / whole) × 100.
    static func formatPercent(part: UInt64, whole: UInt64) -> String {
        guard whole > 0 else { return formatPercent(0) }
        return formatPercent(Double(part) / Double(whole) * 100.0)
    }

    /// Whole-number percentage for compact places (menu bar): "62%".
    static func formatPercentRounded(part: UInt64, whole: UInt64) -> String {
        guard whole > 0 else { return "0%" }
        return "\(Int((Double(part) / Double(whole) * 100).rounded()))%"
    }

    // MARK: - Private Implementations

    private static let kb = 1024.0
    private static let mb = 1_048_576.0
    private static let gb = 1_073_741_824.0

    private static func formatAdaptive(_ bytes: UInt64) -> String {
        let d = Double(bytes)
        switch d {
        case gb...:
            return "\(number(d / gb, decimals: d / gb >= 10 ? 1 : 2)) GB"
        case mb...:
            return "\(number(d / mb, decimals: d / mb >= 100 ? 0 : 1)) MB"
        case kb...:
            return "\(number(d / kb, decimals: 0)) KB"
        default:
            return "\(bytes) B"
        }
    }

    private static func formatMiB(_ bytes: UInt64) -> String {
        "\(number(Double(bytes) / mb, decimals: 1)) MB"
    }

    private static func formatGiB(_ bytes: UInt64) -> String {
        let value = Double(bytes) / gb
        let whole = abs(value - value.rounded()) < 0.005
        return "\(number(value, decimals: whole ? 0 : 2)) GB"
    }

    private static func formatExact(_ bytes: UInt64) -> String {
        String(localized: "\(integer(bytes)) byte")
    }

    private static func formatCompact(_ bytes: UInt64) -> String {
        let d = Double(bytes)
        switch d {
        case gb...:
            return "\(number(d / gb, decimals: 1))G"
        case mb...:
            return "\(number(d / mb, decimals: 0))M"
        case kb...:
            return "\(number(d / kb, decimals: 0))K"
        default:
            return "\(bytes)B"
        }
    }
}

// MARK: - Address Formatting

extension ByteFormatter {
    private static let hexChars: [UInt8] = Array("0123456789ABCDEF".utf8)

    /// Format a virtual memory address as "0x00007FF8A1234000" without ObjC bridging.
    static func formatAddress(_ address: UInt64) -> String {
        withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 18) { buf in
            buf[0] = 0x30 /* '0' */
            buf[1] = 0x78 /* 'x' */
            var v = address
            for i in stride(from: 17, through: 2, by: -1) {
                buf[i] = hexChars[Int(v & 0xF)]
                v >>= 4
            }
            return String(decoding: buf, as: UTF8.self)
        }
    }

    /// Format an address range: "0x...1000 – 0x...2000".
    static func formatAddressRange(start: UInt64, end: UInt64) -> String {
        "\(formatAddress(start)) – \(formatAddress(end))"
    }
}
