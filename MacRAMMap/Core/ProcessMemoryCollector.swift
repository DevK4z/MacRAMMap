//
//  ProcessMemoryCollector.swift
//  MacRAMMap
//
//  Collects per-process memory metrics from macOS.
//
//  Two-tier data collection strategy:
//
//  Tier 1 — Always available (libproc, no special privileges):
//    • proc_listallpids()         → enumerate all running PIDs
//    • proc_pidinfo(PIDTBSDINFO)  → process name, UID, status
//    • proc_pid_rusage(V4)        → ri_phys_footprint, ri_resident_size, ri_wired_size
//
//  Tier 2 — Requires task_for_pid (may be blocked by SIP / Hardened Runtime):
//    • task_info(TASK_VM_INFO)    → compressed, internal (private), external (shared),
//                                   purgeable_volatile_resident, phys_footprint (authoritative)
//
//  When Tier 2 fails, the process is marked `isRestricted = true` and only
//  Tier 1 metrics are shown. The UI badges these rows accordingly.
//

import Foundation
#if SWIFT_PACKAGE
import MachHelpers   // the app gets these through its bridging header
#endif
import Darwin

enum ProcessMemoryCollector {

    // MARK: - Public API

    /// Collect memory info for every running process.
    ///
    /// Processes that have exited between the PID enumeration and the info query
    /// are silently skipped (compactMap filters them out).
    ///
    /// - Returns: Array of `ProcessMemoryInfo`, unordered.
    static func collectAll() -> [ProcessMemoryInfo] {
        collectAllCounted().processes
    }

    /// Every process this user may read, plus how many others are running.
    /// The others belong to root and system accounts: without root, macOS
    /// refuses both their BSD info and their memory usage.
    static func collectAllCounted() -> (processes: [ProcessMemoryInfo], unreadableCount: Int) {
        let pids = listAllPIDs()
        var userCache: [uid_t: String] = [:]
        let processes = pids.compactMap { collectInfo(for: $0, userCache: &userCache) }
        return (processes, max(0, pids.count - processes.count))
    }

    /// Collect memory info for a single process by PID.
    ///
    /// - Parameter pid: The target process ID.
    /// - Returns: `ProcessMemoryInfo` or nil if the process doesn't exist or
    ///   basic info cannot be retrieved.
    static func collectInfo(for pid: pid_t) -> ProcessMemoryInfo? {
        var userCache: [uid_t: String] = [:]
        return collectInfo(for: pid, userCache: &userCache)
    }

