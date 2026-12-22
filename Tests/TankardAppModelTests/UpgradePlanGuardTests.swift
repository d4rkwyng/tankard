import Foundation
import Testing
import TankardCore
@testable import TankardAppModel

// Guards. An open Upgrade All plan drops a package that became
// skipped, or was left to its own updater, after the plan was made. A version
// that was already skipped stays, and a hand-picked list (remoteExplicit) keeps
// today's behavior. The _FIX tests fail until revalidateUpgradePlan applies that.
@MainActor
struct UpgradePlanGuardTests {
    /// The plan requestUpgrade([package]) would show. A bottle formula starts
    /// at once, so the plan is assigned the way the other store tests do.
    @discardableResult
    func openHandPicked(_ s: AppStore, _ package: Package) async throws -> UpgradePlan {
        var shown = UpgradePlan(packages: [package], classifier: s.deps.classifier)
        shown.runningApps = s.runningCaskApps([package])
        if shown.needsConfirmation {
            await s.requestUpgrade([package])
        } else {
            s.upgradePlan = UpgradePlan(packages: [package], classifier: s.deps.classifier)
        }
        let plan = try #require(s.upgradePlan, "the hand-picked plan is open")
        try #require(plan.rows.contains { $0.package.id == package.id }, "\(package.name) is in the plan")
        return plan
    }

    func startsAtOnce(_ s: AppStore, _ package: Package) -> Bool {
        var plan = UpgradePlan(packages: [package], classifier: s.deps.classifier)
        plan.runningApps = s.runningCaskApps([package])
        return !plan.needsConfirmation
    }

    // A version skipped before the plan was made still upgrades by hand, including
    // a hand-picked plan whose remoteExplicit stays false.
    @Test func upgradeAllPlanSkippedBeforeHandPickedPlanStays() async throws {
        let s = AppStore(deps: Demo.dependencies(.intelbrew, pace: 0), settings: testSettings())
        await s.start()
        let target = try #require(s.upgradable.first { startsAtOnce(s, $0) }, "the demo has an upgrade that starts at once")
        s.setVersionSkipped(target, true)
        let skipped = try #require(s.packages.first { $0.id == target.id })
        try #require(skipped.versionSkipped == true)
        let before = try await openHandPicked(s, skipped)
        try #require(!before.remoteExplicit)
        try #require(before.rows.first { $0.package.id == skipped.id }?.package.versionSkipped == true)
        s.revalidateUpgradePlan()
        let after = try #require(s.upgradePlan)
        #expect(after.rows.map(\.package.id).contains(skipped.id))
    }

    // Revalidation with nothing newly skipped leaves an Upgrade All plan's rows as they are.
    @Test func upgradeAllPlanRevalidateKeepsRowsWhenNothingSkipped() async throws {
        let s = AppStore(deps: Demo.dependencies(.intelbrew, pace: 0), settings: testSettings())
        await s.start()
        #expect(s.upgradable.count >= 2, "the demo needs several upgrades")
        await s.requestUpgradeAllPlan()
        let before = try #require(s.upgradePlan)
        let ids = before.rows.map(\.package.id)
        try #require(ids.count >= 2)
        try #require(!before.remoteExplicit)
        s.revalidateUpgradePlan()
        let after = try #require(s.upgradePlan)
        #expect(after.rows.map(\.package.id) == ids)
    }

    // Skipping one row of an open Upgrade All plan drops that row and leaves the others.
    @Test func upgradeAllPlanSkipRemovesOnlyThatRow_FIX() async throws {
        let s = AppStore(deps: Demo.dependencies(.intelbrew, pace: 0), settings: testSettings())
        await s.start()
        #expect(s.upgradable.count >= 2, "the demo needs several upgrades")
        await s.requestUpgradeAllPlan()
        let before = try #require(s.upgradePlan)
        try #require(before.rows.count >= 2)
        try #require(!before.remoteExplicit)
        let victim = before.rows[0].package
        let rest = before.rows.dropFirst().map(\.package.id)
        s.setVersionSkipped(victim, true)
        let skippedNow = try #require(s.packages.first { $0.id == victim.id })
        try #require(skippedNow.versionSkipped == true)
        s.revalidateUpgradePlan()
        let after = try #require(s.upgradePlan)
        #expect(!after.rows.map(\.package.id).contains(victim.id))
        #expect(after.rows.map(\.package.id) == rest)
        // No open app and no remote session here, so absence checks on
        // runningApps and the remote lists passed even with the filters
        // removed. Those lists are checked in UpgradePlanSkipBaselineTests, where
        // the app and the session are real first. Upgrade All also leaves
        // remoteSafe and remoteDeferred empty, so this row was never in them.
    }

