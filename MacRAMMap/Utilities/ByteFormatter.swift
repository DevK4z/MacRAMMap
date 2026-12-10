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

    // MARK: - Number Helpers

    /// Follows the interface language (see AppLanguage).
    static let locale = AppLanguage.numberLocale

    /// A number with a fixed count of decimals, Vietnamese style ("12,7").
    static func number(_ value: Double, decimals: Int) -> String {
        value.formatted(
            .number
                .precision(.fractionLength(decimals))
                .locale(locale)
        )
    }

    /// An integer with dot grouping ("1.234.567").
    static func integer<T: BinaryInteger>(_ value: T) -> String {
        Int64(clamping: value).formatted(.number.locale(locale))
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
    /// Format a virtual memory address as "0x00007FF8A1234000".
    static func formatAddress(_ address: UInt64) -> String {
        String(format: "0x%016llX", address)
    }

    /// Format an address range: "0x...1000 – 0x...2000".
    static func formatAddressRange(start: UInt64, end: UInt64) -> String {
        "\(formatAddress(start)) – \(formatAddress(end))"
    }
}
