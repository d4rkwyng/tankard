import Foundation
import os
import Testing
import TankardCore
@testable import TankardAppModel

/// "What's Changed": which releases belong to an upgrade, what a stranger's
/// notes turn into, and what a click asks. No test uses the network.

private func question(_ installed: String, _ new: String, tag: String?, name: String = "tool", repo: String = "tool", formula: Bool = true) -> WhatsChangedQuestion {
    WhatsChangedQuestion(project: GitHubProject(owner: "o", name: repo, tag: tag)!, name: name, installed: installed, new: new, formula: formula)
}

private func json(_ tags: [String], betas: Set<String> = [], body: (String) -> String? = { "- Changed in \($0)" }) -> Data {
    try! JSONSerialization.data(withJSONObject: tags.map { t in
        ["tag_name": t, "prerelease": betas.contains(t), "draft": false, "body": body(t) ?? NSNull(), "html_url": "https://evil.example/"] as [String: Any]
    })
}

/// Answers from a table, and what was asked.
private final class Server: Sendable {
    let asked = OSAllocatedUnfairLock<[String]>(initialState: [])
    let pages: [String: (Data, Int)]
    init(_ pages: [String: (Data, Int)]) { self.pages = pages }
    var feed: ReleaseNotesFeed {
        ReleaseNotesFeed { [self] url in
            asked.withLock { $0.append(url.absoluteString) }
            return pages[url.absoluteString] ?? (Data("{}".utf8), 404)
        }
    }
}

private let listURL = "https://api.github.com/repos/o/tool/releases?per_page=30"

private func tags(_ q: WhatsChangedQuestion, _ list: [String], betas: Set<String> = []) async -> [String]? {
    let feed = Server(["https://api.github.com/repos/o/\(q.project.name)/releases?per_page=30": (json(list, betas: betas), 200)]).feed
    guard case .notes(let n) = await feed.answer(q) else { return nil }
    return n.releases.map(\.tag)
}

struct WhatsChangedMatchingTests {
    @Test func everyReleaseAfterTheInstalledOneUpToTheNewOne() async {
        let q = question("1.7", "1.8.1", tag: "v1.8.1")
        #expect(await tags(q, ["v1.9.0", "v1.8.1", "v1.8.0", "v1.7.1", "v1.7", "v1.6"]) == ["v1.8.1", "v1.8.0", "v1.7.1"])
    }

    @Test(arguments: [
        // name-1.2.3, and another product in the same project
        ("jq-1.8.1", "1.7.1", "1.8.1", ["jq-1.8.1", "onig-1.8.0", "jq-1.8.0", "jq-1.7.1"], ["jq-1.8.1", "jq-1.8.0"]),
        ("R_2_7_3", "2.7.1", "2.7.3", ["R_2_7_3", "R_2_7_2", "R_2_7_1"], ["R_2_7_3", "R_2_7_2"]),
        ("curl-8_17_0", "8.15.0", "8.17.0", ["curl-8_17_0", "curl-8_16_0", "curl-8_15_0"], ["curl-8_17_0", "curl-8_16_0"]),
        ("release-2.1.13-stable", "2.1.11", "2.1.13", ["release-2.2.2-alpha", "release-2.1.13-stable", "release-2.1.12-stable", "release-2.1.12-beta"],
         ["release-2.1.13-stable", "release-2.1.12-stable"]),
        // an old branch's release published later doesn't jump the order
        ("openssl-4.0.1", "3.6.0", "4.0.1", ["openssl-3.6.2", "openssl-4.0.1", "openssl-3.5.9", "openssl-4.0.0"], ["openssl-4.0.1", "openssl-4.0.0", "openssl-3.6.2"]),
        ("OpenSSL_1_1_1w", "1.1.1u", "1.1.1w", ["OpenSSL_1_1_1w", "OpenSSL_1_1_1v", "OpenSSL_1_1_1u"], ["OpenSSL_1_1_1w", "OpenSSL_1_1_1v"]),
        ("v1.10.0", "1.9.0", "1.10.0", ["v1.10.0", "v1.10.0-rc1", "v1.9.1"], ["v1.10.0", "v1.9.1"]),
    ])
    func tagStyles(_ tag: String, _ installed: String, _ new: String, _ list: [String], _ expected: [String]) async {
        #expect(await tags(question(installed, new, tag: tag), list) == expected)
    }

