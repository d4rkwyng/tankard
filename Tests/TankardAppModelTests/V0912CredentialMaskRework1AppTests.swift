import Foundation
import Testing
import TankardCore
@testable import TankardAppModel

// 0.9.12 cred-mask rework 1 (second-family review): an Intelbrew remote the
// user set with a password stays out of status.json while brew gets it as
// set, also when the report on screen came from the cache; and a cache
// written before masking (status.json, insights.json) is scrubbed when it
// is read back, in memory and on disk.
@MainActor
struct V0912CredentialMaskRework1AppTests {
    nonisolated static let secret = "S3CRET-MARKER-0912R"
    nonisolated static let brewFork = "ssh://alice:\(secret)@github.com/d4rkwyng/brew.git"
    nonisolated static let coreFork = "ssh://alice:\(secret)@github.com/d4rkwyng/intelbrew-core.git"
    nonisolated static let credURL = "https://alice:\(secret)@github.com/me/brew-private.git"

    func fileText(_ url: URL) -> String { (try? String(contentsOf: url, encoding: .utf8)) ?? "" }

    /// Intelbrew mode from HOMEBREW_CORE_GIT_REMOTE; both remotes are the
    /// forks, spelled with a password.
    static func client() -> BrewClient {
        BrewClient(installation: intelInstall, platform: intelPlatform,
                   runner: FakeInfoRunner(log: CallLog(), info: demoIntelInfo()),
                   sources: EnvironmentSources(process: ["HOME": "/Users/test", "USER": "test",
                                                        Intelbrew.coreRemoteKey: coreFork,
                                                        Intelbrew.brewRemoteKey: brewFork]),
                   fileExists: { _ in false })
    }

