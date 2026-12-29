import Foundation
import Testing
@testable import TankardCore
@testable import TankardAppModel

/// 0.9.12: a restore is a session of its own (`startRestoreSession`). After
/// Tankard replaced itself on disk it must not run (a cask reinstall can fail
/// its sudo after brew moved the old app aside and leave it half-removed), and
/// one that is running when the replace happens holds its cask steps.
@MainActor
struct V0912RestoreHoldTests {
    func step(_ kind: RestoreStep.Kind, _ package: String, _ args: [String]) -> RestoreStep {
        RestoreStep(kind: kind, package: package, arguments: args, environment: [:])
    }

    var caskStep: RestoreStep { step(.reinstall, "cask:zz-plain", ["install", "--cask", "zz-plain"]) }
    var formulaStep: RestoreStep { step(.reinstall, "formula:xz", ["install", "--formula", "xz"]) }

    func store(_ runner: EnvRecordingRunner, replaced: (@Sendable () -> SelfBundleIdentity.State)? = nil) async -> AppStore {
        var deps = Demo.dependencies(.arm64, pace: 0)
        deps.streamRunner = runner
        deps.selfBundleReplaced = replaced
        let store = AppStore(deps: deps, settings: testSettings())
        await store.start()
        return store
    }

    func installs(_ runner: EnvRecordingRunner) -> [[String]] {
        runner.calls.map(\.args).filter { $0.first == "install" }
    }

    /// Tankard was replaced earlier (selfReplaced): nothing starts, the
    /// relaunch is offered, brew is never invoked.
    @Test func aRestoreWithACaskIsRefusedAfterTheSelfReplace() async throws {
        let runner = EnvRecordingRunner()
        let store = await store(runner)
        store.selfReplaced = true
        store.offerRelaunch = false
        store.restorePoints.pendingPlan = RestorePlan(steps: [caskStep])
        store.confirmRestore()
        let started = store.upgrade != nil
        let ran = installs(runner)
        #expect(!started)
        #expect(ran.isEmpty)
        #expect(store.offerRelaunch)
        #expect(store.busyNotice?.contains("restore did not start") == true, "\(store.busyNotice ?? "none")")
    }

    /// Casks must not run; a restore of formulae only is refused too.
    @Test func aFormulaOnlyRestoreIsRefusedAfterTheSelfReplace() async throws {
        let runner = EnvRecordingRunner()
        let store = await store(runner)
        store.selfReplaced = true
        store.restorePoints.pendingPlan = RestorePlan(steps: [formulaStep])
        store.confirmRestore()
        let started = store.upgrade != nil
        let ran = installs(runner)
        #expect(!started)
        #expect(ran.isEmpty)
    }

    /// Control: no self-replace, the restore runs.
    @Test func withoutASelfReplaceTheRestoreRuns() async throws {
        let runner = EnvRecordingRunner()
        let store = await store(runner)
        store.restorePoints.pendingPlan = RestorePlan(steps: [formulaStep, caskStep])
        store.confirmRestore()
        let session = try #require(store.upgrade)
        #expect(await waitUntil { session.isFinished })
        let ran = installs(runner)
        #expect(ran.count == 2)
        #expect(!store.offerRelaunch)
        #expect(store.busyNotice == nil)
    }

    /// Tankard is replaced while the restore runs (its first step): the cask
    /// step after it is held, brew never runs for it, the sheet says why.
    @Test func aCaskStepIsHeldWhenTheReplaceHappensDuringTheRestore() async throws {
        let replaced = Latch()
        let runner = EnvRecordingRunner { args, _ in
            if args.contains("xz") { replaced.release() }
            return 0
        }
        let store = await store(runner, replaced: { replaced.isOpen ? .replaced : .same })
        store.restorePoints.pendingPlan = RestorePlan(steps: [formulaStep, caskStep])
        store.confirmRestore()
        let session = try #require(store.upgrade)
        #expect(await waitUntil { session.isFinished })
        let ran = installs(runner)
        let ranCask = ran.contains { $0.contains("zz-plain") }
        #expect(!ranCask)
        let items = session.items
        #expect(items.count == 2)
        #expect(items[0].state == .done)
        #expect(items[1].state == .failed(-1))
        #expect(session.sudoOutcome == .tankardReplaced)
        #expect(session.heldForRelaunch)
    }
}