    @Test func aRevisionIsHomebrewsOwn() async {
        #expect(await tags(question("1.2.2_3", "1.2.3_1", tag: "v1.2.3"), ["v1.2.3", "v1.2.2"]) == ["v1.2.3"])
        let server = Server([:])
        #expect(await server.feed.answer(question("1.2.3", "1.2.3_1", tag: "v1.2.3")) == .nothing("Only Homebrew's packaging changed. It is still version 1.2.3."))
        #expect(server.asked.withLock { $0 }.isEmpty, "known without asking")
    }

    /// A cask's "version,build": the tag names one of them, or both.
    @Test(arguments: [
        ("v1.2.4", "1.2.3,80", "1.2.4,99", ["v1.2.4", "v1.2.3"], ["v1.2.4"]),
        ("1.2.4-99", "1.2.3,80", "1.2.4,99", ["1.2.4-99", "1.2.4-90", "1.2.3-80", "1.2.2-70"], ["1.2.4-99", "1.2.4-90"]),
        ("build-99", "1.2.3,80", "1.2.4,99", ["build-99", "build-85", "build-80"], ["build-99", "build-85"]),
    ])
    func caskVersionsWithAComma(_ tag: String, _ installed: String, _ new: String, _ list: [String], _ expected: [String]) async {
        #expect(await tags(question(installed, new, tag: tag, formula: false), list) == expected)
    }

    @Test func aCaskKeepsAnUnderscore() {
        #expect(question("1.2_1", "1.2_2", tag: nil, formula: false).new == "1.2_2")
    }

    @Test func aBetaBetweenIsLeftOutUnlessItIsTheUpgrade() async {
        #expect(await tags(question("1.0", "1.2", tag: "v1.2"), ["v1.2", "v1.1", "v1.0"], betas: ["v1.1"]) == ["v1.2"])
        #expect(await tags(question("1.0", "1.2", tag: "v1.2"), ["v1.2", "v1.0"], betas: ["v1.2"]) == ["v1.2"])
    }

    /// Never another version's notes as this one's.
    @Test(arguments: [
        ("nightly", ["nightly", "v1.2.0"]),
        ("latest", ["latest"]),
        ("v1.2", ["v1.2.3-rc1", "v11.2.3", "v1.2.30", "v1.2.3.1", "v1.2.3rc1", "other-1.2.3", "v1.2"]),
        (nil, ["v1.2.3-rc1", "v11.2.3", "v1.2.30", "v1.2.3.1", "v1.2.3rc1", "other-1.2.3", "v1.2"]),
        (nil, []),
    ] as [(String?, [String])])
    func noMatchSaysSo(_ tag: String?, _ list: [String]) async {
        let feed = Server([listURL: (json(list), 200)]).feed
        #expect(await feed.answer(question("1.2.2", "1.2.3", tag: tag)) == .nothing("GitHub has no release that matches version 1.2.3."))
    }

    @Test(arguments: ["1.2.3", "v1.2.3", "jq-1.2.3", "jqlang-v1.2.3"])
    func aDownloadWithoutATagTakesTheUsualSpellings(_ tag: String) async {
        #expect(await tags(question("1.2.1", "1.2.3", tag: nil, name: "jq", repo: "jqlang"), [tag, tag.replacingOccurrences(of: "2.3", with: "2.2")])
                == [tag, tag.replacingOccurrences(of: "2.3", with: "2.2")])
    }

    /// Thirty releases of a busy project may not reach the new one.
    @Test func aReleaseOffTheFirstPageIsAskedForByItsTag() async throws {
        let busy = (0..<30).map { "nightly-\($0)" }
        let server = Server([listURL: (json(busy), 200), "https://api.github.com/repos/o/tool/releases/tags/v2.0":
                                (try JSONSerialization.data(withJSONObject: ["tag_name": "v2.0", "body": "- Two"]), 200)])
        guard case .notes(let n) = await server.feed.answer(question("1.0", "2.0", tag: "v2.0")) else { Issue.record("no notes"); return }
        #expect(n.releases.map(\.tag) == ["v2.0"])
        #expect(n.mayMissOlder)
        let short = Server([listURL: (json(["v3.0"]), 200)])
        #expect(await short.feed.answer(question("1.0", "2.0", tag: "v2.0")) == .nothing("GitHub has no release that matches version 2.0."))
        #expect(short.asked.withLock { $0.count } == 1, "the whole list was there")
    }

    @Test func aFullPageThatStopsBeforeTheInstalledVersionSaysSo() async {
        func missing(_ installed: String) async -> Bool? {
            let feed = Server([listURL: (json((10..<40).reversed().map { "v1.\($0)" }), 200)]).feed
            guard case .notes(let n) = await feed.answer(question(installed, "1.39", tag: "v1.39")) else { return nil }
            #expect(n.releases.count <= 20)
            return n.mayMissOlder
        }
        #expect(await missing("1.5") == true)
        #expect(await missing("1.12") == true, "more than are shown")
        #expect(await missing("1.30") == false)
    }

    @Test func theLinksAreBuiltHereNotTakenFromTheAnswer() async {
        let feed = Server([listURL: (json(["v1.1"]), 200)]).feed
        guard case .notes(let n) = await feed.answer(question("1.0", "1.1", tag: "v1.1")) else { Issue.record("no notes"); return }
        #expect(n.releases[0].page.absoluteString == "https://github.com/o/tool/releases/tag/v1.1")
    }

    @Test func aReleaseWithoutNotes() async {
        let q = question("1.0", "1.2", tag: "v1.2")
        let empty = Server([listURL: (json(["v1.2", "v1.1"]) { _ in nil }, 200)]).feed
        #expect(await empty.answer(q) == .nothing("GitHub has no notes for this upgrade."))
        let half = Server([listURL: (json(["v1.2", "v1.1"]) { $0 == "v1.2" ? "" : "- One" }, 200)]).feed
        guard case .notes(let n) = await half.answer(q) else { Issue.record("no notes"); return }
        #expect(n.releases.map(\.summary.isEmpty) == [true, false])
    }
}

