import Foundation
import os
import Testing
import TankardCore
@testable import TankardAppModel

// 0.9.10: remote-session-safe upgrades. Classification, the Upgrade All
// filter, the --no-quit environment and its GUI-session guard, the plan, and
// the reopen safety net.
@MainActor
struct V0910RemoteSafeTests {
    static let ssh = RemoteSession(peers: [.init(service: .ssh, address: "192.168.64.1", viaTailscale: false)])
    static let remote = RemotePolicy(remote: ssh, userTokens: [], guiSession: true)

    func cask(_ name: String, quit: [String]? = nil) -> Package {
        var p = pkg(name, kind: .cask, apps: ["/Applications/\(name).app"], quit: quit)
        p.installsPkg = true
        return p
    }

    // MARK: classification

    @Test func builtInListsAndTheUsersListClassify() {
        #expect(ConnectionCritical.classify(cask("tailscale-app"), userTokens: []) == .a)
        #expect(ConnectionCritical.classify(cask("anydesk"), userTokens: []) == .a)
        #expect(ConnectionCritical.classify(cask("nordvpn"), userTokens: []) == .b)
        #expect(ConnectionCritical.classify(cask("zerotier-one"), userTokens: []) == .b)
        #expect(ConnectionCritical.classify(cask("iterm2"), userTokens: []) == nil)
        // The user's own tokens are class B: Tankard can't know what their uninstall does.
        #expect(ConnectionCritical.classify(cask("iterm2"), userTokens: ["iterm2"]) == .b)
        // Built-in A stays A even when the user also lists it; formulae never count.
        #expect(ConnectionCritical.classify(cask("tailscale-app"), userTokens: ["tailscale-app"]) == .a)
        #expect(ConnectionCritical.classify(pkg("tailscale-app"), userTokens: ["tailscale-app"]) == nil)
        // A tap-qualified name is its token.
        var q = cask("x"); q.name = "homebrew/cask/Tailscale-App"
        #expect(ConnectionCritical.classify(q, userTokens: []) == .a)
    }

    @Test func theSettingsListIsParsedAsTokens() {
        #expect(ConnectionCritical.tokens(from: "Foo, bar;baz\nhomebrew/cask/Qux  foo ,") == ["foo", "bar", "baz", "qux"])
        #expect(ConnectionCritical.tokens(from: "  ,, ").isEmpty)
        let s = testSettings()
        let insights = InsightSettings(defaults: s.defaults)
        #expect(insights.connectionCriticalCasks.isEmpty)
        insights.connectionCriticalCasks = "iterm2, Foo"
        #expect(InsightSettings(defaults: s.defaults).connectionCriticalTokens == ["iterm2", "foo"])
    }

    // MARK: Upgrade All filter

    @Test func upgradeAllLeavesCriticalCasksOutOnlyWhileRemote() {
        let list = [pkg("xz"), cask("tailscale-app"), cask("nordvpn"), cask("iterm2")]
        let r = RemoteUpgrade.filterUpgradeAll(list, policy: Self.remote)
        #expect(r.kept.map(\.name) == ["xz", "iterm2"])
        #expect(r.leftOut.map(\.name) == ["tailscale-app", "nordvpn"])
        let local = RemoteUpgrade.filterUpgradeAll(list, policy: RemotePolicy(remote: .none, userTokens: [], guiSession: true))
        #expect(local.kept == list && local.leftOut.isEmpty)
    }

    @Test func anExplicitSelectionRunsClassAAndDefersClassB() {
        let list = [cask("tailscale-app"), cask("nordvpn"), cask("iterm2")]
        let s = RemoteUpgrade.splitExplicit(list, policy: Self.remote)
        #expect(s.run.map(\.name) == ["tailscale-app", "iterm2"])
        #expect(s.safe.map(\.name) == ["tailscale-app"])
        #expect(s.deferred.map(\.name) == ["nordvpn"])
        // Without a GUI session class A can't use --no-quit: it is held like class B.
        let ssh = RemotePolicy(remote: Self.ssh, userTokens: [], guiSession: false)
        #expect(RemoteUpgrade.splitExplicit(list, policy: ssh).deferred.map(\.name) == ["tailscale-app", "nordvpn"])
    }

