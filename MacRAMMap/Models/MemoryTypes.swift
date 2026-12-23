//
//  MemoryTypes.swift
//  MacRAMMap
//
//  Canonical data models for all memory telemetry. Every type is Sendable
//  for safe cross-actor/thread transfer, and Codable where snapshot
//  serialization is needed.
//

import Foundation
import SwiftUI
#if SWIFT_PACKAGE
import MachHelpers   // the app gets these through its bridging header
#endif

// MARK: - ═══════════════════════════════════════════════════════════════════════
// MARK:   System Memory Snapshot
// MARK: - ═══════════════════════════════════════════════════════════════════════

/// A complete point-in-time capture of system-wide memory state from the XNU kernel.
struct SystemMemorySnapshot: Sendable, Codable, Identifiable {
    let id: UUID
    let timestamp: Date
    let totalPhysicalMemory: UInt64
    let pageSize: UInt64

    // ── Memory States (all values in bytes) ────────────────────────────────

    /// Non-pageable kernel & driver memory.
    let wiredBytes: UInt64
    /// Pages recently referenced and in active use.
    let activeBytes: UInt64
    /// Pages not recently referenced; can be reclaimed.
    let inactiveBytes: UInt64
    /// Truly unused pages available for immediate allocation.
    let freeBytes: UInt64
    /// Physical pages consumed by the in-memory compressor pool.
    let compressorBytes: UInt64
    /// Pre-fetched pages not yet referenced by any process.
    let speculativeBytes: UInt64
    /// Pages marked purgeable (can be discarded without paging out).
    let purgeableBytes: UInt64
    /// File-backed pages (unified buffer cache / page cache).
    let externalBytes: UInt64
    /// Anonymous (app-allocated) pages.
    let internalBytes: UInt64
    /// Throttled pages (memory-constrained).
    let throttledBytes: UInt64

    // ── Compression Details ────────────────────────────────────────────────

    /// Original (uncompressed) size of data held in the compressor.
    let totalUncompressedInCompressor: UInt64
    /// Ratio: uncompressed / compressor pool (> 1.0 means effective compression).
    let compressionRatio: Double

    // ── Swap ───────────────────────────────────────────────────────────────

    let swapTotal: UInt64
    let swapUsed: UInt64
    let swapFree: UInt64

    // ── Activity Counters (cumulative since boot) ──────────────────────────

    let pageins: UInt64
    let pageouts: UInt64
    let compressions: UInt64
    let decompressions: UInt64
    let swapins: UInt64
    let swapouts: UInt64
    let zeroFills: UInt64
    let faults: UInt64
    let cowFaults: UInt64

    // ── Pressure ───────────────────────────────────────────────────────────

    let pressureLevel: MemoryPressureLevel

    // ── CPU ────────────────────────────────────────────────────────────────

    /// Cumulative CPU ticks of the whole machine. Load is the difference
    /// between two snapshots (see `CPULoad.between`).
    var cpuTicks: CPUTicks = .zero

    // ── Computed Properties ────────────────────────────────────────────────

    /// App memory ≈ anonymous (internal) pages.
    /// Anonymous pages minus purgeable ones (matches Activity Monitor's "App Memory").
    var appMemoryBytes: UInt64 {
        internalBytes > purgeableBytes ? internalBytes - purgeableBytes : 0
    }

    /// File-backed page cache.
    var fileCacheBytes: UInt64 { externalBytes }

    /// Cache macOS can drop instantly when RAM is needed
    /// (Activity Monitor's "Cached Files"): file cache + purgeable.
    var cachedFilesBytes: UInt64 { externalBytes &+ purgeableBytes }

    /// Memory genuinely in use, matching Activity Monitor's "Memory Used":
    /// App Memory + Wired + Compressed. Excludes reclaimable cache, so it
    /// only drops when apps release memory or are quit.
    var usedBytes: UInt64 {
        min(appMemoryBytes &+ wiredBytes &+ compressorBytes, totalPhysicalMemory)
    }

    /// Physical pages occupied by anything (physical − free), including cache.
    var occupiedBytes: UInt64 {
        totalPhysicalMemory > freeBytes ? totalPhysicalMemory - freeBytes : 0
    }

    /// Memory under pressure: wired + compressor + active.
    var pressuredBytes: UInt64 {
        wiredBytes &+ compressorBytes &+ activeBytes
    }

