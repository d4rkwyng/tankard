import Foundation
import TankardCore
import Testing
@testable import TankardAppModel

// 0.9.17: small behavior fixes in uninstall, taps, History, services,
// notifications and pins.

/// `brew services list` answering whatever `list` is now.
final class ChangingServicesRunner: CommandRunning, @unchecked Sendable {
    private let inner: FakeInfoRunner
    private let lock = NSLock()
    private var _list: Data
    var list: Data {
        get { lock.withLock { _list } }
        set { lock.withLock { _list = newValue } }
    }
    init(_ inner: FakeInfoRunner, list: Data) { self.inner = inner; _list = list }
    func run(_ executable: String, _ arguments: [String], environment: [String: String]) async throws -> ProcessResult {
        if arguments == BrewServices.listArguments { return ProcessResult(exitCode: 0, stdout: list, stderr: Data()) }
        return try await inner.run(executable, arguments, environment: environment)
    }
}

/// `brew outdated --greedy` with as many casks as the real answer has or
/// more, none of them the real ones.
final class OtherCasksRunner: CommandRunning, @unchecked Sendable {
    let inner: CommandRunning
    init(_ inner: CommandRunning) { self.inner = inner }
    func run(_ executable: String, _ arguments: [String], environment: [String: String]) async throws -> ProcessResult {
        guard arguments == BrewClient.greedyOutdatedArguments else {
            return try await inner.run(executable, arguments, environment: environment)
        }
        let casks = (0..<40).map { ["name": "other-\($0)", "installed_versions": ["1"], "current_version": "2"] as [String: Any] }
        let data = try JSONSerialization.data(withJSONObject: ["formulae": [Any](), "casks": casks])
        return ProcessResult(exitCode: 0, stdout: data, stderr: Data())
    }
}

@MainActor
struct V0917LowsBehaviorTests {
    static func services(_ names: [String], user: String = "test") -> Data {
        let rows = names.map { ["name": $0, "status": "started", "user": user, "file": "/x/\($0).plist", "exit_code": 0] as [String: Any] }
        return (try? JSONSerialization.data(withJSONObject: rows)) ?? Data()
    }

    func rig(_ runner: CommandRunning, log: CallLog,
             stream: @escaping @Sendable ([String], (Data) -> Void) async throws -> Int32 = { _, _ in 0 }) -> AppStore {
        let client = makeClient(runner)
        return AppStore(deps: AppStore.Dependencies(makeClient: { client }, streamRunner: FakeStreamRunner(log: log, behaviour: stream),
                                                    cache: nil, logURL: nil), settings: testSettings())
    }

    // tank-astra-02
    @Test func continueWithoutAppManagementKeepsTheUninstallsRecheck() async throws {
        let store = AppStore(deps: Demo.dependencies(.arm64, pace: 0), settings: testSettings())
        await store.start()
        let chrome = try #require(store.packages.first { $0.name == "google-chrome" })
        await store.startSession(.uninstall, packages: [chrome], skipCheck: { _ in { "still needed" } }, autoremoveVetted: [])
        try #require(store.appManagementPrompt?.reason == .firstUse)
        await store.appManagementNotNow()
        #expect(await waitUntil { store.upgrade?.isFinished == true })
        #expect(store.upgrade?.items.first?.state == .skipped)
        #expect(store.packages.contains { $0.id == chrome.id })
    }

    // tank-astra-08
    @Test func aFailedUntrustStopsTheTapsRemoval() async throws {
        let log = CallLog()
        let store = rig(FakeInfoRunner(log: log, info: demoIntelInfo()), log: log) { args, _ in args.first == "untrust" ? 1 : 0 }
        await store.start()
        await store.startSession(.untap, packages: AppStore.removeTapPlaceholders(TapInfo(name: "me/tools")))
        #expect(await waitUntil { store.upgrade?.isFinished == true })
        #expect(log.count("untrust") == 1)
        #expect(log.count("untap") == 0)
    }

    // tank-astra-21
    @Test func retryingAFailedUpdateFromHistoryClearsTheFailure() async throws {
        let log = CallLog()
        let fails = OSAllocatedFlag()
        let store = rig(FakeInfoRunner(log: log, info: demoIntelInfo()), log: log) { args, out in
            guard args.first == "update", fails.takeFirst() else { return 0 }
            out(Data("Error: no luck\n".utf8))
            return 1
        }
        await store.start()
        await store.refresh(manual: true)
        try #require(store.updateFailure != nil)
        try #require(await waitUntil { store.history.entries.contains { $0.arguments.first == "update" && $0.outcome == .failed } })
        let failed = try #require(store.history.entries.first { $0.arguments.first == "update" })
        await store.retry(failed)
        #expect(await waitUntil { store.updateFailure == nil && !store.isRefreshing })
        #expect(log.count("update") == 2)
    }

    // tank-astra-62
    @Test func retryingARootServiceFromHistoryShowsTheSudoCommand() async throws {
        let log = CallLog()
        let store = rig(ChangingServicesRunner(FakeInfoRunner(log: log, info: demoIntelInfo()), list: Self.services(["unbound"], user: "root")), log: log)
        await store.start()
        let args = BrewServices.arguments(.start, "unbound")
        await store.retry(HistoryEntry(startedAt: Date(), duration: 1, command: "brew services start unbound", arguments: args,
                                       outcome: .failed, exitCode: 1))
        #expect(await waitUntil { store.error?.terminalCommand == "sudo brew services start unbound" })
        #expect(!log.calls.contains(args))
    }

