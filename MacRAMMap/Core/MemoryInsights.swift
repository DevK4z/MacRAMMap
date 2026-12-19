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
//  Fed by MemoryMonitorViewModel (UI refreshes + the lightweight background
//  monitor). All state lives on the main actor; ingest work is O(processes).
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

    private let leakSampleSpacing: TimeInterval = 50              // one footprint sample / ~min
    private let leakMaxSamples = 90                               // ≈ 1.5 h of history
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
    private struct FootprintSample { let time: Date; let bytes: UInt64 }
    private struct FootprintHistory { var name: String; var samples: [FootprintSample] }
    private struct CPUSnapshot { let time: Date; let cpuByPID: [Int32: UInt64] }

    private var footprintHistory: [Int32: FootprintHistory] = [:]
    /// The same samples for app rows (as grouped in "Theo ứng dụng"), keyed
    /// by app rather than PID so the line goes on across a restart.
    private struct GroupHistory { var samples: [FootprintSample]; var lastSeen: Date }
    private var groupHistory: [String: GroupHistory] = [:]
    private var cpuSnapshots: [CPUSnapshot] = []
    private var lastActivation: [Int32: Date] = [:]
    private var activationObserver: NSObjectProtocol?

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
    /// Each process's app key at the last walk, to match leaks (found per
    /// process, often in a helper) against the ignore list.
    private var keyByPID: [Int32: String] = [:]

    init() {
        let now = Date()
        if let front = NSWorkspace.shared.frontmostApplication {
            lastActivation[front.processIdentifier] = now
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
            }
        }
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

        recordCPU(processes, at: now)
        recordFootprints(processes, at: now)
        recordGroupFootprints(groups, at: now)

        var keys = [Int32: String](minimumCapacity: processes.count)
        for proc in processes { keys[proc.pid] = Self.historyKey(for: proc) }
        keyByPID = keys

        let cpuPercentByPID = averageCPUPercent(now: now)
        leakSuspects = detectLeaks(processes: processes)
        cpuHogs = detectCPUHogs(groups: groups)
        suggestions = buildSuggestions(
            groups: groups,
            cpuPercentByPID: cpuPercentByPID,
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
        leakSuspects.removeAll { keyByPID[$0.pid].map(ignoredKeys.contains) ?? false }
    }

    /// Forgets processes that were just quit or are restarting, so neither
    /// the views nor the alerts keep reporting them until the next walk.
    func forget(pids: Set<Int32>) {
        guard !pids.isEmpty else { return }
        leakSuspects.removeAll { pids.contains($0.pid) }
        suggestions.removeAll { pids.contains($0.group.pid) }
        cpuHogs.removeAll { pids.contains($0.group.pid) }
        for pid in pids { footprintHistory[pid] = nil }
    }

    // MARK: - CPU

    private func recordCPU(_ processes: [ProcessMemoryInfo], at now: Date) {
        if let last = cpuSnapshots.last, now.timeIntervalSince(last.time) < 4 { return }
        var map: [Int32: UInt64] = [:]
        map.reserveCapacity(processes.count)
        for proc in processes { map[proc.pid] = proc.cpuTimeNanos }
        cpuSnapshots.append(CPUSnapshot(time: now, cpuByPID: map))
        // Keep ~3 minutes of CPU snapshots.
        cpuSnapshots.removeAll { now.timeIntervalSince($0.time) > 180 }
    }

    /// CPU % per PID averaged from the oldest kept snapshot to the newest.
    /// Returns nil when there is not yet enough history.
    private func averageCPUPercent(now: Date) -> [Int32: Double]? {
        guard let oldest = cpuSnapshots.first, let newest = cpuSnapshots.last,
              newest.time.timeIntervalSince(oldest.time) >= minCPUWindow else { return nil }
        let elapsedNs = newest.time.timeIntervalSince(oldest.time) * 1_000_000_000
        var result: [Int32: Double] = [:]
        for (pid, cpuNow) in newest.cpuByPID {
            guard let cpuThen = oldest.cpuByPID[pid], cpuNow >= cpuThen else { continue }
            result[pid] = Double(cpuNow - cpuThen) / elapsedNs * 100
        }
        return result
    }

    /// Apps whose average CPU over the kept window (1.5–3 min) is above the
    /// threshold and that are still busy now, busiest first.
    private func detectCPUHogs(groups: [ProcessMemoryInfo]) -> [CPUHog] {
        guard let oldest = cpuSnapshots.first, let newest = cpuSnapshots.last else { return [] }
        let window = newest.time.timeIntervalSince(oldest.time)
        guard window >= hogMinWindow else { return [] }
        let stored = UserDefaults.standard.double(forKey: Self.cpuHogThresholdKey)
        let threshold = stored > 0 ? stored : Self.defaultCPUHogThreshold
        let elapsedNs = window * 1_000_000_000
        let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier

        var hogs: [CPUHog] = []
        for group in groups {
            // Cheap first test: busy since the previous walk.
            guard group.cpuPercent >= threshold * 0.5 else { continue }
            let members = group.isGroup ? group.memberPIDs : [group.pid]
            var used: UInt64 = 0
            for pid in members {
                if let now = newest.cpuByPID[pid], let then = oldest.cpuByPID[pid], now >= then {
                    used += now - then
                }
            }
            let average = Double(used) / elapsedNs * 100
            guard average >= threshold else { continue }
            hogs.append(CPUHog(group: group, cpuPercent: average, window: window,
                               isFrontmost: group.pid == frontPID))
        }
        return Array(hogs.sorted { $0.cpuPercent > $1.cpuPercent }.prefix(5))
    }

    // MARK: - Leak Detection

    private func recordFootprints(_ processes: [ProcessMemoryInfo], at now: Date) {
        var alive = Set<Int32>()
        for proc in processes {
            alive.insert(proc.pid)
            var history = footprintHistory[proc.pid] ?? FootprintHistory(name: proc.name, samples: [])
            if history.name != proc.name {
                // PID was reused by a different program — start over.
                history = FootprintHistory(name: proc.name, samples: [])
            }
            if let last = history.samples.last, now.timeIntervalSince(last.time) < leakSampleSpacing {
                footprintHistory[proc.pid] = history
                continue
            }
            history.samples.append(FootprintSample(time: now, bytes: proc.physicalFootprint))
            if history.samples.count > leakMaxSamples {
                history.samples.removeFirst(history.samples.count - leakMaxSamples)
            }
            footprintHistory[proc.pid] = history
        }
        footprintHistory = footprintHistory.filter { alive.contains($0.key) }
    }

    /// Same key as ProcessMemoryCollector.groupByApp groups by.
    nonisolated static func historyKey(for group: ProcessMemoryInfo) -> String {
        if let path = group.appBundlePath { return path }
        if let exe = group.executablePath { return "exe:" + exe }
        return "pid:\(group.pid)"
    }

    private func recordGroupFootprints(_ groups: [ProcessMemoryInfo], at now: Date) {
        for group in groups {
            let key = Self.historyKey(for: group)
            var history = groupHistory[key] ?? GroupHistory(samples: [], lastSeen: now)
            history.lastSeen = now
            if history.samples.last.map({ now.timeIntervalSince($0.time) >= leakSampleSpacing }) ?? true {
                history.samples.append(FootprintSample(time: now, bytes: group.physicalFootprint))
                if history.samples.count > leakMaxSamples {
                    history.samples.removeFirst(history.samples.count - leakMaxSamples)
                }
            }
            groupHistory[key] = history
        }
        // Forget apps gone for 10 minutes. A restart takes seconds, so the
        // restarted app keeps its line (and shows the drop).
        if groupHistory.count > groups.count {
            groupHistory = groupHistory.filter { now.timeIntervalSince($0.value.lastSeen) < 600 }
        }
    }

    /// Footprint samples (one a minute, up to ~75 minutes) for a row of the
    /// Apps table: an app row while grouped by app, else the process.
    func footprintHistory(for row: ProcessMemoryInfo, grouped: Bool) -> [FootprintPoint] {
        let samples = grouped
            ? groupHistory[Self.historyKey(for: row)]?.samples
            : footprintHistory[row.pid]?.samples
        return (samples ?? []).map { FootprintPoint(time: $0.time, bytes: $0.bytes) }
    }

    private func detectLeaks(processes: [ProcessMemoryInfo]) -> [LeakSuspect] {
        let byPID = Dictionary(processes.map { ($0.pid, $0) }, uniquingKeysWith: { a, _ in a })
        var suspects: [LeakSuspect] = []

        for (pid, history) in footprintHistory {
            let samples = history.samples
            guard samples.count >= leakMinSamples,
                  let first = samples.first, let last = samples.last
            else { continue }

            let isLeak = withUnsafeTemporaryAllocation(of: Double.self, capacity: samples.count) { times in
                withUnsafeTemporaryAllocation(of: UInt64.self, capacity: samples.count) { bytes in
                    for i in samples.indices {
                        times[i] = samples[i].time.timeIntervalSinceReferenceDate
                        bytes[i] = samples[i].bytes
                    }
                    return mrm_rs_detect_leak(
                        times.baseAddress,
                        bytes.baseAddress,
                        samples.count,
                        leakMinSamples,
                        leakMinSpan,
                        leakMinGrowth,
                        leakMinRatio,
                        leakMonotonicFraction,
                        0.95
                    )
                }
            }
            guard isLeak else { continue }

            suspects.append(LeakSuspect(
                pid: pid,
                name: history.name,
                appName: byPID[pid]?.appName,
                startBytes: first.bytes,
                currentBytes: last.bytes,
                duration: last.time.timeIntervalSince(first.time)
            ))
        }
        return suspects.sorted { $0.growthBytes > $1.growthBytes }
    }

    // MARK: - Quit Suggestions

    private func buildSuggestions(
        groups: [ProcessMemoryInfo],
        cpuPercentByPID: [Int32: Double]?,
        now: Date,
        blockReason: (ProcessMemoryInfo) -> String?
    ) -> [QuitSuggestion] {
        guard let cpuPercentByPID else { return [] }
        let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier

        var result: [QuitSuggestion] = []
        for group in groups where group.physicalFootprint >= suggestionMinFootprint {
            guard group.pid != frontPID,
                  blockReason(group) == nil,
                  let app = NSRunningApplication(processIdentifier: group.pid),
                  app.activationPolicy == .regular
            else { continue }

            let members = group.isGroup ? group.memberPIDs : [group.pid]
            let cpu = members.reduce(0.0) { $0 + (cpuPercentByPID[$1] ?? 0) }
            guard cpu < suggestionMaxCPU else { continue }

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
