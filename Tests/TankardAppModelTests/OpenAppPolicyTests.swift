import Foundation
import Testing
import TankardCore
@testable import TankardAppModel

/// "If it's open": Quit, Leave open or Skip, for one app.
@MainActor
struct OpenAppPolicyTests {
    static let chromeApp = V085RunningAppsTests.chrome
    let brew = "/opt/homebrew/bin/brew"

    struct Rig {
        let store: AppStore
        let conditions: QuitFakeConditions
        let envs: EnvLog
        let chrome: Package
        /// The environment of the brew that upgraded Chrome, if one ran.
        var chromeEnv: [String: String]? {
            envs.calls.first { $0.0.first == "upgrade" && $0.0.contains { $0.hasSuffix("google-chrome") } }?.1
        }
    }

    func rig(_ policy: OpenAppPolicy, global: Bool = false, open: Bool = true, askpass: Bool = false,
             remote: RemoteSession = .none) async throws -> Rig {
        var deps = Demo.dependencies(.arm64, pace: 0)
        deps.appManagementGate = false
        deps.remoteProbe = { remote }
        deps.remoteProbeTTL = 0
        if askpass { deps.askpassHelper = "/Applications/Tankard.app/Contents/MacOS/tankard-askpass" }
        let envs = EnvLog()
        deps.streamRunner = RecordingRunner(inner: FakeStreamRunner(log: CallLog()) { _, _ in 0 }, log: envs)
        let settings = testSettings()
        settings.appManagementExplained = true
        let insight = InsightSettings(defaults: settings.defaults)
        insight.includeSelfUpdatingApps = true
        insight.dontQuitAppsDuringUpgrade = global
        let store = AppStore(deps: deps, settings: settings)
        let conditions = QuitFakeConditions(apps: open ? [Self.chromeApp] : [])
        store.autoUpdate.conditions = conditions
        await store.start()
        let chrome = try V085RunningAppsTests().chromeCask(store)
        store.setOpenAppPolicy(chrome, policy)
        try #require(store.openAppPolicy(chrome) == policy)
        return Rig(store: store, conditions: conditions, envs: envs, chrome: chrome)
    }

    func finish(_ store: AppStore) async throws -> UpgradeSession {
        let s = try #require(store.upgrade)
        try #require(await waitUntil { s.isFinished })
        return s
    }

    // MARK: the choice

    @Test func theChoiceIsKeptPerApp() throws {
        let settings = testSettings()
        let rules = UpgradeRulesSettings(defaults: settings.defaults)
        rules.setOpenAppPolicy("homebrew/cask/a", .skip)
        rules.setOpenAppPolicy("homebrew/cask/b", .quit)
        rules.setOpenAppPolicy("homebrew/cask/b", .automatic)
        let again = UpgradeRulesSettings(defaults: settings.defaults)
        #expect(again.openAppPolicies == ["homebrew/cask/a": "skip"])
        #expect(again.openAppPolicy("homebrew/cask/a") == .skip)
        #expect(again.openAppPolicy("homebrew/cask/b") == .automatic)
    }

    @Test func onlyWhatCanHappenIsOffered() async throws {
        let r = try await rig(.automatic)
        var p = r.chrome
        p.quitBundleIDs = ["com.google.Chrome"]
        #expect(OpenAppPolicy.choices(for: p) == OpenAppPolicy.allCases)
        p.quitBundleIDs = []
        #expect(OpenAppPolicy.choices(for: p) == [.automatic, .skip], "Homebrew can't quit it")
        #expect(r.store.defaultLeavesOpen(p))
        p.appPaths = nil
        #expect(OpenAppPolicy.choices(for: p).isEmpty, "a font has no app")
        var hook = r.chrome
        hook.name = "wispr-flow"
        #expect(OpenAppPolicy.choices(for: hook) == [.automatic, .quit, .skip], "never replaced while open")
        var formula = r.chrome
        formula.kind = .formula
        #expect(OpenAppPolicy.choices(for: formula).isEmpty)
    }

    // MARK: upgrades the user starts

    @Test func leaveOpenBeatsTheSetting() async throws {
        let r = try await rig(.keepOpen)
        #expect(r.store.insights.upgradeDisplay(for: r.chrome).hasPrefix("HOMEBREW_NO_UPGRADE_QUIT_CASKS=1 "))
        await r.store.requestUpgrade([r.chrome])
        let plan = try #require(r.store.upgradePlan)
        #expect(plan.runningAppsToRun.isEmpty)
        #expect(plan.keepsRunningApps.map(\.name) == ["Google Chrome"])
        await r.store.confirmUpgradePlan()
        _ = try await finish(r.store)
        #expect(r.chromeEnv?[InsightSettings.noQuitKey] == "1")
    }