    /// RAM macOS can hand out at once, without compressing or swapping:
    /// free pages plus the cache it drops instantly (file cache, which already
    /// includes the read-ahead pages, and purgeable memory). Inactive pages
    /// are not added on top: they are part of the file cache or app memory.
    var reclaimableBytes: UInt64 {
        freeBytes &+ cachedFilesBytes
    }
}

// MARK: - ═══════════════════════════════════════════════════════════════════════
// MARK:   Memory Pressure
// MARK: - ═══════════════════════════════════════════════════════════════════════

enum MemoryPressureLevel: Int, Sendable, Codable, CaseIterable {
    case unknown  = 0
    case normal   = 1
    case warning  = 2
    case critical = 4

    var label: String {
        switch self {
        case .unknown:  String(localized: "Không rõ")
        case .normal:   String(localized: "Bình thường")
        case .warning:  String(localized: "Cảnh báo")
        case .critical: String(localized: "Nghiêm trọng")
        }
    }

    /// Plain-language meaning of the level, for non-technical users.
    var explanation: String {
        switch self {
        case .unknown:
            String(localized: "Chưa đọc được trạng thái bộ nhớ.")
        case .normal:
            String(localized: "Máy đang đủ RAM, không cần dọn dẹp gì.")
        case .warning:
            String(localized: "RAM bắt đầu thiếu: macOS đang nén dữ liệu và ghi bớt ra ổ đĩa. Thoát các ứng dụng không dùng sẽ giúp máy nhanh hơn.")
        case .critical:
            String(localized: "RAM đang thiếu nghiêm trọng, máy có thể chậm rõ rệt. Hãy thoát ngay những ứng dụng lớn không cần thiết.")
        }
    }

    var color: Color {
        switch self {
        case .unknown:  .gray
        case .normal:   MemoryColors.good
        case .warning:  .orange
        case .critical: .red
        }
    }

    var systemImage: String {
        switch self {
        case .unknown:  "questionmark.circle.fill"
        case .normal:   "checkmark.circle.fill"
        case .warning:  "exclamationmark.triangle.fill"
        case .critical: "xmark.octagon.fill"
        }
    }
}

// MARK: - ═══════════════════════════════════════════════════════════════════════
// MARK:   Swap Usage
// MARK: - ═══════════════════════════════════════════════════════════════════════

struct SwapUsage: Sendable, Codable {
    let total: UInt64
    let used: UInt64
    let free: UInt64

    var usagePercent: Double {
        guard total > 0 else { return 0 }
        return Double(used) / Double(total) * 100.0
    }

    static let zero = SwapUsage(total: 0, used: 0, free: 0)
}

// MARK: - ═══════════════════════════════════════════════════════════════════════
// MARK:   VM Activity Rates
// MARK: - ═══════════════════════════════════════════════════════════════════════

/// Per-second rates computed from two consecutive SystemMemorySnapshots.
// MARK: - CPU Load

/// Cumulative CPU ticks of all cores, from host_statistics(HOST_CPU_LOAD_INFO).
/// 32-bit counters that wrap, so differences use wrapping subtraction.
struct CPUTicks: Sendable, Codable, Equatable {
    var user: UInt32 = 0
    var system: UInt32 = 0
    var idle: UInt32 = 0
    var nice: UInt32 = 0

    static let zero = CPUTicks()
}

/// Share of the whole machine's CPU capacity in use between two samples,
/// 0…1 (1 = every core busy).
struct CPULoad: Sendable, Equatable {
    /// Apps (user + nice).
    let user: Double
    /// The kernel and drivers.
    let system: Double

    var total: Double { min(1, user + system) }
    var idle: Double { max(0, 1 - total) }

    static func between(_ older: CPUTicks, _ newer: CPUTicks) -> CPULoad? {
        guard older != .zero, newer != .zero else { return nil }
        let user = Double(newer.user &- older.user) + Double(newer.nice &- older.nice)
        let system = Double(newer.system &- older.system)
        let idle = Double(newer.idle &- older.idle)
        let all = user + system + idle
        guard all > 0 else { return nil }
        return CPULoad(user: user / all, system: system / all)
    }
}

// MARK: - GPU Memory

/// Memory allocated by the GPU driver. On Apple silicon the GPU has no memory
/// of its own: this is part of the RAM already counted as used, not extra.
struct GPUMemoryStatus: Sendable, Equatable {
    let inUseBytes: UInt64
    let allocatedBytes: UInt64
    let utilizationPercent: Int?
}