    // An explicit selection keeps a version skipped while its plan is open.
    @Test func upgradeAllPlanExplicitPlanKeepsSkipMadeWhileOpen() async throws {
        let s = AppStore(deps: Demo.dependencies(.intelbrew, pace: 0), settings: testSettings())
        await s.start()
        let ruby = try #require(s.upgradable.first { $0.name == "ruby" })
        var preview = UpgradePlan(packages: [ruby], classifier: s.deps.classifier)
        preview.runningApps = s.runningCaskApps([ruby])
        try #require(preview.needsConfirmation, "ruby's upgrade shows the plan")
        await s.requestUpgrade([ruby])
        let before = try #require(s.upgradePlan)
        try #require(before.remoteExplicit)
        try #require(before.rows.contains { $0.package.id == ruby.id })
        s.setVersionSkipped(ruby, true)
        let skippedNow = try #require(s.packages.first { $0.id == ruby.id })
        try #require(skippedNow.versionSkipped == true)
        s.revalidateUpgradePlan()
        let after = try #require(s.upgradePlan)
        #expect(after.rows.map(\.package.id).contains(ruby.id))
        #expect(after.remoteExplicit)
    }

    // A cask already left to its own updater stays in a hand-picked plan built
    // with remoteExplicit false, the way appManagementUpgradeStillHolds builds one.
    @Test func upgradeAllPlanHeldBeforeHandPickedPlanStays() async throws {
        let s = AppStore(deps: Demo.dependencies(.arm64, pace: 0), settings: testSettings())
        await s.start()
        let ts = try #require(s.packages.first { $0.name == "tailscale-app" })
        try #require(ts.selfUpdateHeld == true && ts.isManualUpgradeTarget)
        s.upgradePlan = UpgradePlan(packages: [ts], classifier: s.deps.classifier)
        let before = try #require(s.upgradePlan)
        try #require(!before.remoteExplicit)
        try #require(before.rows.first { $0.package.id == ts.id }?.package.selfUpdateHeld == true)
        s.revalidateUpgradePlan()
        let after = try #require(s.upgradePlan)
        #expect(after.rows.map(\.package.id).contains(ts.id))
    }

    // A cask left to its own updater after an Upgrade All plan opened leaves that plan.
    @Test func upgradeAllPlanSelfUpdateHeldLeavesUpgradeAll_FIX() async throws {
        let settings = testSettings()
        InsightSettings(defaults: settings.defaults).includeSelfUpdatingApps = true
        let s = AppStore(deps: Demo.dependencies(.arm64, pace: 0), settings: settings)
        await s.start()
        let ts = try #require(s.packages.first { $0.name == "tailscale-app" })
        try #require(ts.isUpgradeTarget && ts.selfUpdateHeld != true)
        await s.requestUpgradeAllPlan()
        let before = try #require(s.upgradePlan)
        try #require(!before.remoteExplicit)
        try #require(before.rows.count >= 2)
        try #require(before.rows.contains { $0.package.id == ts.id })
        try #require(before.rows.first { $0.package.id == ts.id }?.package.selfUpdateHeld != true)
        let rest = before.rows.map(\.package.id).filter { $0 != ts.id }
        s.setSelfUpdatePolicy(ts, .app)
        let held = try #require(s.packages.first { $0.id == ts.id })
        try #require(held.selfUpdateHeld == true)
        s.revalidateUpgradePlan()
        let after = try #require(s.upgradePlan)
        #expect(!after.rows.map(\.package.id).contains(ts.id))
        #expect(after.rows.map(\.package.id) == rest)
        // Tailscale is not running in this demo. The open-app check is
        // upgradeAllR2RunningAppListedBeforeHoldLeavesUpgradeAll.
    }

    // A version skipped while an Upgrade All plan is open leaves the remote
    // left-out list, and the runnable subset taken from it.
    @Test func upgradeAllPlanSkipDropsLeftOutCask_FIX() async throws {
        var deps = Demo.dependencies(.arm64, pace: 0)
        deps.remoteProbe = { RemoteSession(peers: [.init(service: .ssh, address: "192.0.2.1", viaTailscale: false)]) }
        deps.guiSession = { true }
        deps.remoteProbeTTL = 0
        let settings = testSettings()
        InsightSettings(defaults: settings.defaults).includeSelfUpdatingApps = true
        let s = AppStore(deps: deps, settings: settings)
        await s.start()
        await s.requestUpgradeAllPlan()
        let before = try #require(s.upgradePlan)
        try #require(!before.remoteExplicit)
        let ts = try #require(before.remoteLeftOut.first { $0.name == "tailscale-app" })
        let restLeft = before.remoteLeftOut.map(\.id).filter { $0 != ts.id }
        let restRunnable = before.remoteLeftOutRunnable.map(\.id).filter { $0 != ts.id }
        try #require(before.remoteLeftOutRunnable.contains { $0.id == ts.id })
        let rowIDs = before.rows.map(\.package.id)
        s.setVersionSkipped(ts, true)
        let skippedNow = try #require(s.packages.first { $0.id == ts.id })
        try #require(skippedNow.versionSkipped == true)
        s.revalidateUpgradePlan()
        let after = try #require(s.upgradePlan)
        #expect(after.rows.map(\.package.id) == rowIDs)
        #expect(after.remoteLeftOut.map(\.id) == restLeft)
        #expect(after.remoteLeftOutRunnable.map(\.id) == restRunnable)
        // remoteSafe stays empty on Upgrade All: this cask is remoteLeftOut,
        // which the requires above already list before the skip. An absence
        // check on remoteSafe passed even with that filter removed.
    }
}
