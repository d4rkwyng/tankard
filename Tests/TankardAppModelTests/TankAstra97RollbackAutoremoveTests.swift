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
    func rig(_ files: [String: BrewEnvFileRead], dryRun: UninstallDryRunStub.Answer? = nil) async -> (AppStore, CallLog) {
        var deps = Demo.dependencies(.intelbrew, pace: 0)
        if let dryRun {
            var client = try! deps.makeClient()
            client.runner = UninstallDryRunStub(inner: client.runner, answers: [dryRun])
            let fixed = client
            deps.makeClient = { fixed }
        }
        let log = CallLog()
        deps.streamRunner = FakeStreamRunner(log: log) { _, _ in 0 }
        let disk = V094BrewEnvDisk(files)
        deps.readBrewEnvFile = { disk.read($0) }
        let store = AppStore(deps: deps, settings: testSettings())
        await store.start()
        return (store, log)
    }

    func runRollback(_ store: AppStore) async throws {
        let xz = try #require(store.packages.first { $0.name == "xz" })
        let plan = RestorePlan(steps: [
            RestoreStep(kind: .rollbackUninstall, package: xz.id, arguments: ["uninstall", "--formula", xz.qualifiedName],
                        environment: ["HOMEBREW_NO_AUTOREMOVE": "1"],
                        keg: RestoreStep.Keg(name: "xz", version: Demo.olderVersion(xz.installedVersion)),
                        removing: xz.installedVersion),
            RestoreStep(kind: .rollbackLink, package: xz.id, arguments: ["link", "--formula", xz.qualifiedName], environment: [:]),
            RestoreStep(kind: .pin, package: xz.id, arguments: ["pin", "--formula", xz.qualifiedName], environment: [:]),
        ])
        store.restorePoints.pendingPlan = plan
        store.confirmRestore()
        _ = await waitUntil { store.upgrade == nil || store.upgrade?.isFinished == true }
    }

    @Test func aRollbackUninstallDoesNotRunWhenBrewEnvTurnsAutoremoveOn() async throws {
        let (store, log) = await rig(["/Users/demo/.homebrew/brew.env": .text("HOMEBREW_NO_AUTOREMOVE=0\n")])
        try await runRollback(store)
        #expect(log.count("uninstall") == 0, "the rollback ran brew uninstall although brew.env turns autoremove on")
    }

    /// The dry run lists another package, so the uninstall is skipped: "the package stays
    /// as it is". The link and pin after it must not run either, or the version the user
    /// wanted to leave is pinned.
    @Test func aSkippedRollbackUninstallSkipsItsLinkAndPinToo() async throws {
        let (store, log) = await rig([:], dryRun: .ok(extras: ["lib-a"]))
        try await runRollback(store)
        let session = try #require(store.upgrade)
        #expect(log.count("uninstall") == 0)
        #expect(log.count("link") == 0, "the link ran after a skipped uninstall")
        #expect(log.count("pin") == 0, "the version to leave was pinned after a skipped uninstall")
        #expect(session.items.map(\.state) == [.skipped, .cancelled, .cancelled])
    }

    /// Guard: nothing else would go, so all three steps run, in order.
    @Test func guardARollbackWithNoExtrasRunsAllItsSteps() async throws {
        let (store, log) = await rig([:], dryRun: .ok(extras: []))
        try await runRollback(store)
        #expect(log.count("uninstall") == 1 && log.count("link") == 1 && log.count("pin") == 1)
    }

    /// Guard: in an uninstall of several packages a skipped one is only its own:
    /// the others still go.
    @Test func guardASkippedPackageDoesNotStopAnUninstallOfSeveral() async throws {
        let log = CallLog()
        let packages = ["a", "b"].map { Package.placeholder(kind: .formula, name: $0) }
        let kept: CommandQueue.SkipCheck = { "kept" }
        let session = UpgradeSession(
            packages: packages, intelbrewMode: false, action: .uninstall,
            queue: CommandQueue(runner: FakeStreamRunner(log: log) { _, _ in 0 }),
            makeCommand: { QueuedCommand(executable: "/opt/homebrew/bin/brew", arguments: ["uninstall", $0.name], environment: [:], display: "brew uninstall \($0.name)") },
            logURL: nil, chainKey: { _ in "uninstall" },
            skipCheck: { p in p.name == "a" ? kept : nil }, onFinish: { _ in })
        _ = await waitUntil { session.isFinished }
        #expect(session.items.map(\.state) == [.skipped, .done])
        #expect(log.count("uninstall") == 1)
    }

    /// Guard: with no override the same plan does run its uninstall.
    @Test func guardRollbackUninstallRunsWithoutTheOverride() async throws {
        let (store, log) = await rig([:])
        try await runRollback(store)
        #expect(log.count("uninstall") == 1)
    }
}
