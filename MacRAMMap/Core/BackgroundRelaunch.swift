//
//  BackgroundRelaunch.swift
//  MacRAMMap
//
//  Gives back the memory of a window that was closed. SwiftUI and AppKit keep
//  what they loaded for it until the process ends: about 80 MB, where the menu
//  bar icon and the alerts alone need about 20. So once the window has been
//  closed for a while, a fresh copy of the app without a window takes over:
//
//    1. the running copy starts the new one, telling it its PID
//    2. the new one asks for its place (SIGUSR1) and waits
//    3. the running one, if still idle, writes what it has learned to a file
//       (HandoverState) and quits, saving its history as always
//    4. only then does the new one start: never two icons, two owners of the
//       shortcut or two writers of the history file
//
//  If anything goes wrong, or the user opened something in the meantime, the
//  running copy stays and ends the new one. It alone decides, and only quits
//  with the new one still waiting, so there is always one left, however slow
//  the Mac is just then. macOS 15 and later: before, an app cannot start
//  without opening its window.
//

import AppKit

/// What the next copy needs to go on where this one stops: property list
/// values, by the name of the part they belong to.
typealias HandoverState = [String: [String: Any]]

enum BackgroundRelaunch {

    private static let argument = "--resume="

    /// The copy that started this one, to take over from.
    private static let previousPID = ProcessInfo.processInfo.arguments.dropFirst().lazy.compactMap(previousPID(from:)).first

    /// true in a copy that took over: it starts without the main window.
    static let isResumed = previousPID != nil

    static func previousPID(from argument: String) -> pid_t? {
        guard argument.hasPrefix(Self.argument), let pid = pid_t(argument.dropFirst(Self.argument.count)), pid > 1 else { return nil }
        return pid
    }

    // MARK: - The New Copy

    /// Call before anything else runs. Waits for the previous copy to quit.
    /// false: it keeps its place (or never offered it), so quit at once.
    static func takeOver(hidingDockIcon: Bool) -> Bool {
        signal(SIGUSR1, SIG_IGN)   // its default is to end the process
        guard let previousPID else { return true }
        let path = executablePath(of: getpid())
        guard path != nil, executablePath(of: previousPID) == path else { return false }
        if hidingDockIcon { hideDockIcon() }
        guard kill(previousPID, SIGUSR1) == 0 else { return false }
        /// Written when it makes room, right before it quits.
        var hasState: Bool { FileManager.default.fileExists(atPath: stateFile(from: previousPID).path) }
        var waited = 0
        // Not kill(pid, 0): that still finds a process that has ended, until
        // the one that started it collects it.
        while executablePath(of: previousPID) == path {
            // It ends this copy itself if it stays (see `stop`). 30 s: it
            // does not know about it, or is stuck.
            if waited >= 1_500, !hasState { return false }
            usleep(20_000)
            waited += 1
        }
        return hasState   // none: the user quit it
    }

    /// Starts without a Dock icon, as if Info.plist said so. The activation
    /// policy can only be set once the app is registered, and by then the
    /// Dock has made room for the icon. Comes before the previous copy is
    /// asked to quit: should this ever fail, that one is still there.
    private static func hideDockIcon() {
        guard let info = CFBundleGetInfoDictionary(CFBundleGetMainBundle()),
              let changeable = (info as NSDictionary) as? NSMutableDictionary else { return }
        changeable["LSUIElement"] = true
    }

    /// What the previous copy left, once. Empty in a normal launch.
    static func takeState() -> HandoverState {
        guard let previousPID else { return [:] }
        let file = stateFile(from: previousPID)
        defer { try? FileManager.default.removeItem(at: file) }
        return (try? Data(contentsOf: file)).flatMap(decode) ?? [:]
    }

    static func encode(_ state: HandoverState) -> Data? {
        try? PropertyListSerialization.data(fromPropertyList: state, format: .binary, options: 0)
    }

