//
//  CleanPermission.swift
//  MacRAMMap
//
//  Cleaning RAM without typing a password every time.
//
//  macOS lets only root empty the file cache or tell apps that RAM is short.
//  The usual way in, a privileged helper, needs a Developer ID signature,
//  which MacRAMMap does not have. Instead the user can allow it once: a rule
//  for sudo lets this one account run the commands below without a password,
//  with exactly these arguments, and nothing else.
//
//    • one file per account, /etc/sudoers.d/macrammap-<uid>; /etc/sudoers
//      itself is never touched
//    • visudo checks the rule before it counts: a bad one would break sudo
//    • the rule covers its own removal, so taking it back needs no password
//

import Foundation

/// A program only root may run, with its fixed arguments. Nothing the user
/// typed ever gets in here.
struct RootCommand: Equatable, Sendable {
    let path: String
    var arguments: [String] = []

    /// Empties the file cache.
    static let purge = RootCommand(path: "/usr/sbin/purge")
    /// Tells every app for 2 seconds that RAM is short, so that it lets go of
    /// its caches. Takes no RAM itself.
    static let warnApps = RootCommand(path: "/usr/bin/memory_pressure", arguments: ["-S", "-l", "warn", "-s", "2"])
    static let pressApps = RootCommand(path: "/usr/bin/memory_pressure", arguments: ["-S", "-l", "critical", "-s", "2"])

    /// Everything a clean may run, and all that the permission covers.
    static let all = [purge, warnApps, pressApps]

    var line: String { ([path] + arguments).joined(separator: " ") }
}

struct CleanPermission: Sendable {

    static let system = CleanPermission()

    /// How a clean gets root rights.
    enum Access: Sendable {
        /// Allowed before: no password.
        case granted
        /// With a password, for this time.
        case passwordOnce
        /// With a password for the last time: saves the permission as well.
        case passwordAndRemember
    }

    // Other values only in the tests.
    var folder = "/private/etc/sudoers.d"
    var sudoers = "/private/etc/sudoers"
    var sudo = "/usr/bin/sudo"
    var osascript = "/usr/bin/osascript"
    var uid = getuid()

    // MARK: - The Rule

    private var ruleName: String { "macrammap-\(uid)" }
    var ruleFile: String { "\(folder)/\(ruleName)" }

    /// Only root can write there, so the file being there says it all.
    var isGranted: Bool { FileManager.default.fileExists(atPath: ruleFile) }

    private var removal: RootCommand { RootCommand(path: "/bin/rm", arguments: ["-f", ruleFile]) }

    var rule: String {
        // `""` means "only without arguments": none at all would allow any.
        let commands = (RootCommand.all + [removal]).map { $0.arguments.isEmpty ? "\($0.path) \"\"" : $0.line }
        return "#\(uid) ALL=(root) NOPASSWD: " + commands.joined(separator: ", ")
    }

    /// For root's shell. Writes the rule under a name sudo skips (one with a
    /// dot), has it checked, puts it in place, then makes sure that sudo reads
    /// that folder at all. If any of it fails, nothing is left behind.
    var installScript: String {
        let note = "# MacRAMMap: lets this account clean RAM without a password. Safe to delete."
        return [
            "f=\(ruleFile); t=$(/usr/bin/mktemp \"$f.XXXXXX\")",
            "/usr/bin/printf '%s\\n' '\(note)' '\(rule)' > \"$t\"",
            "/bin/chmod 0440 \"$t\"",
            "/usr/sbin/visudo -cqf \"$t\"",
            "/bin/mv -f \"$t\" \"$f\"",
            "/usr/sbin/visudo -cf \(sudoers) 2>&1 | /usr/bin/grep -qF '/\(ruleName):'",
        ].joined(separator: " && ") + " || /bin/rm -f \"$t\" \"$f\""
    }

    // MARK: - Changing It

    /// Asks for an administrator's password.
    func grant() throws {
        try runWithPassword(installScript, prompt: Self.rememberPrompt)
        guard isGranted else { throw MemoryCleanError.permissionNotSaved }
    }

    func revoke() throws {
        guard isGranted else { return }
        do {
            try runGranted([removal])
        } catch is Refused {
            try runWithPassword(removal.line, prompt: String(localized: "Nhập mật khẩu để xoá quyền dọn RAM không cần mật khẩu của MacRAMMap."))
        }
    }

    // MARK: - Running

    /// Runs the commands one after the other. Like a shell, it reports how
    /// the last one ended.
    func run(_ commands: [RootCommand], access: Access) throws {
        let script = "{ " + commands.map(\.line).joined(separator: "; ") + "; } >/dev/null"
        switch access {
        case .granted:
            do {
                try runGranted(commands)
            } catch is Refused {
                // Another version wrote the rule, or someone changed it. The
                // user has said yes to this before: ask once and renew it.
                try runWithPassword(installScript + "; " + script, prompt: Self.rememberPrompt)
            }
        case .passwordOnce:
            try runWithPassword(script, prompt: String(localized: "MacRAMMap cần quyền quản trị để dọn RAM."))
        case .passwordAndRemember:
            try runWithPassword(installScript + "; " + script, prompt: Self.rememberPrompt)
        }
    }

    private static var rememberPrompt: String {
        String(localized: "Nhập mật khẩu lần này để từ nay MacRAMMap dọn RAM mà không hỏi lại.")
    }

    /// sudo does not let this account run the command without a password.
    private struct Refused: Error {}

    private func runGranted(_ commands: [RootCommand]) throws {
        var failure: MemoryCleanError?
        for command in commands {
            failure = nil
            do {
                // -n: fail at once where sudo would ask for a password.
                try Self.launch(sudo, ["-n", command.path] + command.arguments)
            } catch MemoryCleanError.executionFailed(let status, let message) {
                if message.hasPrefix("sudo:") { throw Refused() }
                failure = .executionFailed(status, message)
            }
        }
        if let failure { throw failure }
    }

    /// macOS's own password dialog. osascript is a separate process: loading
    /// AppleScript into this one would cost memory for good.
    private func runWithPassword(_ script: String, prompt: String) throws {
        do {
            try Self.launch(osascript, [
                "-e", "on run argv",
                "-e", "do shell script (item 1 of argv) with prompt (item 2 of argv) with administrator privileges",
                "-e", "end run",
                script, prompt,
            ])
        } catch MemoryCleanError.executionFailed(_, let message) where message.contains("(-128)") {
            throw MemoryCleanError.cancelledByUser
        }
    }

    private static func launch(_ executable: String, _ arguments: [String]) throws {
        try autoreleasepool {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            let errors = Pipe()
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            process.standardError = errors
            try process.run()
            // Read first: a full pipe would keep the process from ending.
            let output = errors.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else {
                let message = String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                throw MemoryCleanError.executionFailed(process.terminationStatus, message)
            }
        }
    }
}
