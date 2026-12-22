import Foundation
import Testing
@testable import TankardCore
@testable import TankardAppModel

// 0.9.4 fix R1 (hardening): Clean Up's keep list fails closed. With no
// preview and no keep list that can be worked out, cleanupKeepForRun() is
// nil (never an empty list) and Clean Up starts nothing. Defense in depth:
// startSession's own guards already refuse these states.

final class V094KeepGuardFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var _on = false
    var on: Bool { get { lock.withLock { _on } } set { lock.withLock { _on = newValue } } }
}

@MainActor
struct V094CleanupKeepGuardTests {
    /// A started store with keepPrevious on, a formula with an old version
    /// on disk, no preview; `lost.on` makes the client unresolvable.
    func rig(oldVersion: Bool = true) async throws -> (AppStore, CallLog, V094KeepGuardFlag, Package?) {
        var deps = Demo.dependencies(.intelbrew, pace: 0, pinned: ["ruby"])
        let log = CallLog()
        deps.streamRunner = FakeStreamRunner(log: log) { _, _ in 0 }
        let lost = V094KeepGuardFlag()
        let make = deps.makeClient
        deps.makeClient = {
            if lost.on { throw BrewClientError.brewNotFound(searched: []) }
            return try make()
        }
        let store = AppStore(deps: deps, settings: testSettings())
        await store.start()
        store.restorePoints.settings.keepPreviousVersion = true
        var r = try #require(store.report)
        // Nothing else has an old version on disk.
        for j in r.packages.indices { r.packages[j].installedVersions = [r.packages[j].installedVersion] }
        var f: Package?
        if oldVersion {
            let i = try #require(r.packages.firstIndex { $0.kind == .formula })
            r.packages[i].installedVersions = ["0.0.1", r.packages[i].installedVersion]
            f = r.packages[i]
        }
        store.report = r
        try #require(store.cleanup == nil)
        return (store, log, lost, f)
    }

    func expectNothingStarted(_ store: AppStore, _ log: CallLog, _ what: Comment) {
        #expect(store.upgrade == nil, what)
        #expect(log.count("cleanup") == 0, what)
        #expect(!store.showUpgradeSheet, what)
    }

    func expectNothingStartsAnyWay(_ store: AppStore, _ log: CallLog) async {
        await store.startCleanup()
        expectNothingStarted(store, log, "startCleanup")
        await store.startSession(.cleanup, packages: [Package.command("brew cleanup")])
        expectNothingStarted(store, log, "startSession")
        await store.startSession(.cleanup, packages: [Package.command("brew cleanup")], isRetry: true, skipGate: true,
                           fromActivity: true)
        expectNothingStarted(store, log, "startSession (retry)")
    }

    func keepNames(_ s: UpgradeSession) -> Set<String> {
        let keep = s.items.first?.command.environment[CleanupKeep.key] ?? ""
        return Set(keep.split(separator: ",").map(String.init))
    }

    // MARK: fails closed

    /// No report (so no Intelbrew detection): no keep list, nothing runs.
    @Test func noReportHasNoKeepListAndStartsNothing() async throws {
        let (store, log, _, _) = try await rig()
        store.report = nil
        let keep: [String: String]? = store.cleanupKeepForRun()
        #expect(keep == nil, "no keep list, not an empty one")
        await expectNothingStartsAnyWay(store, log)
    }

    /// The client is lost (Check Again found no brew): no keep list, nothing runs.
    @Test func noClientHasNoKeepListAndStartsNothing() async throws {
        let (store, log, lost, _) = try await rig()
        lost.on = true
        await store.checkAgain()
        try #require(store.currentCleanupInputs() == nil)
        let keep: [String: String]? = store.cleanupKeepForRun()
        #expect(keep == nil, "no keep list, not an empty one")
        await expectNothingStartsAnyWay(store, log)
    }

    // MARK: controls

    /// A ready preview: the run carries the preview's keep list.
    @Test func aReadyPreviewRunsWithItsKeepList() async throws {
        let (store, _, _, f) = try await rig()
        let name = try #require(f?.name)
        store.openCleanup()
        let preview = try #require(store.cleanup)
        #expect(await waitUntil { preview.phase == .ready })
        #expect(store.cleanupKeepForRun() == preview.extraEnvironment)
        await store.startCleanup()
        let s = try #require(store.upgrade)
        #expect(s.action == .cleanup)
        #expect(store.cleanup === preview, "the preview was not rebuilt")
        #expect(s.items.first?.command.environment[CleanupKeep.key] == preview.extraEnvironment[CleanupKeep.key])
        #expect(keepNames(s).contains(name))
        #expect(await waitUntil { s.isFinished })
    }

    /// No preview but a keep list that can be worked out: it runs with it.
    @Test func noPreviewRunsWithTheWorkedOutKeepList() async throws {
        let (store, log, _, f) = try await rig()
        let name = try #require(f?.name)
        let computed: [String: String]? = store.cleanupKeepForRun()
        let worked = try #require(computed)
        #expect(worked[CleanupKeep.key]?.split(separator: ",").map(String.init).contains(name) == true)
        await store.startCleanup()
        let s = try #require(store.upgrade)
        #expect(s.action == .cleanup)
        #expect(s.items.first?.command.environment[CleanupKeep.key] == worked[CleanupKeep.key])
        #expect(await waitUntil { s.isFinished })
        #expect(log.count("cleanup") == 1)
    }

    /// keepPrevious on and nothing to keep: an empty list is still a list.
    @Test func anEmptyKeepListStillRuns() async throws {
        let (store, log, _, _) = try await rig(oldVersion: false)
        #expect(store.cleanupKeepForRun() == [:])
        await store.startCleanup()
        let s = try #require(store.upgrade, "a legitimately empty keep list runs")
        #expect(s.action == .cleanup)
        #expect(s.items.first?.command.environment[CleanupKeep.key] == nil)
        #expect(s.items.first?.command.display == "HOMEBREW_NO_AUTOREMOVE=1 brew cleanup")
        #expect(await waitUntil { s.isFinished })
        #expect(log.count("cleanup") == 1)
    }

    /// keepPrevious off (with an old version on disk): it runs, keeping nothing.
    @Test func keepPreviousOffStillRuns() async throws {
        let (store, log, _, _) = try await rig()
        store.restorePoints.settings.keepPreviousVersion = false
        #expect(store.cleanupKeepForRun() == [:])
        await store.startCleanup()
        let s = try #require(store.upgrade)
        #expect(s.action == .cleanup)
        #expect(s.items.first?.command.environment[CleanupKeep.key] == nil)
        #expect(await waitUntil { s.isFinished })
        #expect(log.count("cleanup") == 1)
    }
}