    @Test func quitBeatsTheSetting() async throws {
        let r = try await rig(.quit, global: true)
        #expect(!r.store.insights.upgradeDisplay(for: r.chrome).contains(InsightSettings.noQuitKey))
        await r.store.requestUpgrade([r.chrome])
        let plan = try #require(r.store.upgradePlan)
        #expect(plan.runningAppsToRun == ["Google Chrome"], "it warns before closing")
        #expect(plan.keepsRunningApps.isEmpty)
        await r.store.confirmUpgradePlan()
        _ = try await finish(r.store)
        let env = try #require(r.chromeEnv)
        #expect(env[InsightSettings.noQuitKey] == nil)
    }

    @Test func aKeyboardAppSetToQuitIsQuitWithTheSettingOn() async throws {
        let t = V0912InputHookQuitStoreTests()
        let r = try await t.rig(running: [wisprApp], dontQuit: true)
        r.store.setOpenAppPolicy(r.wispr, .quit)
        let s = try await t.run(r)
        #expect(r.conditions.quitRequests == [wisprApp])
        #expect(t.state(s, "wispr-flow") == .done)
    }

    // MARK: Skip in Upgrade All

    @Test func upgradeAllLeavesAnOpenAppOutAndSaysSo() async throws {
        let r = try await rig(.skip)
        await r.store.requestUpgrade()
        let plan = try #require(r.store.upgradePlan)
        #expect(plan.openSkipped.map(\.id) == [r.chrome.id])
        #expect(!plan.rows.contains { $0.id == r.chrome.id })
        #expect(plan.runningAppsToRun.isEmpty)
        #expect(plan.openSkippedNote == "Google Chrome is open, so it is left out, as you chose for it. Quit it first, or upgrade it by itself.")
        await r.store.confirmUpgradePlan()
        let s = try await finish(r.store)
        #expect(!s.items.isEmpty && !s.items.contains { $0.package.id == r.chrome.id })
        #expect(r.chromeEnv == nil)
    }

    @Test func aClosedAppIsUpgradedWithTheRest() async throws {
        let r = try await rig(.skip, open: false)
        let plan = r.store.makeUpgradePlan([r.chrome], explicit: false)
        #expect(plan.openSkipped.isEmpty && plan.rows.count == 1)
    }

    @Test func theNotificationPlanLeavesItOutToo() async throws {
        let r = try await rig(.skip)
        await r.store.requestUpgradeAllPlan()
        #expect(r.store.upgradePlan?.openSkipped.map(\.id) == [r.chrome.id])
    }

    @Test func nothingLeftIsAnExplanationNotUpgradeZero() async throws {
        let r = try await rig(.skip)
        let plan = r.store.makeUpgradePlan([r.chrome], explicit: false)
        #expect(plan.nothingFromHere && plan.needsConfirmation)
        #expect(plan.nothingTitle == "Nothing to upgrade while these apps are open")
    }

    @Test func askedForByNameItIsUpgradedWithTheUsualWarning() async throws {
        let r = try await rig(.skip)
        await r.store.requestUpgrade([r.chrome])
        let plan = try #require(r.store.upgradePlan)
        #expect(plan.openSkipped.isEmpty)
        #expect(plan.runningAppsToRun == ["Google Chrome"])
        await r.store.confirmUpgradePlan()
        let s = try await finish(r.store)
        #expect(s.items.first?.state == .done)
    }

    @Test func anAppOpenedWhileThePlanIsUpLeavesIt() async throws {
        let r = try await rig(.skip, open: false)
        await r.store.requestUpgradeAllPlan()
        try #require(r.store.upgradePlan?.rows.contains { $0.id == r.chrome.id } == true)
        r.conditions.apps = [Self.chromeApp]
        await r.store.confirmUpgradePlan()
        let plan = try #require(r.store.upgradePlan, "the plan shows what changed first")
        #expect(r.store.upgrade == nil)
        #expect(plan.openSkipped.map(\.id) == [r.chrome.id])
        #expect(!plan.rows.contains { $0.id == r.chrome.id })
        #expect(plan.changedNote == UpgradePlan.openedMeanwhileNote)
        // Closed again: the plan on screen still means what it says.
        r.conditions.apps = []
        await r.store.confirmUpgradePlan()
        let s = try await finish(r.store)
        #expect(!s.items.contains { $0.package.id == r.chrome.id })
    }

    @Test func anAppOpenedAfterStartIsLeftAloneAtItsStep() async throws {
        let r = try await rig(.skip)
        // Straight to the run: no plan left it out.
        await r.store.startUpgrade()
        let s = try await finish(r.store)
        let item = try #require(s.items.first { $0.package.id == r.chrome.id })
        #expect(item.state == .skipped)
        #expect(r.chromeEnv == nil)
        #expect(s.appNotices == ["Google Chrome is open, so its upgrade was skipped, as you chose for it."])
        #expect(s.items.contains { $0.state == .done }, "the rest still ran")
    }

