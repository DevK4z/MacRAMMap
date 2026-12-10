//
//  SnapshotTests.swift
//  MacRAMMapTests
//
//  .macrammap files, the comparison of two moments and the CSV export.
//

import Foundation
import Testing
@testable import MacRAMMapCore

private let earlier = Date(timeIntervalSince1970: 1_800_000_000)
private let later = earlier.addingTimeInterval(3_600)

private func file(version: Int = MemorySnapshotFile.currentVersion) -> MemorySnapshotFile {
    MemorySnapshotFile(
        version: version, createdAt: earlier, machineModel: "Mac15,6", appVersion: "1.1.0",
        system: snapshot(at: earlier),
        processes: [process(pid: 1, name: "A", footprint: 10 * MiB), process(pid: 2, name: "B", footprint: 20 * MiB)]
    )
}

@Suite("MemorySnapshotFile")
struct SnapshotFileTests {
    @Test func roundTrip() throws {
        let data = try file().encoded()
        #expect(data.first != UInt8(ascii: "{"))            // compressed
        let decoded = try MemorySnapshotFile.decode(data)
        #expect(decoded.machineModel == "Mac15,6")
        #expect(decoded.system.timestamp == earlier)
        #expect(decoded.system.usedBytes == snapshot(at: earlier).usedBytes)
        #expect(decoded.processes.map(\.name) == ["A", "B"])
        #expect(decoded.processes.map(\.physicalFootprint) == [10 * MiB, 20 * MiB])
    }

    @Test func plainJSONIsAccepted() throws {
        let json = try JSONEncoder().encode(file())
        #expect(try MemorySnapshotFile.decode(json).processes.count == 2)
    }

    @Test func garbageIsRejected() {
        #expect(throws: SnapshotFileError.self) {
            try MemorySnapshotFile.decode(Data("not a snapshot".utf8))
        }
        #expect(throws: SnapshotFileError.self) {
            try MemorySnapshotFile.decode(Data("{\"version\": 1}".utf8))
        }
    }

    @Test func newerFormatIsRejected() throws {
        let json = try JSONEncoder().encode(file(version: 99))
        do {
            _ = try MemorySnapshotFile.decode(json)
            Issue.record("expected an error")
        } catch SnapshotFileError.newerVersion(let version) {
            #expect(version == 99)
        }
    }

    @Test func suggestedName() {
        let name = MemorySnapshotFile.suggestedFileName(for: earlier)
        #expect(name.hasPrefix("MacRAMMap 20"))
        #expect(name.hasSuffix(".macrammap"))
        #expect(MemorySnapshotFile.suggestedFileName(for: earlier, extension: "csv", prefix: "X").hasSuffix(".csv"))
    }
}

@Suite("SnapshotComparison")
struct SnapshotComparisonTests {
    private let appA = "/Applications/A.app"
    private let appB = "/Applications/B.app"
    private let appD = "/Applications/D.app"

    private var before: SnapshotComparison.Side {
        SnapshotComparison.Side(label: "before", system: snapshot(at: earlier, app: 6 * GiB), processes: [
            process(pid: 10, name: "A", footprint: 100 * MiB, bundle: appA),
            process(pid: 11, name: "A Helper", footprint: 50 * MiB, bundle: appA, exe: "\(appA)/Contents/Helpers/A Helper"),
            process(pid: 20, name: "B", footprint: 200 * MiB, bundle: appB),
            process(pid: 30, name: "node", footprint: 30 * MiB),
        ])
    }

    private var after: SnapshotComparison.Side {
        SnapshotComparison.Side(label: "after", system: snapshot(at: later, app: 7 * GiB), processes: [
            process(pid: 10, name: "A", footprint: 300 * MiB, bundle: appA),
            process(pid: 20, name: "B", footprint: 200 * MiB, bundle: appB),
            process(pid: 40, name: "D", footprint: 80 * MiB, bundle: appD),
        ])
    }

    @Test func appsAreComparedByAppAndSortedByChange() {
        let comparison = SnapshotComparison(before: before, after: after)
        #expect(comparison.apps.map(\.id) == [appA, appD, "exe:/usr/bin/node", appB])
        let a = comparison.apps[0]
        #expect(a.before == 150 * MiB && a.after == 300 * MiB && a.change == Int64(150 * MiB))
        #expect(a.processCountBefore == 2 && a.processCountAfter == 1)
        #expect(comparison.apps[1].isNew)
        #expect(comparison.apps[2].isGone && comparison.apps[2].change == -Int64(30 * MiB))
        #expect(comparison.apps[3].change == 0)
    }

    @Test func olderSideIsAlwaysBefore() {
        let comparison = SnapshotComparison(before: after, after: before)
        #expect(comparison.before.label == "before")
        #expect(comparison.timeBetween == 3_600)
    }

    @Test func totals() {
        let comparison = SnapshotComparison(before: before, after: after)
        #expect(comparison.usedChange == Int64(GiB))
        #expect(comparison.metrics.count == 7)
        #expect(comparison.metrics.first?.change == Int64(GiB))
        #expect(comparison.metrics.last?.higherIsWorse == false)     // free RAM
    }
}

@Suite("ProcessCSVExporter")
struct CSVTests {
    @Test func escaping() {
        #expect(ProcessCSVExporter.escape("plain") == "plain")
        #expect(ProcessCSVExporter.escape("a,b") == "\"a,b\"")
        #expect(ProcessCSVExporter.escape("say \"hi\"") == "\"say \"\"hi\"\"\"")
        #expect(ProcessCSVExporter.escape("two\r\nlines") == "\"two\r\nlines\"")
    }

    @Test func formulasAreDefused() {
        #expect(ProcessCSVExporter.escape(text: "-zsh") == "'-zsh")
        #expect(ProcessCSVExporter.escape(text: "=SUM(A1)") == "'=SUM(A1)")
        #expect(ProcessCSVExporter.escape(text: "Safari") == "Safari")
    }

    @Test func rowsAreSortedBiggestFirst() {
        let csv = ProcessCSVExporter.csv(for: [
            process(pid: 1, name: "small", footprint: 1 * MiB),
            process(pid: 2, name: "big, really", footprint: 2 * MiB, cpuPercent: 12.34),
        ])
        let lines = csv.components(separatedBy: "\r\n").filter { !$0.isEmpty }
        #expect(lines.count == 3)
        #expect(lines[0].split(separator: ",").count == ProcessCSVExporter.header.count)
        #expect(lines[1].hasPrefix("\"big, really\",,2,tester,2097152,2.0,2.0,0.0,12.3,"))
        #expect(lines[2].hasPrefix("small,,1,"))
        #expect(csv.hasSuffix("\r\n"))
    }

    @Test func fileStartsWithABOM() {
        let data = ProcessCSVExporter.data(for: [])
        #expect(Array(data.prefix(3)) == [0xEF, 0xBB, 0xBF])
    }
}
