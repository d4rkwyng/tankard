import Foundation
import os
import Testing
import TankardCore
@testable import TankardAppModel

// tank-j1b: Resume and Retry pass confirmedLeftOut so a left-out row already
// confirmed for that (id, targetVersion) does not force the plan sheet again.
// A newer currentVersion still does, and refresh/revalidate keep the set.

@MainActor
struct V0912ConfirmedLeftOutTests {
    func intelStore(failFirstUpgrade: Bool = false) async throws -> AppStore {
        var deps = Demo.dependencies(.intelbrew, pace: 0)
        deps.appManagementGate = false
        if failFirstUpgrade {
            let demo = deps.streamRunner
            let calls = CallLog()
            deps.streamRunner = FakeStreamRunner(log: calls) { args, out in
                if args.first == "upgrade", calls.count("upgrade") == 1 {
                    out(Data("curl: (6) Could not resolve host: ghcr.io\n".utf8))
                    return 1
                }
                return try await demo.stream("/usr/local/bin/brew", args, environment: [:], output: out)
            }
        }
        let settings = testSettings()
        settings.appManagementExplained = true
        let s = AppStore(deps: deps, settings: settings)
        await s.start()
        #expect(s.upgradable.count >= 3, "the demo needs several upgrades")
        return s
    }

