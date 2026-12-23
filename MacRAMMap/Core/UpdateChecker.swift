//
//  UpdateChecker.swift
//  MacRAMMap
//
//  Asks GitHub for the latest release and compares it with this version.
//  The request runs in /usr/bin/curl: URLSession would load CFNetwork's
//  machinery into this process and keep several MB of it for good.
//

import Foundation

// MARK: - Version

/// Semantic version: 1.3.0, v1.3, 1.4.0-beta.2 (build metadata is ignored).
struct AppVersion: Comparable, Sendable, CustomStringConvertible {
    let numbers: [Int]
    let prerelease: [String]

    init?(_ string: String) {
        var s = Substring(string.trimmingCharacters(in: .whitespaces))
        if s.first == "v" || s.first == "V" { s = s.dropFirst() }
        s = s.prefix { $0 != "+" }
        let parts = s.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        let core = parts[0].split(separator: ".", omittingEmptySubsequences: false)
        let numbers = core.compactMap { part in
            part.allSatisfy { ("0"..."9").contains($0) } ? Int(part) : nil
        }
        guard (1...4).contains(core.count), numbers.count == core.count else { return nil }
        self.numbers = numbers + Array(repeating: 0, count: max(0, 3 - numbers.count))
        prerelease = parts.count > 1 ? parts[1].split(separator: ".").map(String.init) : []
    }

    var description: String {
        numbers.map(String.init).joined(separator: ".")
            + (prerelease.isEmpty ? "" : "-" + prerelease.joined(separator: "."))
    }

    static func == (a: AppVersion, b: AppVersion) -> Bool { !(a < b) && !(b < a) }

    static func < (a: AppVersion, b: AppVersion) -> Bool {
        for i in 0..<max(a.numbers.count, b.numbers.count) {
            let x = i < a.numbers.count ? a.numbers[i] : 0
            let y = i < b.numbers.count ? b.numbers[i] : 0
            if x != y { return x < y }
        }
        // 1.3.0-beta comes before 1.3.0.
        if a.prerelease.isEmpty || b.prerelease.isEmpty { return !a.prerelease.isEmpty && b.prerelease.isEmpty }
        for (x, y) in zip(a.prerelease, b.prerelease) where x != y {
            switch (Int(x), Int(y)) {
            case let (m?, n?): return m < n
            case (_?, nil):    return true      // numbers before words
            case (nil, _?):    return false
            default:           return x < y
            }
        }
        return a.prerelease.count < b.prerelease.count
    }
}

// MARK: - Release

struct ReleaseInfo: Codable, Equatable, Sendable {
    /// Without the leading "v".
    let version: String
    let notes: String
    let pageURL: URL
    let dmgURL: URL?
    let zipURL: URL?

    func isNewer(than current: String) -> Bool {
        guard let new = AppVersion(version), let old = AppVersion(current) else { return false }
        return old < new
    }
}

/// A line of the release notes, for the sheet: enough of Markdown for a changelog.
struct ReleaseNoteLine: Equatable, Sendable {
    enum Kind: Sendable { case heading, bullet, text }
    let kind: Kind
    let text: String

    static func parse(_ notes: String) -> [ReleaseNoteLine] {
        notes.split(whereSeparator: \.isNewline).compactMap { raw in
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("---") || line.hasPrefix("```") { return nil }
            if line.hasPrefix("#") {
                return ReleaseNoteLine(kind: .heading, text: line.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces))
            }
            if line.hasPrefix("- ") || line.hasPrefix("* ") {
                return ReleaseNoteLine(kind: .bullet, text: line.dropFirst(2).trimmingCharacters(in: .whitespaces))
            }
            return ReleaseNoteLine(kind: .text, text: line)
        }
    }
}

// MARK: - Checker

enum UpdateError: LocalizedError, Equatable {
    case offline, rateLimited, server(Int), badResponse