    // MARK: --no-quit

    @Test func noQuitOnlyForAClassACaskUpgradeWhileRemoteInTheGuiSession() {
        let ts = cask("tailscale-app")
        #expect(RemoteUpgrade.environment(.upgrade, ts, policy: Self.remote) == [InsightSettings.noQuitKey: "1"])
        // Not remote.
        #expect(RemoteUpgrade.environment(.upgrade, ts, policy: RemotePolicy(remote: .none, userTokens: [], guiSession: true)).isEmpty)
        // The guard: not in the user's GUI session (ssh, root, another console user).
        #expect(RemoteUpgrade.environment(.upgrade, ts, policy: RemotePolicy(remote: Self.ssh, userTokens: [], guiSession: false)).isEmpty)
        // Other actions, class B, other casks and formulae.
        #expect(RemoteUpgrade.environment(.uninstall, ts, policy: Self.remote).isEmpty)
        #expect(RemoteUpgrade.environment(.upgrade, cask("nordvpn"), policy: Self.remote).isEmpty)
        #expect(RemoteUpgrade.environment(.upgrade, cask("iterm2"), policy: Self.remote).isEmpty)
        #expect(RemoteUpgrade.environment(.upgrade, pkg("tailscale-app"), policy: Self.remote).isEmpty)
    }

    @Test func theWordsMakeNoPromiseAboutStayingConnected() {
        let a = RemoteUpgrade.classANote
        #expect(a == "Asks for your password first, while you're still connected. The app restarts briefly afterward; your remote session may drop for a moment and reconnect.")
        #expect(!a.lowercased().contains("stays connected") && !a.contains(where: \.isNumber))
        #expect(RemoteUpgrade.classBNote(["nordvpn"]).hasPrefix("This will drop your remote connection: nordvpn"))
        #expect(RemoteUpgrade.deferButton == "Upgrade when at this Mac")
    }

    // MARK: the store

    func store(remote: RemoteSession = ssh, gui: Bool = true, tokens: String = "", apps: OpenApps = OpenApps(),
               reopen: @escaping @Sendable (String) async -> Bool = { _ in true }) async -> AppStore {
        var deps = Demo.dependencies(.arm64, pace: 0)
        deps.appManagementGate = false
        deps.askpassHelper = AdminPasswordTests.helper
        deps.remoteProbe = { remote }
        deps.guiSession = { gui }
        deps.remoteProbeTTL = 0
        deps.reopenApp = reopen
        deps.reopenGrace = .milliseconds(20)
        deps.reopenPoll = .milliseconds(5)
        deps.reopenVerify = .milliseconds(20)
        let settings = testSettings()
        settings.appManagementExplained = true
        let insights = InsightSettings(defaults: settings.defaults)
        insights.includeSelfUpdatingApps = true
        insights.connectionCriticalCasks = tokens
        let store = AppStore(deps: deps, settings: settings)
        store.autoUpdate.conditions = apps
        await store.start()
        store.demoRequirePassword("tailscale-app")
        return store
    }

    final class OpenApps: AutoUpdateConditions {
        let apps = OSAllocatedUnfairLock<[RunningApp]>(initialState: [])
        func onACPower() -> Bool? { nil }
        func idleSeconds() -> TimeInterval? { nil }
        func runningApps() -> [RunningApp] { apps.withLock { $0 } }
    }

    @Test func remoteUpgradeAllPlanLeavesTheCriticalCaskOut() async throws {
        let store = await store()
        #expect(store.upgradable.contains { $0.name == "tailscale-app" })
        await store.requestUpgrade()
        let plan = try #require(store.upgradePlan)
        #expect(plan.rows.allSatisfy { $0.package.name != "tailscale-app" })
        #expect(plan.remoteLeftOut.map(\.name) == ["tailscale-app"])
        #expect(plan.needsConfirmation)
        await store.confirmUpgradePlan()
        let session = try #require(store.upgrade)
        #expect(session.items.allSatisfy { $0.package.name != "tailscale-app" })
        #expect(session.items.allSatisfy { $0.command.environment[InsightSettings.noQuitKey] == nil })
        await #expect(waitUntil { session.isFinished })
    }