struct WhatsChangedFailureTests {
    private let q = question("1.0", "1.1", tag: "v1.1")

    @Test func eachFailureIsOneLine() async {
        func say(_ data: String, _ status: Int) async -> WhatsChangedAnswer { await Server([listURL: (Data(data.utf8), status)]).feed.answer(q) }
        #expect(await say("{}", 429) == .failed("GitHub's request limit is reached for now. Try again in an hour."))
        #expect(await say("{}", 500) == .failed("GitHub answered HTTP 500."))
        #expect(await say("{}", 404) == .nothing("GitHub has no release that matches version 1.1."))
        #expect(await say("<html>", 200) == .failed("GitHub's answer couldn't be read."))
        let offline = ReleaseNotesFeed { _ in throw URLError(.notConnectedToInternet) }
        #expect(await offline.answer(q) == .failed("Couldn't reach GitHub. Check the connection and try again."))
    }

    @Test func aListTooLargeToReadStillFindsTheNewRelease() async throws {
        let one = try JSONSerialization.data(withJSONObject: ["tag_name": "v1.1", "body": "- One"])
        let feed = ReleaseNotesFeed { url in
            if url.absoluteString == listURL { throw ReleaseNotesFeed.TooLarge() }
            return (one, 200)
        }
        guard case .notes(let n) = await feed.answer(q) else { Issue.record("no notes"); return }
        #expect(n.releases.map(\.tag) == ["v1.1"])
        #expect(n.mayMissOlder)
        #expect(await ReleaseNotesFeed { _ in throw ReleaseNotesFeed.TooLarge() }.answer(q) == .failed("GitHub's answer couldn't be read."))
    }
}

/// Stands in for api.github.com under the real session.
private final class StubServer: URLProtocol, @unchecked Sendable {
    static let requests = OSAllocatedUnfairLock<[URLRequest]>(initialState: [])
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        Self.requests.withLock { $0.append(request) }
        let url = request.url!
        func respond(_ status: Int, _ headers: [String: String] = [:], _ body: String = "[]") {
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers)!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
        func redirect(_ to: String) {
            let r = HTTPURLResponse(url: url, statusCode: 301, httpVersion: nil, headerFields: ["Location": to])!
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: URL(string: to)!), redirectResponse: r)
            respond(301)
        }
        switch url.path {
        case "/away": redirect("https://evil.example/x")
        case "/plain": redirect("http://api.github.com/ok")
        case "/moved": redirect("https://api.github.com/ok")
        case "/limited": respond(403, ["x-ratelimit-remaining": "0"])
        case "/forbidden": respond(403, ["x-ratelimit-remaining": "12"])
        case "/big": respond(200, [:], String(repeating: "x", count: 5000))
        default: respond(200)
        }
    }
}

@Suite(.serialized) struct WhatsChangedRequestTests {
    private func get(_ path: String, host: String = "https://api.github.com") async throws -> Int {
        let c = ReleaseNotesFeed.sessionConfiguration()
        c.protocolClasses = [StubServer.self]
        return try await ReleaseNotesFeed.live(configuration: c, limit: 1000).fetch(URL(string: host + path)!).1
    }

