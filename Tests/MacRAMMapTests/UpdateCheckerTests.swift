//
//  UpdateCheckerTests.swift
//  MacRAMMapTests
//
//  Version comparison, reading GitHub's answer, and when to ask.
//

import Foundation
import Testing
@testable import MacRAMMapCore

@Suite("AppVersion")
struct AppVersionTests {
    @Test(arguments: [
        ("1.2.0", "1.3.0"), ("1.9.0", "1.10.0"), ("1.3", "1.3.1"), ("v1.2.9", "1.3"),
        ("1.3.0-beta", "1.3.0"), ("1.3.0-beta.2", "1.3.0-beta.10"), ("1.3.0-1", "1.3.0-alpha"),
        ("1.3.0-beta", "1.3.0-beta.1"), ("1.3.0", "2.0.0-rc.1"), ("1.3.0", "1.3.0.1"),
    ])
    func olderComesFirst(older: String, newer: String) throws {
        let a = try #require(AppVersion(older)), b = try #require(AppVersion(newer))
        #expect(a < b)
        #expect(!(b < a))
        #expect(a != b)
    }

    @Test(arguments: [("1.3", "1.3.0"), ("v1.3.0", "1.3.0"), ("1.3.0+build.4", "1.3.0")])
    func equalVersions(a: String, b: String) {
        #expect(AppVersion(a) == AppVersion(b))
    }

    @Test(arguments: ["", "v", "latest", "1..2", "1.x", "1.2.3.4.5", "-1", "1.-2"])
    func nonsenseIsRejected(text: String) {
        #expect(AppVersion(text) == nil)
    }
}

private func releaseJSON(tag: String = "v1.4.0", page: String = "https://github.com/DevK4z/MacRAMMap/releases/tag/v1.4.0",
                         download: String = "https://github.com/DevK4z/MacRAMMap/releases/download/v1.4.0") -> Data {
    Data("""
    {"tag_name": "\(tag)", "html_url": "\(page)", "body": "## Mới\\n- Một\\n- Hai", "draft": false,
     "assets": [
       {"name": "SHA256SUMS.txt", "browser_download_url": "\(download)/SHA256SUMS.txt"},
       {"name": "macrammap-cli-1.4.0-universal.zip", "browser_download_url": "\(download)/macrammap-cli-1.4.0-universal.zip"},
       {"name": "MacRAMMap-1.4.0-universal.zip", "browser_download_url": "\(download)/MacRAMMap-1.4.0-universal.zip"},
       {"name": "MacRAMMap-1.4.0-universal.dmg", "browser_download_url": "\(download)/MacRAMMap-1.4.0-universal.dmg"}
     ]}
    """.utf8)
}

@Suite("UpdateChecker")
struct UpdateCheckerTests {
    @Test func readsARelease() throws {
        let release = try UpdateChecker.parse(releaseJSON())
        #expect(release.version == "1.4.0")
        #expect(release.dmgURL?.lastPathComponent == "MacRAMMap-1.4.0-universal.dmg")
        #expect(release.zipURL?.lastPathComponent == "MacRAMMap-1.4.0-universal.zip")   // not the CLI's
        #expect(release.isNewer(than: "1.3.0"))
        #expect(!release.isNewer(than: "1.4.0"))
        #expect(!release.isNewer(than: "1.5.0"))
        #expect(!release.isNewer(than: "?"))
    }

