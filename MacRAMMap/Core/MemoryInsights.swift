//
//  MemoryInsights.swift
//  MacRAMMap
//
//  Turns periodic process samples into actionable advice:
//    • Quit suggestions — heavy GUI apps that sit idle in the background.
//    • Leak suspects    — processes whose footprint keeps climbing and never drops.
//    • CPU hogs         — apps that keep the CPU busy for minutes on end.
//  and keeps each app's and process's footprint over the last ~75 minutes
//  for the inspector's chart.
//
//  All long-running time-series buffers (per-PID rings, per-app rings, and
//  CPU snapshots) live in the compact Rust `MrmInsightsStore` (8 bytes/sample,
//  flat sorted CPU snapshots) to minimize RAM footprint and heap fragmentation.
//

import Foundation
import AppKit
#if SWIFT_PACKAGE
import MachHelpers
#endif

// MARK: - Output Types

struct QuitSuggestion: Identifiable, Sendable, Equatable {
    var id: Int32 { group.pid }
    /// App-grouped row (footprint summed over all helper processes).
    let group: ProcessMemoryInfo
    /// Average CPU over the sampling window, 0–100 × cores.
    let cpuPercent: Double
    /// Human-readable reason, e.g. "Not used for 25 min · CPU 0.2%".
    let reason: String
}

struct LeakSuspect: Identifiable, Sendable, Equatable {
    var id: Int32 { pid }
    let pid: Int32
    let name: String
    let appName: String?
    let startBytes: UInt64
    let currentBytes: UInt64
    let duration: TimeInterval

    var growthBytes: UInt64 { currentBytes > startBytes ? currentBytes - startBytes : 0 }
    /// "Google Chrome Helper (Google Chrome)", but just "Safari" for an app's own process.
    var displayName: String {
        guard let appName, appName != name else { return name }
        return "\(name) (\(appName))"
    }

    var summary: String {
        let minutes = max(1, Int(duration / 60))
        return String(localized: "Tăng từ \(ByteFormatter.format(startBytes)) lên \(ByteFormatter.format(currentBytes)) trong \(minutes) phút")
    }
}

/// One point of an app's or a process's memory over time (inspector chart).
struct FootprintPoint: Identifiable, Sendable, Equatable {
    var id: Date { time }
    let time: Date
    let bytes: UInt64
}

/// An app (or process) that has kept the CPU busy for the last few minutes.
struct CPUHog: Identifiable, Sendable, Equatable {
    var id: Int32 { group.pid }
    /// App-grouped row.
    let group: ProcessMemoryInfo
    /// Average over `window`, in % of one core.
    let cpuPercent: Double
    let window: TimeInterval
    /// The app the user is working in: busy on purpose, so no notification.
    let isFrontmost: Bool

    /// "CPU 182% liên tục 3 phút"
    var shortReason: String {
        String(localized: "CPU \(Int(cpuPercent.rounded()))% liên tục \(MemoryInsightsEngine.formatDuration(window))")
    }

    var summary: String {
        String(localized: "Dùng trung bình \(Int(cpuPercent.rounded()))% CPU trong \(MemoryInsightsEngine.formatDuration(window)) qua")
    }
}

// MARK: - Engine

@MainActor
final class MemoryInsightsEngine {

    // ── Tunables ───────────────────────────────────────────────────────────
    private let suggestionMinFootprint: UInt64 = 400 * 1_048_576  // 400 MB
    private let suggestionMaxCPU: Double = 2.0                    // % of one core
    private let recentlyUsedWindow: TimeInterval = 5 * 60         // skip apps used < 5 min ago
    private let minCPUWindow: TimeInterval = 20                   // need ≥ 20 s of CPU data

    private let leakMinSamples = 10                               // ≥ 10 samples
    private let leakMinSpan: TimeInterval = 10 * 60               // spanning ≥ 10 min
    private let leakMinGrowth: UInt64 = 300 * 1_048_576           // ≥ 300 MB growth
    private let leakMinRatio = 1.5                                // and ≥ +50 %
    private let leakMonotonicFraction = 0.8                       // ≥ 80 % of steps non-negative

