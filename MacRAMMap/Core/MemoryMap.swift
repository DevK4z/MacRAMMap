//
//  MemoryMap.swift
//  MacRAMMap
//
//  What the RAM map and the headline above it say, without any drawing:
//  how many cells each part of RAM gets, and the one-line verdict.
//

import Foundation

/// RAM as a grid of equal cells, filled column by column.
struct MemoryMapLayout: Equatable, Sendable {
    /// RAM one cell stands for: a power of two, so it reads "128 MB".
    let cellBytes: UInt64
    let rows: Int
    /// Cells per part, in the order the parts were given.
    let counts: [Int]

    var cellCount: Int { counts.reduce(0, +) }
    var columns: Int { rows > 0 ? (cellCount + rows - 1) / rows : 0 }

    /// `parts` add up to `total`. The smallest cell that keeps the map within
    /// `maxCells` is used: 128 MB on an 18 GB Mac, 512 MB on a 64 GB one.
    static func make(total: UInt64, parts: [UInt64], rows: Int, maxCells: Int) -> MemoryMapLayout {
        guard total > 0, rows > 0, maxCells > 0 else {
            return MemoryMapLayout(cellBytes: 0, rows: max(rows, 1), counts: parts.map { _ in 0 })
        }
        var cell: UInt64 = 64 << 20
        while (total + cell - 1) / cell > UInt64(maxCells) { cell *= 2 }
        let cells = Int((total + cell / 2) / cell)

        // Largest remainder: the cells add up to exactly the whole of RAM.
        let sum = max(parts.reduce(0) { $0 + Double($1) }, 1)
        let shares = parts.map { Double($0) / sum * Double(cells) }
        var counts = shares.map { Int($0.rounded(.down)) }
        let byRemainder = shares.indices.sorted {
            (shares[$0] - shares[$0].rounded(.down)) > (shares[$1] - shares[$1].rounded(.down))
        }
        for index in byRemainder.prefix(max(0, cells - counts.reduce(0, +))) { counts[index] += 1 }

        // A part that exists shows at least one cell, taken from the biggest.
        for index in parts.indices where parts[index] > 0 && counts[index] == 0 {
            guard let biggest = counts.indices.max(by: { counts[$0] < counts[$1] }), counts[biggest] > 1 else { break }
            counts[biggest] -= 1
            counts[index] = 1
        }
        return MemoryMapLayout(cellBytes: cell, rows: rows, counts: counts)
    }

    /// The part the cell at `column`, `row` belongs to, nil outside the map.
    func part(column: Int, row: Int) -> Int? {
        guard column >= 0, row >= 0, row < rows else { return nil }
        var index = column * rows + row
        for (part, count) in counts.enumerated() {
            if index < count { return part }
            index -= count
        }
        return nil
    }
}

/// The answer to "does this Mac have enough RAM?", in a few words.
struct MemoryVerdict: Equatable, Sendable {
    let level: MemoryPressureLevel
    /// "Máy đủ RAM"
    let title: String
    /// What that means and what to do, for the main window.
    let detail: String
    /// The same in one short line, for the menu bar panel.
    let summary: String

    init(level: MemoryPressureLevel, swapUsed: UInt64) {
        self.level = level
        let swap = ByteFormatter.format(swapUsed)
        switch level {
        case .normal:
            title = String(localized: "Máy đủ RAM")
            detail = swapUsed == 0
                ? String(localized: "Áp lực bình thường, chưa dùng swap. Không cần dọn gì.")
                : String(localized: "Áp lực bình thường, swap đang giữ \(swap). Không cần dọn gì.")
            summary = String(localized: "Áp lực bình thường, swap \(swap)")
        case .warning:
            title = String(localized: "RAM bắt đầu thiếu")
            detail = String(localized: "macOS đang nén dữ liệu và ghi bớt ra ổ đĩa (swap \(swap)). Thoát ứng dụng không dùng sẽ giúp máy nhanh hơn.")
            summary = String(localized: "Áp lực tăng cao, swap \(swap)")
        case .critical:
            title = String(localized: "Máy thiếu RAM")
            detail = String(localized: "Máy có thể chậm rõ rệt (swap \(swap)). Thoát ngay những ứng dụng lớn không cần thiết.")
            summary = String(localized: "Áp lực nghiêm trọng, swap \(swap)")
        case .unknown:
            title = String(localized: "Chưa rõ tình trạng RAM")
            detail = String(localized: "Chưa đọc được trạng thái bộ nhớ.")
            summary = "Swap \(swap)"
        }
    }
}
