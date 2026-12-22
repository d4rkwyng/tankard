import Foundation
import os
import Testing
import TankardCore
@testable import TankardAppModel

// Round 2. A plan drops a package that gained "Skip Version"
// or "left to its own updater" only when it is Upgrade All. The baseline is
// the flags at open, and it survives revalidation and a remote resplit.
// An Upgrade All plan still drops a flag gained after open:
// upgradeAllPlanSkipRemovesOnlyThatRow_FIX and upgradeAllPlanSelfUpdateHeldLeavesUpgradeAll_FIX.
@MainActor
struct UpgradePlanSkipBaselineTests {
    func arm64Store(running: [RunningApp] = [], remote: OSAllocatedUnfairLock<RemoteSession>? = nil) async -> AppStore {
        var deps = Demo.dependencies(.arm64, pace: 0)
        deps.remoteProbeTTL = 0
        if let remote {
            deps.remoteProbe = { remote.withLock { $0 } }
        }
        let settings = testSettings()
        InsightSettings(defaults: settings.defaults).includeSelfUpdatingApps = true
        let s = AppStore(deps: deps, settings: settings)
        s.autoUpdate.conditions = FixedConditions(ac: nil, idle: nil, apps: running)
        await s.start()
        return s
    }

    static let tailscale = RunningApp(path: "/Applications/Tailscale.app", bundleID: "io.tailscale.ipn.macsys")
    static let ssh = RemoteSession(peers: [.init(service: .ssh, address: "192.0.2.1", viaTailscale: false)])

    // Why: App Management rebuilds with UpgradePlan(packages:), which leaves
    // remoteExplicit false. That list was hand-picked, so a version skipped
    // while the rebuilt plan is open must stay.
    @Test func upgradeAllR2AppManagementRebuiltPlanKeepsHandPickedSkip_FIX() async throws {
        let s = await arm64Store(running: [V085RunningAppsTests.chrome])
        let chrome = try #require(s.packages.first { $0.name == "google-chrome" && $0.isManualUpgradeTarget })
        try #require(!s.runningCaskApps([chrome]).isEmpty, "Chrome is open, so the rebuild has something new to show")
        let prompt = AppManagementPrompt(reason: .firstUse, action: .upgrade, packages: [chrome])
        let ran = s.appManagementUpgradeStillHolds(prompt, run: [chrome])
        #expect(!ran, "the open app shows the rebuilt plan instead of starting")
        let before = try #require(s.upgradePlan)
        try #require(before.rows.contains { $0.package.id == chrome.id }, "the rebuilt plan holds the hand-picked cask")
        try #require(!before.remoteExplicit, "the rebuild leaves remoteExplicit false")
        s.setVersionSkipped(chrome, true)
        let skippedNow = try #require(s.packages.first { $0.id == chrome.id })
        try #require(skippedNow.versionSkipped == true)
        s.revalidateUpgradePlan()
        let after = try #require(s.upgradePlan)
        #expect(after.rows.map(\.package.id).contains(chrome.id), "a hand-picked plan keeps a version skipped while it is open")
    }

    // Why: revalidation replaces the row's package with the current copy, so
    // un-skip then skip again looked like a new skip. The flags at open are
    // the baseline. Resplit rebuilds through makeUpgradePlan and must keep
    // that baseline rather than read the flags now. The plan stays Upgrade
    // All through those steps: another package skipped after the resplit
    // still leaves. Losing isUpgradeAll would skip that filter and keep it.
    @Test func upgradeAllR2UnskipThenReskipKeepsAlreadySkippedPackage_FIX() async throws {
        let remote = OSAllocatedUnfairLock(initialState: RemoteSession.none)
        let s = await arm64Store(remote: remote)
        let formula = try #require(s.upgradable.first { $0.kind == .formula })
        let other = try #require(s.upgradable.first { $0.kind == .formula && $0.id != formula.id })
        let tailscale = try #require(s.packages.first { $0.name == "tailscale-app" && $0.isUpgradeTarget })
        s.setVersionSkipped(formula, true)
        let skipped = try #require(s.packages.first { $0.id == formula.id })
        try #require(skipped.versionSkipped == true)
        // requestUpgradeAllPlan builds from upgradable, which leaves a skipped
        // version out. Upgrade All here is makeUpgradePlan(explicit: false)
        // with that package passed in, so the plan holds one that was already
        // skipped when it opened.
        let plan = s.makeUpgradePlan([skipped, other, tailscale], explicit: false)
        s.upgradePlan = plan
        s.showUpgradeSheet = true
        let before = try #require(s.upgradePlan)
        try #require(!before.remoteExplicit)
        try #require(before.isUpgradeAll)
        try #require(before.rows.contains { $0.package.id == skipped.id })
        try #require(before.rows.contains { $0.package.id == other.id })
        try #require(before.rows.contains { $0.package.id == tailscale.id })
        try #require(before.rows.first { $0.package.id == skipped.id }?.package.versionSkipped == true)
        s.setVersionSkipped(skipped, false)
        let cleared = try #require(s.packages.first { $0.id == skipped.id })
        try #require(cleared.versionSkipped != true)
        s.revalidateUpgradePlan()
        let midway = try #require(s.upgradePlan)
        try #require(midway.rows.map(\.package.id).contains(skipped.id), "un-skip keeps the package")
        #expect(midway.isUpgradeAll)
        let ssh = Self.ssh
        remote.withLock { $0 = ssh }
        let resplit = try #require(await s.resplitPlanForRemote(midway), "a new remote session resplits the plan")
        try #require(resplit.rows.map(\.package.id).contains(skipped.id))
        try #require(resplit.rows.map(\.package.id).contains(other.id))
        try #require(!resplit.rows.map(\.package.id).contains(tailscale.id))
        try #require(resplit.remoteLeftOut.contains { $0.id == tailscale.id })
        #expect(resplit.isUpgradeAll)
        s.upgradePlan = resplit
        s.setVersionSkipped(cleared, true)
        let skippedAgain = try #require(s.packages.first { $0.id == skipped.id })
        try #require(skippedAgain.versionSkipped == true)
        s.revalidateUpgradePlan()
        let after = try #require(s.upgradePlan)
        #expect(after.rows.map(\.package.id).contains(skipped.id), "a version skipped when the plan opened stays after un-skip and skip again")
        #expect(after.isUpgradeAll)
        // A different package, skipped only after the resplit, leaves. If the
        // plan lost isUpgradeAll, skip filtering is bypassed and this stays.
        let otherNow = try #require(s.packages.first { $0.id == other.id })
        try #require(otherNow.versionSkipped != true)
        try #require(after.rows.map(\.package.id).contains(other.id), "the other package is in the plan before its skip")
        s.setVersionSkipped(otherNow, true)
        let otherSkipped = try #require(s.packages.first { $0.id == other.id })
        try #require(otherSkipped.versionSkipped == true)
        s.revalidateUpgradePlan()
        let dropped = try #require(s.upgradePlan)
        #expect(dropped.isUpgradeAll)
        #expect(dropped.rows.map(\.package.id).contains(skipped.id))
        #expect(!dropped.rows.map(\.package.id).contains(other.id), "a package skipped after the resplit leaves an Upgrade All plan")
    }