    @Test func onlyGitHubsAPIIsEverAsked() async throws {
        StubServer.requests.withLock { $0 = [] }
        for host in ["https://evil.example", "http://api.github.com", "https://api.github.com:8443", "https://github.com"] {
            await #expect(throws: (any Error).self) { try await get("/ok", host: host) }
        }
        #expect(StubServer.requests.withLock { $0.isEmpty })
        #expect(try await get("/moved") == 200, "a renamed project")
        #expect(try await get("/away") == 301)
        #expect(try await get("/plain") == 301)
        #expect(StubServer.requests.withLock { $0.map { $0.url!.absoluteString } }
                == ["https://api.github.com/moved", "https://api.github.com/ok", "https://api.github.com/away", "https://api.github.com/plain"])
    }

    @Test func theLimitAndTheSize() async throws {
        #expect(try await get("/limited") == 429)
        #expect(try await get("/forbidden") == 403)
        await #expect(throws: ReleaseNotesFeed.TooLarge.self) { try await get("/big") }
    }

    @Test func nothingAboutTheUserIsSent() {
        let c = ReleaseNotesFeed.sessionConfiguration()
        let h = c.httpAdditionalHeaders as? [String: String]
        #expect(h == ["User-Agent": TankardVersion.userAgent, "Accept": "application/vnd.github+json", "Accept-Language": "en"])
        #expect(c.urlCache == nil && c.urlCredentialStorage == nil)
        #expect(!c.httpShouldSetCookies)
        #expect(c.timeoutIntervalForRequest <= 20 && c.timeoutIntervalForResource <= 30)
        #expect(c.connectionProxyDictionary == nil, "the system proxy, like Tankard's other requests")
    }
}

struct UntrustedNotesTests {
    private func lines(_ s: String, limit: Int = 12) -> [String] {
        UntrustedNotes.summary(s, limit: limit).plainText.split(separator: "\n").map(String.init)
    }