    static func decode(_ data: Data) -> HandoverState? {
        (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? HandoverState
    }

    // MARK: - The Running Copy

    @MainActor private static var request: DispatchSourceSignal?
    /// The copy waiting to take over, until it is known to have ended.
    @MainActor private static var copy: pid_t?
    /// false once a copy did not ask for its place: not tried again.
    @MainActor private static var isWorking = true

    /// Starts a copy that takes over from this one, unless `isIdle` is no
    /// longer true once it is ready.
    @MainActor
    static func start(isIdle: @escaping @MainActor () -> Bool, state: @escaping @MainActor () -> HandoverState) {
        guard request == nil, isWorking else { return }
        // Opened where it was downloaded, macOS runs the app from a temporary
        // volume, which goes away with the process it was made for.
        guard !Bundle.main.bundlePath.contains("/AppTranslocation/") else { return }

        let source = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
        source.setEventHandler {
            MainActor.assumeIsolated {
                makeRoom(isIdle: isIdle, state: state)
                stop()   // still here: it keeps its place
            }
        }
        source.resume()
        request = source
        copy = spawnCopy()
        guard copy != nil else { return stop() }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(10))
            guard request === source else { return }
            // It is stuck, or an older version was installed over this one,
            // which knows nothing of all this.
            isWorking = false
            stop()
        }
    }

    /// Quits, if nothing speaks against it.
    @MainActor
    private static func makeRoom(isIdle: @MainActor () -> Bool, state: @MainActor () -> HandoverState) {
        guard isIdle(), let data = encode(state()) else { return }
        let file = stateFile(from: getpid())
        guard FileManager.default.createFile(atPath: file.path, contents: data,
                                             attributes: [.posixPermissions: 0o600]) else { return }
        if isCopyWaiting() { NSApp.terminate(nil) }
        // Only gets here if the copy is gone, or something stopped the quit.
        try? FileManager.default.removeItem(at: file)
    }

    @MainActor
    private static func isCopyWaiting() -> Bool {
        var status: Int32 = 0
        if let copy, waitpid(copy, &status, WNOHANG) == 0 { return true }
        copy = nil   // collected: its PID can be given to another process
        return false
    }

    /// Ends the copy, if there still is one: never two of them.
    @MainActor
    private static func stop() {
        if isCopyWaiting(), let copy {
            var status: Int32 = 0
            kill(copy, SIGKILL)
            waitpid(copy, &status, 0)
        }
        copy = nil
        request?.cancel()
        request = nil
    }

    /// Runs this app's executable itself: opened through LaunchServices, the
    /// Dock would show a second icon bouncing until the first one is gone.
    private static func spawnCopy() -> pid_t? {
        guard let path = executablePath(of: getpid()) else { return nil }

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        // Its own session, so it outlives this process; none of its files.
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF))
        var signals = sigset_t()
        sigemptyset(&signals)
        sigaddset(&signals, SIGUSR1)
        posix_spawnattr_setsigdefault(&attributes, &signals)

        var files: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&files)
        defer { posix_spawn_file_actions_destroy(&files) }
        for descriptor in Int32(0)...2 {
            posix_spawn_file_actions_addopen(&files, descriptor, "/dev/null", O_RDWR, 0)
        }

        // The types are spelled out for Swift 6.2, which infers others here.
        let words: [String] = [path, argument + String(getpid())]
        let arguments: [UnsafeMutablePointer<CChar>?] = words.map { strdup($0) } + [nil]
        // Names this process as the job launchd started: not true for the copy.
        let environment: [UnsafeMutablePointer<CChar>?] = ProcessInfo.processInfo.environment
            .filter { !$0.key.hasPrefix("XPC_") }
            .map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { (arguments + environment).forEach { free($0) } }

        var pid: pid_t = 0
        return posix_spawn(&pid, path, &files, &attributes, arguments, environment) == 0 ? pid : nil
    }

    // MARK: - Helpers

    /// In the user's own temporary folder, which no other account can read.
    private static func stateFile(from pid: pid_t) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("MacRAMMap-\(pid).handover")
    }

    private static func executablePath(of pid: pid_t) -> String? {
        withUnsafeTemporaryAllocation(of: CChar.self, capacity: 4 * Int(MAXPATHLEN)) { buffer in
            guard proc_pidpath(pid, buffer.baseAddress, UInt32(buffer.count)) > 0, let start = buffer.baseAddress else { return nil }
            return String(cString: start)
        }
    }

    /// This app's memory as Activity Monitor shows it.
    static func ownFootprint() -> UInt64 {
        var info = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
        }
        return result == 0 ? info.ri_phys_footprint : 0
    }
}
