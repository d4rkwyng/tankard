import Foundation
import Testing
import TankardCore
@testable import TankardAppModel

// tank-astra-97: a rollback's uninstall step passes HOMEBREW_NO_AUTOREMOVE=1,
// but bin/brew exports every brew.env line over it, so with
// HOMEBREW_NO_AUTOREMOVE=0 in brew.env `brew uninstall` also autoremoves
// unrelated formulae the sheet never listed. Clean Up refuses in that case
// (0.9.4 A1); a restore's restorePrecondition has only the keg check and the
// askpass refusal.
@MainActor
struct TankAstra97RollbackAutoremoveTests {
    func rig(_ files: [String: BrewEnvFileRead]) async -> (AppStore, CallLog) {
        var deps = Demo.dependencies(.intelbrew, pace: 0)
        let log = CallLog()
        deps.streamRunner = FakeStreamRunner(log: log) { _, _ in 0 }
        let disk = V094BrewEnvDisk(files)
        deps.readBrewEnvFile = { disk.read($0) }
        let store = AppStore(deps: deps, settings: testSettings())
        await store.start()
        return (store, log)
    }

    func runRollback(_ store: AppStore) async {
        let plan = RestorePlan(steps: [
            RestoreStep(kind: .rollbackUninstall, package: "a", arguments: ["uninstall", "--formula", "homebrew/core/aaa"],
                        environment: ["HOMEBREW_NO_AUTOREMOVE": "1"]),
            RestoreStep(kind: .rollbackLink, package: "a", arguments: ["link", "--formula", "homebrew/core/aaa"], environment: [:]),
        ])
        store.restorePoints.pendingPlan = plan
        store.confirmRestore()
        _ = await waitUntil { store.upgrade == nil || store.upgrade?.isFinished == true }
    }

    @Test func aRollbackUninstallDoesNotRunWhenBrewEnvTurnsAutoremoveOn() async throws {
        let (store, log) = await rig(["/Users/demo/.homebrew/brew.env": .text("HOMEBREW_NO_AUTOREMOVE=0\n")])
        await runRollback(store)
        #expect(log.count("uninstall") == 0, "the rollback ran brew uninstall although brew.env turns autoremove on")
    }

    /// Guard: with no override the same plan does run its uninstall.
    @Test func guardRollbackUninstallRunsWithoutTheOverride() async throws {
        let (store, log) = await rig([:])
        await runRollback(store)
        #expect(log.count("uninstall") == 1)
    }
}
