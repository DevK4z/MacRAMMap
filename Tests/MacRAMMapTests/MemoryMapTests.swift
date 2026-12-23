//
//  MemoryMapTests.swift
//  MacRAMMapTests
//
//  The RAM map (how many cells each part gets) and the verdict above it.
//

import Testing
@testable import MacRAMMapCore

@Suite("MemoryMapLayout")
struct MemoryMapLayoutTests {
    private func make(_ totalGB: UInt64, _ parts: [UInt64], rows: Int = 4, maxCells: Int = 192) -> MemoryMapLayout {
        .make(total: totalGB * GiB, parts: parts, rows: rows, maxCells: maxCells)
    }

    @Test(arguments: [(8, 64), (16, 128), (18, 128), (24, 128), (64, 512), (128, 1024), (192, 1024)] as [(UInt64, UInt64)])
    func cellSizeKeepsTheMapSmall(gb: UInt64, cellMB: UInt64) {
        let map = make(gb, [gb * GiB])
        #expect(map.cellBytes == cellMB * MiB)
        #expect(map.cellCount <= 192)
        #expect(UInt64(map.cellCount) * map.cellBytes == gb * GiB)
    }

    @Test func cellsAddUpToAllOfRAM() {
        // 16.5 cells each: rounded one by one they would make 148.
        let part = 2 * GiB + 64 * MiB
        let map = make(18, [part, part, part, part, part, part, part, 18 * GiB - 7 * part])
        #expect(map.cellCount == 144)
        #expect(map.columns == 36)
    }

    @Test func eachPartGetsItsShare() {
        #expect(make(16, [8 * GiB, 4 * GiB, 2 * GiB, 2 * GiB]).counts == [64, 32, 16, 16])
    }

    @Test func aSmallPartStillShows() {
        let map = make(16, [16 * GiB - 5 * MiB, 5 * MiB, 0])
        #expect(map.counts == [127, 1, 0])
    }

    @Test func cellsAreFilledColumnByColumn() {
        let map = make(16, [8 * GiB + 256 * MiB, 8 * GiB - 256 * MiB])       // 66 + 62
        #expect(map.part(column: 0, row: 0) == 0)
        #expect(map.part(column: 16, row: 1) == 0)
        #expect(map.part(column: 16, row: 2) == 1)
        #expect(map.part(column: 31, row: 3) == 1)
    }

    @Test func outsideTheMapThereIsNoPart() {
        let map = make(16, [16 * GiB])
        #expect(map.part(column: 32, row: 0) == nil)
        #expect(map.part(column: 0, row: 4) == nil)
        #expect(map.part(column: -1, row: 0) == nil)
    }

    @Test func nothingReadYet() {
        let map = MemoryMapLayout.make(total: 0, parts: [0, 0], rows: 4, maxCells: 192)
        #expect(map.counts == [0, 0])
        #expect(map.columns == 0)
        #expect(map.part(column: 0, row: 0) == nil)
        // RAM is known, what is in it is not.
        #expect(make(16, [0, 0]).cellBytes == 128 * MiB)
    }
}

@Suite("MemoryVerdict")
struct MemoryVerdictTests {
    @Test func eachLevelSaysSomethingElse() {
        let all = [MemoryPressureLevel.normal, .warning, .critical, .unknown].map { MemoryVerdict(level: $0, swapUsed: GiB) }
        #expect(Set(all.map(\.title)).count == 4)
        #expect(Set(all.map(\.summary)).count == 4)
    }

    @Test func swapIsNamedOnlyWhenThereIsSome() {
        let amount = ByteFormatter.format(512 * MiB)
        #expect(MemoryVerdict(level: .normal, swapUsed: 512 * MiB).detail.contains(amount))
        #expect(!MemoryVerdict(level: .normal, swapUsed: 0).detail.contains(ByteFormatter.format(0)))
        #expect(MemoryVerdict(level: .critical, swapUsed: 512 * MiB).summary.contains(amount))
    }
}
