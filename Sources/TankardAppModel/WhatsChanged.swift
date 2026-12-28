import Foundation
import Observation
import TankardCore

// "What's Changed" in the upgrade plan and in Details: the release notes
// between the installed version and the new one, for a package that
// downloads from GitHub. Asked for only on a click, because the request
// tells GitHub which project was looked up. The notes are anyone's text:
// shown as plain text only.

/// What one click asks.
public struct WhatsChangedQuestion: Hashable, Sendable {
    public var project: GitHubProject
    /// The package's short name, for tags such as "jq-1.8.1".
    public var name: String
    /// Without a formula's `_N` revision: GitHub knows nothing of those.
    public var installed: String
    public var new: String

    /// nil: no upgrade, or it doesn't come from GitHub.
    public init?(_ p: Package) {
        guard p.upgradeAvailable, let project = p.github, let new = p.currentVersion, !new.isEmpty else { return nil }
        self.init(project: project, name: p.name, installed: p.installedVersion, new: new, formula: p.kind == .formula)
    }

    init(project: GitHubProject, name: String, installed: String, new: String, formula: Bool) {
        func upstream(_ v: String) -> String {
            guard formula, let r = v.range(of: #"_[0-9]+$"#, options: .regularExpression), r.lowerBound > v.startIndex else { return v }
            return String(v[..<r.lowerBound])
        }
        self.project = project
        self.name = name
        self.installed = upstream(installed)
        self.new = upstream(new)
    }
}

/// The notes found, newest release first.
public struct WhatsChanged: Equatable, Sendable {
    public struct Release: Equatable, Sendable, Identifiable {
        public var tag: String
        public var summary: ReleaseNotesSummary
        public var page: URL
        public var id: String { tag }
    }

    public var releases: [Release]
    /// Releases between the two versions may be missing from the list.
    public var mayMissOlder: Bool
}

public enum WhatsChangedAnswer: Equatable, Sendable {
    case loading
    case notes(WhatsChanged)
    /// Nothing to show, in one line; asking again gives the same.
    case nothing(String)
    /// It didn't work this time.
    case failed(String)
}

// MARK: tags

/// How a project writes a version in its tags: "jq-" + version, "R_" +
/// version with "_" for ".", "release-" + version + "-stable".
struct ReleaseTagStyle: Equatable {
    var prefix: String
    var suffix: String
    /// What the tag has where the version has ".".
    var dot: Character
    /// Which part of a cask's "1.2.3,456" the tag names; nil: both, joined
    /// with `joint`.
    var part: Int?
    var joint: Character = "-"

    /// The style of `tag`, when it names `version`; nil when it doesn't
    /// ("latest", or another version).
    init?(tag: String, version: String) {
        for (part, joint) in Self.readings(version) {
            guard let text = Self.reading(version, part: part, joint: joint) else { continue }
            for dot: Character in text.contains(".") ? [".", "_", "-"] : ["."] {
                let written = String(text.map { $0 == "." ? dot : $0 })
                guard let r = Self.find(written, in: tag, dot: dot) else { continue }
                prefix = String(tag[..<r.lowerBound])
                suffix = String(tag[r.upperBound...])
                self.dot = dot
                self.part = part
                self.joint = joint
                return
            }
        }
        return nil
    }

    private static func readings(_ version: String) -> [(Int?, Character)] {
        let n = version.split(separator: ",", omittingEmptySubsequences: false).count
        guard n > 1 else { return [(0, "-")] }
        return (n == 2 ? ["-", "+", "_", "."].map { (nil, $0) } : []) + (0..<n).map { ($0, "-") }
    }

    private static func reading(_ version: String, part: Int?, joint: Character) -> String? {
        let parts = version.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
        guard let part else { return parts.count == 2 ? parts.joined(separator: String(joint)) : nil }
        guard parts.indices.contains(part), !parts[part].isEmpty else { return nil }
        return parts[part]
    }

    /// `text` in `tag` as a whole version: "1.2" is not in "v11.2", "v1.2.3" or "v1.2rc1".
    private static func find(_ text: String, in tag: String, dot: Character) -> Range<String.Index>? {
        var from = tag.startIndex
        while let r = tag.range(of: text, range: from..<tag.endIndex) {
            let before = tag[..<r.lowerBound], after = tag[r.upperBound...]
            // A digit, or a digit and a dot, on either side is more version.
            let left = before.last.map { $0.isNumber || (($0 == dot || $0 == ".") && before.dropLast().last?.isNumber == true) } ?? false
            let right = after.first.map { $0.isNumber || $0.isLetter || (($0 == dot || $0 == ".") && after.dropFirst().first?.isNumber == true) } ?? false
            if !left && !right { return r }
            from = tag.index(after: r.lowerBound)
        }
        return nil
    }

