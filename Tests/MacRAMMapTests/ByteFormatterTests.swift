//
//  ByteFormatterTests.swift
//  MacRAMMapTests
//

import Testing
@testable import MacRAMMapCore

@Suite("ByteFormatter")
struct ByteFormatterTests {
    @Test func bytesBelowOneKilobyte() {
        #expect(ByteFormatter.format(0) == "0 B")
        #expect(ByteFormatter.format(512) == "512 B")
    }

    @Test func adaptiveUnits() {
        #expect(ByteFormatter.format(1024) == "1 KB")
        #expect(ByteFormatter.format(1536 * 1024) == localized("1.5 MB"))
        #expect(ByteFormatter.format(150 * MiB) == "150 MB")
        #expect(ByteFormatter.format(GiB + GiB / 2) == localized("1.50 GB"))
        #expect(ByteFormatter.format(UInt64(12.7 * Double(GiB))) == localized("12.7 GB"))
    }

    @Test func gibStyleDropsDecimalsForWholeNumbers() {
        #expect(ByteFormatter.format(16 * GiB, style: .gib) == "16 GB")
        #expect(ByteFormatter.format(GiB / 2, style: .gib) == localized("0.50 GB"))
    }

    @Test func compactStyle() {
        #expect(ByteFormatter.format(GiB + GiB / 5, style: .compact) == localized("1.2G"))
        #expect(ByteFormatter.format(340 * MiB, style: .compact) == "340M")
        #expect(ByteFormatter.format(12 * 1024, style: .compact) == "12K")
    }

    @Test func deltaHasASign() {
        #expect(ByteFormatter.formatDelta(Int64(MiB)) == localized("+1.0 MB"))
        #expect(ByteFormatter.formatDelta(-Int64(MiB)) == localized("−1.0 MB"))
        #expect(ByteFormatter.formatDelta(0) == "+0 B")
    }

    @Test func percentages() {
        #expect(ByteFormatter.formatPercent(part: 1, whole: 4) == localized("25.0%"))
        #expect(ByteFormatter.formatPercent(part: 1, whole: 0) == localized("0.0%"))
        #expect(ByteFormatter.formatPercentRounded(part: 2, whole: 3) == "67%")
        #expect(ByteFormatter.formatPercentRounded(part: 1, whole: 0) == "0%")
    }

    @Test func numberUsesTheInterfaceLocale() {
        #expect(ByteFormatter.number(12.75, decimals: 1) == localized("12.8"))
        #expect(ByteFormatter.number(3, decimals: 0) == "3")
    }
}
