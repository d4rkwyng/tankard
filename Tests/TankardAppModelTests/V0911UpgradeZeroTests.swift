import Foundation
import Testing
import TankardCore
@testable import TankardAppModel

/// 0.9.11: Upgrade All with every candidate left out (connected remotely)
/// is an explanation with one OK, never an "Upgrade 0" confirmation.
@MainActor
struct V0911UpgradeZeroTests {
    static let remote = V0910RemoteSafeTests.ssh

    func cask(_ name: String) -> Package {
        var p = pkg(name, kind: .cask, apps: ["/Applications/\(name).app"])
        p.installsPkg = true
        return p
    }

    func policy(gui: Bool = true, remote: RemoteSession = ssh) -> RemotePolicy {
        RemotePolicy(remote: remote, userTokens: [], guiSession: gui)
    }
    static let ssh = V0910RemoteSafeTests.ssh

    func store(remote: RemoteSession = ssh, gui: Bool = true) async -> AppStore {
        var deps = Demo.dependencies(.arm64, pace: 0)
        deps.appManagementGate = false
        deps.remoteProbe = { remote }
        deps.guiSession = { gui }
        deps.remoteProbeTTL = 0
        let settings = testSettings()
        settings.appManagementExplained = true
        let store = AppStore(deps: deps, settings: settings)
        await store.start()
        await store.refreshRemotePolicy()
        return store
    }

    @Test func everyCandidateLeftOutIsNotAnUpgradeZeroPlan() async throws {
        let store = await store()
        let plan = store.makeUpgradePlan([cask("tailscale-app")], explicit: false)
        #expect(plan.rows.isEmpty && plan.remoteLeftOut.map(\.name) == ["tailscale-app"])
        #expect(plan.nothingFromHere && !plan.waitsForThisMac)
        #expect(plan.toRun.isEmpty)
        #expect(plan.needsConfirmation, "the sheet still opens: it is the explanation")
        #expect(plan.remoteLeftOutRunnable.map(\.name) == ["tailscale-app"])
        #expect(RemoteUpgrade.nothingFromHereTitle == "Nothing to upgrade from here")
    }

    @Test func theSheetOnlyEverOffersOKWhenNothingRuns() async throws {
        // The view shows OK instead of Cancel/Upgrade exactly when `nothingFromHere`.
        let store = await store()
        let mixed = store.makeUpgradePlan([cask("tailscale-app"), cask("iterm2")], explicit: false)
        #expect(!mixed.nothingFromHere && mixed.rows.map(\.package.name) == ["iterm2"])
        let local = await self.store(remote: .none)
        let notRemote = local.makeUpgradePlan([cask("tailscale-app")], explicit: false)
        #expect(!notRemote.nothingFromHere && notRemote.rows.count == 1 && notRemote.remoteLeftOut.isEmpty)
        let explicit = store.makeUpgradePlan([cask("tailscale-app")], explicit: true)
        #expect(!explicit.nothingFromHere && explicit.rows.count == 1, "a single-package upgrade of the class A cask is allowed")
        let b = store.makeUpgradePlan([cask("nordvpn")], explicit: true)
        #expect(!b.nothingFromHere && b.waitsForThisMac, "class B keeps its own sheet")
    }

    @Test func theHowNoteSaysWhatReallyWorks() async throws {
        // Class A with a desktop session: one on its own works (with --no-quit), may drop the connection.
        let a = await store().makeUpgradePlan([cask("tailscale-app")], explicit: false)
        let how = RemoteUpgrade.leftOutHow(runnable: a.remoteLeftOutRunnable.map(\.name))
        #expect(how == "At this Mac, Tankard upgrades these as usual. From here, upgrade tailscale-app on its own; it may drop your connection for a moment, so do it when you can reconnect.")
        #expect(!how.localizedCaseInsensitiveContains("stays connected"))
        #expect(RemoteUpgrade.leftOutNote(["tailscale-app"]) == "Left out because you're connected remotely: tailscale-app.")
        // Class B (or class A without a desktop session): not from here.
        let b = await store().makeUpgradePlan([cask("nordvpn")], explicit: false)
        #expect(b.nothingFromHere && b.remoteLeftOutRunnable.isEmpty)
        let noGui = await store(gui: false).makeUpgradePlan([cask("tailscale-app")], explicit: false)
        #expect(noGui.nothingFromHere && noGui.remoteLeftOutRunnable.isEmpty)
        #expect(RemoteUpgrade.leftOutHow(runnable: []) == "At this Mac, Tankard upgrades these as usual. Upgrading them from here would drop your connection.")
    }

    @Test func twoOrMoreRunnableCasksReadEachOnItsOwn() async throws {
        let store = await store()
        let plan = store.makeUpgradePlan([cask("tailscale-app"), cask("anydesk")], explicit: false)
        #expect(plan.nothingFromHere && plan.remoteLeftOutRunnable.map(\.name) == ["tailscale-app", "anydesk"])
        let how = RemoteUpgrade.leftOutHow(runnable: plan.remoteLeftOutRunnable.map(\.name))
        #expect(how == "At this Mac, Tankard upgrades these as usual. From here, upgrade tailscale-app and anydesk each on its own; it may drop your connection for a moment, so do it when you can reconnect.")
        #expect(!how.localizedCaseInsensitiveContains("stays connected"))
    }

    @Test func theRunnableListSurvivesAReadWhileTheSheetIsOpen() async throws {
        let store = await store()
        let ts = try #require(store.packages.first { $0.name == "tailscale-app" })
        var plan = store.makeUpgradePlan([ts], explicit: false)
        plan.id = UUID()
        store.upgradePlan = plan
        store.showUpgradeSheet = true
        store.revalidateUpgradePlan()
        let now = try #require(store.upgradePlan)
        #expect(now.nothingFromHere && now.remoteLeftOutRunnable.map(\.name) == ["tailscale-app"])
        // Confirm can't start anything from it.
        await store.confirmUpgradePlan()
        #expect(store.upgrade == nil && !store.isUpgrading)
    }
}