    /// The version another tag of this style names, or nil: another product
    /// of the same project, a beta, or no version.
    func version(of tag: String) -> BrewVersion? {
        guard tag.count > prefix.count + suffix.count, tag.hasPrefix(prefix), tag.hasSuffix(suffix) else { return nil }
        let middle = String(tag.dropFirst(prefix.count).dropLast(suffix.count))
        var text = middle
        var build = ""
        if part == nil {
            guard let j = middle.lastIndex(of: joint) else { return nil }
            text = String(middle[..<j])
            build = "." + middle[middle.index(after: j)...]
        }
        if dot != "." { text = String(text.map { $0 == dot ? "." : $0 }) }
        return Self.plain(text + build)
    }

    /// The same part of a package's version.
    func version(package v: String) -> BrewVersion? {
        Self.reading(v, part: part, joint: ".").flatMap(Self.plain)
    }

    /// Digits and dots, and at most one letter at the end ("1.1.1w").
    private static func plain(_ s: String) -> BrewVersion? {
        s.range(of: #"^[0-9]+(\.[0-9]+)*[a-z]?$"#, options: .regularExpression) == nil ? nil : BrewVersion(s)
    }

    /// The tags to look for when the download names none.
    static func usualTags(_ q: WhatsChangedQuestion) -> [String] {
        let v = String(q.new.split(separator: ",").first ?? "")
        guard v.contains(where: \.isNumber) else { return [] }
        return [v, "v" + v] + [q.name, q.project.name].flatMap { ["\($0)-\(v)", "\($0)-v\(v)"] }
    }
}

// MARK: asking

/// The requests. nil in the store's dependencies (tests): no button.
public struct ReleaseNotesFeed: Sendable {
    /// GitHub's answer and its HTTP status; 429 whenever its limit is reached.
    public typealias Fetch = @Sendable (URL) async throws -> (Data, Int)
    struct TooLarge: Error {}

    public static let pageSize = 30
    /// 30 releases of a project with many files are about 3 MB.
    static let sizeLimit = 8_000_000
    /// Releases shown.
    static let shown = 20

    public var fetch: Fetch

    public init(fetch: @escaping Fetch) { self.fetch = fetch }

    struct Release: Decodable, Sendable {
        var tag_name: String
        var body: String?
        var draft: Bool?
        var prerelease: Bool?
    }

    /// At most two requests: the newest releases, and the new version's own
    /// when it isn't among them.
    public func answer(_ q: WhatsChangedQuestion) async -> WhatsChangedAnswer {
        // A formula's revision: Homebrew built the same version again.
        if q.installed == q.new { return .nothing(String(localized: "Only Homebrew's packaging changed. It is still version \(q.new).")) }
        do {
            var list: [Release] = []
            var full = true
            do {
                let (data, status) = try await fetch(q.project.releasesRequest(count: Self.pageSize))
                if status == 404 { return Self.noRelease(q) }
                guard status == 200 else { return Self.refused(status) }
                guard let all = try? JSONDecoder().decode([Release].self, from: data) else { return Self.unreadable }
                list = all
                full = all.count >= Self.pageSize
            } catch is TooLarge {}
            try Task.checkCancellation()
            if let tag = q.project.tag, ReleaseTagStyle(tag: tag, version: q.new) != nil, full, !list.contains(where: { $0.tag_name == tag }),
               let url = q.project.releaseRequest(tag: tag) {
                let (data, status) = try await fetch(url)
                if status != 404 {
                    guard status == 200 else { return Self.refused(status) }
                    guard let one = try? JSONDecoder().decode(Release.self, from: data) else { return Self.unreadable }
                    list.append(one)
                }
            }
            return Self.answer(q, list: list, full: full)
        } catch is TooLarge {
            return Self.unreadable
        } catch {
            return .failed(UpdateFeed.offlineMessage(error))
        }
    }

    static var unreadable: WhatsChangedAnswer { .failed(String(localized: "GitHub's answer couldn't be read.")) }

    static func noRelease(_ q: WhatsChangedQuestion) -> WhatsChangedAnswer {
        .nothing(String(localized: "GitHub has no release that matches version \(q.new)."))
    }

    static func refused(_ status: Int) -> WhatsChangedAnswer {
        .failed(status == 429 ? String(localized: "GitHub's request limit is reached for now. Try again in an hour.")
                              : String(localized: "GitHub answered HTTP \(status)."))
    }