    @Test func notRemoteChangesNothing() async throws {
        let store = await store(remote: .none)
        let all = store.upgradable
        await store.requestUpgrade()
        let plan = try #require(store.upgradePlan)
        #expect(plan.remoteLeftOut.isEmpty && plan.remoteSafe.isEmpty && plan.remoteDeferred.isEmpty)
        #expect(plan.rows.count == all.count)
        let ts = try #require(store.packages.first { $0.name == "tailscale-app" })
        store.cancelUpgradePlan()
        await store.startUpgrade([ts])
        let session = try #require(store.upgrade)
        #expect(session.items[0].command.environment[InsightSettings.noQuitKey] == nil)
        await #expect(waitUntil { session.isFinished })
    }

    @Test func anExplicitClassAUpgradeRunsWithNoQuitAndTheWording() async throws {
        let store = await store()
        let ts = try #require(store.packages.first { $0.name == "tailscale-app" })
        await store.requestUpgrade([ts])
        let plan = try #require(store.upgradePlan)
        #expect(plan.rows.map(\.package.name) == ["tailscale-app"] && plan.remoteSafe.map(\.name) == ["tailscale-app"])
        #expect(!plan.waitsForThisMac)
        // brew is told not to quit it, so the plan doesn't claim the app will be closed.
        #expect(plan.runningApps.isEmpty)
        await store.confirmUpgradePlan()
        let session = try #require(store.upgrade)
        let c = session.items[0].command
        #expect(c.environment[InsightSettings.noQuitKey] == "1")
        #expect(c.display == "HOMEBREW_NO_UPGRADE_QUIT_CASKS=1 brew upgrade --cask \(ts.qualifiedName)")
        await #expect(waitUntil { session.isFinished })
    }

    @Test func withoutAGuiSessionNoQuitIsNeverPassedAndTheCaskWaits() async throws {
        let store = await store(gui: false)
        let ts = try #require(store.packages.first { $0.name == "tailscale-app" })
        await store.requestUpgrade([ts])
        let plan = try #require(store.upgradePlan)
        #expect(plan.rows.isEmpty && plan.remoteDeferred.map(\.name) == ["tailscale-app"])
        // Even a direct start (a Retry, the menu) can't run it or pass --no-quit.
        store.cancelUpgradePlan()
        await store.startUpgrade([ts])
        #expect(store.upgrade == nil)
    }

    @Test func aClassBCaskIsOfferedOnlyUpgradeWhenAtThisMacAndComesBackWhenLocal() async throws {
        let probe = OSAllocatedUnfairLock(initialState: Self.ssh)
        var deps = Demo.dependencies(.arm64, pace: 0)
        deps.appManagementGate = false
        deps.askpassHelper = AdminPasswordTests.helper
        deps.remoteProbe = { probe.withLock { $0 } }
        deps.guiSession = { true }
        deps.remoteProbeTTL = 0
        deps.activationOfferGap = 0
        let settings = testSettings()
        settings.appManagementExplained = true
        InsightSettings(defaults: settings.defaults).includeSelfUpdatingApps = true
        InsightSettings(defaults: settings.defaults).connectionCriticalCasks = "google-chrome"
        let store = AppStore(deps: deps, settings: settings)
        await store.start()
        store.demoRequirePassword("google-chrome")
        let chrome = try #require(store.packages.first { $0.name == "google-chrome" })
        await store.requestUpgrade([chrome])
        let plan = try #require(store.upgradePlan)
        #expect(plan.rows.isEmpty && plan.remoteDeferred.map(\.name) == ["google-chrome"] && plan.toRun.isEmpty)
        #expect(plan.waitsForThisMac, "only Upgrade when at this Mac is on offer")
        #expect(RemoteUpgrade.waitsTitle == "Not while you're connected remotely")
        store.deferUpgradesUntilLocal(plan.remoteDeferred)
        #expect(store.upgradePlan == nil && store.deferredUpgrades == [chrome.id: "google-chrome"])
        // Still remote: nothing is offered.
        await store.appDidBecomeActive()
        #expect(store.upgradePlan == nil && store.deferredUpgrades.count == 1)
        // Back at this Mac, Tankard comes forward: the plan comes back, and the wait is over.
        probe.withLock { $0 = RemoteSession.none }
        await store.appDidBecomeActive()
        #expect(store.upgradePlan?.rows.map(\.package.name) == ["google-chrome"])
        #expect(store.deferredUpgrades.isEmpty)
    }