// MARK: - Startup Disk

/// Free space on the startup disk. macOS needs room there for swap, caches
/// and updates; a nearly full disk makes a Mac short of RAM much slower.
struct DiskStatus: Sendable, Equatable {
    /// Free space. When it is low, this also counts purgeable files macOS
    /// deletes by itself when needed, as Finder does.
    let availableBytes: UInt64
    let totalBytes: UInt64

    enum Level: Int, Comparable, Sendable {
        case ok, low, critical
        static func < (a: Level, b: Level) -> Bool { a.rawValue < b.rawValue }
    }

    var level: Level {
        if availableBytes < 5 << 30 { return .critical }
        if availableBytes < 20 << 30 { return .low }
        return .ok
    }

    var usedFraction: Double {
        totalBytes > 0 ? 1 - Double(availableBytes) / Double(totalBytes) : 0
    }
}

struct VMActivityRates: Sendable {
    let interval: TimeInterval
    let pageinsPerSecond: Double
    let pageoutsPerSecond: Double
    let compressionsPerSecond: Double
    let decompressionsPerSecond: Double
    let swapinsPerSecond: Double
    let swapoutsPerSecond: Double
    let zeroFillsPerSecond: Double
    let faultsPerSecond: Double

    static let zero = VMActivityRates(
        interval: 0,
        pageinsPerSecond: 0, pageoutsPerSecond: 0,
        compressionsPerSecond: 0, decompressionsPerSecond: 0,
        swapinsPerSecond: 0, swapoutsPerSecond: 0,
        zeroFillsPerSecond: 0, faultsPerSecond: 0
    )

    /// Compute per-second deltas between two snapshots.
    static func between(
        _ older: SystemMemorySnapshot,
        _ newer: SystemMemorySnapshot
    ) -> VMActivityRates {
        let dt = newer.timestamp.timeIntervalSince(older.timestamp)
        guard dt > 0.01 else { return .zero }

        func rate(_ old: UInt64, _ new: UInt64) -> Double {
            guard new >= old else { return 0 } // counter wrapped
            return Double(new &- old) / dt
        }

        return VMActivityRates(
            interval:                dt,
            pageinsPerSecond:        rate(older.pageins, newer.pageins),
            pageoutsPerSecond:       rate(older.pageouts, newer.pageouts),
            compressionsPerSecond:   rate(older.compressions, newer.compressions),
            decompressionsPerSecond: rate(older.decompressions, newer.decompressions),
            swapinsPerSecond:        rate(older.swapins, newer.swapins),
            swapoutsPerSecond:       rate(older.swapouts, newer.swapouts),
            zeroFillsPerSecond:      rate(older.zeroFills, newer.zeroFills),
            faultsPerSecond:         rate(older.faults, newer.faults)
        )
    }
}

// MARK: - ═══════════════════════════════════════════════════════════════════════
// MARK:   Process Memory Info
// MARK: - ═══════════════════════════════════════════════════════════════════════

/// Per-process memory metrics, combining libproc rusage and task_vm_info data.
struct ProcessMemoryInfo: Identifiable, Sendable, Codable, Hashable {
    var id: Int32 { pid }

    let pid: Int32
    let name: String
    let user: String

    /// The true macOS memory metric: compressed + wired + anonymous private
    /// + internal COW. This is what Activity Monitor calls "Memory".
    let physicalFootprint: UInt64

    /// Pages currently resident in physical RAM.
    let residentSize: UInt64

    /// Size of this process's data in the compressor pool.
    let compressedSize: UInt64

    /// Non-pageable (wired) memory held by this process.
    let wiredSize: UInt64

    /// Private anonymous memory.
    let privateSize: UInt64

    /// Shared (file-backed / mapped) memory.
    let sharedSize: UInt64

    /// Purgeable volatile resident memory.
    let purgeableSize: UInt64

    /// true when task_for_pid was denied (SIP / Hardened Runtime).
    /// Only rusage-level metrics are available.
    let isRestricted: Bool

    /// Path of the outermost `.app` bundle containing the executable
    /// (e.g. "/Applications/Google Chrome.app" for every Chrome helper).
    /// nil for daemons and command-line tools.
    var appBundlePath: String? = nil

    /// Display name derived from `appBundlePath` ("Google Chrome").
    var appName: String? = nil

    /// Cumulative CPU time (user + system) in nanoseconds; used for idle detection.
    var cpuTimeNanos: UInt64 = 0

