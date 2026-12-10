//
//  SystemMemoryCollector.swift
//  MacRAMMap
//
//  Collects system-wide memory statistics from the XNU kernel.
//
//  Data sources:
//  • host_statistics64(HOST_VM_INFO64) → vm_statistics64_data_t
//    — Page counts for each state (wired, active, inactive, free, compressed,
//      speculative, purgeable, external, internal, throttled).
//    — Cumulative event counters (page-ins/-outs, compressions, swap, faults).
//    — Compressor pool size + original uncompressed size.
//
//  • sysctl("hw.memsize") → Total installed physical RAM.
//  • sysctl("vm.swapusage") → Swap file total/used/free.
//  • sysctl("kern.memorystatus_vm_pressure_level") → Current pressure level.
//
//  All methods are static (no shared mutable state) so they can be called
//  freely from any actor or dispatch queue.
//

import Foundation
#if SWIFT_PACKAGE
import MachHelpers   // the app gets these through its bridging header
#endif

enum SystemMemoryCollector {

    // MARK: - Public API

    /// Capture a complete system memory snapshot.
    ///
    /// This is the primary entry point. Gathers all VM statistics, swap info,
    /// and pressure level in a single call. Takes ~0.1ms on typical hardware.
    ///
    /// - Throws: `MemoryCollectionError.machCallFailed` if `host_statistics64` fails.
    /// - Returns: A fully populated `SystemMemorySnapshot`.
    static func captureSnapshot() throws -> SystemMemorySnapshot {
        let pageSize = getPageSize()
        let totalPhysical = getTotalPhysicalMemory()

        // ── Fetch VM statistics from the Mach host port ────────────────────
        var vmStat = vm_statistics64_data_t()
        let kr = mrm_get_host_vm_info64(&vmStat)
        guard kr == KERN_SUCCESS else {
            throw MemoryCollectionError.machCallFailed("host_statistics64(HOST_VM_INFO64)", kr)
        }

        let swap = getSwapUsage()
        let pressure = getMemoryPressureLevel()

        // ── Compressor metrics ─────────────────────────────────────────────
        let compressorBytes = UInt64(vmStat.compressor_page_count) * pageSize
        let uncompressedBytes = vmStat.total_uncompressed_pages_in_compressor * pageSize
        let compressionRatio: Double = compressorBytes > 0
            ? Double(uncompressedBytes) / Double(compressorBytes)
            : 0.0

        return SystemMemorySnapshot(
            id:                            UUID(),
            timestamp:                     Date(),
            totalPhysicalMemory:           totalPhysical,
            pageSize:                      pageSize,

            // States
            wiredBytes:                    UInt64(vmStat.wire_count) * pageSize,
            activeBytes:                   UInt64(vmStat.active_count) * pageSize,
            inactiveBytes:                 UInt64(vmStat.inactive_count) * pageSize,
            // free_count already includes the speculative (read-ahead) pages,
            // which are also file cache; vm_stat subtracts them for "Pages
            // free". Count them once, as speculative.
            freeBytes:                     UInt64(vmStat.free_count &- min(vmStat.speculative_count, vmStat.free_count)) * pageSize,
            compressorBytes:               compressorBytes,
            speculativeBytes:              UInt64(vmStat.speculative_count) * pageSize,
            purgeableBytes:                UInt64(vmStat.purgeable_count) * pageSize,
            externalBytes:                 UInt64(vmStat.external_page_count) * pageSize,
            internalBytes:                 UInt64(vmStat.internal_page_count) * pageSize,
            throttledBytes:                UInt64(vmStat.throttled_count) * pageSize,

            // Compression
            totalUncompressedInCompressor: uncompressedBytes,
            compressionRatio:              compressionRatio,

            // Swap
            swapTotal:                     swap.total,
            swapUsed:                      swap.used,
            swapFree:                      swap.free,

            // Activity counters
            pageins:                       vmStat.pageins,
            pageouts:                      vmStat.pageouts,
            compressions:                  vmStat.compressions,
            decompressions:                vmStat.decompressions,
            swapins:                       vmStat.swapins,
            swapouts:                      vmStat.swapouts,
            zeroFills:                     vmStat.zero_fill_count,
            faults:                        vmStat.faults,
            cowFaults:                     vmStat.cow_faults,

            // Pressure
            pressureLevel:                 pressure,

            // CPU
            cpuTicks:                      getCPUTicks()
        )
    }