    // 0.9.10: deferred class B casks are offered only when Tankard
    // comes forward, only when nobody is remote at that moment, and always as a
    // plan that waits for Confirm.

    /// A store with google-chrome (class B, no password needed) deferred while remote.
    private func storeWithDeferredChrome(probe: OSAllocatedUnfairLock<RemoteSession>, ttl: TimeInterval = 0) async throws -> (AppStore, Package) {
        var deps = Demo.dependencies(.arm64, pace: 0)
        deps.appManagementGate = false
        deps.askpassHelper = AdminPasswordTests.helper
        deps.remoteProbe = { probe.withLock { $0 } }
        deps.guiSession = { true }
        deps.remoteProbeTTL = ttl
        deps.activationOfferGap = 0
        let settings = testSettings()
        settings.appManagementExplained = true
        InsightSettings(defaults: settings.defaults).includeSelfUpdatingApps = true
        InsightSettings(defaults: settings.defaults).connectionCriticalCasks = "google-chrome"
        let store = AppStore(deps: deps, settings: settings)
        await store.start()
        let chrome = try #require(store.packages.first { $0.name == "google-chrome" })
        store.deferUpgradesUntilLocal([chrome])
        return (store, chrome)
    }

    // 0.9.11: Confirm takes its own fresh reading and splits the plan again.

    /// A store whose probe is `probe`, with google-chrome (class B) listed as critical. The
    /// reading is reused for an hour, so only Confirm's own fresh reading can see a change.
    private func storeWithChromeListed(probe: OSAllocatedUnfairLock<RemoteSession>, probes: OSAllocatedUnfairLock<Int>? = nil) async throws -> (AppStore, Package) {
        var deps = Demo.dependencies(.arm64, pace: 0)
        deps.appManagementGate = false
        deps.askpassHelper = AdminPasswordTests.helper
        deps.remoteProbe = { probes?.withLock { $0 += 1 }; return probe.withLock { $0 } }
        deps.guiSession = { true }
        deps.remoteProbeTTL = 3600
        let settings = testSettings()
        settings.appManagementExplained = true
        InsightSettings(defaults: settings.defaults).includeSelfUpdatingApps = true
        InsightSettings(defaults: settings.defaults).connectionCriticalCasks = "google-chrome"
        let store = AppStore(deps: deps, settings: settings)
        await store.start()
        let chrome = try #require(store.packages.first { $0.name == "google-chrome" })
        return (store, chrome)
    }

    @Test func remoteStartingWhileTheSheetIsOpenDefersTheClassBCaskAtConfirm() async throws {
        let probe = OSAllocatedUnfairLock(initialState: RemoteSession.none)
        let (store, chrome) = try await storeWithChromeListed(probe: probe)
        await store.requestUpgradeInActivity([chrome], forceConfirmation: true)
        let opened = try #require(store.upgradePlan)
        #expect(opened.rows.map(\.package.name) == ["google-chrome"] && opened.remoteDeferred.isEmpty)
        let ssh = Self.ssh
        probe.withLock { $0 = ssh }                      // a session starts while the sheet is open
        await store.confirmUpgradePlan()
        #expect(store.upgrade == nil && !store.isUpgrading, "the critical cask does not run")
        let plan = try #require(store.upgradePlan)
        #expect(store.showUpgradeSheet)
        #expect(plan.rows.isEmpty && plan.remoteDeferred.map(\.name) == ["google-chrome"] && plan.toRun.isEmpty)
        #expect(plan.waitsForThisMac, "the same 'Upgrade when at this Mac' offer the first split shows")
        #expect(plan.id == opened.id)
        // Confirm again changes nothing: still nothing runs.
        await store.confirmUpgradePlan()
        #expect(store.upgrade == nil && !store.isUpgrading)
    }