    /// CPU use since the previous process walk, in % of one core (100 = one
    /// core fully busy), like Activity Monitor's "% CPU". Summed for groups.
    var cpuPercent: Double = 0

    /// Full path of the executable (of the leader, for group rows).
    var executablePath: String? = nil

    /// The process that started this one (1 = launchd). Optional so snapshot
    /// files saved before 1.3 still open.
    var parentPID: Int32? = nil

    /// For an app-group row: every member PID, leader first. Empty for single rows.
    var memberPIDs: [Int32] = []

    var memberCount: Int { max(memberPIDs.count, 1) }
    var isGroup: Bool { memberPIDs.count > 1 }

    /// Part of macOS itself (SIP-protected system folders): agents, daemons and
    /// system XPC services that launchd restarts as soon as they exit, so
    /// quitting frees nothing. Not included: built-in apps (Safari, Mail… live
    /// in /System/Applications or a cryptex, as do WebKit's per-tab processes)
    /// and the utility apps in CoreServices/Applications.
    var isMacOSComponent: Bool {
        guard let exe = executablePath,
              Self.macOSComponentPrefixes.contains(where: { exe.hasPrefix($0) })
        else { return false }
        return !exe.hasPrefix("/System/Library/CoreServices/Applications/")
    }

    private static let macOSComponentPrefixes = [
        "/System/Library/", "/usr/libexec/", "/usr/sbin/", "/sbin/", "/Library/Apple/",
        // Daemons shipped in the OS cryptex (WebKit there stays quittable).
        "/System/Volumes/Preboot/Cryptexes/OS/usr/",
    ]

    /// Name shown in lists: the app's name for grouped rows, else the process name.
    var displayName: String {
        isGroup ? (appName ?? name) : name
    }
}

// MARK: - ═══════════════════════════════════════════════════════════════════════
// MARK:   VM Region Info (Tab 4)
// MARK: - ═══════════════════════════════════════════════════════════════════════

/// A single virtual memory region from a process's address space
/// (output of mach_vm_region_recurse, analogous to `vmmap`).
struct VMRegionInfo: Identifiable, Sendable {
    let id = UUID()
    let startAddress: UInt64
    let endAddress: UInt64
    let virtualSize: UInt64
    let residentPages: UInt32
    let dirtyPages: UInt32
    let swappedPages: UInt32
    let protection: VMProtection
    let maxProtection: VMProtection
    let shareMode: VMShareMode
    let userTag: Int32
    let userTagName: String
    let depth: UInt32
    let path: String
}

/// Decoded vm_prot_t flags rendered as "rwx".
struct VMProtection: Sendable, CustomStringConvertible {
    let rawValue: Int32

    var isReadable:   Bool { rawValue & VM_PROT_READ    != 0 }
    var isWritable:   Bool { rawValue & VM_PROT_WRITE   != 0 }
    var isExecutable: Bool { rawValue & VM_PROT_EXECUTE != 0 }

    var description: String {
        var s = ""
        s += isReadable   ? "r" : "-"
        s += isWritable   ? "w" : "-"
        s += isExecutable ? "x" : "-"
        return s
    }
}

/// Share mode for a VM region, mapping SM_* constants.
enum VMShareMode: UInt8, Sendable, CustomStringConvertible {
    case cow           = 1  // SM_COW
    case `private`     = 2  // SM_PRIVATE
    case empty         = 3  // SM_EMPTY
    case shared        = 4  // SM_SHARED
    case trustedShared = 5  // SM_TRUESHARED
    case privateCOW    = 6  // SM_PRIVATE_ALIASED
    case sharedAlias   = 7  // SM_SHARED_ALIASED
    case largePage     = 8  // SM_LARGE_PAGE
    case unknown       = 0

    var description: String {
        switch self {
        case .cow:           "COW"
        case .private:       "Private"
        case .empty:         "Empty"
        case .shared:        "Shared"
        case .trustedShared: "Trusted Shared"
        case .privateCOW:    "Private COW"
        case .sharedAlias:   "Shared Alias"
        case .largePage:     "Large Page"
        case .unknown:       "Unknown"
        }
    }
}

// MARK: - ═══════════════════════════════════════════════════════════════════════
// MARK:   VM_MEMORY_* User Tag Names
// MARK: - ═══════════════════════════════════════════════════════════════════════