    private static func collectInfo(
        for pid: pid_t,
        userCache: inout [uid_t: String]
    ) -> ProcessMemoryInfo? {
        // ── Tier 1: BSD info (name, UID) ───────────────────────────────────
        var bsdInfo = proc_bsdinfo()
        let bsdSize = proc_pidinfo(
            pid,
            PROC_PIDTBSDINFO,
            0,
            &bsdInfo,
            Int32(MemoryLayout<proc_bsdinfo>.size)
        )
        guard bsdSize > 0 else {
            return nil // Process died or permission denied at the basic level
        }

        // pbi_name is cut at 32 characters ("Browser Helper (Aperitif Render");
        // the executable's file name is the same name, untruncated.
        let exePath = executablePath(for: pid)
        let name = exePath.map { ($0 as NSString).lastPathComponent }.flatMap { $0.isEmpty ? nil : $0 }
            ?? extractProcessName(from: bsdInfo)
        let uid = bsdInfo.pbi_uid
        let user: String
        if let cached = userCache[uid] {
            user = cached
        } else {
            user = lookupUserName(uid: uid)
            userCache[uid] = user
        }
        let bundle = exePath.flatMap(appBundle(forExecutable:))

        // ── Tier 1: Resource usage ─────────────────────────────────────────
        var rusage = rusage_info_v4()
        let rusageOK = mrm_get_proc_rusage_v4(pid, &rusage) == 0

        var physFootprint: UInt64 = 0
        var residentSize: UInt64  = 0
        var wiredSize: UInt64     = 0
        var cpuTimeNanos: UInt64  = 0

        if rusageOK {
            physFootprint = rusage.ri_phys_footprint
            residentSize  = rusage.ri_resident_size
            wiredSize     = rusage.ri_wired_size
            // rusage CPU times are in mach absolute-time units, not ns.
            cpuTimeNanos  = machTicksToNanos(rusage.ri_user_time &+ rusage.ri_system_time)
        }

        // ── Tier 2: Detailed task VM info ──────────────────────────────────
        var compressed: UInt64    = 0
        var privateSize: UInt64   = 0
        var sharedSize: UInt64    = 0
        var purgeableSize: UInt64 = 0
        var isRestricted          = false

        var task: task_t = 0
        // Without root, task_for_pid only ever works for our own process.
        // Asking for every other one took ~20% of a walk for a sure refusal.
        let tfpResult = (pid == ownPID || canInspectOtherTasks)
            ? mrm_get_task_for_pid(pid, &task)
            : KERN_FAILURE

        if tfpResult == KERN_SUCCESS {
            defer { mach_port_deallocate(mach_task_self_, task) }

            var vmInfo = task_vm_info_data_t()
            let vmResult = mrm_get_task_vm_info(task, &vmInfo)

            if vmResult == KERN_SUCCESS {
                compressed    = UInt64(vmInfo.compressed)
                // `internal` is a Swift keyword → backtick-escape the C field name
                privateSize   = UInt64(vmInfo.`internal`)
                sharedSize    = UInt64(vmInfo.external)
                purgeableSize = UInt64(vmInfo.purgeable_volatile_resident)

                // task_vm_info's phys_footprint is more authoritative than rusage
                if vmInfo.phys_footprint > 0 {
                    physFootprint = UInt64(vmInfo.phys_footprint)
                }
                if vmInfo.resident_size > 0 {
                    residentSize = UInt64(vmInfo.resident_size)
                }
            }
        } else {
            // task_for_pid failed — this is expected for most processes
            // when SIP is enabled or the app isn't running as root.
            // Only mark as restricted if it's not our own process.
            isRestricted = (pid != ownPID)
        }

        return ProcessMemoryInfo(
            pid:               pid,
            name:              name,
            user:              user,
            physicalFootprint: physFootprint,
            residentSize:      residentSize,
            compressedSize:    compressed,
            wiredSize:         wiredSize,
            privateSize:       privateSize,
            sharedSize:        sharedSize,
            purgeableSize:     purgeableSize,
            isRestricted:      isRestricted,
            appBundlePath:     bundle?.path,
            appName:           bundle?.name,
            cpuTimeNanos:      cpuTimeNanos,
            executablePath:    exePath
        )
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
        var groups: [String: [ProcessMemoryInfo]] = [:]
        var singles: [ProcessMemoryInfo] = []
        for proc in processes {
            if let path = proc.appBundlePath {
                groups[path, default: []].append(proc)
            } else if let exe = proc.executablePath {
                groups["exe:" + exe, default: []].append(proc)
            } else {
                singles.append(proc)
            }
        }

        let grouped = groups.map { key, members -> ProcessMemoryInfo in
            guard members.count > 1 else { return members[0] }
            let bundlePath = members[0].appBundlePath
            // Leader: the process whose executable is the app's own main binary
            // (directly in <App>.app/Contents/MacOS), else the lowest PID.
            let leader = bundlePath.flatMap { path in
                members.first { $0.executablePath?.hasPrefix(path + "/Contents/MacOS/") == true }
            } ?? members.min { $0.pid < $1.pid }!
            let others = members.filter { $0.pid != leader.pid }

            func sum(_ key: KeyPath<ProcessMemoryInfo, UInt64>) -> UInt64 {
                members.reduce(0) { $0 &+ $1[keyPath: key] }
            }

            return ProcessMemoryInfo(
                pid:               leader.pid,
                name:              leader.name,
                user:              leader.user,
                physicalFootprint: sum(\.physicalFootprint),
                residentSize:      sum(\.residentSize),
                compressedSize:    sum(\.compressedSize),
                wiredSize:         sum(\.wiredSize),
                privateSize:       sum(\.privateSize),
                sharedSize:        sum(\.sharedSize),
                purgeableSize:     sum(\.purgeableSize),
                isRestricted:      members.allSatisfy(\.isRestricted),
                appBundlePath:     bundlePath,
                appName:           leader.appName,
                cpuTimeNanos:      sum(\.cpuTimeNanos),
                cpuPercent:        members.reduce(0) { $0 + $1.cpuPercent },
                executablePath:    leader.executablePath,
                memberPIDs:        [leader.pid] + others.map(\.pid)
            )
        }
        return grouped + singles
    }

    // MARK: - Private Helpers

