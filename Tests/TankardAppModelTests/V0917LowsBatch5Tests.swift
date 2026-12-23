import Foundation
import os
import Testing
import TankardCore
@testable import TankardAppModel

/// Someone connects after Confirm, while the App Management page or check is up.
@MainActor
struct V0917RemoteAfterConfirmTests {
    let rig = TankG443ConfirmResplitTests()

    private func open(_ session: RemoteSession, explicit: Bool = false) async throws -> (AppStore, OSAllocatedUnfairLock<RemoteSession>) {
        let probe = OSAllocatedUnfairLock(initialState: session)
        let store = await rig.store(probe: probe, gate: true)
        let kept = try rig.formula(store)
        try rig.keepOutdated(store, names: ["tailscale-app", kept.name])
        store.demoRequirePassword("tailscale-app")
        store.settings.appManagementExplained = false
        await store.requestUpgrade(explicit ? store.packages.filter { $0.name == "tailscale-app" } : nil)
        try #require(store.upgradePlan != nil)
        await store.confirmUpgradePlan()
        try #require(store.appManagementPrompt?.reason == .firstUse)
        return (store, probe)
    }

    private func expectLeftOut(_ store: AppStore) throws {
        #expect(store.upgrade == nil)
        #expect(store.appManagementPrompt == nil)
        #expect(store.showUpgradeSheet)
        let plan = try #require(store.upgradePlan)
        #expect(plan.isUpgradeAll)
        #expect(plan.remoteLeftOut.map(\.name) == ["tailscale-app"])
        #expect(plan.rows.count == 1)
    }

    @Test func continuingShowsThePlanAgain() async throws {
        let (store, probe) = try await open(RemoteSession.none)
        let ssh = TankG443ConfirmResplitTests.ssh
        probe.withLock { $0 = ssh }
        await store.appManagementContinue()
        try expectLeftOut(store)
    }

    @Test func continuingWithoutItShowsThePlanAgain() async throws {
        let (store, probe) = try await open(RemoteSession.none)
        let ssh = TankG443ConfirmResplitTests.ssh
        probe.withLock { $0 = ssh }
        await store.appManagementNotNow()
        try expectLeftOut(store)
    }

    @Test func theGrantCheckShowsThePlanAgain() async throws {
        let (store, probe) = try await open(RemoteSession.none)
        let prompt = try #require(store.appManagementPrompt)
        store.appManagementCancel()
        let ssh = TankG443ConfirmResplitTests.ssh
        probe.withLock { $0 = ssh }
        await store.startSession(.upgrade, packages: prompt.packages, fromActivity: true, grantChecked: true, origin: prompt.origin)
        try expectLeftOut(store)
    }

    /// The plan already named the cask as running while connected.
    @Test func aCaskThePlanNamedStillRuns() async throws {
        let ssh = TankG443ConfirmResplitTests.ssh
        let (store, _) = try await open(ssh, explicit: true)
        await store.appManagementContinue()
        #expect(store.upgradePlan == nil)
        #expect(store.upgrade?.items.map(\.package.name) == ["tailscale-app"])
    }

    @Test func withNobodyConnectedItRuns() async throws {
        let (store, _) = try await open(RemoteSession.none)
        await store.appManagementContinue()
        #expect(store.upgradePlan == nil)
        #expect(store.upgrade?.items.count == 2)
    }
}