    /// GUARD: Refresh's `brew update` built while the list on screen is the
    /// cached one gets the remotes as the user set them: the same
    /// environment live detection gives.
    @Test func updateCommandFromACachedReportPassesTheRealRemote() async throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let client = Self.client()
        let live = await client.detectIntelbrew()
        #expect(live.detected)
        let cache = StatusCache(url: dir.appendingPathComponent("status.json"))
        try cache.save(try await client.status(detection: live))
        let cached = try #require(cache.load())
        let store = AppStore(deps: AppStore.Dependencies(makeClient: { client }, streamRunner: FakeStreamRunner(log: CallLog()) { _, _ in 0 },
                                                         cache: cache, logURL: nil),
                             settings: testSettings())
        store.report = cached
        let cmd = await store.updateCommand(client)
        #expect(cmd.arguments == ["update"])
        #expect(cmd.environment[Intelbrew.brewRemoteKey] == Self.brewFork)
        #expect(cmd.environment[Intelbrew.coreRemoteKey] == Self.coreFork)
        #expect(cmd.environment == client.environment(for: live, readOnly: false), "byte for byte what live detection gives")
    }

    /// Refresh on Intelbrew's core tap with upstream Homebrew: `brew update`
    /// gets no HOMEBREW_BREW_GIT_REMOTE, which would move Homebrew itself to
    /// the fork (0.9.16 did, and with developer mode on it went from 7.0.21
    /// back to 7.0.10).
    @Test func updateCommandLeavesUpstreamHomebrewWhereItIs() async throws {
        let client = BrewClient(installation: intelInstall, platform: intelPlatform,
                                runner: FakeInfoRunner(log: CallLog(), info: demoIntelInfo()),
                                sources: EnvironmentSources(process: ["HOME": "/Users/test", "USER": "test",
                                                                     Intelbrew.coreRemoteKey: Intelbrew.coreRemote]),
                                fileExists: { _ in false })
        let store = AppStore(deps: AppStore.Dependencies(makeClient: { client }, streamRunner: FakeStreamRunner(log: CallLog()) { _, _ in 0 },
                                                         cache: nil, logURL: nil),
                             settings: testSettings())
        let cmd = await store.updateCommand(client)
        #expect(cmd.arguments == ["update"])
        #expect(cmd.environment[Intelbrew.coreRemoteKey] == Intelbrew.coreRemote, "Intelbrew mode is on")
        #expect(cmd.environment[Intelbrew.brewRemoteKey] == nil)
    }

    /// Rework, item 1: the status.json the app writes after
    /// a read holds no credential from an Intelbrew remote.
    @Test func statusCacheHoldsNoIntelbrewEnvCredential() async throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let client = Self.client()
        let cache = StatusCache(url: dir.appendingPathComponent("status.json"))
        let deps = AppStore.Dependencies(makeClient: { client }, streamRunner: FakeStreamRunner(log: CallLog()) { _, _ in 0 },
                                         cache: cache, logURL: nil)
        let store = AppStore(deps: deps, settings: testSettings())
        await store.start()
        #expect(await waitUntil { FileManager.default.fileExists(atPath: cache.url.path) })
        let text = fileText(cache.url)
        #expect(text.contains("github.com/d4rkwyng/brew.git"), "the remote is there, masked")
        #expect(!text.contains(Self.secret), "status.json")
    }

    /// Item 2: a status.json written before masking (fork remotes, the
    /// Intelbrew values, warnings, an unreadable row's reason) is scrubbed
    /// when it is read back, and the next save writes it without them
    /// (rework 2: load itself leaves the file alone).
    @Test func oldStatusJSONIsScrubbedWhenLoadedAndOnDisk() async throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let cache = StatusCache(url: dir.appendingPathComponent("status.json"))
        try cache.save(try await Self.client().status())
        // As an older Tankard wrote it.
        var obj = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: cache.url)) as? [String: Any])
        var fork = try #require(obj["fork"] as? [String: Any])
        fork["brewOrigin"] = Self.credURL
        fork["coreOrigin"] = Self.credURL
        obj["fork"] = fork
        var intelbrew = try #require(obj["intelbrew"] as? [String: Any])
        intelbrew["env"] = [Intelbrew.brewRemoteKey: Self.brewFork, Intelbrew.coreRemoteKey: Self.coreFork, Intelbrew.noAPIKey: "1"]
        intelbrew["found"] = [Intelbrew.brewRemoteKey: ["value": Self.brewFork, "source": "~/.zshenv"]]
        intelbrew["reasons"] = ["homebrew/core origin is \(Self.credURL)"]
        obj["intelbrew"] = intelbrew
        obj["warnings"] = ["git: fetch from \(Self.credURL) failed"]
        var packages = try #require(obj["packages"] as? [[String: Any]])
        #expect(!packages.isEmpty)
        packages[0]["unreadable"] = "fetch failed from \(Self.credURL)"
        obj["packages"] = packages
        try JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]).write(to: cache.url)
        #expect(fileText(cache.url).contains(Self.secret), "the old file has it")

        let loaded = try #require(cache.load())
        #expect(loaded.fork.brewOrigin == "https://•••@github.com/me/brew-private.git")
        #expect(loaded.fork.coreOrigin == "https://•••@github.com/me/brew-private.git")
        #expect(loaded.intelbrew.env[Intelbrew.brewRemoteKey] == "ssh://•••@github.com/d4rkwyng/brew.git")
        #expect(loaded.intelbrew.found[Intelbrew.brewRemoteKey]?.value == "ssh://•••@github.com/d4rkwyng/brew.git")
        #expect(loaded.intelbrew.reasons == ["homebrew/core origin is https://•••@github.com/me/brew-private.git"])
        #expect(loaded.warnings == ["git: fetch from https://•••@github.com/me/brew-private.git failed"])
        #expect(loaded.packages[0].unreadable == "fetch failed from https://•••@github.com/me/brew-private.git")
        try cache.save(loaded)
        let disk = fileText(cache.url)
        #expect(disk.contains("brew-private"), "saved, not emptied")
        #expect(!disk.contains(Self.secret), "on disk after the first save")
        #expect(cache.load() != nil, "the saved cache still loads")
    }

    /// Item 2: insights.json (the vulnerability scan's warnings from brew's
    /// stderr) is written masked, and one written before masking is
    /// scrubbed when read back, and on disk at the next save.
    @Test func oldInsightsJSONIsScrubbedWhenLoadedAndOnDisk() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let json = try BrewVulnsJSON.decode(stdout: Data(#"{"findings":[],"checked":1,"complete":false}"#.utf8))
        let stderr = "Warning: can't fetch \(Self.credURL)\nError: token ?access_token=\(Self.secret) refused\n"
        var scan = VulnerabilityScan(json: json, scannedAt: Date(), stderr: stderr)
        #expect(!scan.warnings.joined().contains(Self.secret), "masked when the scan is made")
        #expect(scan.warnings.first == "Warning: can't fetch https://•••@github.com/me/brew-private.git")
        // As an older Tankard wrote it.
        scan.warnings = stderr.split(separator: "\n").map(String.init)
        let cache = InsightsCache(url: dir.appendingPathComponent("insights.json"))
        try StatusReport.jsonEncoder().encode(InsightsCache.Contents(vulnerabilityScan: scan)).write(to: cache.url)
        #expect(fileText(cache.url).contains(Self.secret), "the old file has it")
        let loaded = try #require(cache.load()?.vulnerabilityScan)
        #expect(loaded.warnings == ["Warning: can't fetch https://•••@github.com/me/brew-private.git",
                                    "Error: token ?access_token=••• refused"])
        try cache.save(InsightsCache.Contents(vulnerabilityScan: loaded))
        #expect(!fileText(cache.url).contains(Self.secret), "on disk after the first save")
        #expect(fileText(cache.url).contains("brew-private"), "saved, not emptied")
    }
}