    @Test func aSkippedKeyboardAppIsNotQuit() async throws {
        let t = V0912InputHookQuitStoreTests()
        let r = try await t.rig(running: [wisprApp])
        r.store.insights.settings.includeSelfUpdatingApps = true
        r.store.setOpenAppPolicy(r.wispr, .skip)
        await r.store.startSession(.upgrade, packages: [r.wispr],
                                   origin: PlanOrigin(isUpgradeAll: true, skippedWhenOpened: [], heldWhenOpened: []))
        let s = try await finish(r.store)
        #expect(t.state(s, "wispr-flow") == .skipped)
        #expect(r.conditions.quitRequests.isEmpty)
    }

    /// A remote session makes Confirm split the plan again: a hand-picked
    /// one keeps the app, and Upgrade All keeps it out.
    @Test func splittingAgainKeepsTheChoice() async throws {
        let r = try await rig(.skip)
        let all = r.store.makeUpgradePlan([r.chrome], explicit: false)
        #expect(await r.store.resplitPlanForRemote(all) == nil)
        var picked = r.store.makeUpgradePlan([r.chrome], explicit: true)
        picked.remoteExplicit = false // as App Management rebuilds it
        #expect(await r.store.resplitPlanForRemote(picked) == nil)
    }

    // MARK: the password group

    @Test func anAppWithItsOwnChoiceRunsOutsideThePasswordGroup() async throws {
        for policy in [OpenAppPolicy.keepOpen, .skip] {
            let r = try await rig(policy, askpass: true)
            let others = r.store.packages.filter { $0.kind == .cask && $0.id != r.chrome.id && $0.isManualUpgradeTarget }.prefix(2)
            try #require(others.count == 2)
            for p in others + [r.chrome] { r.store.demoRequirePassword(p.name) }
            let pw = r.store.packages.filter { $0.kind == .cask && AdminPassword.required($0) && $0.isManualUpgradeTarget }
            let plan = try #require(r.store.passwordGroupPlan(.upgrade, pw, env: [:], brew: brew, foreign: nil), "\(policy): the others still share one dialog")
            #expect(!plan.packageIDs.contains(r.chrome.id), "\(policy)")
            #expect(plan.packageIDs.count >= 2)
        }
    }

    // MARK: automatic runs

    func unattended(_ policy: OpenAppPolicy, global: Bool, envQuits: Bool = false) async throws -> (run: AutoUpdateRun, rig: Rig) {
        let r = try await rig(policy, global: global)
        r.store.autoUpdate.calendar = utc
        r.store.autoUpdate.brewEnvFiles = { _ in envQuits ? [("~/.homebrew/brew.env", [InsightSettings.noQuitKey: ""])] : [] }
        r.store.autoUpdate.settings.enabled = true
        return (try #require(await r.store.autoUpdate.run(store: r.store, notifier: FakeNotifier())), r)
    }

    @Test(arguments: [
        (OpenAppPolicy.automatic, false, false), (.automatic, true, true),
        (.keepOpen, false, true), (.quit, true, false), (.skip, true, false),
    ])
    func anAutomaticRunFollowsTheChoice(policy: OpenAppPolicy, global: Bool, upgrades: Bool) async throws {
        let (run, r) = try await unattended(policy, global: global)
        // The brew that ran, not `run.upgraded`: the demo's stays outdated.
        let env = r.chromeEnv
        #expect((env != nil) == upgrades)
        #expect(run.skipped.contains { $0.name == "google-chrome" } == !upgrades)
        if upgrades { #expect(env?[InsightSettings.noQuitKey] == "1", "brew is told to leave it open") }
    }

    /// brew.env can make brew quit apps whatever Tankard asks: then an open
    /// app waits, "Leave it open" or not.
    @Test func leaveOpenWaitsWhenBrewWouldQuitItAnyway() async throws {
        let (run, r) = try await unattended(.keepOpen, global: false, envQuits: true)
        #expect(r.chromeEnv == nil)
        #expect(run.skipped.contains { $0.name == "google-chrome" })
    }

    @Test func anAppOpenedDuringAnAutomaticRunIsLeftAlone() async throws {
        let r = try await rig(.skip, open: false)
        r.store.autoUpdate.brewEnvFiles = { _ in [] }
        #expect(r.store.autoUpdate.quitsOpenAppSkip(r.chrome, store: r.store) == nil)
        r.conditions.apps = [Self.chromeApp]
        #expect(r.store.autoUpdate.quitsOpenAppSkip(r.chrome, store: r.store) != nil)
        r.store.setOpenAppPolicy(r.chrome, .keepOpen)
        #expect(r.store.autoUpdate.quitsOpenAppSkip(r.chrome, store: r.store) == nil)
    }
}