    /// UserDefaults key for the CPU-hog threshold (% of one core).
    static let cpuHogThresholdKey = "cpuHogThreshold"
    static let defaultCPUHogThreshold = 80.0
    private let hogMinWindow: TimeInterval = 90                   // busy for ≥ 1.5 min

    // ── State ──────────────────────────────────────────────────────────────
    /// Compact Rust time-series store (owns per-PID rings, per-group rings, and CPU snapshots).
    nonisolated(unsafe) private let store: OpaquePointer? = mrm_rs_insights_new()
    private var lastActivation: [Int32: Date] = [:]
    nonisolated(unsafe) private var activationObserver: NSObjectProtocol?
    /// The app in use: the last one in front other than MacRAMMap itself.
    private(set) var inUsePID: Int32?

    /// Latest app-grouped process list (for menu bar "Top apps").
    private(set) var latestGroups: [ProcessMemoryInfo] = []
    private(set) var lastIngest: Date?
    private(set) var suggestions: [QuitSuggestion] = []
    private(set) var leakSuspects: [LeakSuspect] = []
    private(set) var cpuHogs: [CPUHog] = []

    /// Ignore-list keys (see `historyKey`): never suggested or reported.
    /// Applied at once to the current results.
    var ignoredKeys: Set<String> = [] {
        didSet { if ignoredKeys != oldValue { applyIgnoreList() } }
    }
    /// App key of each leak suspect PID, kept only for the active suspects.
    private var leakKeyByPID: [Int32: String] = [:]

