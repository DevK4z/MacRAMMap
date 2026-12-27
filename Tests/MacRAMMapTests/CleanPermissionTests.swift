//
//  CleanPermissionTests.swift
//  MacRAMMapTests
//
//  Cleaning RAM without a password: what the rule for sudo allows, how it is
//  written and removed, and when a password is asked for after all. Works in
//  a temporary folder with stand-ins for sudo and osascript; visudo is real.
//

import Foundation
import Testing
@testable import MacRAMMapCore

/// A folder like /etc/sudoers.d with a sudoers file next to it.
private final class Sandbox {
    let root: URL
    var permission: CleanPermission

    init(readsFolder: Bool = true) throws {
        root = FileManager.default.temporaryDirectory.appending(path: "macrammap-sudo-\(UUID().uuidString)")
        let folder = root.appending(path: "sudoers.d")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let main = root.appending(path: "sudoers")
        try ("root ALL=(ALL) ALL\n" + (readsFolder ? "#includedir \(folder.path)\n" : "")).write(to: main, atomically: true, encoding: .utf8)
        permission = CleanPermission(
            folder: folder.path, sudoers: main.path,
            sudo: root.appending(path: "sudo").path, osascript: root.appending(path: "osascript").path, uid: 501
        )
        try standIn("sudo", "exit 0")
        try standIn("osascript", "exit 0")
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    /// A shell script that notes how it was called, then runs `body`.
    func standIn(_ name: String, _ body: String) throws {
        let file = root.appending(path: name)
        try "#!/bin/sh\nprintf '%s\\n' \"$*\" >> '\(file.path).log'\n\(body)\n".write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
    }

    func calls(of name: String) -> [String] {
        let log = try? String(contentsOf: root.appending(path: "\(name).log"), encoding: .utf8)
        return log?.split(separator: "\n").map(String.init) ?? []
    }

    var files: [String] { (try? FileManager.default.contentsOfDirectory(atPath: permission.folder)) ?? [] }

    func shell(_ script: String) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
    }
}

@Suite("CleanPermission")
struct CleanPermissionTests {

    // MARK: The Rule

