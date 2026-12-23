//
//  ProcessMemoryCollector.swift
//  MacRAMMap
//
//  Collects per-process memory metrics from macOS via the Rust telemetry core
//  (`libmacrammap_core.a`).
//
//  Optimization strategy:
//    • Generation-validated `(pid, start_time, uid, comm, name)` metadata cache
//      in Rust skips `proc_pidpath` and path/bundle parsing on cache hits.
//    • Persistent `uid → username` cache backed by `getpwuid_r`.
//    • Single-threaded stack-buffered kernel walk (< 1 ms warm) by default
//      to avoid per-thread OS stack and libmalloc magazine overhead.
//    • Intra-batch deduplicated UTF-8 string arena decoded once per unique
//      `(offset, len)` on the Swift side so helper processes share String buffers.
//

import Foundation
#if SWIFT_PACKAGE
import MachHelpers   // the app gets these through its bridging header
#endif
import Darwin

enum ProcessMemoryCollector {

    // MARK: - Public API

    /// Collect memory info for every running process.
    static func collectAll() -> [ProcessMemoryInfo] {
        collectAllCounted().processes
    }

    /// Every process this user may read, plus how many others are running.
    /// When `cpuTracker` is provided, Rust also computes per-process `cpuPercent`
    /// deltas in-place using `CLOCK_UPTIME_RAW`.
    static func collectAllCounted(
        cpuTracker: OpaquePointer? = nil
    ) -> (processes: [ProcessMemoryInfo], unreadableCount: Int) {
        let batch = mrm_rs_collect_all_processes(cpuTracker)
        defer { mrm_rs_free_process_batch(batch) }
        return (decodeBatch(batch), Int(batch.unreadable_count))
    }

    /// Collect memory info for a single process by PID.
    static func collectInfo(for pid: pid_t) -> ProcessMemoryInfo? {
        let batch = mrm_rs_collect_single_process(pid)
        defer { mrm_rs_free_process_batch(batch) }
        return decodeBatch(batch).first
    }

    /// Check whether `task_for_pid` can inspect the given PID.
    static func canInspect(pid: pid_t) -> Bool {
        if pid == getpid() { return true }
        var task: task_t = 0
        let kr = mrm_get_task_for_pid(pid, &task)
        if kr == KERN_SUCCESS {
            mach_port_deallocate(mach_task_self_, task)
            return true
        }
        return false
    }

    // MARK: - Convenience Queries

    /// Collect only processes whose name or PID matches the filter string.
    static func collect(matching filter: String) -> [ProcessMemoryInfo] {
        collectAll().filter { proc in
            proc.name.localizedCaseInsensitiveContains(filter) ||
            String(proc.pid) == filter
        }
    }

    /// Collect the top N processes sorted by physical footprint (descending).
    static func topProcesses(count: Int = 20) -> [ProcessMemoryInfo] {
        Array(
            collectAll()
                .sorted { $0.physicalFootprint > $1.physicalFootprint }
                .prefix(count)
        )
    }

    /// Check if SIP is preventing full process inspection.
    /// Tests by trying `task_for_pid` on PID 1 (launchd).
    static var isSIPBlockingInspection: Bool {
        var task: task_t = 0
        let kr = mrm_get_task_for_pid(1, &task)
        if kr == KERN_SUCCESS {
            mach_port_deallocate(mach_task_self_, task)
            return false
        }
        return true
    }

    // MARK: - App Grouping

    /// Group processes by their outermost .app bundle so that e.g. Chrome and
    /// all its "Google Chrome Helper (Renderer)" children become one row.
    /// Several copies of the same command-line binary (e.g. three `node`
    /// processes) also become one row. Everything else stays single.
    static func groupByApp(_ processes: [ProcessMemoryInfo]) -> [ProcessMemoryInfo] {
        guard !processes.isEmpty else { return [] }

        enum GroupKey: Hashable {
            case bundle(String)
            case executable(String)
        }

        // Map each group key to the indices of its members in `processes` to
        // avoid copying ProcessMemoryInfo structs into intermediate arrays.
        var groupIndexByKey: [GroupKey: Int] = [:]
        groupIndexByKey.reserveCapacity(processes.count / 2 + 16)
        var buckets: [[Int]] = []
        buckets.reserveCapacity(processes.count / 2 + 16)
        var singles: [ProcessMemoryInfo] = []

        for idx in processes.indices {
            let proc = processes[idx]
            let key: GroupKey
            if let path = proc.appBundlePath {
                key = .bundle(path)
            } else if let exe = proc.executablePath {
                key = .executable(exe)
            } else {
                singles.append(proc)
                continue
            }

            if let bucketIdx = groupIndexByKey[key] {
                buckets[bucketIdx].append(idx)
            } else {
                groupIndexByKey[key] = buckets.count
                buckets.append([idx])
            }
        }

        var result: [ProcessMemoryInfo] = []
        result.reserveCapacity(buckets.count + singles.count)

        for memberIndices in buckets {
            if memberIndices.count == 1 {
                result.append(processes[memberIndices[0]])
                continue
            }

            let first = processes[memberIndices[0]]
            let bundlePath = first.appBundlePath
            let macOSPrefix = bundlePath.map { $0 + "/Contents/MacOS/" }

            var leaderIdx = memberIndices[0]
            var foundMainBinary = false
            var lowestPID = first.pid

            var totalFootprint: UInt64 = 0
            var totalResident: UInt64 = 0
            var totalCompressed: UInt64 = 0
            var totalWired: UInt64 = 0
            var totalPrivate: UInt64 = 0
            var totalShared: UInt64 = 0
            var totalPurgeable: UInt64 = 0
            var totalCPUTime: UInt64 = 0
            var totalCPUPercent: Double = 0
            var allRestricted = true

            for idx in memberIndices {
                let m = processes[idx]
                totalFootprint  &+= m.physicalFootprint
                totalResident   &+= m.residentSize
                totalCompressed &+= m.compressedSize
                totalWired      &+= m.wiredSize
                totalPrivate    &+= m.privateSize
                totalShared     &+= m.sharedSize
                totalPurgeable  &+= m.purgeableSize
                totalCPUTime    &+= m.cpuTimeNanos
                totalCPUPercent  += m.cpuPercent
                if !m.isRestricted { allRestricted = false }

                if !foundMainBinary {
                    if let prefix = macOSPrefix, m.executablePath?.hasPrefix(prefix) == true {
                        leaderIdx = idx
                        foundMainBinary = true
                    } else if m.pid < lowestPID {
                        lowestPID = m.pid
                        leaderIdx = idx
                    }
                }
            }

            let leader = processes[leaderIdx]
            var memberPIDs: [Int32] = []
            memberPIDs.reserveCapacity(memberIndices.count)
            memberPIDs.append(leader.pid)
            for idx in memberIndices {
                let pid = processes[idx].pid
                if pid != leader.pid { memberPIDs.append(pid) }
            }

            result.append(ProcessMemoryInfo(
                pid:               leader.pid,
                name:              leader.name,
                user:              leader.user,
                physicalFootprint: totalFootprint,
                residentSize:      totalResident,
                compressedSize:    totalCompressed,
                wiredSize:         totalWired,
                privateSize:       totalPrivate,
                sharedSize:        totalShared,
                purgeableSize:     totalPurgeable,
                isRestricted:      allRestricted,
                appBundlePath:     bundlePath,
                appName:           leader.appName,
                cpuTimeNanos:      totalCPUTime,
                cpuPercent:        totalCPUPercent,
                executablePath:    leader.executablePath,
                parentPID:         leader.parentPID,
                memberPIDs:        memberPIDs
            ))
        }

        result.append(contentsOf: singles)
        return result
    }