    @Test func linksElsewhereAreNotOffered() throws {
        let release = try UpdateChecker.parse(releaseJSON(download: "https://example.com/DevK4z/MacRAMMap"))
        #expect(release.dmgURL == nil && release.zipURL == nil)
        #expect(throws: UpdateError.badResponse) {
            try UpdateChecker.parse(releaseJSON(page: "http://github.com/DevK4z/MacRAMMap/releases"))
        }
        for bad in ["https://github.com.evil.io/DevK4z/MacRAMMap/x", "https://github.com/Other/MacRAMMap/x",
                    "https://user@github.com/DevK4z/MacRAMMap/x", "file:///DevK4z/MacRAMMap/x",
                    "https://github.com/DevK4z/MacRAMMap/../../Other/x"] {
            #expect(UpdateChecker.trustedURL(bad) == nil, "\(bad)")
        }
    }

    @Test func httpStatuses() throws {
        #expect(try UpdateChecker.interpret(status: 200, body: releaseJSON())?.version == "1.4.0")
        #expect(try UpdateChecker.interpret(status: 404, body: Data()) == nil)
        #expect(throws: UpdateError.rateLimited) { try UpdateChecker.interpret(status: 403, body: Data()) }
        #expect(throws: UpdateError.server(500)) { try UpdateChecker.interpret(status: 500, body: Data()) }
        #expect(throws: UpdateError.badResponse) { try UpdateChecker.interpret(status: 200, body: Data("<html>".utf8)) }

        let (status, body) = try UpdateChecker.splitStatus(Data("{\n}\n200".utf8))
        #expect(status == 200)
        #expect(body == Data("{\n}".utf8))
        #expect(throws: UpdateError.badResponse) { try UpdateChecker.splitStatus(Data("200".utf8)) }
    }

    @Test func notesAreSplitIntoLines() {
        let lines = ReleaseNoteLine.parse("## Mới\r\n\r\n- Một\n* Hai\n---\nBa")
        #expect(lines == [.init(kind: .heading, text: "Mới"), .init(kind: .bullet, text: "Một"),
                          .init(kind: .bullet, text: "Hai"), .init(kind: .text, text: "Ba")])
    }
}

@Suite("UpdateController")
@MainActor
struct UpdateControllerTests {
    private let defaults = MemoryDefaults()

    private func controller(_ current: String = "1.3.0", answer: Result<ReleaseInfo?, UpdateError>? = nil) -> UpdateController {
        let result = answer ?? Result { try UpdateChecker.parse(releaseJSON()) }.mapError { _ in .badResponse }
        return UpdateController(currentVersion: current, defaults: defaults) { try result.get() }
    }

    @Test func automaticCheckIsOffThenOnceADay() async {
        let updates = controller()
        let now = Date()
        #expect(!updates.isDue(at: now))

        defaults.set(true, forKey: UpdateController.automaticKey)
        let enabled = controller()
        #expect(enabled.isDue(at: now))
        await enabled.checkNow()
        #expect(!enabled.isDue(at: Date().addingTimeInterval(23 * 3600)))
        #expect(enabled.isDue(at: Date().addingTimeInterval(25 * 3600)))
        // The time is remembered across launches.
        #expect(!controller().isDue(at: Date().addingTimeInterval(60)))
    }

    @Test func aNewReleaseIsAnnouncedAndRemembered() async {
        let updates = controller()
        await updates.checkNow()
        #expect(updates.announced?.version == "1.4.0")
        #expect(updates.isSheetShown)
        #expect(controller().announced?.version == "1.4.0")
        #expect(controller("1.4.0").announced == nil)      // installed since
    }

    @Test func skippingAndPostponing() async {
        let updates = controller()
        await updates.checkNow()
        updates.postpone()
        #expect(updates.announced == nil && !updates.isSheetShown)
        #expect(controller().announced != nil)              // until the next launch
        updates.skip()
        #expect(controller().announced == nil)              // for good
        await updates.checkNow()                             // unless asked again
        #expect(updates.announced != nil)
    }

    @Test func nothingNewAndErrors() async {
        let same = controller("1.4.0")
        await same.checkNow()
        #expect(same.status == .upToDate && same.announced == nil && !same.isSheetShown)
        let none = controller(answer: .success(nil))
        await none.checkNow()
        #expect(none.status == .upToDate)
        let offline = controller(answer: .failure(.offline))
        await offline.checkNow()
        #expect(offline.status == .failed(UpdateError.offline.localizedDescription))
        #expect(offline.lastCheck != nil)
    }
}
