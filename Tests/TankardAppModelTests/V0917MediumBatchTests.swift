import Foundation
import os
import TankardCore
import Testing
@testable import TankardAppModel

// 0.9.17: refresh, auto-update, restore and replace act on what is set now,
// not on an older reading or on the wrong Homebrew.

@MainActor
struct RefreshModeTests {
    /// A cached list saved in Intelbrew mode, opened after the user went back
    /// to plain Homebrew: the first `brew update` must not get the fork's
    /// settings.
    @Test func updateAfterLeavingIntelbrewDoesNotUseTheCachedMode() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mode-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        func client(_ extra: [String: String]) -> BrewClient {
            BrewClient(installation: intelInstall, platform: intelPlatform,
                       runner: FakeInfoRunner(log: CallLog(), info: demoIntelInfo()),
                       sources: EnvironmentSources(process: ["HOME": "/Users/test", "USER": "test"].merging(extra) { $1 }),
                       fileExists: { _ in false })
        }
        let before = client([Intelbrew.coreRemoteKey: Intelbrew.coreRemote])
        let fork = await before.detectIntelbrew()
        try #require(fork.detected)
        let cache = StatusCache(url: dir.appendingPathComponent("status.json"))
        try cache.save(try await before.status(detection: fork))

        let now = client([:])
        let plain = await now.detectIntelbrew()
        try #require(!plain.detected)
        let store = AppStore(deps: AppStore.Dependencies(makeClient: { now },
                                                         streamRunner: FakeStreamRunner(log: CallLog()) { _, _ in 0 },
                                                         cache: cache, logURL: nil),
                             settings: testSettings())
        store.report = cache.load()
        try #require(store.report?.intelbrew.detected == true)
        let cmd = await store.updateCommand(now)
        #expect(cmd.environment[Intelbrew.coreRemoteKey] == nil)
        #expect(cmd.environment == now.environment(for: plain, readOnly: false))
    }
}

/// What is running, by how often it was asked.
@MainActor
final class OpenApps: AutoUpdateConditions {
    private var reads = 0
    private let answer: (Int) -> [RunningApp]
    init(_ answer: @escaping (Int) -> [RunningApp]) { self.answer = answer }
    func onACPower() -> Bool? { nil }
    func idleSeconds() -> TimeInterval? { nil }
    func requestQuit(_ app: RunningApp) {}
    func runningApps() -> [RunningApp] {
        reads += 1
        return answer(reads)
    }
}

/// tank-astra-83: brew.env beats the variable Tankard sets to keep apps open.
extension AutoUpdateRunTests {
    static let quitsAnyway: [(String, [String: String])] = [("~/.homebrew/brew.env", [InsightSettings.noQuitKey: ""])]

    /// Every outdated cask in the demo, with its app open.
    private func openApps(_ store: AppStore) throws -> [RunningApp] {
        let apps = store.packages.filter { $0.kind == .cask && $0.isUpgradeTarget }
            .compactMap { $0.appPaths?.first }.map { RunningApp(path: $0, bundleID: nil) }
        try #require(!apps.isEmpty)
        return apps
    }

    @Test(arguments: ["", "0", "false", "No", "off"])
    func brewEnvThatQuitsAppsKeepsOpenAppsOut(value: String) async throws {
        let (store, envs, notifier) = await casksRig { [("~/.homebrew/brew.env", [InsightSettings.noQuitKey: value])] }
        let open = try openApps(store)
        store.autoUpdate.conditions = OpenApps { _ in open }
        let run = try #require(await store.autoUpdate.run(store: store, notifier: notifier))
        #expect(!envs.calls.contains { $0.0.first == "upgrade" && $0.0.contains("--cask") })
        #expect(run.skipped.contains { $0.isCask && $0.detail.contains("is running") })
        #expect(run.upgraded.contains { !$0.isCask })
    }

    @Test func anAppOpenedAfterThePlanIsLeftAlone() async throws {
        let (store, envs, notifier) = await casksRig { Self.quitsAnyway }
        let open = try openApps(store)
        store.autoUpdate.conditions = OpenApps { read in read == 1 ? [] : open }
        let run = try #require(await store.autoUpdate.run(store: store, notifier: notifier))
        #expect(!envs.calls.contains { $0.0.first == "upgrade" && $0.0.contains("--cask") })
        #expect(run.skipped.contains { $0.isCask && $0.detail.contains("is running") })
    }

    /// GUARD: with brew.env silent, or agreeing, an open app is upgraded and kept open.
    @Test(arguments: [[:], [InsightSettings.noQuitKey: "1"]])
    func openAppsStillUpgradeWhenBrewKeepsThemOpen(vars: [String: String]) async throws {
        let (store, _, notifier) = await casksRig { [("~/.homebrew/brew.env", vars)] }
        let open = try openApps(store)
        store.autoUpdate.conditions = OpenApps { _ in open }
        let run = try #require(await store.autoUpdate.run(store: store, notifier: notifier))
        #expect(run.upgraded.contains { $0.isCask })
    }
}