    @Test func remoteStartingWhileTheSheetIsOpenLeavesTheCaskOutOfUpgradeAll() async throws {
        let probe = OSAllocatedUnfairLock(initialState: RemoteSession.none)
        let (store, chrome) = try await storeWithChromeListed(probe: probe)
        store.demoRequirePassword("google-chrome")       // so the Upgrade All plan shows a sheet
        await store.requestUpgrade()
        let opened = try #require(store.upgradePlan)
        #expect(opened.rows.contains { $0.package.id == chrome.id } && !opened.remoteExplicit)
        let ssh = Self.ssh
        probe.withLock { $0 = ssh }
        await store.confirmUpgradePlan()
        #expect(store.upgrade == nil, "re-split, nothing started")
        let plan = try #require(store.upgradePlan)
        #expect(plan.rows.allSatisfy { $0.package.id != chrome.id })
        #expect(plan.remoteLeftOut.contains { $0.id == chrome.id }, "left out like any critical cask in Upgrade All")
    }

    @Test func remoteStayingInactiveRunsTheConfirmedPlanAsBefore() async throws {
        let probe = OSAllocatedUnfairLock(initialState: RemoteSession.none)
        let probes = OSAllocatedUnfairLock(initialState: 0)
        let (store, chrome) = try await storeWithChromeListed(probe: probe, probes: probes)
        await store.requestUpgradeInActivity([chrome], forceConfirmation: true)
        let before = probes.withLock { $0 }
        await store.confirmUpgradePlan()
        #expect(probes.withLock { $0 } > before, "Confirm took a fresh reading, not the reused one")
        let session = try #require(store.upgrade)
        #expect(session.items.map(\.package.id) == [chrome.id])
        #expect(store.upgradePlan == nil)
        await #expect(waitUntil { session.isFinished })
    }

    @Test func remoteEndingWhileTheSheetIsOpenAllowsTheCaskAtConfirm() async throws {
        let probe = OSAllocatedUnfairLock(initialState: Self.ssh)
        let (store, chrome) = try await storeWithChromeListed(probe: probe)
        await store.requestUpgradeInActivity([chrome], forceConfirmation: true)
        let opened = try #require(store.upgradePlan)
        #expect(opened.remoteDeferred.map(\.id) == [chrome.id] && opened.rows.isEmpty)
        probe.withLock { $0 = RemoteSession.none }       // the session ends
        await store.confirmUpgradePlan()
        #expect(store.upgrade == nil, "the page shows what it will run first")
        let plan = try #require(store.upgradePlan)
        #expect(plan.rows.map(\.package.id) == [chrome.id] && plan.remoteDeferred.isEmpty)
        await store.confirmUpgradePlan()
        let session = try #require(store.upgrade)
        #expect(session.items.map(\.package.id) == [chrome.id])
        await #expect(waitUntil { session.isFinished })
    }

    @Test func aBackgroundStatusReadAfterTheSessionEndsOffersNothingAndStartsNothing() async throws {
        let probe = OSAllocatedUnfairLock(initialState: Self.ssh)
        let (store, chrome) = try await storeWithDeferredChrome(probe: probe)
        // The session ends; two background status reads follow.
        probe.withLock { $0 = RemoteSession.none }
        await store.refresh(manual: false)
        await store.refresh(manual: false)
        #expect(store.upgrade == nil, "no upgrade started")
        #expect(!store.isUpgrading)
        #expect(store.upgradePlan == nil && !store.showUpgradeSheet, "no sheet")
        #expect(store.deferredUpgrades == [chrome.id: "google-chrome"], "still waiting, nothing queued or cleared")
    }