    var errorDescription: String? {
        switch self {
        case .offline:          String(localized: "Không kết nối được GitHub. Kiểm tra mạng rồi thử lại.")
        case .rateLimited:      String(localized: "GitHub đang giới hạn số lần hỏi từ mạng này. Thử lại sau một giờ.")
        case .server(let code): String(localized: "GitHub trả về lỗi \(code).")
        case .badResponse:      String(localized: "Không đọc được thông tin bản phát hành.")
        }
    }
}

enum UpdateChecker {
    static let repository = "DevK4z/MacRAMMap"
    static let releasesPage = URL(string: "https://github.com/\(repository)/releases")!
    static let latestReleaseAPI = "https://api.github.com/repos/\(repository)/releases/latest"
    private static let maxNotesLength = 8_000

    /// The latest published release, or nil when there is none yet.
    static func fetchLatest() async throws -> ReleaseInfo? {
        // On a Dispatch thread: this waits for curl, up to 15 s.
        let (status, body) = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<(Int, Data), Error>) in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(with: autoreleasepool { Result { try runCurl() } })
            }
        }
        return try interpret(status: status, body: body)
    }

    static func interpret(status: Int, body: Data) throws -> ReleaseInfo? {
        switch status {
        case 200:      return try parse(body)
        case 404:      return nil
        case 403, 429: throw UpdateError.rateLimited
        default:       throw UpdateError.server(status)
        }
    }

    static func parse(_ data: Data) throws -> ReleaseInfo {
        struct Asset: Decodable { let name: String; let browser_download_url: String }
        struct Release: Decodable { let tag_name: String; let body: String?; let html_url: String; let assets: [Asset]? }
        guard let release = try? JSONDecoder().decode(Release.self, from: data),
              let version = AppVersion(release.tag_name),
              let page = trustedURL(release.html_url)
        else { throw UpdateError.badResponse }
        func download(_ suffix: String) -> URL? {
            release.assets?
                .filter { $0.name.hasPrefix("MacRAMMap-") && $0.name.hasSuffix(suffix) }
                .lazy.compactMap { trustedURL($0.browser_download_url) }.first
        }
        return ReleaseInfo(
            version: version.description,
            notes: String((release.body ?? "").prefix(maxNotesLength)),
            pageURL: page,
            dmgURL: download(".dmg"),
            zipURL: download(".zip")
        )
    }

    /// Only this repository's pages on github.com are ever opened.
    static func trustedURL(_ string: String) -> URL? {
        guard let url = URL(string: string), url.scheme == "https", url.host() == "github.com",
              url.user() == nil, url.port == nil,
              url.path().hasPrefix("/\(repository)/"), !url.pathComponents.contains("..")
        else { return nil }
        return url
    }

    /// HTTP status and body.
    private static func runCurl() throws -> (Int, Data) {
        let curl = Process()
        curl.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        curl.arguments = [
            "-q",   // no ~/.curlrc
            "--silent", "--location", "--proto", "=https", "--proto-redir", "=https",
            "--connect-timeout", "10", "--max-time", "15", "--max-filesize", "2000000",
            "--user-agent", "MacRAMMap", "--header", "Accept: application/vnd.github+json",
            "--write-out", "\n%{http_code}", latestReleaseAPI,
        ]
        let output = Pipe()
        curl.standardOutput = output
        curl.standardError = FileHandle.nullDevice
        curl.standardInput = FileHandle.nullDevice
        do { try curl.run() } catch { throw UpdateError.offline }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        curl.waitUntilExit()
        guard curl.terminationStatus == 0 else { throw UpdateError.offline }
        return try splitStatus(data)
    }

    /// curl writes the status code on a line of its own after the body.
    static func splitStatus(_ data: Data) throws -> (Int, Data) {
        guard let newline = data.lastIndex(of: 0x0A),
              let status = Int(String(decoding: data[data.index(after: newline)...], as: UTF8.self))
        else { throw UpdateError.badResponse }
        return (status, Data(data[..<newline]))
    }
}

