import Foundation
import os
import Testing
import TankardCore
@testable import TankardAppModel

// tank-g44-3: Confirm used to return as soon as revalidateUpgradePlan
// reported a list change, before resplitPlanForRemote. Revalidate only
// filters the remote split from when the sheet opened, so a session that
// started or ended meanwhile stayed stale: leftover "Nothing to upgrade
// from here", or targets still held back after the session ended.
@MainActor
struct TankG443ConfirmResplitTests {
    static let ssh = V0910RemoteSafeTests.ssh
    static let listChangedNote = String(localized: "Homebrew's list changed while this was open. The plan now shows what is still outdated.")
    static let everythingNote = String(localized: "Everything in this plan was upgraded or removed meanwhile. Nothing is left to upgrade.")

    /// Probe is reused for an hour, so only Confirm's own fresh reading
    /// sees a session that started or ended while the sheet was open.
    func store(probe: OSAllocatedUnfairLock<RemoteSession>, tokens: String = "", gate: Bool = false) async -> AppStore {
        var deps = Demo.dependencies(.arm64, pace: 0)
        deps.appManagementGate = gate
        deps.askpassHelper = AdminPasswordTests.helper
        deps.remoteProbe = { probe.withLock { $0 } }
        deps.guiSession = { true }
        deps.remoteProbeTTL = 3600
        let settings = testSettings()
        settings.appManagementExplained = true
        let insights = InsightSettings(defaults: settings.defaults)
        insights.includeSelfUpdatingApps = true
        insights.connectionCriticalCasks = tokens
        let store = AppStore(deps: deps, settings: settings)
        await store.start()
        return store
    }

    func markUpgraded(_ store: AppStore, _ p: Package) throws {
        var r = try #require(store.report)
        let i = try #require(r.packages.firstIndex { $0.id == p.id })
        r.packages[i].installedVersion = p.currentVersion ?? "9"
        r.packages[i].installedVersions = [r.packages[i].installedVersion]
        r.packages[i].upgradeAvailable = false
        store.report = r
    }

    func keepOutdated(_ store: AppStore, names: Set<String>) throws {
        var report = try #require(store.report)
        for i in report.packages.indices where !names.contains(report.packages[i].name) {
            report.packages[i].upgradeAvailable = false
        }
        store.report = report
    }

    func stampPlan(_ store: AppStore, hidden: Package.ID) throws -> UpgradePlan {
        store.setPlanSkipCompiling(true)
        var plan = try #require(store.upgradePlan)
        plan.hiddenIDs = [hidden]
        store.upgradePlan = plan
        return try #require(store.upgradePlan)
    }

    /// A report write revalidates an open plan. Putting the opened plan
    /// back leaves Confirm's own revalidateUpgradePlan to report the change.
    func showStalePlan(_ store: AppStore, _ opened: UpgradePlan) {
        var stale = opened
        stale.changedNote = nil
        store.upgradePlan = stale
        store.showUpgradeSheet = true
    }

    func formula(_ store: AppStore, besides: Package.ID? = nil) throws -> Package {
        try #require(store.upgradable.first { $0.kind == .formula && $0.id != besides })
    }