    // MARK: - CPU, Disk, Uptime

    /// Cumulative CPU ticks of all cores. Takes a few microseconds.
    static func getCPUTicks() -> CPUTicks {
        var info = host_cpu_load_info_data_t()
        guard mrm_get_host_cpu_load(&info) == KERN_SUCCESS else { return .zero }
        // cpu_ticks is indexed by CPU_STATE_USER, _SYSTEM, _IDLE, _NICE.
        let t = info.cpu_ticks
        return CPUTicks(user: t.0, system: t.1, idle: t.2, nice: t.3)
    }

    /// Free space on the startup disk (the volume holding the home folder,
    /// which shares its space with the system volume).
    static func getStartupDiskStatus() -> DiskStatus? {
        let url = URL(fileURLWithPath: NSHomeDirectory())
        guard let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityKey, .volumeTotalCapacityKey]),
              let free = values.volumeAvailableCapacity,
              let total = values.volumeTotalCapacity, total > 0
        else { return nil }
        var status = DiskStatus(availableBytes: UInt64(max(free, 0)), totalBytes: UInt64(total))
        // The plain figure is a ~5 ms file-system query. The one Finder shows
        // also counts purgeable files macOS deletes by itself, but asking for
        // it takes ~30 ms and wakes the CacheDelete daemon, so only ask when
        // space looks low (it may not be).
        if status.level != .ok,
           let important = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
               .volumeAvailableCapacityForImportantUsage {
            status = DiskStatus(availableBytes: max(status.availableBytes, UInt64(max(important, 0))),
                                totalBytes: UInt64(total))
        }
        return status
    }

    // MARK: - Individual Queries

    /// System page size in bytes via `getpagesize()`.
    static func getPageSize() -> UInt64 {
        UInt64(max(4096, Int(getpagesize())))
    }

    /// Total installed physical RAM in bytes via `sysctl("hw.memsize")`.
    static func getTotalPhysicalMemory() -> UInt64 {
        var size: UInt64 = 0
        var len = MemoryLayout<UInt64>.size
        let result = sysctlbyname("hw.memsize", &size, &len, nil, 0)
        if result != 0 {
            // Fallback: Foundation (always works, slightly less precise)
            return UInt64(ProcessInfo.processInfo.physicalMemory)
        }
        return size
    }

    /// Current swap usage via `sysctl("vm.swapusage")`.
    static func getSwapUsage() -> SwapUsage {
        var usage = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        let result = sysctlbyname("vm.swapusage", &usage, &size, nil, 0)
        guard result == 0 else { return .zero }
        return SwapUsage(
            total: usage.xsu_total,
            used:  usage.xsu_used,
            free:  usage.xsu_avail
        )
    }

    /// Current memory pressure level via `sysctl("kern.memorystatus_vm_pressure_level")`.
    static func getMemoryPressureLevel() -> MemoryPressureLevel {
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        let result = sysctlbyname(
            "kern.memorystatus_vm_pressure_level", &level, &size, nil, 0
        )
        guard result == 0 else { return .unknown }
        return MemoryPressureLevel(rawValue: Int(level)) ?? .unknown
    }

    /// Number of active CPUs (useful context in diagnostics).
    static func getActiveCPUCount() -> Int {
        var count: Int32 = 0
        var size = MemoryLayout<Int32>.size
        sysctlbyname("hw.activecpu", &count, &size, nil, 0)
        return Int(count)
    }

    /// Machine model identifier (e.g., "Mac14,2").
    static func getMachineModel() -> String {
        var size = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        guard size > 0 else { return "Unknown" }
        var model = [UInt8](repeating: 0, count: size)
        sysctlbyname("hw.model", &model, &size, nil, 0)
        let trimmed = model.prefix { $0 != 0 }
        return String(decoding: trimmed, as: UTF8.self)
    }

    /// When the Mac was last started, nil if the kernel does not say.
    static func getBootTime() -> Date? {
        var boottime = timeval()
        var size = MemoryLayout<timeval>.size
        guard sysctlbyname("kern.boottime", &boottime, &size, nil, 0) == 0, boottime.tv_sec > 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(boottime.tv_sec))
    }

    /// System uptime in seconds.
    static func getUptime() -> TimeInterval {
        getBootTime().map { Date().timeIntervalSince($0) } ?? 0
    }
}