    /// The new version's release, and those between it and the installed one.
    static func answer(_ q: WhatsChangedQuestion, list: [Release], full: Bool) -> WhatsChangedAnswer {
        let list = list.filter { $0.draft != true }
        // The download's own tag, when it names the version; else the usual
        // spellings, whole. Never a guess from a part of a tag.
        let named = q.project.tag.flatMap { ReleaseTagStyle(tag: $0, version: q.new) == nil ? nil : $0 }
        let tags = named.map { [$0] } ?? ReleaseTagStyle.usualTags(q)
        guard let tag = tags.first(where: { t in list.contains { $0.tag_name == t } }),
              let newest = list.first(where: { $0.tag_name == tag }),
              let style = ReleaseTagStyle(tag: tag, version: q.new) else { return noRelease(q) }

        var found: [(BrewVersion, Release)] = []
        var reachedInstalled = false
        if let from = style.version(package: q.installed), let to = style.version(package: q.new) {
            for r in list where r.tag_name != tag {
                guard let v = style.version(of: r.tag_name) else { continue }
                if v <= from { reachedInstalled = true }
                if v > from, v < to, r.prerelease != true { found.append((v, r)) }
            }
            found.sort { $0.0 > $1.0 }
        }
        let wanted = [newest] + found.map(\.1)
        let releases = wanted.prefix(shown).map {
            WhatsChanged.Release(tag: $0.tag_name, summary: UntrustedNotes.summary($0.body ?? ""), page: q.project.releasePage($0.tag_name))
        }
        guard releases.contains(where: { !$0.summary.isEmpty }) else {
            return .nothing(String(localized: "GitHub has no notes for this upgrade."))
        }
        return .notes(WhatsChanged(releases: releases, mayMissOlder: wanted.count > shown || (full && !reachedInstalled)))
    }

    // MARK: the real thing

    /// Like UpdateFeed's (no cookies, no cache, no credentials, the system
    /// proxy), and without the Mac's languages, which URLSession would send.
    public static func sessionConfiguration() -> URLSessionConfiguration {
        let c = UpdateFeed.sessionConfiguration()
        c.httpAdditionalHeaders?["Accept-Language"] = "en"
        c.httpShouldSetCookies = false
        c.httpCookieAcceptPolicy = .never
        c.urlCredentialStorage = nil
        return c
    }

    public static func live(configuration: URLSessionConfiguration = sessionConfiguration(), limit: Int? = nil) -> ReleaseNotesFeed {
        let limit = limit ?? sizeLimit
        return ReleaseNotesFeed { url in
            guard allowed(url) else { throw URLError(.unsupportedURL) }
            return try await LimitedDownload(limit: limit).run(url, configuration: configuration)
        }
    }

    /// The one server these requests go to, redirects included (GitHub
    /// redirects a renamed project to its new address there).
    static func allowed(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && url.host?.lowercased() == "api.github.com" && url.port == nil && url.user == nil
    }
}

/// One GET that stops at a size, and follows a redirect only within
/// api.github.com.
private final class LimitedDownload: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let limit: Int
    private let lock = NSLock()
    private var data = Data()
    private var tooLarge = false
    private var done: CheckedContinuation<(Data, Int), Error>?

    init(limit: Int) { self.limit = limit }

    func run(_ url: URL, configuration: URLSessionConfiguration) async throws -> (Data, Int) {
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let task = session.dataTask(with: url)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { c in
                lock.withLock { done = c }
                task.resume()
            }
        } onCancel: { task.cancel() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(request.url.map(ReleaseNotesFeed.allowed) == true ? request : nil)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
        let stop = lock.withLock {
            tooLarge = tooLarge || data.count + chunk.count > limit
            if !tooLarge { data.append(chunk) }
            return tooLarge
        }
        if stop { dataTask.cancel() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let (c, data, tooLarge) = lock.withLock { () -> (CheckedContinuation<(Data, Int), Error>?, Data, Bool) in
            defer { done = nil }
            return (done, self.data, self.tooLarge)
        }
        if tooLarge { c?.resume(throwing: ReleaseNotesFeed.TooLarge()); return }
        if let error { c?.resume(throwing: error); return }
        let http = task.response as? HTTPURLResponse
        var status = http?.statusCode ?? 0
        // GitHub says 403 for its hourly limit too.
        if status == 403, http?.value(forHTTPHeaderField: "x-ratelimit-remaining") == "0" || http?.value(forHTTPHeaderField: "retry-after") != nil { status = 429 }
        c?.resume(returning: (data, status))
    }
}

// MARK: the store

/// The answers, kept until Tankard quits.
@MainActor @Observable
public final class WhatsChangedStore {
    public private(set) var answers: [WhatsChangedQuestion: WhatsChangedAnswer] = [:]
    /// The notes are open.
    public var isShowing = false
    /// The upgrade plan behind the notes must not take their Esc. On macOS
    /// 26 its Cancel button and the sheet itself both did. Older systems
    /// get this right, and macOS 15 loses the button's Esc for good once
    /// it is taken away, so nothing changes there.
    public var holdsEsc: Bool {
        guard #available(macOS 26, *) else { return false }
        return isShowing
    }
    @ObservationIgnored private let feed: ReleaseNotesFeed

    public init(feed: ReleaseNotesFeed) { self.feed = feed }

    /// A click: asks once. A failure is asked again; nothing else is.
    public func ask(_ q: WhatsChangedQuestion) async {
        switch answers[q] {
        case .loading, .notes, .nothing: return
        case .failed, nil: break
        }
        answers[q] = .loading
        let feed = self.feed
        // Not tied to the popover: closing it keeps the answer coming.
        answers[q] = await Task.detached { await feed.answer(q) }.value
    }
}