    func quietFormula(_ s: AppStore) throws -> Package {
        try #require(s.upgradable.first {
            $0.kind == .formula && !UpgradePlan(packages: [$0], classifier: s.deps.classifier).needsConfirmation
        })
    }

    func skippedQuiet(_ s: AppStore) throws -> Package {
        let up = try quietFormula(s)
        s.setVersionSkipped(up, true)
        return try #require(s.packages.first { $0.id == up.id })
    }

    func bumpVersion(_ s: AppStore, _ p: Package, to version: String) throws -> Package {
        var r = try #require(s.report)
        let i = try #require(r.packages.firstIndex { $0.id == p.id })
        r.packages[i].currentVersion = version
        r.packages[i].upgradeAvailable = true
        s.report = r
        s.setVersionSkipped(try #require(s.packages.first { $0.id == p.id }), true)
        return try #require(s.packages.first { $0.id == p.id })
    }

    @Test func confirmedLeftOutLetsAQuietSkippedUpgradeStart() async throws {
        let s = try await intelStore()
        let skipped = try skippedQuiet(s)
        await s.requestUpgrade([skipped])
        #expect(s.upgradePlan != nil, "the first explicit pick still asks")
        s.cancelUpgradePlan()
        await s.requestUpgrade([skipped], confirmedLeftOut: UpgradePlan.leftOutKeys([skipped]))
        #expect(s.upgradePlan == nil)
        let session = try #require(s.upgrade)
        #expect(session.items.map(\.package.id) == [skipped.id])
        #expect(await waitUntil { session.isFinished })
    }

    @Test func aNewerVersionOfAConfirmedLeftOutRowStillForcesThePlan() async throws {
        let s = try await intelStore()
        let skipped = try skippedQuiet(s)
        let confirmed = UpgradePlan.leftOutKeys([skipped])
        let newer = try bumpVersion(s, skipped, to: "99.0.0")
        #expect(newer.currentVersion == "99.0.0")
        #expect(newer.versionSkipped == true)
        await s.requestUpgrade([newer], confirmedLeftOut: confirmed)
        let plan = try #require(s.upgradePlan)
        #expect(plan.needsConfirmation)
        #expect(plan.upgradeAllLeftOut.map(\.id) == [skipped.id])
        #expect(s.upgrade == nil)
    }

    @Test func retryDoesNotReForceThePlanForTheSameLeftOutVersion() async throws {
        let s = try await intelStore(failFirstUpgrade: true)
        let skipped = try skippedQuiet(s)
        await s.requestUpgrade([skipped])
        #expect(s.upgradePlan != nil)
        await s.confirmUpgradePlan()
        let first = try #require(s.upgrade)
        #expect(await waitUntil { first.isFinished && !s.isRefreshing })
        #expect(first.retryableItems.map(\.package.id) == [skipped.id])
        await s.retryInSheet()
        #expect(s.upgradePlan == nil, "Retry already confirmed this left-out version")
        let again = try #require(s.upgrade)
        #expect(again !== first)
        #expect(again.items.map(\.package.id) == [skipped.id])
        #expect(await waitUntil { again.isFinished })
    }

    @Test func retryForcesThePlanWhenTheLeftOutVersionMoved() async throws {
        let s = try await intelStore(failFirstUpgrade: true)
        let skipped = try skippedQuiet(s)
        await s.requestUpgrade([skipped])
        await s.confirmUpgradePlan()
        let first = try #require(s.upgrade)
        #expect(await waitUntil { first.isFinished && !s.isRefreshing })
        _ = try bumpVersion(s, skipped, to: "99.0.0")
        await s.retryInSheet()
        let plan = try #require(s.upgradePlan)
        #expect(plan.rows.map(\.package.id) == [skipped.id])
        #expect(plan.needsConfirmation)
        #expect(s.upgrade === first)
    }

    @Test func interruptedResumeDoesNotReForceThePlanForTheSameLeftOutVersion() async throws {
        let s = try await intelStore()
        let skipped = try skippedQuiet(s)
        s.interruptedRun = InterruptedRunOffer(packages: [skipped], total: 1,
                                               skippedWhenOpened: [skipped.id], heldWhenOpened: [])
        await s.interruptedRunConfirm()
        #expect(s.upgradePlan == nil, "Resume already confirmed this left-out version")
        let session = try #require(s.upgrade)
        #expect(session.items.map(\.package.id) == [skipped.id])
        #expect(await waitUntil { session.isFinished })
    }

    @Test func interruptedResumeForcesThePlanWhenTheLeftOutVersionMoved() async throws {
        let s = try await intelStore()
        let skipped = try skippedQuiet(s)
        s.interruptedRun = InterruptedRunOffer(packages: [skipped], total: 1,
                                               skippedWhenOpened: [skipped.id], heldWhenOpened: [])
        _ = try bumpVersion(s, skipped, to: "99.0.0")
        await s.interruptedRunConfirm()
        let plan = try #require(s.upgradePlan)
        #expect(plan.rows.map(\.package.currentVersion) == ["99.0.0"])
        #expect(plan.needsConfirmation)
        #expect(s.upgrade == nil)
    }

    @Test func appManagementResumePassesConfirmedLeftOut() async throws {
        let s = try await intelStore()
        let skipped = try skippedQuiet(s)
        s.appManagementResume = AppManagementResume(action: .upgrade, packages: [skipped], dropped: [])
        s.showUpgradeSheet = true
        await s.appManagementResumeConfirm()
        #expect(s.upgradePlan == nil, "Resume already confirmed this left-out version")
        let session = try #require(s.upgrade)
        #expect(session.items.map(\.package.id) == [skipped.id])
        #expect(await waitUntil { session.isFinished })
    }

    @Test func appManagementResumeShowsThePlanWhenTargetsChanged() async throws {
        let s = try await intelStore()
        let skipped = try skippedQuiet(s)
        s.appManagementResume = AppManagementResume(action: .upgrade, packages: [skipped], dropped: [])
        s.showUpgradeSheet = true
        _ = try bumpVersion(s, skipped, to: "99.0.0")
        await s.appManagementResumeConfirm()
        let plan = try #require(s.upgradePlan)
        #expect(plan.remoteExplicit)
        #expect(plan.confirmedLeftOut == UpgradePlan.leftOutKeys([skipped]))
        #expect(plan.needsConfirmation)
        #expect(s.upgrade == nil)
    }

    @Test func revalidateKeepsConfirmedLeftOut() async throws {
        let s = try await intelStore()
        let skipped = try skippedQuiet(s)
        await s.requestUpgrade([skipped])
        var plan = try #require(s.upgradePlan)
        plan.confirmedLeftOut = UpgradePlan.leftOutKeys([skipped])
        s.upgradePlan = plan
        s.revalidateUpgradePlan()
        let after = try #require(s.upgradePlan)
        #expect(after.confirmedLeftOut == plan.confirmedLeftOut)
        #expect(after.remoteExplicit)
        #expect(after.upgradeAllLeftOut.map(\.id) == [skipped.id])
    }

    @Test func revalidateWithANewerLeftOutVersionStillNeedsConfirmation() async throws {
        let s = try await intelStore()
        let skipped = try skippedQuiet(s)
        await s.requestUpgrade([skipped])
        var plan = try #require(s.upgradePlan)
        plan.confirmedLeftOut = UpgradePlan.leftOutKeys([skipped])
        s.upgradePlan = plan
        _ = try bumpVersion(s, skipped, to: "99.0.0")
        s.revalidateUpgradePlan()
        let after = try #require(s.upgradePlan)
        #expect(after.confirmedLeftOut == plan.confirmedLeftOut)
        #expect(after.rows.map(\.package.currentVersion) == ["99.0.0"])
        #expect(after.needsConfirmation)
    }

    @Test func confirmResplitKeepsConfirmedLeftOut() async throws {
        let probe = OSAllocatedUnfairLock(initialState: RemoteSession.none)
        var deps = Demo.dependencies(.arm64, pace: 0)
        deps.appManagementGate = false
        deps.remoteProbe = { probe.withLock { $0 } }
        deps.guiSession = { true }
        deps.remoteProbeTTL = 0
        let settings = testSettings()
        settings.appManagementExplained = true
        let s = AppStore(deps: deps, settings: settings)
        s.autoUpdate.conditions = FixedConditions(ac: nil, idle: nil, apps: [])
        await s.start()
        let ts = try #require(s.packages.first { $0.name == "tailscale-app" && $0.isManualUpgradeTarget })
        await s.requestUpgrade([ts])
        var plan = try #require(s.upgradePlan)
        plan.confirmedLeftOut = UpgradePlan.leftOutKeys([ts])
        s.upgradePlan = plan
        let ssh = RemoteSession(peers: [.init(service: .ssh, address: "192.168.64.1", viaTailscale: false)])
        probe.withLock { $0 = ssh }
        await s.confirmUpgradePlan()
        let after = try #require(s.upgradePlan)
        #expect(after.confirmedLeftOut == plan.confirmedLeftOut)
        #expect(after.remoteExplicit)
    }
}