/// Maps XNU `VM_MEMORY_*` tags (<mach/vm_statistics.h>) to their names.
/// These tags annotate the purpose of each VM region (malloc zones,
/// stack, dylibs, IOKit, CoreGraphics, etc.).
enum VMUserTag {
    /// Tags the Rust core gives untagged regions: files mapped by the
    /// process, and the system libraries every process shares.
    static let mappedFile = Int32(MRM_TAG_MAPPED_FILE)
    static let sharedCache = Int32(MRM_TAG_SHARED_CACHE)

    static func name(for tag: Int32) -> String {
        switch tag {
        case 0: return "UNTAGGED"
        case 1: return "MALLOC"
        case 2: return "MALLOC_SMALL"
        case 3: return "MALLOC_LARGE"
        case 4: return "MALLOC_HUGE"
        case 5: return "SBRK"
        case 6: return "REALLOC"
        case 7: return "MALLOC_TINY"
        case 8: return "MALLOC_LARGE_REUSABLE"
        case 9: return "MALLOC_LARGE_REUSED"
        case 10: return "ANALYSIS_TOOL"
        case 11: return "MALLOC_NANO"
        case 12: return "MALLOC_MEDIUM"
        case 13: return "MALLOC_PROB_GUARD"
        case 20: return "MACH_MSG"
        case 21: return "IOKIT"
        case 22: return "VM_RECLAIM"
        case 30: return "STACK"
        case 31: return "GUARD"
        case 32: return "SHARED_PMAP"
        case 33: return "DYLIB"
        case 34: return "OBJC_DISPATCHERS"
        case 35: return "UNSHARED_PMAP"
        case 36: return "LIBCHANNEL"
        case 40: return "APPKIT"
        case 41: return "FOUNDATION"
        case 42: return "COREGRAPHICS"
        case 43: return "CORESERVICES"
        case 44: return "JAVA"
        case 45: return "COREDATA"
        case 46: return "COREDATA_OBJECTIDS"
        case 50: return "ATS"
        case 51: return "LAYERKIT"
        case 52: return "CGIMAGE"
        case 53: return "TCMALLOC"
        case 54: return "COREGRAPHICS_DATA"
        case 55: return "COREGRAPHICS_SHARED"
        case 56: return "COREGRAPHICS_FRAMEBUFFERS"
        case 57: return "COREGRAPHICS_BACKINGSTORES"
        case 58: return "COREGRAPHICS_XALLOC"
        case 60: return "DYLD"
        case 61: return "DYLD_MALLOC"
        case 62: return "SQLITE"
        case 63: return "JAVASCRIPT_CORE"
        case 64: return "JAVASCRIPT_JIT_EXEC"
        case 65: return "JAVASCRIPT_JIT_REGISTER"
        case 66: return "GLSL"
        case 67: return "OPENCL"
        case 68: return "COREIMAGE"
        case 69: return "WEBCORE_PURGEABLE"
        case 70: return "IMAGEIO"
        case 71: return "COREPROFILE"
        case 72: return "ASSETSD"
        case 73: return "OS_ALLOC_ONCE"
        case 74: return "LIBDISPATCH"
        case 75: return "ACCELERATE"
        case 76: return "COREUI"
        case 77: return "COREUIFILE"
        case 78: return "GENEALOGY"
        case 79: return "RAWCAMERA"
        case 80: return "CORPSEINFO"
        case 81: return "ASL"
        case 82: return "SWIFT_RUNTIME"
        case 83: return "SWIFT_METADATA"
        case 84: return "DHMM"
        case 85: return "DFR"
        case 86: return "SCENEKIT"
        case 87: return "SKYWALK"
        case 88: return "IOSURFACE"
        case 89: return "LIBNETWORK"
        case 90: return "AUDIO"
        case 91: return "VIDEOBITSTREAM"
        case 92: return "CM_XPC"
        case 93: return "CM_RPC"
        case 94: return "CM_MEMORYPOOL"
        case 95: return "CM_READCACHE"
        case 96: return "CM_CRABS"
        case 97: return "QUICKLOOK_THUMBNAILS"
        case 98: return "ACCOUNTS"
        case 99: return "SANITIZER"
        case 100: return "IOACCELERATOR"
        case 101: return "CM_REGWARP"
        case 102: return "EAR_DECODER"
        case 103: return "COREUI_CACHED_IMAGE_DATA"
        case 104: return "COLORSYNC"
        case 105: return "BTINFO"
        case 106: return "CM_HLS"
        case 107: return "COMPOSITOR_SERVICES"
        case 108: return "DEBUG"
        case 109: return "NEURAL"
        case 230...239: return "ROSETTA"
        case 240...255: return "APP_SPECIFIC_\(tag - 239)"
        case mappedFile:  return "MAPPED_FILE"
        case sharedCache: return "SHARED_CACHE"
        default: return "TAG_\(tag)"
        }
    }