// MARK: - Controller

/// State behind the banner, the sheet and Cài đặt → Cập nhật.
@MainActor
@Observable
final class UpdateController {
    enum Status: Equatable {
        case idle, checking, upToDate, failed(String)
    }

    static let automaticKey = "checksForUpdates"
    static let lastCheckKey = "lastUpdateCheck"
    static let skippedKey = "skippedUpdate"
    static let foundKey = "foundUpdate"
    static let interval: TimeInterval = 24 * 3600

    let currentVersion: String
    private(set) var status: Status = .idle
    /// A newer release than this one, kept across launches.
    private(set) var release: ReleaseInfo?
    private(set) var lastCheck: Date?
    private(set) var skippedVersion: String?
    /// "Để sau": hides the banner until the app is opened again.
    private var isPostponed = false
    /// The sheet in the main window.
    var isSheetShown = false

    /// Off by default: MacRAMMap contacts nobody unless asked to.
    var isAutomatic: Bool {
        didSet {
            guard isAutomatic != oldValue else { return }
            defaults.set(isAutomatic, forKey: Self.automaticKey)
            if isAutomatic { checkIfDue() }
        }
    }

    /// What the banner and the menu bar panel announce.
    var announced: ReleaseInfo? {
        guard let release, !isPostponed, release.version != skippedVersion else { return nil }
        return release
    }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let fetch: @Sendable () async throws -> ReleaseInfo?

    init(
        currentVersion: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0",
        defaults: UserDefaults = .standard,
        fetch: @escaping @Sendable () async throws -> ReleaseInfo? = { try await UpdateChecker.fetchLatest() }
    ) {
        self.currentVersion = currentVersion
        self.defaults = defaults
        self.fetch = fetch
        isAutomatic = defaults.bool(forKey: Self.automaticKey)
        lastCheck = defaults.object(forKey: Self.lastCheckKey) as? Date
        skippedVersion = defaults.string(forKey: Self.skippedKey)
        if let data = defaults.data(forKey: Self.foundKey) {
            release = (try? JSONDecoder().decode(ReleaseInfo.self, from: data))
                .flatMap { $0.isNewer(than: currentVersion) ? $0 : nil }
            if release == nil { defaults.removeObject(forKey: Self.foundKey) }
        }
    }

    /// At most one automatic request a day, whether or not it succeeds.
    func isDue(at now: Date) -> Bool {
        guard isAutomatic, status != .checking else { return false }
        guard let lastCheck else { return true }
        let elapsed = now.timeIntervalSince(lastCheck)
        return elapsed >= Self.interval || elapsed < 0   // < 0: the clock was set back
    }

    func checkIfDue(now: Date = Date()) {
        guard isDue(at: now) else { return }
        Task { await check() }
    }

    /// "Kiểm tra cập nhật…": also shows a version skipped or put off earlier.
    func checkNow() async {
        isPostponed = false
        await check()
        if case .idle = status, let release {
            if skippedVersion == release.version { setSkipped(nil) }
            isSheetShown = true
        }
    }

    private func check() async {
        guard status != .checking else { return }
        status = .checking
        lastCheck = Date()
        defaults.set(lastCheck, forKey: Self.lastCheckKey)
        do {
            let latest = try await fetch()
            release = latest.flatMap { $0.isNewer(than: currentVersion) ? $0 : nil }
            if let release, let data = try? JSONEncoder().encode(release) {
                defaults.set(data, forKey: Self.foundKey)
            } else {
                defaults.removeObject(forKey: Self.foundKey)
            }
            status = release == nil ? .upToDate : .idle
        } catch {
            status = .failed(error.localizedDescription)
        }
    }

    func postpone() {
        isPostponed = true
        isSheetShown = false
    }

    func skip() {
        setSkipped(release?.version)
        isSheetShown = false
    }

    private func setSkipped(_ version: String?) {
        skippedVersion = version
        defaults.set(version, forKey: Self.skippedKey)
    }
}
