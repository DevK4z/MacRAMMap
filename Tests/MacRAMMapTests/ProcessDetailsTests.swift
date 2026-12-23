//
//  ProcessDetailsTests.swift
//  MacRAMMapTests
//
//  Command line, ports, process tree, VM map and GPU memory: read from this
//  test process, plus the pure parts.
//

import Foundation
import Testing
@testable import MacRAMMapCore

@Suite("ProcessDetails")
struct ProcessDetailsTests {
    @Test func thisProcess() throws {
        let details = ProcessDetails.read(pid: getpid())
        let command = try #require(details.commandLine)
        #expect(command.contains((CommandLine.arguments[0] as NSString).lastPathComponent))
        #expect(details.ancestors.first?.pid == getppid())
        #expect(details.ancestors.last?.pid == 1)
        #expect(details.ports != nil)
    }

    @Test func aListeningPortIsFound() throws {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        #expect(fd >= 0)
        defer { close(fd) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let port = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { raw -> UInt16 in
                #expect(bind(fd, raw, size) == 0 && listen(fd, 1) == 0 && getsockname(fd, raw, &size) == 0)
                return UInt16(bigEndian: pointer.pointee.sin_port)
            }
        }
        let ports = try #require(ProcessDetails.read(pid: getpid(), members: [getpid()]).ports)
        let found = try #require(ports.first { $0.port == port })
        #expect(found.isTCP && found.isLocalOnly && found.address == "127.0.0.1" && found.pid == getpid())
    }

    @Test func aMissingProcess() {
        let details = ProcessDetails.read(pid: 99_999_999)
        #expect(details == ProcessDetails(commandLine: nil, ports: nil, ancestors: []))
    }

    @Test func parentsComeWithTheProcessList() {
        let own = ProcessMemoryCollector.collectInfo(for: getpid())
        #expect(own?.parentPID == getppid())
    }

    @Test func snapshotsWithoutAParentStillOpen() throws {
        let encoded = try JSONEncoder().encode(process(pid: 7))
        #expect(!String(decoding: encoded, as: UTF8.self).contains("parentPID"))   // as written by 1.2
        #expect(try JSONDecoder().decode(ProcessMemoryInfo.self, from: encoded).parentPID == nil)
    }
}

@Suite("ProcessTree")
struct ProcessTreeTests {
    private func child(_ pid: Int32, of parent: Int32, mb: UInt64 = 1) -> ProcessMemoryInfo {
        var p = process(pid: pid, name: "p\(pid)", footprint: mb * MiB)
        p.parentPID = parent
        return p
    }

    @Test func ancestorsThenSelfThenDescendants() {
        let processes = [child(10, of: 5), child(11, of: 10, mb: 1), child(12, of: 10, mb: 9), child(13, of: 12), child(99, of: 1)]
        let tree = ProcessTree.rows(for: processes[0],
                                    ancestors: [.init(pid: 5, name: "zsh"), .init(pid: 1, name: "launchd")], processes: processes)
        #expect(tree.rows.map(\.pid) == [1, 5, 10, 12, 13, 11])       // biggest child first
        #expect(tree.rows.map(\.depth) == [0, 1, 2, 3, 4, 3])
        #expect(tree.rows.filter(\.isSelected).map(\.pid) == [10])
        #expect(tree.rows[0].footprint == nil && tree.rows[3].footprint == 9 * MiB)
        #expect(tree.hidden == 0)
    }

    @Test func longListsAreCutAndLoopsEnd() {
        let processes = [child(10, of: 11)] + (11...60).map { child($0, of: 10) }
        let tree = ProcessTree.rows(for: processes[0], ancestors: [], processes: processes, maxDescendants: 30)
        #expect(tree.rows.count == 31)
        #expect(tree.hidden == 20)
    }
}

@Suite("VMMap")
struct VMMapTests {
    @Test func ownMemoryIsGroupedByTag() throws {
        guard case .regions(let groups, let largest) = VMMap.read(pid: getpid(), maxRegions: 10) else {
            Issue.record("own process must be readable")
            return
        }
        let names = Set(groups.map(\.name))
        #expect(names.isSuperset(of: ["MALLOC", "STACK", "SHARED_CACHE", "MAPPED_FILE"]))
        #expect(names.count == groups.count)                    // one row per kind
        let malloc = try #require(groups.first { $0.name == "MALLOC" })
        #expect(malloc.residentBytes > 0 && malloc.residentBytes <= malloc.virtualBytes && malloc.regionCount > 1)
        #expect(largest.count == 10)
        #expect(largest.allSatisfy { $0.endAddress - $0.startAddress == $0.virtualSize })
    }

    @Test func protectedAndMissingProcesses() {
        if case .denied = VMMap.read(pid: 1) {} else { Issue.record("launchd must be denied") }
        if case .exited = VMMap.read(pid: 99_999_999) {} else { Issue.record("must be reported as gone") }
    }

    // <mach/vm_statistics.h>
    @Test(arguments: [(1, "MALLOC"), (21, "IOKIT"), (30, "STACK"), (31, "GUARD"), (33, "DYLIB"), (52, "CGIMAGE"),
                      (88, "IOSURFACE"), (100, "IOACCELERATOR"), (230, "ROSETTA"), (240, "APP_SPECIFIC_1"),
                      (255, "APP_SPECIFIC_16"), (1000, "MAPPED_FILE"), (1001, "SHARED_CACHE"), (200, "TAG_200")])
    func tagNames(tag: Int, name: String) {
        #expect(VMUserTag.name(for: Int32(tag)) == name)
    }

    @Test func protectionFlags() {
        #expect(VMProtection(rawValue: 5).description == "r-x")
        #expect(VMProtection(rawValue: 3).description == "rw-")
    }
}

@Suite("GPU memory")
struct GPUMemoryTests {
    @Test func readingIsPlausibleOrAbsent() {
        // nil in a virtual machine without a GPU, such as the CI runner.
        guard let gpu = SystemMemoryCollector.gpuMemory() else { return }
        #expect(gpu.allocatedBytes < SystemMemoryCollector.getTotalPhysicalMemory() * 4)
        #expect(gpu.utilizationPercent.map { (0...100).contains($0) } ?? true)
    }
}