    @Test func comingForwardWhileStillRemoteOffersNothingEvenIfTheLastReadingSaidLocal() async throws {
        let probe = OSAllocatedUnfairLock(initialState: RemoteSession.none)
        // A long reuse window: only a fresh reading at the moment of coming forward sees the new session.
        let (store, chrome) = try await storeWithDeferredChrome(probe: probe, ttl: 3600)
        await store.refreshRemotePolicy()                // caches "not remote"
        let ssh = Self.ssh
        probe.withLock { $0 = ssh }                      // the user reconnected
        await store.appDidBecomeActive()
        #expect(store.upgradePlan == nil && !store.showUpgradeSheet && store.upgrade == nil)
        #expect(store.deferredUpgrades == [chrome.id: "google-chrome"], "they stay deferred")
    }

    @Test func comingForwardLocallyAlwaysShowsThePlanAndNothingRunsUntilConfirm() async throws {
        let probe = OSAllocatedUnfairLock(initialState: Self.ssh)
        let (store, chrome) = try await storeWithDeferredChrome(probe: probe)
        probe.withLock { $0 = RemoteSession.none }
        await store.appDidBecomeActive()
        // google-chrome needs no password and nothing of it is open: the sheet still comes up.
        let plan = try #require(store.upgradePlan)
        #expect(store.showUpgradeSheet && plan.rows.map(\.package.name) == ["google-chrome"])
        #expect(store.upgrade == nil && !store.isUpgrading, "nothing runs before Confirm")
        #expect(store.deferredUpgrades.isEmpty, "offered once")
        await store.confirmUpgradePlan()
        let session = try #require(store.upgrade)
        #expect(session.items.first?.package.id == chrome.id)
        await #expect(waitUntil { session.isFinished })
    }

    @Test func cancellingTheOfferedPlanLeavesNothingWaitingAndRunsNothing() async throws {
        let probe = OSAllocatedUnfairLock(initialState: Self.ssh)
        let (store, _) = try await storeWithDeferredChrome(probe: probe)
        probe.withLock { $0 = RemoteSession.none }
        await store.appDidBecomeActive()
        #expect(store.upgradePlan != nil)
        store.cancelUpgradePlan()
        #expect(store.upgradePlan == nil && store.upgrade == nil && store.deferredUpgrades.isEmpty)
        await store.appDidBecomeActive()
        #expect(store.upgradePlan == nil, "cleared: not offered again")
    }