/// tank-astra-86: a restore point belongs to the Homebrew it was saved from.
extension RestoreStoreTests {
    private func store() async throws -> (AppStore, RestorePoint, CallLog) {
        let log = CallLog()
        let (store, point, _) = try await rollbackStore(KegSet(), runner: FakeStreamRunner(log: log, behaviour: { _, _ in 0 }))
        return (store, point, log)
    }

    @Test func aSavedPointRemembersItsHomebrew() async throws {
        let (store, _, _) = try await store()
        let saved = try #require(store.saveRestorePoint(.manual))
        #expect(saved.prefix == "/usr/local")
        let read = try StatusReport.jsonDecoder().decode(RestorePoint.self, from: StatusReport.jsonEncoder().encode(saved))
        #expect(read.prefix == "/usr/local")
    }

    @Test func aPointFromAnotherHomebrewOffersNothing() async throws {
        let (store, point, _) = try await store()
        var other = point
        other.prefix = "/opt/homebrew"
        store.restorePoints.seed([other])
        store.requestRestore(other, pinAfter: true)
        let plan = try #require(store.restorePoints.pendingPlan)
        #expect(plan.steps.isEmpty)
        #expect(plan.notice?.contains("/opt/homebrew") == true)
        #expect(plan.notice?.contains("/usr/local") == true)
    }

    @Test func confirmingAPointFromAnotherHomebrewRunsNothing() async throws {
        let (store, point, log) = try await store()
        store.restorePoints.seed([point])
        store.requestRestore(point, pinAfter: true)
        var plan = try #require(store.restorePoints.pendingPlan)
        try #require(!plan.steps.isEmpty)
        var other = point
        other.prefix = "/opt/homebrew"
        plan.source = RestorePlan.Source(point: other, pinAfter: true, keepPrevious: false)
        store.restorePoints.seed([other])
        store.restorePoints.pendingPlan = plan
        store.confirmRestore()
        #expect(store.upgrade == nil)
        #expect(!log.calls.contains { ["uninstall", "link"].contains($0.first) })
        #expect(store.restorePoints.pendingPlan?.steps.isEmpty == true)
    }

    /// GUARD: points saved before this was recorded, and this Homebrew's own, still restore.
    @Test(arguments: [nil, "/usr/local"])
    func olderPointsAndThisHomebrewsOwnStillRestore(prefix: String?) async throws {
        let (store, point, _) = try await store()
        var p = point
        p.prefix = prefix
        store.restorePoints.seed([p])
        store.requestRestore(p, pinAfter: false)
        let plan = try #require(store.restorePoints.pendingPlan)
        #expect(!plan.steps.isEmpty)
        #expect(plan.notice == nil)
    }
}

/// tank-astra-54: brew.env's --appdir sends brew to another folder than the
/// one the safety copy was made from.
extension V0810ReplaceFixTests {
    private func demo(_ r: Recorder, caskOptions: String?) async throws -> AppStore {
        var deps = Demo.dependencies(.arm64, pace: 0)
        deps.appReplaceSafety = r.safety
        deps.brewEnvFiles = { _ in caskOptions.map { [("~/.homebrew/brew.env", [CaskOptions.key: $0])] } ?? [] }
        let store = AppStore(deps: deps)
        store.settings.appManagementExplained = true
        await store.start()
        store.openAdopt()
        #expect(await waitUntil { store.adopt.phase == .ready })
        return store
    }

    @Test(arguments: ["--appdir=~/Applications", "--require-sha --appdir=/Volumes/Apps", "--appdir=/Applications --appdir=\"/My Apps\""])
    func anotherAppFolderStopsTheReplaceBeforeTheCopy(options: String) async throws {
        let r = Recorder(info: Self.audacity)
        let store = try await demo(r, caskOptions: options)
        #expect(await !store.startReplace(try plan(store)))
        #expect(store.upgrade == nil)
        #expect(!r.calls.withLock { $0.contains("backup") })
        #expect(store.busyNotice?.contains("Audacity") == true)
        #expect(store.busyNotice?.contains("brew.env") == true)
    }

    /// GUARD: the usual folder, however it is written.
    @Test(arguments: [nil, "--appdir=/Applications", "--appdir=/Applications/", "--appdir=/elsewhere --appdir=/Applications", "--fontdir=/x"])
    func theUsualAppFolderStillReplaces(options: String?) async throws {
        let r = Recorder(info: Self.audacity)
        let store = try await demo(r, caskOptions: options)
        #expect(await store.startReplace(try plan(store)))
        #expect(await waitUntil { store.upgrade?.isFinished == true })
    }
}
