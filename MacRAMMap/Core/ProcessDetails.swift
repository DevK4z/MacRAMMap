//
//  ProcessDetails.swift
//  MacRAMMap
//
//  What the inspector reads for the selected process only: its command line,
//  parents, listening ports and memory map. Never part of the periodic walk.
//

import Foundation
#if SWIFT_PACKAGE
import MachHelpers   // the app gets these through its bridging header
#endif

// MARK: - Command Line, Parents, Ports

struct ListeningPort: Identifiable, Hashable, Sendable {
    let pid: Int32
    let port: UInt16
    let isTCP: Bool
    /// "127.0.0.1", "*" (every interface), "::1"…
    let address: String

    var id: String { "\(pid)-\(isTCP)-\(port)-\(address)" }
    /// Reachable only from this Mac.
    var isLocalOnly: Bool { address.hasPrefix("127.") || address == "::1" }
}

struct ProcessAncestor: Hashable, Sendable {
    let pid: Int32
    let name: String
}

struct ProcessDetails: Equatable, Sendable {
    /// nil when macOS does not let us read it.
    let commandLine: String?
    let ports: [ListeningPort]?
    /// The direct parent first, launchd last.
    let ancestors: [ProcessAncestor]

    /// `members`: the processes of an app row (their ports are listed too).
    static func read(pid: Int32, members: [Int32] = []) -> ProcessDetails {
        let raw = members.withUnsafeBufferPointer { mrm_rs_process_details(pid, $0.baseAddress, $0.count) }
        defer { mrm_rs_free_process_details(raw) }
        let strings = UnsafeBufferPointer(start: raw.strings, count: raw.strings_len)
        func text(_ off: UInt32, _ len: UInt32) -> String {
            len == 0 ? "" : String(decoding: strings[Int(off)..<Int(off) + Int(len)], as: UTF8.self)
        }
        return ProcessDetails(
            commandLine: raw.has_command != 0 ? text(raw.command_off, raw.command_len) : nil,
            ports: raw.has_ports == 0 ? nil : UnsafeBufferPointer(start: raw.ports, count: raw.port_count).map {
                ListeningPort(pid: $0.pid, port: $0.port, isTCP: $0.is_tcp != 0, address: text($0.addr_off, $0.addr_len))
            },
            ancestors: UnsafeBufferPointer(start: raw.ancestors, count: raw.ancestor_count).map {
                ProcessAncestor(pid: $0.pid, name: text($0.name_off, $0.name_len))
            }
        )
    }
}

// MARK: - Process Tree

struct ProcessTreeRow: Identifiable, Equatable, Sendable {
    let pid: Int32
    let name: String
    let depth: Int
    let footprint: UInt64?
    let isSelected: Bool

    var id: Int32 { pid }
}

enum ProcessTree {
    /// Ancestors, the process itself and everything it started, as indented
    /// rows. `hidden` = descendants left out to stay within `maxDescendants`.
    static func rows(
        for selected: ProcessMemoryInfo,
        ancestors: [ProcessAncestor],
        processes: [ProcessMemoryInfo],
        maxDescendants: Int = 30
    ) -> (rows: [ProcessTreeRow], hidden: Int) {
        let own = processes.first { $0.pid == selected.pid }
        var rows = ancestors.reversed().enumerated().map { depth, ancestor in
            ProcessTreeRow(pid: ancestor.pid, name: ancestor.name, depth: depth,
                           footprint: processes.first { $0.pid == ancestor.pid }?.physicalFootprint, isSelected: false)
        }
        rows.append(ProcessTreeRow(pid: selected.pid, name: own?.name ?? selected.name, depth: rows.count,
                                   footprint: own?.physicalFootprint ?? selected.physicalFootprint, isSelected: true))

        var children: [Int32: [ProcessMemoryInfo]] = [:]
        for process in processes {
            if let parent = process.parentPID, parent > 0 { children[parent, default: []].append(process) }
        }
        // Depth first, biggest child first. `seen` guards against a PID
        // reused between two reads making a loop.
        var seen = Set(rows.map(\.pid))
        var total = 0
        var stack = (children[selected.pid] ?? []).sorted { $0.physicalFootprint < $1.physicalFootprint }
            .map { ($0, rows.count) }
        while let (process, depth) = stack.popLast() {
            guard seen.insert(process.pid).inserted else { continue }
            total += 1
            if total <= maxDescendants {
                rows.append(ProcessTreeRow(pid: process.pid, name: process.name, depth: depth,
                                           footprint: process.physicalFootprint, isSelected: false))
            }
            stack += (children[process.pid] ?? []).sorted { $0.physicalFootprint < $1.physicalFootprint }
                .map { ($0, depth + 1) }
        }
        return (rows, max(0, total - maxDescendants))
    }
}