    @Test func aPasswordGroupIsNotFormedWhenOnlyOneMemberGetsNoQuit() async throws {
        let store = await store()
        let ts = cask("tailscale-app"), other = cask("iterm2")
        #expect(store.passwordGroupPlan(.upgrade, [ts, other], env: [:], brew: "/x/brew", foreign: nil, remote: Self.remote) == nil,
                "their environments differ: one brew per step")
        #expect(store.passwordGroupPlan(.upgrade, [ts, other], env: [:], brew: "/x/brew", foreign: nil, remote: .off) != nil)
    }

    // MARK: reopen safety net

    @Test func reopenTargetsAreCriticalCasksThatAreOpen() {
        let ts = cask("tailscale-app", quit: ["io.tailscale.ipn.macsys"])
        let vpn = cask("nordvpn", quit: ["com.nordvpn.macos"])
        let other = cask("iterm2", quit: ["com.googlecode.iterm2"])
        let t = ReopenWatch.targets([ts, vpn, other], userTokens: [], running: ["io.tailscale.ipn.macsys", "com.googlecode.iterm2"])
        #expect(t == [ReopenTarget(packageID: ts.id, appName: "tailscale-app", bundleID: "io.tailscale.ipn.macsys")])
        #expect(ReopenWatch.targets([ts], userTokens: [], running: []).isEmpty, "an app that wasn't open isn't opened")
    }

    @Test func reopenNoteNamesTheAppByBrewsDisplayNameAndFallsBackToTheToken() {
        var named = cask("tailscale-app", quit: ["io.tailscale.ipn.macsys"])
        named.displayName = "Tailscale"
        var bare = cask("tailscale-app", quit: ["io.tailscale.ipn.macsys"])
        bare.appPaths = nil
        let running: Set<String> = ["io.tailscale.ipn.macsys"]
        #expect(ReopenWatch.targets([named], userTokens: [], running: running).map(\.appName) == ["Tailscale"])
        #expect(ReopenWatch.targets([bare], userTokens: [], running: running).map(\.appName) == ["tailscale-app"],
                "no display name and no app path: the token")
    }

    @Test func aLookAtDeferredCasksIsDueOnlyAfterTheGap() {
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        #expect(AppStore.activationOfferDue(last: nil, now: t0, gap: 30), "the first one is due")
        #expect(!AppStore.activationOfferDue(last: t0, now: t0.addingTimeInterval(29.9), gap: 30))
        #expect(AppStore.activationOfferDue(last: t0, now: t0.addingTimeInterval(30), gap: 30))
        #expect(!AppStore.activationOfferDue(last: t0, now: t0.addingTimeInterval(-5), gap: 30), "a clock set back waits")
    }

    @Test func comingForwardOffersDeferredCasksDebouncedAndNeverProbesWithNoneWaiting() async throws {
        let probe = OSAllocatedUnfairLock(initialState: Self.ssh)
        let probes = OSAllocatedUnfairLock(initialState: 0)
        let clock = OSAllocatedUnfairLock(initialState: Date(timeIntervalSince1970: 2_000_000))
        var deps = Demo.dependencies(.arm64, pace: 0)
        deps.appManagementGate = false
        deps.askpassHelper = AdminPasswordTests.helper
        deps.remoteProbe = { probes.withLock { $0 += 1 }; return probe.withLock { $0 } }
        deps.guiSession = { true }
        deps.remoteProbeTTL = 0
        deps.now = { clock.withLock { $0 } }
        let settings = testSettings()
        settings.appManagementExplained = true
        InsightSettings(defaults: settings.defaults).includeSelfUpdatingApps = true
        InsightSettings(defaults: settings.defaults).connectionCriticalCasks = "google-chrome"
        let store = AppStore(deps: deps, settings: settings)
        await store.start()
        // Nothing waiting: coming forward doesn't run netstat.
        let before = probes.withLock { $0 }
        await store.appDidBecomeActive()
        #expect(probes.withLock { $0 } == before)
        store.demoRequirePassword("google-chrome")
        let chrome = try #require(store.packages.first { $0.name == "google-chrome" })
        await store.requestUpgrade([chrome])
        store.deferUpgradesUntilLocal(try #require(store.upgradePlan).remoteDeferred)
        // Still remote: looked, nothing offered.
        let p0 = probes.withLock { $0 }
        await store.appDidBecomeActive()
        #expect(probes.withLock { $0 } == p0 + 1 && store.upgradePlan == nil)
        // Back at this Mac, but inside the gap: not looked at again.
        probe.withLock { $0 = RemoteSession.none }
        clock.withLock { $0 = $0.addingTimeInterval(10) }
        await store.appDidBecomeActive()
        #expect(probes.withLock { $0 } == p0 + 1 && store.upgradePlan == nil)
        // After the gap: offered.
        clock.withLock { $0 = $0.addingTimeInterval(25) }
        await store.appDidBecomeActive()
        #expect(store.upgradePlan?.rows.map(\.package.name) == ["google-chrome"] && store.deferredUpgrades.isEmpty)
    }

    @Test func reopenWaitsThenOpensThenVerifies() async {
        let t = ReopenTarget(packageID: "x", appName: "Tailscale", bundleID: "b")
        // Already running: nothing is opened.
        let opened = OSAllocatedUnfairLock(initialState: 0)
        let running = OSAllocatedUnfairLock(initialState: true)
        var out = await ReopenWatch.run(t, grace: .seconds(15), poll: .seconds(1), verify: .seconds(5),
                                        isRunning: { _ in running.withLock { $0 } },
                                        reopen: { _ in opened.withLock { $0 += 1 }; return true }, sleep: { _ in })
        #expect(out == .running && opened.withLock { $0 } == 0)
        // Never comes back within the grace: opened, and then it runs.
        running.withLock { $0 = false }
        let slept = OSAllocatedUnfairLock(initialState: Duration.zero)
        out = await ReopenWatch.run(t, grace: .seconds(15), poll: .seconds(1), verify: .seconds(5),
                                    isRunning: { _ in running.withLock { $0 } },
                                    reopen: { _ in opened.withLock { $0 += 1 }; running.withLock { $0 = true }; return true },
                                    sleep: { d in slept.withLock { $0 += d } })
        #expect(out == .reopened && opened.withLock { $0 } == 1)
        #expect(slept.withLock { $0 } >= .seconds(15), "the app got its 15 s first")
        // It returns by itself inside the grace (brew's reopen or the pkg's postinstall): no open.
        running.withLock { $0 = false }
        let polls = OSAllocatedUnfairLock(initialState: 0)
        out = await ReopenWatch.run(t, grace: .seconds(15), poll: .seconds(1), verify: .seconds(5),
                                    isRunning: { _ in polls.withLock { $0 += 1; return $0 > 4 } },
                                    reopen: { _ in opened.withLock { $0 += 1 }; return true }, sleep: { _ in })
        #expect(out == .running && opened.withLock { $0 } == 1)
    }

    @Test func aFailedReopenIsReported() async {
        let t = ReopenTarget(packageID: "x", appName: "Tailscale", bundleID: "b")
        var out = await ReopenWatch.run(t, grace: .seconds(2), poll: .seconds(1), verify: .seconds(2),
                                        isRunning: { _ in false }, reopen: { _ in false }, sleep: { _ in })
        #expect(out == .failed, "open -b failed")
        out = await ReopenWatch.run(t, grace: .seconds(2), poll: .seconds(1), verify: .seconds(2),
                                    isRunning: { _ in false }, reopen: { _ in true }, sleep: { _ in })
        #expect(out == .failed, "open -b said yes but the app never ran")
        #expect(RemoteUpgrade.reopenFailedNote("Tailscale") == "Tailscale is not running and Tankard could not open it again. Open it from the Applications folder when you are at this Mac.")
    }

    /// A step whose password dialog failed after brew quit the app: the run
    /// ends, the app isn't running, Tankard opens it and says so in the sheet.
    @Test func aFinishedRunReopensTheQuitApp() async throws {
        let apps = OpenApps()
        apps.apps.withLock { $0 = [RunningApp(path: "/Applications/Tailscale.app", bundleID: "io.tailscale.ipn.macsys")] }
        let opened = OSAllocatedUnfairLock(initialState: [String]())
        let store = await store(remote: .none, apps: apps, reopen: { id in
            opened.withLock { $0.append(id) }
            apps.apps.withLock { $0 = [RunningApp(path: "/Applications/Tailscale.app", bundleID: id)] }
            return true
        })
        var r = try #require(store.report)
        let i = try #require(r.packages.firstIndex { $0.name == "tailscale-app" })
        r.packages[i].quitBundleIDs = ["io.tailscale.ipn.macsys"]
        r.packages[i].appPaths = ["/Applications/Tailscale.app"]
        store.report = r
        let ts = try #require(store.packages.first { $0.name == "tailscale-app" })
        await store.startUpgrade([ts])
        let session = try #require(store.upgrade)
        // brew quit it (not running any more) and the run ends.
        apps.apps.withLock { $0 = [] }
        await #expect(waitUntil { session.isFinished })
        await #expect(waitUntil { store.reopenOutcomes[ts.id] != nil })
        #expect(store.reopenOutcomes[ts.id] == .reopened && opened.withLock { $0 } == ["io.tailscale.ipn.macsys"])
        #expect(session.sessionNotes.contains { $0.text == RemoteUpgrade.reopenedNote("Tailscale") })
    }
}
