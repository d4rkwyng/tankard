import Foundation
import Testing
import TankardCore
@testable import TankardAppModel

// 0.9.12 (tank-astra-09/10/81/88): credentials never reach a file Tankard
// writes. Each test drives the real path that writes the file (Add Tap
// through the queue, a refresh, an automatic run, the status cache) and
// then reads the file itself.
@MainActor
struct V0912CredentialMaskAppTests {
    nonisolated static let secret = "S3CRET-MARKER-0912"
    nonisolated static let tapURL = "https://alice:\(secret)@git.example.com/me/homebrew-tools.git"

    func fileText(_ url: URL) -> String { (try? String(contentsOf: url, encoding: .utf8)) ?? "" }

    /// tank-astra-09: Add Tap with credentials in the URL: brew gets the
    /// real URL; History's file and upgrade.log keep it masked.
    @Test func addTapWithCredentialsKeepsThemOutOfHistoryAndTheLog() async throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        var deps = Demo.dependencies(.arm64, pace: 0)
        deps.historyURL = dir.appendingPathComponent("history.json")
        deps.logURL = dir.appendingPathComponent("upgrade.log")
        let store = AppStore(deps: deps, settings: testSettings())
        await store.start()
        #expect(store.taps.requestAdd(name: "me/tools", url: Self.tapURL) == nil)
        store.confirmAddTap()
        #expect(await waitUntil { store.upgrade?.isFinished == true })
        #expect(store.upgrade?.items.first?.command.arguments == ["tap", "me/tools", Self.tapURL], "brew runs the real URL")
        #expect(await waitUntil { store.history.entries.contains { $0.arguments.first == "tap" } })
        let e = try #require(store.history.entries.first { $0.arguments.first == "tap" })
        #expect(e.arguments == ["tap", "me/tools", "https://•••@git.example.com/me/homebrew-tools.git"])
        #expect(!e.command.contains(Self.secret))
        let history = fileText(deps.historyURL!)
        #expect(history.contains("me/homebrew-tools.git"), "the entry was written")
        #expect(!history.contains(Self.secret), "history.json")
        #expect(!fileText(deps.logURL!).contains(Self.secret), "upgrade.log")
    }

    /// tank-astra-09: a history.json written before masking is masked when
    /// read at launch and written without its credentials at the next save
    /// (rework 2: not at load), and a masked command is never offered for
    /// Retry.
    @Test func historyWrittenBeforeMaskingIsScrubbedAtLaunch() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("history.json")
        let old = [
            HistoryEntry(startedAt: Date(), duration: 1, command: "brew tap me/tools \(Self.tapURL)",
                         arguments: ["tap", "me/tools", Self.tapURL], outcome: .succeeded),
            HistoryEntry(startedAt: Date().addingTimeInterval(-60), duration: 1,
                         command: "brew upgrade me/tools/x", arguments: ["upgrade", "https://\(Self.secret)@example.com/x.rb"],
                         outcome: .failed, exitCode: 1, outputTail: ["fetch ?access_token=\(Self.secret)"]),
        ]
        try StatusReport.jsonEncoder().encode(old).write(to: url)
        let log = HistoryLog(url: url)
        #expect(log.entries.count == 2)
        #expect(!log.entries.map { $0.command + $0.arguments.joined() + $0.outputTail.joined() }.joined().contains(Self.secret),
                "masked in memory at launch")
        log.record(HistoryEntry(startedAt: Date().addingTimeInterval(60), duration: 1, command: "brew update",
                                arguments: ["update"], outcome: .succeeded))
        #expect(!fileText(url).contains(Self.secret), "on disk after the first save")
        #expect(fileText(url).contains("me/tools"))
        let upgrade = try #require(log.entries.first { $0.category == .upgrade })
        #expect(upgrade.isFailure && !upgrade.canRetry, "a masked command is not the one that ran")
    }

    static func credentialClient() -> BrewClient {
        let inner = FakeInfoRunner(log: CallLog(), info: demoIntelInfo())
        let runner = GitOriginRunner(inner: inner, origin: "https://alice:\(secret)@github.com/me/brew-private.git")
        return BrewClient(installation: intelInstall, platform: intelPlatform, runner: runner,
                          sources: EnvironmentSources(process: ["HOME": "/Users/test", "USER": "test",
                                                               Intelbrew.coreRemoteKey: Intelbrew.coreRemote,
                                                               Intelbrew.brewRemoteKey: "https://alice:\(secret)@github.com/me/brew-private.git"]),
                          fileExists: { _ in false })
    }

    /// tank-astra-10: the status cache (status.json) the app writes after a
    /// read holds no credential from a git remote or an Intelbrew setting.
    @Test func statusCacheHoldsNoCredential() async throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let client = Self.credentialClient()
        let cache = StatusCache(url: dir.appendingPathComponent("status.json"))
        let deps = AppStore.Dependencies(makeClient: { client }, streamRunner: FakeStreamRunner(log: CallLog()) { _, _ in 0 },
                                         cache: cache, logURL: nil)
        let store = AppStore(deps: deps, settings: testSettings())
        await store.start()
        #expect(await waitUntil { FileManager.default.fileExists(atPath: cache.url.path) })
        let text = fileText(cache.url)
        #expect(text.contains("brew-private"), "the remote is there, masked")
        #expect(!text.contains(Self.secret), "status.json")
        #expect(cache.load() != nil, "the cache still loads")
    }

    nonisolated static let credentialUpdate: @Sendable ([String], @escaping @Sendable (Data) -> Void) async throws -> Int32 = { args, output in
        guard args.first == "update" else { output(Data("ok\n".utf8)); return 0 }
        output(Data("fatal: unable to access 'https://alice:\(secret)@github.com/me/homebrew-tools/': 403\n".utf8))
        output(Data("Error: Fetching https://dl.example.com/x?access_token=\(secret) failed!\n".utf8))
        return 1
    }

    /// tank-astra-88: a failed Refresh is saved in the preferences
    /// (lastUpdateFailure) without the credential brew printed; one saved
    /// before masking is read back masked and saved without it the next
    /// time it is saved (rework 2: not at load).
    @Test func savedRefreshFailureHoldsNoCredential() async throws {
        let client = makeClient(FakeInfoRunner(log: CallLog(), info: demoIntelInfo()))
        let settings = testSettings()
        let deps = AppStore.Dependencies(makeClient: { client }, streamRunner: FakeStreamRunner(log: CallLog(), behaviour: Self.credentialUpdate),
                                         cache: nil, logURL: nil)
        let store = AppStore(deps: deps, settings: settings)
        await store.start()
        await store.refresh(manual: true)
        let saved = try #require(settings.defaults.data(forKey: "lastUpdateFailure"))
        let text = String(decoding: saved, as: UTF8.self)
        #expect(text.contains("github.com"), "the failure was saved")
        #expect(!text.contains(Self.secret), "lastUpdateFailure")

        let old = UpdateFailureRecord(error: StoreError(title: "brew update failed", detail: "https://alice:\(Self.secret)@x.example.com/"),
                                      at: Date())
        settings.lastUpdateFailure = try JSONEncoder().encode(old)
        let loaded = try #require(UpdateFailureRecord.load(settings))
        #expect(!loaded.detail.contains(Self.secret))
        store.updateFailure = loaded
        #expect(!String(decoding: settings.defaults.data(forKey: "lastUpdateFailure") ?? Data(), as: UTF8.self).contains(Self.secret),
                "saved again, masked")
    }

    /// tank-astra-81: an automatic run whose brew update failed keeps the
    /// note in the Auto-update log file and the notification masked.
    @Test func autoUpdateLogAndNotificationHoldNoCredential() async throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let client = makeClient(FakeInfoRunner(log: CallLog(), info: demoIntelInfo()))
        var deps = AppStore.Dependencies(makeClient: { client }, streamRunner: FakeStreamRunner(log: CallLog(), behaviour: Self.credentialUpdate),
                                         cache: nil, logURL: nil)
        deps.autoUpdateLogURL = dir.appendingPathComponent("auto-update-log.json")
        let store = AppStore(deps: deps, settings: testSettings())
        await store.start()
        let notifier = FakeNotifier()
        let run = try #require(await store.autoUpdate.run(store: store, notifier: notifier))
        #expect(run.note?.hasPrefix("brew update failed (exit 1)") == true)
        let file = fileText(deps.autoUpdateLogURL!)
        #expect(file.contains("brew update failed"), "the run was written")
        #expect(!file.contains(Self.secret), "auto-update-log.json")
        #expect(!notifier.posted.isEmpty)
        #expect(!notifier.posted.map(\.body).joined().contains(Self.secret), "notification")
    }
}

/// `git config --get remote.origin.url` answers `origin`; the rest goes to
/// the fake brew.
final class GitOriginRunner: CommandRunning, @unchecked Sendable {
    let inner: FakeInfoRunner
    let origin: String
    init(inner: FakeInfoRunner, origin: String) {
        self.inner = inner
        self.origin = origin
    }

    func run(_ executable: String, _ arguments: [String], environment: [String: String]) async throws -> ProcessResult {
        if !executable.hasSuffix("brew"), arguments.suffix(3) == ["config", "--get", "remote.origin.url"] {
            return ProcessResult(exitCode: 0, stdout: Data((origin + "\n").utf8), stderr: Data())
        }
        return try await inner.run(executable, arguments, environment: environment)
    }
}