// MARK: - VM Map

/// Regions of one kind (`VMUserTag`) added up.
struct VMRegionGroup: Identifiable, Equatable, Sendable {
    let tag: Int32
    let regionCount: Int
    let virtualBytes: UInt64
    let residentBytes: UInt64
    let dirtyBytes: UInt64
    let swappedBytes: UInt64

    var id: Int32 { tag }
    var name: String { VMUserTag.name(for: tag) }
}

enum VMMap: Sendable {
    /// macOS (SIP, Hardened Runtime or another account) refuses access.
    case denied
    /// The process is gone.
    case exited
    /// Groups and the biggest regions, both biggest first.
    case regions(groups: [VMRegionGroup], largest: [VMRegionInfo])

    /// Takes a few milliseconds, up to ~100 for a big app: not on the main thread.
    static func read(pid: Int32, maxRegions: Int = 40) -> VMMap {
        let raw = mrm_rs_vm_map(pid, maxRegions)
        defer { mrm_rs_free_vm_map(raw) }
        if raw.denied != 0 {
            return kill(pid, 0) != 0 && errno == ESRCH ? .exited : .denied
        }
        let groups = UnsafeBufferPointer(start: raw.groups, count: raw.group_count).map {
            VMRegionGroup(tag: Int32($0.tag), regionCount: Int($0.region_count), virtualBytes: $0.virtual_bytes,
                          residentBytes: $0.resident_bytes, dirtyBytes: $0.dirty_bytes, swappedBytes: $0.swapped_bytes)
        }
        let regions = UnsafeBufferPointer(start: raw.regions, count: raw.region_count).map { r in
            VMRegionInfo(
                startAddress: r.address,
                endAddress: r.address &+ r.size,
                virtualSize: r.size,
                residentPages: r.resident_pages,
                dirtyPages: r.dirty_pages,
                swappedPages: r.swapped_pages,
                protection: VMProtection(rawValue: r.protection),
                maxProtection: VMProtection(rawValue: r.max_protection),
                shareMode: VMShareMode(rawValue: r.share_mode) ?? .unknown,
                userTag: Int32(r.tag),
                userTagName: VMUserTag.name(for: Int32(r.tag)),
                depth: r.depth,
                path: r.tag == MRM_TAG_MAPPED_FILE ? path(pid: pid, address: r.address) : ""
            )
        }
        return .regions(groups: groups, largest: regions)
    }

    /// The file mapped at `address`.
    private static func path(pid: Int32, address: UInt64) -> String {
        withUnsafeTemporaryAllocation(of: proc_regionwithpathinfo.self, capacity: 1) { buffer in
            guard let info = buffer.baseAddress, mrm_get_proc_regionpathinfo(pid, address, info) > 0,
                  let offset = MemoryLayout<proc_regionwithpathinfo>.offset(of: \.prp_vip.vip_path)
            else { return "" }
            return String(cString: UnsafeRawPointer(info).advanced(by: offset).assumingMemoryBound(to: CChar.self))
        }
    }
}
