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

    /// Memory the GPU driver has allocated, or nil when it does not say.
    static func gpuMemory() -> GPUMemoryStatus? {
        let raw = mrm_rs_gpu_memory()
        guard raw.available != 0 else { return nil }
        return GPUMemoryStatus(
            inUseBytes: raw.in_use_bytes,
            allocatedBytes: raw.allocated_bytes,
            utilizationPercent: raw.utilization >= 0 ? Int(raw.utilization) : nil
        )
    }

    /// Capture a complete system memory snapshot.
    ///
    /// Delegates to the native Rust core (`mrm_rs_capture_system_snapshot`),
    /// which caches invariant hardware properties (page size, total RAM) and
    /// reads VM statistics, swap, pressure, and CPU ticks in a single FFI call.
    ///
    /// - Throws: `MemoryCollectionError.machCallFailed` if `host_statistics64` fails.
    /// - Returns: A fully populated `SystemMemorySnapshot`.
    static func captureSnapshot() throws -> SystemMemorySnapshot {
        var raw = MrmSystemSnapshot()
        let kr = mrm_rs_capture_system_snapshot(&raw)
        guard kr == KERN_SUCCESS else {
            throw MemoryCollectionError.machCallFailed("host_statistics64(HOST_VM_INFO64)", kr)
        }

        let totalPhysical = raw.total_physical_memory > 0
            ? raw.total_physical_memory
            : UInt64(ProcessInfo.processInfo.physicalMemory)

        return SystemMemorySnapshot(
            id:                            UUID(),
            timestamp:                     Date(),
            totalPhysicalMemory:           totalPhysical,
            pageSize:                      raw.page_size,

            // States
            wiredBytes:                    raw.wired_bytes,
            activeBytes:                   raw.active_bytes,
            inactiveBytes:                 raw.inactive_bytes,
            freeBytes:                     raw.free_bytes,
            compressorBytes:               raw.compressor_bytes,
            speculativeBytes:              raw.speculative_bytes,
            purgeableBytes:                raw.purgeable_bytes,
            externalBytes:                 raw.external_bytes,
            internalBytes:                 raw.internal_bytes,
            throttledBytes:                raw.throttled_bytes,

            // Compression
            totalUncompressedInCompressor: raw.total_uncompressed_in_compressor,
            compressionRatio:              raw.compression_ratio,

            // Swap
            swapTotal:                     raw.swap_total,
            swapUsed:                      raw.swap_used,
            swapFree:                      raw.swap_free,

            // Activity counters
            pageins:                       raw.pageins,
            pageouts:                      raw.pageouts,
            compressions:                  raw.compressions,
            decompressions:                raw.decompressions,
            swapins:                       raw.swapins,
            swapouts:                      raw.swapouts,
            zeroFills:                     raw.zero_fills,
            faults:                        raw.faults,
            cowFaults:                     raw.cow_faults,

            // Pressure
            pressureLevel:                 MemoryPressureLevel(rawValue: Int(raw.pressure_level)) ?? .unknown,

            // CPU
            cpuTicks:                      CPUTicks(
                user:   raw.cpu_user,
                system: raw.cpu_system,
                idle:   raw.cpu_idle,
                nice:   raw.cpu_nice
            )
        )
    }

    // MARK: - CPU, Disk, Uptime

    /// Cumulative CPU ticks of all cores. Takes a few microseconds.
    static func getCPUTicks() -> CPUTicks {
        var raw = MrmCpuTicks()
        guard mrm_rs_get_cpu_ticks(&raw) == KERN_SUCCESS else { return .zero }
        return CPUTicks(user: raw.user, system: raw.system, idle: raw.idle, nice: raw.nice)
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