    /// Word for word: whatever this line allows, any program of the user can
    /// do without a password.
    @Test func theRuleAllowsOnlyTheseCommands() {
        #expect(CleanPermission(uid: 501).rule == """
            #501 ALL=(root) NOPASSWD: /usr/sbin/purge "", \
            /usr/bin/memory_pressure -S -l warn -s 2, \
            /usr/bin/memory_pressure -S -l critical -s 2, \
            /bin/rm -f /private/etc/sudoers.d/macrammap-501
            """)
    }

    @Test func everyCleanIsCovered() {
        for action in MemoryCleanAction.allCases {
            #expect(!action.commands.isEmpty)
            #expect(action.commands.allSatisfy(RootCommand.all.contains))
        }
        #expect(MemoryCleanAction.allCases.filter { !$0.simulatesPressure } == [.purgeFileCache])
    }

    @Test func eachAccountHasItsOwnFile() {
        #expect(CleanPermission(uid: 501).ruleFile == "/private/etc/sudoers.d/macrammap-501")
        #expect(CleanPermission(uid: 502).ruleFile != CleanPermission(uid: 501).ruleFile)
        // sudo skips names with a dot or a ~ at the end.
        #expect(!CleanPermission(uid: 501).ruleFile.hasSuffix("~"))
        #expect(!CleanPermission(uid: 501).ruleFile.split(separator: "/").last!.contains("."))
    }

    // MARK: Writing It

    @Test func installingLeavesOneReadOnlyFile() throws {
        let box = try Sandbox()
        #expect(!box.permission.isGranted)
        try box.shell(box.permission.installScript)
        #expect(box.permission.isGranted)
        #expect(box.files == ["macrammap-501"])
        let lines = try String(contentsOfFile: box.permission.ruleFile, encoding: .utf8).split(separator: "\n")
        #expect(lines.count == 2)
        #expect(lines.last.map(String.init) == box.permission.rule)
        let mode = try FileManager.default.attributesOfItem(atPath: box.permission.ruleFile)[.posixPermissions] as? Int
        #expect(mode == 0o440)

        // Again, as after an update of the app: still one file.
        try box.shell(box.permission.installScript)
        #expect(box.files == ["macrammap-501"])
    }

    @Test func aRuleWithAMistakeIsNotInstalled() throws {
        let box = try Sandbox()
        try box.shell(box.permission.installScript.replacingOccurrences(of: "NOPASSWD:", with: "NOPASSWD"))
        #expect(box.files.isEmpty)
    }

    @Test func nothingIsLeftWhereSudoDoesNotReadTheFolder() throws {
        let box = try Sandbox(readsFolder: false)
        try box.shell(box.permission.installScript)
        #expect(box.files.isEmpty)
        #expect(!box.permission.isGranted)
    }

    @Test func savingThePermissionReportsWhetherItWorked() throws {
        let box = try Sandbox()
        // The password dialog, then root's shell.
        try box.standIn("osascript", "shift 6; /bin/sh -c \"$1\"")
        try box.permission.grant()
        #expect(box.permission.isGranted)

        let other = try Sandbox(readsFolder: false)
        try other.standIn("osascript", "shift 6; /bin/sh -c \"$1\"")
        #expect(throws: MemoryCleanError.permissionNotSaved) { try other.permission.grant() }
    }

    // MARK: Cleaning

    @Test func onceAllowedNoPasswordIsAsked() throws {
        let box = try Sandbox()
        try box.permission.run(MemoryCleanAction.cleanAll.commands, access: .granted)
        #expect(box.calls(of: "sudo") == ["-n /usr/bin/memory_pressure -S -l warn -s 2", "-n /usr/sbin/purge"])
        #expect(box.calls(of: "osascript").isEmpty)
    }

    @Test func anOutdatedRuleIsRenewedWithOnePassword() throws {
        let box = try Sandbox()
        try box.standIn("sudo", "echo 'sudo: a password is required' >&2; exit 1")
        try box.permission.run(MemoryCleanAction.cleanAll.commands, access: .granted)
        #expect(box.calls(of: "sudo").count == 1)              // refused at once, not tried for each command
        let asked = box.calls(of: "osascript")
        #expect(asked.count == 1)
        #expect(asked.first?.contains(box.permission.installScript) == true)
        #expect(asked.first?.contains("{ /usr/bin/memory_pressure -S -l warn -s 2; /usr/sbin/purge; } >/dev/null") == true)
    }

    @Test func askingEachTimeSavesNothing() throws {
        let box = try Sandbox()
        try box.permission.run([.purge], access: .passwordOnce)
        #expect(box.calls(of: "sudo").isEmpty)
        #expect(box.calls(of: "osascript").count == 1)
        #expect(box.calls(of: "osascript").first?.contains("sudoers") == false)
    }

    @Test func cancellingThePasswordIsNotAnError() throws {
        let box = try Sandbox()
        try box.standIn("osascript", "echo '31:98: execution error: Người dùng đã huỷ. (-128)' >&2; exit 1")
        #expect(throws: MemoryCleanError.cancelledByUser) {
            try box.permission.run([.purge], access: .passwordAndRemember)
        }
        #expect(throws: MemoryCleanError.cancelledByUser) { try box.permission.grant() }
    }

    @Test func theLastCommandDecidesHowItWent() throws {
        let box = try Sandbox()
        // Apps were not told, the cache was emptied: that is a clean.
        try box.standIn("sudo", "case \"$2\" in *memory_pressure) echo 'no such level' >&2; exit 3;; esac")
        try box.permission.run(MemoryCleanAction.cleanAll.commands, access: .granted)
        // The command itself failed: no reason to ask for a password.
        try box.standIn("sudo", "echo 'Unable to purge disk buffers' >&2; exit 1")
        #expect(throws: MemoryCleanError.executionFailed(1, "Unable to purge disk buffers")) {
            try box.permission.run(MemoryCleanAction.cleanAll.commands, access: .granted)
        }
        #expect(box.calls(of: "osascript").isEmpty)
    }

    // MARK: Taking It Back

    @Test func takingItBackNeedsNoPassword() throws {
        let box = try Sandbox()
        try box.shell(box.permission.installScript)
        try box.standIn("sudo", "shift; exec \"$@\"")
        try box.permission.revoke()
        #expect(box.files.isEmpty)
        #expect(box.calls(of: "sudo") == ["-n /bin/rm -f \(box.permission.ruleFile)"])
        #expect(box.calls(of: "osascript").isEmpty)
        try box.permission.revoke()                            // nothing to do, nothing asked
        #expect(box.calls(of: "sudo").count == 1)
    }

    @Test func anOutdatedRuleCanStillBeRemoved() throws {
        let box = try Sandbox()
        try box.shell(box.permission.installScript)
        try box.standIn("sudo", "echo 'sudo: a password is required' >&2; exit 1")
        try box.standIn("osascript", "shift 6; /bin/sh -c \"$1\"")
        try box.permission.revoke()
        #expect(box.files.isEmpty)
        #expect(box.calls(of: "osascript").count == 1)
    }
}