    // Why: the old check that a skipped row's app was gone passed with no
    // app running. Chrome is open and listed before the skip, then both the
    // row and the app leave.
    @Test func upgradeAllR2RunningAppListedBeforeSkipLeavesUpgradeAll() async throws {
        let s = await arm64Store(running: [V085RunningAppsTests.chrome])
        let chrome = try #require(s.packages.first { $0.name == "google-chrome" && $0.isUpgradeTarget })
        await s.requestUpgradeAllPlan()
        let before = try #require(s.upgradePlan)
        try #require(!before.remoteExplicit)
        try #require(before.rows.contains { $0.package.id == chrome.id })
        try #require(before.runningApps.contains { $0.packageID == chrome.id }, "the plan lists Chrome before the skip")
        let rest = before.rows.map(\.package.id).filter { $0 != chrome.id }
        s.setVersionSkipped(chrome, true)
        let skippedNow = try #require(s.packages.first { $0.id == chrome.id })
        try #require(skippedNow.versionSkipped == true)
        s.revalidateUpgradePlan()
        let after = try #require(s.upgradePlan)
        #expect(!after.rows.map(\.package.id).contains(chrome.id))
        #expect(after.rows.map(\.package.id) == rest)
        #expect(!after.runningApps.contains { $0.packageID == chrome.id })
    }

    // Why: the same absence check for a cask left to its own updater passed
    // with Tailscale not running. It is open and listed, then the hold drops
    // the row and the app.
    @Test func upgradeAllR2RunningAppListedBeforeHoldLeavesUpgradeAll() async throws {
        let s = await arm64Store(running: [Self.tailscale])
        let ts = try #require(s.packages.first { $0.name == "tailscale-app" })
        try #require(ts.isUpgradeTarget && ts.selfUpdateHeld != true)
        await s.requestUpgradeAllPlan()
        let before = try #require(s.upgradePlan)
        try #require(!before.remoteExplicit)
        try #require(before.rows.contains { $0.package.id == ts.id })
        try #require(before.runningApps.contains { $0.packageID == ts.id }, "the plan lists Tailscale before the hold")
        s.setSelfUpdatePolicy(ts, .app)
        let held = try #require(s.packages.first { $0.id == ts.id })
        try #require(held.selfUpdateHeld == true)
        s.revalidateUpgradePlan()
        let after = try #require(s.upgradePlan)
        #expect(!after.rows.map(\.package.id).contains(ts.id))
        #expect(!after.runningApps.contains { $0.packageID == ts.id })
    }

    // Why: a remote Upgrade All plan lists a class A cask in remoteLeftOut
    // and the runnable subset before the skip, then both lose it. remoteSafe
    // stays empty on Upgrade All (that cask is left out, not run with
    // --no-quit), so an absence check there cannot be a precondition.
    @Test func upgradeAllR2RemoteLeftOutListedBeforeSkipLeaves() async throws {
        let remote = OSAllocatedUnfairLock(initialState: Self.ssh)
        var deps = Demo.dependencies(.arm64, pace: 0)
        deps.remoteProbe = { remote.withLock { $0 } }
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
        try #require(!before.remoteLeftOut.isEmpty)
        try #require(before.remoteLeftOutRunnable.contains { $0.id == ts.id }, "the left-out cask is runnable before the skip")
        let restLeft = before.remoteLeftOut.map(\.id).filter { $0 != ts.id }
        let restRunnable = before.remoteLeftOutRunnable.map(\.id).filter { $0 != ts.id }
        s.setVersionSkipped(ts, true)
        let skippedNow = try #require(s.packages.first { $0.id == ts.id })
        try #require(skippedNow.versionSkipped == true)
        s.revalidateUpgradePlan()
        let after = try #require(s.upgradePlan)
        #expect(after.remoteLeftOut.map(\.id) == restLeft)
        #expect(after.remoteLeftOutRunnable.map(\.id) == restRunnable)
    }
}