    // Why: Upgrade All while remote left Tailscale out and kept a formula.
    // The formula was upgraded and the session ended. Revalidate drops the
    // formula and leaves the stale remote split, so the sheet would stay
    // "Nothing to upgrade from here" unless Confirm re-splits first.
    @Test func listChangeAndRemoteEndResplitsNothingFromHere() async throws {
        let probe = OSAllocatedUnfairLock(initialState: Self.ssh)
        let store = await store(probe: probe)
        let victim = try formula(store)
        try keepOutdated(store, names: ["tailscale-app", victim.name])
        let gone = try #require(store.packages.first { $0.id == victim.id && $0.isManualUpgradeTarget })
        let ts = try #require(store.packages.first { $0.name == "tailscale-app" && $0.isManualUpgradeTarget })
        await store.requestUpgrade()
        let opened = try stampPlan(store, hidden: gone.id)
        try #require(opened.rows.map(\.package.id) == [gone.id])
        try #require(opened.remoteLeftOut.map(\.id) == [ts.id])
        try #require(!opened.nothingFromHere)
        try markUpgraded(store, gone)
        showStalePlan(store, opened)
        probe.withLock { $0 = RemoteSession.none }
        await store.confirmUpgradePlan()
        #expect(store.upgrade == nil)
        #expect(!store.isUpgrading)
        let plan = try #require(store.upgradePlan)
        #expect(store.showUpgradeSheet)
        #expect(plan.id == opened.id)
        #expect(plan.skipCompiling)
        #expect(plan.hiddenIDs == [gone.id])
        #expect(plan.changedNote == Self.everythingNote)
        #expect(!plan.rows.map(\.package.id).contains(gone.id))
        #expect(plan.rows.map(\.package.id) == [ts.id])
        #expect(plan.remoteLeftOut.isEmpty)
        #expect(!plan.nothingFromHere)
    }

    // Why: a class B cask was deferred while remote, and a formula in the
    // same plan was upgraded meanwhile. After the session ends, Confirm
    // must re-split so the cask is no longer held back, without restoring
    // the upgraded formula.
    @Test func listChangeAndRemoteEndPutsHeldBackTargetsOnThePlan() async throws {
        let probe = OSAllocatedUnfairLock(initialState: Self.ssh)
        let store = await store(probe: probe, tokens: "google-chrome")
        let chrome = try #require(store.packages.first { $0.name == "google-chrome" && $0.isManualUpgradeTarget })
        let gone = try formula(store)
        await store.requestUpgradeInActivity([chrome, gone], forceConfirmation: true)
        let opened = try stampPlan(store, hidden: gone.id)
        try #require(opened.remoteDeferred.map(\.id) == [chrome.id])
        try #require(opened.rows.map(\.package.id) == [gone.id])
        try markUpgraded(store, gone)
        showStalePlan(store, opened)
        probe.withLock { $0 = RemoteSession.none }
        await store.confirmUpgradePlan()
        #expect(store.upgrade == nil)
        #expect(!store.isUpgrading)
        let plan = try #require(store.upgradePlan)
        #expect(plan.id == opened.id)
        #expect(plan.skipCompiling)
        #expect(plan.hiddenIDs == [gone.id])
        #expect(plan.changedNote == Self.everythingNote)
        #expect(!plan.rows.map(\.package.id).contains(gone.id))
        #expect(plan.rows.map(\.package.id) == [chrome.id])
        #expect(plan.remoteDeferred.isEmpty)
        #expect(!plan.waitsForThisMac)
    }

    // Why: Upgrade All opened locally with Tailscale in the rows. A formula
    // was upgraded and a remote session started. Revalidate drops the
    // formula but keeps Tailscale in the rows unless Confirm re-splits.
    @Test func listChangeAndRemoteStartLeavesCriticalCaskOut() async throws {
        let probe = OSAllocatedUnfairLock(initialState: RemoteSession.none)
        let store = await store(probe: probe)
        let gone = try formula(store)
        let kept = try formula(store, besides: gone.id)
        try keepOutdated(store, names: ["tailscale-app", gone.name, kept.name])
        let goneNow = try #require(store.packages.first { $0.id == gone.id && $0.isManualUpgradeTarget })
        let keptNow = try #require(store.packages.first { $0.id == kept.id && $0.isManualUpgradeTarget })
        let ts = try #require(store.packages.first { $0.name == "tailscale-app" && $0.isManualUpgradeTarget })
        store.demoRequirePassword("tailscale-app")
        await store.requestUpgrade()
        let opened = try stampPlan(store, hidden: keptNow.id)
        try #require(opened.rows.contains { $0.package.id == ts.id })
        try #require(opened.rows.contains { $0.package.id == goneNow.id })
        try #require(opened.remoteLeftOut.isEmpty)
        try markUpgraded(store, goneNow)
        showStalePlan(store, opened)
        let ssh = Self.ssh
        probe.withLock { $0 = ssh }
        await store.confirmUpgradePlan()
        #expect(store.upgrade == nil)
        #expect(!store.isUpgrading)
        let plan = try #require(store.upgradePlan)
        #expect(store.showUpgradeSheet)
        #expect(plan.id == opened.id)
        #expect(plan.skipCompiling)
        #expect(plan.hiddenIDs == [keptNow.id])
        #expect(plan.changedNote == Self.listChangedNote)
        #expect(!plan.rows.map(\.package.id).contains(goneNow.id))
        #expect(plan.rows.map(\.package.id).contains(keptNow.id))
        #expect(!plan.rows.map(\.package.id).contains(ts.id))
        #expect(plan.remoteLeftOut.map(\.id) == [ts.id])
    }