    // MARK: - Helpers (Rust-backed)

    /// Exact 128-bit conversion of Mach ticks to nanoseconds (saturating on overflow).
    static func machTicksToNanos(_ ticks: UInt64) -> UInt64 {
        mrm_rs_mach_ticks_to_nanos(ticks)
    }

    /// Full executable path of a process (`proc_pidpath`), or nil.
    static func executablePath(for pid: pid_t) -> String? {
        withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 4 * Int(MAXPATHLEN)) { buffer in
            let len = proc_pidpath(pid, buffer.baseAddress, UInt32(buffer.count))
            guard len > 0 else { return nil }
            return String(decoding: UnsafeBufferPointer(rebasing: buffer[..<Int(len)]), as: UTF8.self)
        }
    }

    /// Resolve a numeric UID to a username using the persistent Rust UID cache.
    static func lookupUserName(uid: uid_t) -> String {
        withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 256) { buffer in
            let len = mrm_rs_lookup_username(uid, buffer.baseAddress, buffer.count)
            return String(decoding: UnsafeBufferPointer(rebasing: buffer[..<Int(len)]), as: UTF8.self)
        }
    }

    // MARK: - Arena Decoding

    private static let noStringOffset: UInt32 = UInt32.max

    private static func decodeBatch(_ batch: MrmProcessBatch) -> [ProcessMemoryInfo] {
        let count = Int(batch.count)
        guard count > 0, let recordsPtr = batch.records else { return [] }
        let records = UnsafeBufferPointer(start: recordsPtr, count: count)
        let stringArena = UnsafeBufferPointer(start: batch.strings, count: Int(batch.strings_len))

        // Rust deduplicates identical strings inside the arena, so decoding by
        // (offset, len) shares COW Swift Strings across all helper processes.
        var internCache: [UInt64: String] = [:]
        internCache.reserveCapacity(min(count * 2, 512))

        @inline(__always)
        func decodeString(_ off: UInt32, _ len: UInt32) -> String {
            if len == 0 { return "" }
            let key = (UInt64(off) << 32) | UInt64(len)
            if let existing = internCache[key] { return existing }
            let start = Int(off)
            let end = start + Int(len)
            let str = String(decoding: UnsafeBufferPointer(rebasing: stringArena[start..<end]), as: UTF8.self)
            internCache[key] = str
            return str
        }

        @inline(__always)
        func decodeOptional(_ off: UInt32, _ len: UInt32) -> String? {
            if off == noStringOffset { return nil }
            return decodeString(off, len)
        }

        var output: [ProcessMemoryInfo] = []
        output.reserveCapacity(count)

        for i in 0..<count {
            let r = records[i]
            output.append(ProcessMemoryInfo(
                pid:               r.pid,
                name:              decodeString(r.name_off, r.name_len),
                user:              decodeString(r.user_off, r.user_len),
                physicalFootprint: r.physical_footprint,
                residentSize:      r.resident_size,
                compressedSize:    r.compressed_size,
                wiredSize:         r.wired_size,
                privateSize:       r.private_size,
                sharedSize:        r.shared_size,
                purgeableSize:     r.purgeable_size,
                isRestricted:      r.is_restricted != 0,
                appBundlePath:     decodeOptional(r.bundle_path_off, r.bundle_path_len),
                appName:           decodeOptional(r.app_name_off, r.app_name_len),
                cpuTimeNanos:      r.cpu_time_nanos,
                cpuPercent:        r.cpu_percent,
                executablePath:    decodeOptional(r.exe_path_off, r.exe_path_len),
                parentPID:         r.ppid
            ))
        }
        return output
    }
}