    init() {
        let now = Date()
        if let front = NSWorkspace.shared.frontmostApplication {
            lastActivation[front.processIdentifier] = now
            if front.processIdentifier != getpid() { inUsePID = front.processIdentifier }
        }
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard let pid = app?.processIdentifier else { return }
            MainActor.assumeIsolated {
                self?.lastActivation[pid] = Date()
                if pid != getpid() { self?.inUsePID = pid }
            }
        }
    }

    deinit {
        if let activationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(activationObserver)
        }
        mrm_rs_insights_free(store)
    }

    /// Release spare buffer capacity in the Rust store and prune stale activation records.
    func shrink() {
        mrm_rs_insights_shrink(store)
        if lastActivation.count > 64 {
            let cutoff = Date().addingTimeInterval(-3600)
            lastActivation = lastActivation.filter { $0.value >= cutoff }
        }
    }

    // MARK: - Hand-over (see BackgroundRelaunch)

    func handover() -> [String: Any] {
        let buffer = mrm_rs_insights_encode(store)
        defer { mrm_rs_free_bytes(buffer) }
        var state: [String: Any] = [
            "store": buffer.data.map { Data(bytes: $0, count: buffer.len) } ?? Data(),
            "lastActivation": Dictionary(uniqueKeysWithValues: lastActivation.map { (String($0.key), $0.value) }),
        ]
        if let inUsePID { state["inUsePID"] = Int(inUsePID) }
        return state
    }

    func resume(from state: [String: Any]) {
        if let saved = state["store"] as? Data {
            _ = saved.withUnsafeBytes { mrm_rs_insights_restore(store, $0.bindMemory(to: UInt8.self).baseAddress, $0.count) }
        }
        for (pid, date) in state["lastActivation"] as? [String: Date] ?? [:] {
            // Newer here: the app in front right now.
            if let pid = Int32(pid), lastActivation[pid] == nil { lastActivation[pid] = date }
        }
        if inUsePID == nil { inUsePID = (state["inUsePID"] as? Int).map { Int32(truncatingIfNeeded: $0) } }
    }

    // MARK: - Ingest

    /// Feed a fresh, ungrouped process list. `blockReason` says which groups
    /// must never be suggested (system / other users / MacRAMMap itself).
    func ingest(
        _ processes: [ProcessMemoryInfo],
        groups: [ProcessMemoryInfo],
        at now: Date = Date(),
        blockReason: (ProcessMemoryInfo) -> String?
    ) {
        lastIngest = now
        latestGroups = groups.sorted { $0.physicalFootprint > $1.physicalFootprint }

        let nowSecs = now.timeIntervalSinceReferenceDate
        recordProcessTelemetry(processes, at: nowSecs)
        recordGroupFootprints(groups, at: nowSecs)

        leakSuspects = detectLeaks(processes: processes)
        cpuHogs = detectCPUHogs(groups: groups)
        suggestions = buildSuggestions(
            groups: groups,
            now: now,
            blockReason: blockReason
        )
        applyIgnoreList()
    }

    /// Drops ignored apps from the current results.
    private func applyIgnoreList() {
        guard !ignoredKeys.isEmpty else { return }
        suggestions.removeAll { ignoredKeys.contains(Self.historyKey(for: $0.group)) }
        cpuHogs.removeAll { ignoredKeys.contains(Self.historyKey(for: $0.group)) }
        leakSuspects.removeAll { leakKeyByPID[$0.pid].map(ignoredKeys.contains) ?? false }
    }

    /// Forgets processes that were just quit or are restarting, so neither
    /// the views nor the alerts keep reporting them until the next walk.
    func forget(pids: Set<Int32>) {
        guard !pids.isEmpty else { return }
        leakSuspects.removeAll { pids.contains($0.pid) }
        suggestions.removeAll { pids.contains($0.group.pid) }
        cpuHogs.removeAll { pids.contains($0.group.pid) }
        for pid in pids { leakKeyByPID[pid] = nil }
        let arr = Array(pids)
        arr.withUnsafeBufferPointer { buf in
            mrm_rs_insights_forget(store, buf.baseAddress, buf.count)
        }
    }

    // MARK: - Recording into Compact Rust Store

    private func recordProcessTelemetry(_ processes: [ProcessMemoryInfo], at nowSecs: Double) {
        let count = processes.count
        guard count > 0 else { return }

        var nameArena: [UInt8] = []
        nameArena.reserveCapacity(count * 16 + 1)

        withUnsafeTemporaryAllocation(of: Int32.self, capacity: count) { pids in
            withUnsafeTemporaryAllocation(of: UInt64.self, capacity: count) { cpuNanos in
                withUnsafeTemporaryAllocation(of: UInt64.self, capacity: count) { footprints in
                    withUnsafeTemporaryAllocation(of: UInt32.self, capacity: count) { nameOffs in
                        withUnsafeTemporaryAllocation(of: UInt32.self, capacity: count) { nameLens in
                            for i in 0..<count {
                                let p = processes[i]
                                pids[i] = p.pid
                                cpuNanos[i] = p.cpuTimeNanos
                                footprints[i] = p.physicalFootprint
                                let off = nameArena.count
                                nameArena.append(contentsOf: p.name.utf8)
                                nameOffs[i] = UInt32(off)
                                nameLens[i] = UInt32(nameArena.count - off)
                            }
                            if nameArena.isEmpty { nameArena.append(0) }

                            mrm_rs_insights_record_cpu(store, nowSecs, pids.baseAddress, cpuNanos.baseAddress, count)
                            nameArena.withUnsafeBufferPointer { arenaBuf in
                                mrm_rs_insights_record_footprints(
                                    store,
                                    nowSecs,
                                    pids.baseAddress,
                                    footprints.baseAddress,
                                    arenaBuf.baseAddress,
                                    arenaBuf.count,
                                    nameOffs.baseAddress,
                                    nameLens.baseAddress,
                                    count
                                )
                            }
                        }
                    }
                }
            }
        }
    }

    private func recordGroupFootprints(_ groups: [ProcessMemoryInfo], at nowSecs: Double) {
        let count = groups.count
        guard count > 0 else { return }

        var keyArena: [UInt8] = []
        keyArena.reserveCapacity(count * 40 + 1)

        withUnsafeTemporaryAllocation(of: UInt32.self, capacity: count) { keyOffs in
            withUnsafeTemporaryAllocation(of: UInt32.self, capacity: count) { keyLens in
                withUnsafeTemporaryAllocation(of: UInt64.self, capacity: count) { footprints in
                    for i in 0..<count {
                        let g = groups[i]
                        let key = Self.historyKey(for: g)
                        let off = keyArena.count
                        keyArena.append(contentsOf: key.utf8)
                        keyOffs[i] = UInt32(off)
                        keyLens[i] = UInt32(keyArena.count - off)
                        footprints[i] = g.physicalFootprint
                    }
                    if keyArena.isEmpty { keyArena.append(0) }

                    keyArena.withUnsafeBufferPointer { arenaBuf in
                        mrm_rs_insights_record_group_footprints(
                            store,
                            nowSecs,
                            arenaBuf.baseAddress,
                            arenaBuf.count,
                            keyOffs.baseAddress,
                            keyLens.baseAddress,
                            footprints.baseAddress,
                            count
                        )
                    }
                }
            }
        }
    }

    // MARK: - CPU Hogs

    private func averageCPU(for group: ProcessMemoryInfo, minWindow: TimeInterval) -> Double? {
        var avg: Double = 0
        if group.isGroup {
            let ok = group.memberPIDs.withUnsafeBufferPointer { buf in
                mrm_rs_insights_avg_cpu_for_pids(store, buf.baseAddress, buf.count, minWindow, &avg)
            }
            return ok ? avg : nil
        } else {
            var pid = group.pid
            let ok = mrm_rs_insights_avg_cpu_for_pids(store, &pid, 1, minWindow, &avg)
            return ok ? avg : nil
        }
    }

    /// Apps whose average CPU over the kept window (1.5–3 min) is above the
    /// threshold and that are still busy now, busiest first.
    private func detectCPUHogs(groups: [ProcessMemoryInfo]) -> [CPUHog] {
        var window: Double = 0
        guard mrm_rs_insights_cpu_window(store, hogMinWindow, &window) else { return [] }
        let stored = UserDefaults.standard.double(forKey: Self.cpuHogThresholdKey)
        let threshold = stored > 0 ? stored : Self.defaultCPUHogThreshold
        let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier

        var hogs: [CPUHog] = []
        for group in groups {
            // Cheap first test: busy since the previous walk.
            guard group.cpuPercent >= threshold * 0.5 else { continue }
            guard let average = averageCPU(for: group, minWindow: hogMinWindow),
                  average >= threshold else { continue }
            hogs.append(CPUHog(group: group, cpuPercent: average, window: window,
                               isFrontmost: group.pid == frontPID))
        }
        return Array(hogs.sorted { $0.cpuPercent > $1.cpuPercent }.prefix(5))
    }

    // MARK: - Leak Detection & History Retrieval

    /// Same key as ProcessMemoryCollector.groupByApp groups by.
    nonisolated static func historyKey(for group: ProcessMemoryInfo) -> String {
        if let path = group.appBundlePath { return path }
        if let exe = group.executablePath { return "exe:" + exe }
        return "pid:\(group.pid)"
    }

    /// Footprint samples (one a minute, up to ~75 minutes) for a row of the
    /// Apps table: an app row while grouped by app, else the process.
    func footprintHistory(for row: ProcessMemoryInfo, grouped: Bool) -> [FootprintPoint] {
        let list: MrmFootprintPointList
        if grouped {
            let key = Self.historyKey(for: row)
            list = key.utf8.withContiguousStorageIfAvailable { buf in
                mrm_rs_insights_get_group_history(store, buf.baseAddress, buf.count)
            } ?? {
                let bytes = Array(key.utf8)
                return bytes.withUnsafeBufferPointer { buf in
                    mrm_rs_insights_get_group_history(store, buf.baseAddress, buf.count)
                }
            }()
        } else {
            list = mrm_rs_insights_get_pid_history(store, row.pid)
        }
        defer { mrm_rs_free_footprint_points(list) }

        let count = Int(list.count)
        guard count > 0, let ptr = list.points else { return [] }
        let raw = UnsafeBufferPointer(start: ptr, count: count)
        var points: [FootprintPoint] = []
        points.reserveCapacity(count)
        for i in 0..<count {
            points.append(FootprintPoint(
                time: Date(timeIntervalSinceReferenceDate: raw[i].time_ref_secs),
                bytes: raw[i].bytes
            ))
        }
        return points
    }

    private func detectLeaks(processes: [ProcessMemoryInfo]) -> [LeakSuspect] {
        let list = mrm_rs_insights_detect_leaks(
            store,
            leakMinSamples,
            leakMinSpan,
            leakMinGrowth,
            leakMinRatio,
            leakMonotonicFraction,
            0.95
        )
        defer { mrm_rs_free_leak_list(list) }

        let count = Int(list.count)
        guard count > 0, let ptr = list.records else {
            if !leakKeyByPID.isEmpty { leakKeyByPID.removeAll(keepingCapacity: false) }
            return []
        }

        let records = UnsafeBufferPointer(start: ptr, count: count)
        let arena = UnsafeBufferPointer(start: list.strings, count: Int(list.strings_len))
        var suspects: [LeakSuspect] = []
        suspects.reserveCapacity(count)
        var nextKeys: [Int32: String] = [:]
        nextKeys.reserveCapacity(count)

        for i in 0..<count {
            let r = records[i]
            let proc = processes.first { $0.pid == r.pid }
            if let proc {
                nextKeys[r.pid] = Self.historyKey(for: proc)
            }
            let start = Int(r.name_off)
            let end = start + Int(r.name_len)
            let name = r.name_len > 0
                ? String(decoding: UnsafeBufferPointer(rebasing: arena[start..<end]), as: UTF8.self)
                : (proc?.name ?? "PID \(r.pid)")
            suspects.append(LeakSuspect(
                pid: r.pid,
                name: name,
                appName: proc?.appName,
                startBytes: r.start_bytes,
                currentBytes: r.current_bytes,
                duration: r.duration_secs
            ))
        }
        leakKeyByPID = nextKeys
        return suspects
    }

    // MARK: - Quit Suggestions

    private func buildSuggestions(
        groups: [ProcessMemoryInfo],
        now: Date,
        blockReason: (ProcessMemoryInfo) -> String?
    ) -> [QuitSuggestion] {
        var window: Double = 0
        guard mrm_rs_insights_cpu_window(store, minCPUWindow, &window) else { return [] }
        let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier

        var result: [QuitSuggestion] = []
        for group in groups where group.physicalFootprint >= suggestionMinFootprint {
            guard group.pid != frontPID,
                  blockReason(group) == nil,
                  let app = NSRunningApplication(processIdentifier: group.pid),
                  app.activationPolicy == .regular
            else { continue }

            guard let cpu = averageCPU(for: group, minWindow: minCPUWindow),
                  cpu < suggestionMaxCPU else { continue }

            let reason: String
            if let used = lastActivation[group.pid] {
                let idle = now.timeIntervalSince(used)
                guard idle >= recentlyUsedWindow else { continue }
                reason = String(localized: "Không dùng \(Self.formatDuration(idle)) · CPU \(ByteFormatter.formatPercent(cpu))")
            } else if app.isHidden {
                reason = String(localized: "Đang ẩn · CPU \(ByteFormatter.formatPercent(cpu))")
            } else {
                reason = String(localized: "Chạy nền, không hoạt động · CPU \(ByteFormatter.formatPercent(cpu))")
            }

            result.append(QuitSuggestion(group: group, cpuPercent: cpu, reason: reason))
        }
        return Array(result.sorted { $0.group.physicalFootprint > $1.group.physicalFootprint }.prefix(5))
    }

    nonisolated static func formatDuration(_ seconds: TimeInterval) -> String {
        let minutes = Int(seconds / 60)
        if minutes < 60 { return String(localized: "\(max(minutes, 1)) phút") }
        let hours = minutes / 60
        let rem = minutes % 60
        return rem == 0 ? String(localized: "\(hours) giờ") : String(localized: "\(hours) giờ \(rem) phút")
    }
}