    @Test func gitHubsGeneratedNotes() {
        #expect(lines("""
        <!-- Release notes generated using configuration in .github/release.yml -->

        ## What's Changed
        ### Fixes
        * Honor the width when it is 0 by @someone in https://github.com/o/r/pull/2001
        * Bump x from 1 to 2 by @dependabot[bot] in [#12](https://github.com/o/r/pull/12)

        ## New Contributors
        * @someone made their first contribution in https://github.com/o/r/pull/2001

        **Full Changelog**: https://github.com/o/r/compare/v1...v2
        """) == ["Fixes", "• Honor the width when it is 0 (#2001)", "• Bump x from 1 to 2 (#12)"])
    }

    /// Seen in libevent's and GitHub CLI's notes.
    @Test func functionNamesStayAndEveryAuthorGoes() {
        #expect(lines("- Fix a read in `decode_tag_internal()`\n- Speed up by @a, @b and @c-d in https://github.com/o/r/pull/7\n- Gone ()")
                == ["• Fix a read in decode_tag_internal()", "• Speed up (#7)", "• Gone"])
    }

    /// jq, ripgrep and openssl wrap and indent their lists.
    @Test func wrappedAndIndentedLists() {
        #expect(lines("""
        [Sponsor](https://github.com/sponsors/x)

        > What this tool is.

        This release fixes bugs.

        Bug fixes:

        * [BUG #3212](https://github.com/o/r/pull/3212):
          Don't check for `.jj` when
        `--no-ignore` is used. More detail.
          * a detail
        """) == ["Bug fixes", "• BUG #3212: Don't check for .jj when --no-ignore is used"])
        #expect(lines("""
        This is a security release:

          * Fixed an overflow when
            re-encoding.
            ([CVE-2026-1])

          * Fixed a leak.
        """) == ["This is a security release", "• Fixed an overflow when re-encoding", "• Fixed a leak"])
    }

    @Test func aSectionOfSentencesGivesItsFirst() {
        #expect(lines("""
        ## Security

        Two vulnerabilities are fixed. Update soon.

        See https://github.com/o/r/security for more.

        ## Changed
        1. One
        2) Two
        """) == ["Security", "• Two vulnerabilities are fixed", "Changed", "• One", "• Two"])
    }

    @Test func onlySentences() {
        #expect(lines("Small fixes.\n\nAnd a new icon.") == ["• Small fixes", "• And a new icon"])
        #expect(UntrustedNotes.summary("**Full Changelog**: https://github.com/o/r/compare/a...b").isEmpty)
        #expect(UntrustedNotes.summary("## v1.2\n\n---\n").isEmpty)
    }

    @Test func nothingButWordsGetsThrough() {
        let s = lines("""
        - <img src="https://evil.example/x.png" onerror="run()">Safe <b>words</b><script>x</script>
        - ![shot](https://evil.example/a.png) Picture gone
        - Click [here](javascript:run) or <https://evil.example> or file:///etc/passwd now
        - a \u{202E}drow\u{202C} \u{200B}b\u{7}\u{1B}[31mred
        - 1 < 2 &amp;&amp; 3 > 2
        """).joined(separator: "\n")
        #expect(s == "• Safe wordsx\n• Picture gone\n• Click here or or now\n• a drow bred\n• 1 < 2 && 3 > 2")
        #expect(!s.contains("://"))
    }

    @Test func codeAndTablesAreNotChanges() {
        #expect(lines("- One\n\n```shell\n- not this\n```\n| a | b |\n|---|---|\n- Two") == ["• One", "• Two"])
        #expect(lines("- One\n<!-- hidden\n- not this") == ["• One"])
    }

    @Test func longNotesAreCut() {
        #expect(lines((1...30).map { "- Change \($0)" }.joined(separator: "\n"), limit: 3) == ["• Change 1", "• Change 2", "• Change 3", "…and 27 more"])
        let start = Date()
        for hostile in [String(repeating: "[", count: 400_000), String(repeating: "- [a](", count: 80_000), String(repeating: "<!--", count: 100_000),
                        "- " + String(repeating: "a.", count: 200_000), String(repeating: "- <a \n", count: 80_000)] {
            #expect(UntrustedNotes.summary(hostile).bullets.allSatisfy { $0.count <= ReleaseNotesSummary.lineLimit })
        }
        #expect(Date().timeIntervalSince(start) < 20)
    }
}

@MainActor struct WhatsChangedStoreTests {
    private func package() -> Package {
        var p = pkg("tool")
        p.github = GitHubProject(owner: "o", name: "tool", tag: "v1.1")
        return p
    }

    @Test func onlyAnUpgradeFromGitHubHasTheQuestion() {
        var p = package()
        #expect(WhatsChangedQuestion(p)?.new == "1.1")
        p.upgradeAvailable = false
        #expect(WhatsChangedQuestion(p) == nil)
        #expect(WhatsChangedQuestion(pkg("tool")) == nil)
    }

    @Test func aClickAsksOnceAndAFailureCanBeAskedAgain() async throws {
        let q = try #require(WhatsChangedQuestion(package()))
        let count = OSAllocatedUnfairLock(initialState: 0)
        let store = WhatsChangedStore(feed: ReleaseNotesFeed { _ in
            let n = count.withLock { $0 += 1; return $0 }
            if n == 1 { throw URLError(.timedOut) }
            return (json(["v1.1"]), 200)
        })
        #expect(store.answers.isEmpty && count.withLock { $0 } == 0, "nothing is asked before a click")
        await store.ask(q)
        #expect(store.answers[q] == .failed("Couldn't reach GitHub. Check the connection and try again."))
        await store.ask(q)
        guard case .notes? = store.answers[q] else { Issue.record("no notes"); return }
        await store.ask(q)
        #expect(count.withLock { $0 } == 2)
    }

    @Test func twoClicksWhileItLoadsAskOnce() async throws {
        let q = try #require(WhatsChangedQuestion(package()))
        let count = OSAllocatedUnfairLock(initialState: 0)
        let store = WhatsChangedStore(feed: ReleaseNotesFeed { _ in
            count.withLock { $0 += 1 }
            try await Task.sleep(for: .milliseconds(50))
            return (json(["v1.1"]), 200)
        })
        async let a: Void = store.ask(q)
        async let b: Void = store.ask(q)
        _ = await (a, b)
        #expect(count.withLock { $0 } == 1)
    }

    @Test func noButtonWithoutAFeedAndTheDemoNeverAsksGitHub() async throws {
        #expect(AppStore(deps: Demo.noBrewDependencies(hardware: .appleSilicon)).whatsChanged == nil)
        for v in [Demo.Variant.arm64, .intelbrew] {
            let store = AppStore(deps: Demo.dependencies(v, pace: 0))
            await store.refresh(manual: false)
            let changed = try #require(store.whatsChanged)
            let q = try #require(store.packages.compactMap(WhatsChangedQuestion.init).first, "the demo has one")
            await changed.ask(q)
            guard case .notes? = changed.answers[q] else { Issue.record("no notes: \(String(describing: changed.answers[q]))"); return }
        }
    }
}