    private static let timebase: mach_timebase_info_data_t = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return info
    }()

    /// ticks × numer / denom with a 128-bit intermediate: on Apple silicon
    /// numer/denom is 125/3, so a plain 64-bit multiply wraps for large
    /// CPU times (long-running processes, high uptime).
    static func machTicksToNanos(_ ticks: UInt64) -> UInt64 {
        let tb = timebase
        guard tb.denom != 0, tb.numer != tb.denom else { return ticks }
        let denom = UInt64(tb.denom)
        let product = ticks.multipliedFullWidth(by: UInt64(tb.numer))
        // The quotient fits in 64 bits only if high < denom.
        guard product.high < denom else { return .max }
        return denom.dividingFullWidth(product).quotient
    }

    /// Full executable path of a process (proc_pidpath), or nil.
    static func executablePath(for pid: pid_t) -> String? {
        // Stack buffer: this runs for every process on every walk.
        withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 4 * Int(MAXPATHLEN)) { buffer in
            let len = proc_pidpath(pid, buffer.baseAddress, UInt32(buffer.count))
            guard len > 0 else { return nil }
            return String(decoding: UnsafeBufferPointer(rebasing: buffer[..<Int(len)]), as: UTF8.self)
        }
    }

    private static let ownPID = getpid()
    /// task_for_pid on other processes needs root (or a debugger entitlement).
    private static let canInspectOtherTasks = geteuid() == 0

    /// Outermost ".app" bundle in the executable's path, with a display name.
    private static func appBundle(forExecutable exe: String) -> (path: String, name: String)? {
        guard let range = exe.range(of: ".app/") else { return nil }
        let path = String(exe[..<range.lowerBound]) + ".app"
        let name = (path as NSString).lastPathComponent
            .replacingOccurrences(of: ".app", with: "")
        return (path, name)
    }

    /// Enumerate all running PIDs via `proc_listallpids`.
    ///
    /// Unlike `proc_listpids`, `proc_listallpids` returns a PID *count*, not a
    /// byte count. (Treating it as bytes used to keep only the newest quarter
    /// of all processes, which hid long-running apps.)
    private static func listAllPIDs() -> [pid_t] {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }

        // Headroom for processes spawned between the two calls.
        var pids = [pid_t](repeating: 0, count: Int(count) + 256)
        let written = pids.withUnsafeMutableBytes { buffer in
            proc_listallpids(buffer.baseAddress, Int32(buffer.count))
        }
        guard written > 0 else { return [] }

        return Array(pids.prefix(min(Int(written), pids.count))).filter { $0 > 0 }
    }

    /// Extract the best available process name from BSD info.
    ///
    /// Prefers `pbi_name` (up to 2×MAXCOMLEN = 32 chars) over `pbi_comm`
    /// (up to MAXCOMLEN = 16 chars, may be truncated).
    private static func extractProcessName(from info: proc_bsdinfo) -> String {
        // Try pbi_name first (longer, may include full executable name)
        let fullName: String = withUnsafeBytes(of: info.pbi_name) { buf in
            guard let base = buf.baseAddress else { return "" }
            let cStr = base.assumingMemoryBound(to: UInt8.self)
            var len = 0
            while len < buf.count && cStr[len] != 0 { len += 1 }
            guard len > 0 else { return "" }
            return String(
                bytes: UnsafeBufferPointer(start: cStr, count: len),
                encoding: .utf8
            ) ?? ""
        }

        if !fullName.isEmpty { return fullName }

        // Fall back to pbi_comm (shorter, usually the binary name)
        let shortName: String = withUnsafeBytes(of: info.pbi_comm) { buf in
            guard let base = buf.baseAddress else { return "" }
            let cStr = base.assumingMemoryBound(to: UInt8.self)
            var len = 0
            while len < buf.count && cStr[len] != 0 { len += 1 }
            guard len > 0 else { return "" }
            return String(
                bytes: UnsafeBufferPointer(start: cStr, count: len),
                encoding: .utf8
            ) ?? ""
        }

        return shortName.isEmpty ? "PID \(info.pbi_pid)" : shortName
    }

    /// Resolve a numeric UID to a username with the thread-safe
    /// `getpwuid_r` (the result lives in our own buffer, not in a static one
    /// another thread could overwrite). Falls back to the numeric UID string.
    static func lookupUserName(uid: uid_t) -> String {
        let suggested = sysconf(Int32(_SC_GETPW_R_SIZE_MAX))
        var capacity = suggested > 0 ? suggested : 1024
        while capacity <= 1 << 20 {
            var entry = passwd()
            var result: UnsafeMutablePointer<passwd>?
            let name: String?? = withUnsafeTemporaryAllocation(of: CChar.self, capacity: capacity) { buffer in
                let status = getpwuid_r(uid, &entry, buffer.baseAddress, buffer.count, &result)
                if status == ERANGE { return nil }   // buffer too small: try a bigger one
                guard status == 0, result != nil, let cName = entry.pw_name else { return .some(nil) }
                return .some(String(cString: cName))
            }
            switch name {
            case .some(.some(let user)): return user
            case .some(.none): return fallbackUserName(uid: uid)
            case .none: capacity *= 2
            }
        }
        return fallbackUserName(uid: uid)
    }

    private static func fallbackUserName(uid: uid_t) -> String {
        switch uid {
        case 0:     return "root"
        case 65534: return "nobody"
        default:    return "\(uid)"
        }
    }
}