    /// What a group of regions holds, in words. nil when the name says it all.
    static func explanation(for tag: Int32) -> String? {
        switch tag {
        case 0:           String(localized: "Vùng ứng dụng tự cấp phát, không ghi mục đích")
        case 1:           String(localized: "Dữ liệu ứng dụng cấp phát (malloc)")
        case 21:          String(localized: "Trao đổi với driver")
        case 30:          String(localized: "Ngăn xếp của các luồng")
        case 33:          String(localized: "Thư viện của ứng dụng")
        case 42:          String(localized: "Đồ hoạ 2D")
        case 51:          String(localized: "Các lớp vẽ của cửa sổ")
        case 52:          String(localized: "Ảnh đã giải nén")
        case 60:          String(localized: "Bộ nạp thư viện")
        case 63:          String(localized: "Mã và dữ liệu JavaScript")
        case 68, 70:      String(localized: "Xử lý ảnh")
        case 76:          String(localized: "Biểu tượng và hình của giao diện")
        case 88:          String(localized: "Khung hình cửa sổ, ảnh và video dùng chung với GPU")
        case 90:          String(localized: "Âm thanh")
        case 100:         String(localized: "Bộ nhớ GPU của ứng dụng")
        case mappedFile:  String(localized: "Tệp ánh xạ vào bộ nhớ, kể cả mã của ứng dụng")
        case sharedCache: String(localized: "Thư viện hệ thống, mọi ứng dụng dùng chung")
        default:          nil
        }
    }
}

// MARK: - ═══════════════════════════════════════════════════════════════════════
// MARK:   Snapshot Diff
// MARK: - ═══════════════════════════════════════════════════════════════════════

/// Delta between two SystemMemorySnapshots for the Diff view.
struct SnapshotDiff: Sendable {
    let older: SystemMemorySnapshot
    let newer: SystemMemorySnapshot
    let timeDelta: TimeInterval

    var wiredDelta: Int64       { Int64(newer.wiredBytes) &- Int64(older.wiredBytes) }
    var activeDelta: Int64      { Int64(newer.activeBytes) &- Int64(older.activeBytes) }
    var inactiveDelta: Int64    { Int64(newer.inactiveBytes) &- Int64(older.inactiveBytes) }
    var freeDelta: Int64        { Int64(newer.freeBytes) &- Int64(older.freeBytes) }
    var compressorDelta: Int64  { Int64(newer.compressorBytes) &- Int64(older.compressorBytes) }
    var swapUsedDelta: Int64    { Int64(newer.swapUsed) &- Int64(older.swapUsed) }
    var externalDelta: Int64    { Int64(newer.externalBytes) &- Int64(older.externalBytes) }
    var internalDelta: Int64    { Int64(newer.internalBytes) &- Int64(older.internalBytes) }

    init(older: SystemMemorySnapshot, newer: SystemMemorySnapshot) {
        self.older = older
        self.newer = newer
        self.timeDelta = newer.timestamp.timeIntervalSince(older.timestamp)
    }
}

// MARK: - ═══════════════════════════════════════════════════════════════════════
// MARK:   Errors
// MARK: - ═══════════════════════════════════════════════════════════════════════

enum MemoryCollectionError: LocalizedError {
    case machCallFailed(String, kern_return_t)
    case processNotFound(Int32)
    case permissionDenied(Int32)
    case sysctlFailed(String)
    case snapshotDecodingFailed(String)

    var errorDescription: String? {
        switch self {
        case .machCallFailed(let call, let kr):
            let msg = String(cString: mach_error_string(kr))
            return "Mach call '\(call)' failed (\(kr)): \(msg)"
        case .processNotFound(let pid):
            return "Process \(pid) not found or terminated"
        case .permissionDenied(let pid):
            return "Permission denied for PID \(pid) — blocked by SIP or Hardened Runtime"
        case .sysctlFailed(let name):
            return "sysctl '\(name)' failed: \(String(cString: strerror(errno)))"
        case .snapshotDecodingFailed(let detail):
            return "Failed to decode snapshot: \(detail)"
        }
    }
}