    // Why: the Homebrew list did not change, but a remote session started.
    // Confirm still re-splits, shows the new split, and runs nothing.
    @Test func unchangedPlanResplitsWhenRemoteStarts() async throws {
        let probe = OSAllocatedUnfairLock(initialState: RemoteSession.none)
        let store = await store(probe: probe)
        let kept = try formula(store)
        try keepOutdated(store, names: ["tailscale-app", kept.name])
        store.demoRequirePassword("tailscale-app")
        await store.requestUpgrade()
        let opened = try stampPlan(store, hidden: kept.id)
        try #require(opened.changedNote == nil)
        try #require(opened.remoteLeftOut.isEmpty)
        let ssh = Self.ssh
        probe.withLock { $0 = ssh }
        await store.confirmUpgradePlan()
        #expect(store.upgrade == nil)
        #expect(!store.isUpgrading)
        let plan = try #require(store.upgradePlan)
        #expect(plan.id == opened.id)
        #expect(plan.skipCompiling)
        #expect(plan.hiddenIDs == opened.hiddenIDs)
        #expect(plan.changedNote == nil)
        #expect(plan.rows.allSatisfy { $0.package.name != "tailscale-app" })
        #expect(plan.remoteLeftOut.contains { $0.name == "tailscale-app" })
    }

    // Why: the Homebrew list did not change and the remote split still
    // holds. Confirm runs the plan as before.
    @Test func unchangedPlanRunsWhenSplitHolds() async throws {
        let probe = OSAllocatedUnfairLock(initialState: RemoteSession.none)
        let store = await store(probe: probe)
        let kept = try formula(store)
        try keepOutdated(store, names: [kept.name])
        let target = try #require(store.packages.first { $0.id == kept.id && $0.isManualUpgradeTarget })
        await store.requestUpgradeInActivity([target], forceConfirmation: true)
        let opened = try #require(store.upgradePlan)
        try #require(opened.rows.map(\.package.id) == [target.id])
        await store.confirmUpgradePlan()
        let session = try #require(store.upgrade)
        #expect(session.items.map(\.package.id) == [target.id])
        #expect(store.upgradePlan == nil)
        await #expect(waitUntil { session.isFinished })
    }

    // Why: Confirm's revalidate reports a list change and the remote split
    // still holds. Nothing runs, and the note stays.
    @Test func listChangeWithUnchangedSplitKeepsTheNoteAndRunsNothing() async throws {
        let probe = OSAllocatedUnfairLock(initialState: RemoteSession.none)
        let store = await store(probe: probe)
        let gone = try formula(store)
        let kept = try formula(store, besides: gone.id)
        await store.requestUpgradeInActivity([gone, kept], forceConfirmation: true)
        let opened = try stampPlan(store, hidden: kept.id)
        try markUpgraded(store, gone)
        showStalePlan(store, opened)
        await store.confirmUpgradePlan()
        #expect(store.upgrade == nil)
        #expect(!store.isUpgrading)
        let plan = try #require(store.upgradePlan)
        #expect(plan.id == opened.id)
        #expect(plan.skipCompiling)
        #expect(plan.hiddenIDs == [kept.id])
        #expect(plan.changedNote == Self.listChangedNote)
        #expect(plan.rows.map(\.package.id) == [kept.id])
        #expect(!plan.rows.map(\.package.id).contains(gone.id))
    }
}