    /// GUARD: the user's own service is still retried.
    @Test func retryingOnesOwnServiceRunsIt() async throws {
        let log = CallLog()
        let store = rig(ChangingServicesRunner(FakeInfoRunner(log: log, info: demoIntelInfo()), list: Self.services(["php"])), log: log)
        await store.start()
        let args = BrewServices.arguments(.start, "php")
        await store.retry(HistoryEntry(startedAt: Date(), duration: 1, command: "brew services start php", arguments: args,
                                       outcome: .failed, exitCode: 1))
        #expect(await waitUntil { log.calls.contains(args) })
        #expect(store.error == nil)
    }

    // tank-astra-65
    @Test func reopeningServicesAfterAChangeReadsThemAgain() async throws {
        let log = CallLog()
        let runner = ChangingServicesRunner(FakeInfoRunner(log: log, info: demoIntelInfo()), list: Self.services(["php", "redis"]))
        let store = rig(runner, log: log)
        await store.start()
        let services = try #require(store.openServices())
        await services.load()
        try #require(services.services.count == 2)
        runner.list = Self.services(["redis"])
        try await Task.sleep(for: .milliseconds(20))
        await store.refresh(manual: false)
        store.openServices()
        #expect(await waitUntil { services.services.map(\.name) == ["redis"] })
    }

    // tank-astra-72
    @Test(arguments: [("0.9.18", true), ("0.9.17", false), ("0.9.16", false)])
    func upgradeWithHomebrewWaitsForTheVersionOffered(offered: String, refused: Bool) async throws {
        let log = CallLog()
        let client = makeClient(FakeInfoRunner(log: log, info: demoIntelInfo()))
        var deps = AppStore.Dependencies(makeClient: { client }, streamRunner: FakeStreamRunner(log: log) { _, _ in 0 },
                                         cache: nil, logURL: nil)
        var cask = Package.command("tankard")
        cask.id = "cask:d4rkwyng/tap/tankard"
        cask.kind = .cask
        cask.tap = "d4rkwyng/tap"
        cask.installedVersion = "0.9.16"
        cask.currentVersion = "0.9.17"
        cask.upgradeAvailable = true
        deps.selfCaskOverride = cask
        let store = AppStore(deps: deps, settings: testSettings())
        await store.start()
        try #require(store.tankardCask?.upgradeAvailable == true)
        store.upgradeTankardWithBrew(to: offered)
        if refused {
            #expect(await waitUntil { store.showSelfUpdate })
            #expect(store.upgradePlan == nil && store.upgrade == nil)
            guard case .failed = store.selfUpdate else { Issue.record("no reason shown"); return }
        } else {
            #expect(await waitUntil { log.count("update") == 1 && !store.isRefreshing })
            try await Task.sleep(for: .milliseconds(100))
            #expect(!store.showSelfUpdate, "goes on to the upgrade")
        }
    }

    // tank-astra-73
    @Test func theScheduleFollowsTheMacsTimeZone() {
        let store = AppStore(deps: Demo.dependencies(.arm64, pace: 0), settings: testSettings())
        #expect(store.autoUpdate.calendar == Calendar.autoupdatingCurrent)
    }

    // tank-astra-74
    @Test func upgradeAllFromANotificationOutlastsASlowFirstRead() async throws {
        let log = CallLog()
        let mid = V0914MidReadRunner(FakeInfoRunner(log: log, info: demoIntelInfo()))
        let store = rig(mid, log: log)
        mid.arm()
        let start = Task { await store.start() }
        try #require(await waitUntil { mid.sampled.isOpen })
        let click = Task { await store.handleNotification(.upgradeAll, timeout: .milliseconds(1)) }
        try await Task.sleep(for: .milliseconds(400))
        mid.gate.release()
        await start.value
        await click.value
        #expect(store.upgradePlan != nil)
        #expect(log.count("upgrade") == 0)
    }

    // tank-pin-readfail-01
    @Test func aPinShowsEvenWhenTheListCannotBeReadAfterwards() async throws {
        let log = CallLog()
        let info = FakeInfoRunner(log: log, info: demoIntelInfo())
        let store = rig(info, log: log) { args, _ in
            if args.first == "pin" { info.failInfo = true }
            return 0
        }
        await store.start()
        let xz = try #require(store.packages.first { $0.name == "xz" && !$0.pinned })
        store.setPinned(xz, true)
        try #require(await waitUntil { log.count("pin") == 1 && store.quickAction == nil && !store.isRefreshing })
        #expect(await waitUntil { store.packages.first { $0.id == xz.id }?.pinned == true })
    }
}

/// tank-skip-greedy-content-01
extension V0914SkipPruneTests {
    @Test func greedyListOfOtherCasksKeepsTheSkip() async throws {
        let (store, greedy, reads) = try await rig()
        let ts = try skipTailscale(store)
        let skips = store.upgradeRules.skippedVersions
        reads.transform = { data in
            guard var root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  var casks = root["casks"] as? [[String: Any]] else { return data }
            for i in casks.indices where casks[i]["token"] as? String == "tailscale-app" {
                casks[i]["outdated"] = true
                casks[i]["version"] = "9.9.9"
            }
            root["casks"] = casks
            return (try? JSONSerialization.data(withJSONObject: root)) ?? data
        }
        greedy.inner = OtherCasksRunner(greedy.inner)
        await store.refresh(manual: false)
        try #require(store.packages.first { $0.id == ts.id }?.currentVersion == "9.9.9")
        #expect(store.upgradeRules.skippedVersions == skips)
    }
}
