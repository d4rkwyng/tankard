import Foundation
import os
import Testing
import TankardCore
@testable import TankardAppModel

// 0.9.4: App Management is probed again on a later launch and at the
// first-use gate, and the welcome sheet mentions the password dialog.
// Every probe here is a fake: nothing is ever written into an app.

/// A probe with a settable answer that counts how often it ran.
private final class FakeProbe: Sendable {
    private let state: OSAllocatedUnfairLock<(answer: AppManagementProbe.Result, calls: Int)>
    init(_ answer: AppManagementProbe.Result) { state = .init(initialState: (answer, 0)) }
    var answer: AppManagementProbe.Result {
        get { state.withLock { $0.answer } }
        set { state.withLock { $0.answer = newValue } }
    }
    var calls: Int { state.withLock { $0.calls } }
    func run(_ path: String) -> AppManagementProbe.Result {
        state.withLock { $0.calls += 1; return $0.answer }
    }
}

/// The first call signals once it is suspended and waits for the test to answer.
private actor HeldGrantProbe {
    private let signal = AsyncStream<Void>.makeStream()
    private var pending: CheckedContinuation<AppManagementProbe.Result, Never>?
    private(set) var calls = 0

    func run(_ path: String) async -> AppManagementProbe.Result {
        calls += 1
        guard calls == 1 else { return .blocked }
        return await withCheckedContinuation { continuation in
            pending = continuation
            signal.continuation.yield(())
        }
    }

    func waitForFirstCall() async {
        var started = signal.stream.makeAsyncIterator()
        _ = await started.next()
    }

    func answer(_ result: AppManagementProbe.Result) {
        pending?.resume(returning: result)
        pending = nil
    }
}

@MainActor
struct V094AppManagementGrantTests {
    private func store(_ probe: FakeProbe, settings: AppSettings = testSettings(), refreshes: Bool = true,
                       exists: Bool = true, fail: Bool = false,
                       relaunch: (@MainActor @Sendable () -> Bool)? = nil) async -> AppStore {
        var deps = Demo.dependencies(.arm64, pace: 0.01, failAppManagement: fail)
        deps.refreshesAppManagementGrant = refreshes
        deps.appManagementProbe = { probe.run($0) }
        deps.appManagementProbeExists = { _ in exists }
        deps.relaunch = relaunch
        let store = AppStore(deps: deps, settings: settings)
        await store.start()
        return store
    }

    private func store(_ probe: HeldGrantProbe, running: [RunningApp] = []) async -> AppStore {
        var deps = Demo.dependencies(.arm64, pace: 0.01)
        deps.refreshesAppManagementGrant = true
        deps.appManagementProbe = { await probe.run($0) }
        let settings = closedSettings()
        InsightSettings(defaults: settings.defaults).includeSelfUpdatingApps = true
        let store = AppStore(deps: deps, settings: settings)
        store.autoUpdate.conditions = FixedConditions(ac: nil, idle: nil, apps: running)
        await store.start()
        return store
    }

    /// A cask with an app, not installed in the demo.
    private var appCask: CatalogEntry {
        CatalogEntry(kind: .cask, name: "anybar", fullName: "anybar", tap: "homebrew/cask", desc: nil, version: "1.0", bottle: .cask)
    }

    private func closedSettings(explained: Bool = false) -> AppSettings {
        let settings = testSettings()
        settings.onboardingDone = true
        settings.appManagementExplained = explained
        return settings
    }

    private func expectWelcomeClosed(_ store: AppStore) {
        #expect(store.settings.onboardingDone)
        #expect(store.toolSheet != .welcome)
        #expect(store.onboarding == nil)
    }

    @Test func allowedAfterDoneWithoutACheckSkipsTheExplainer() async throws {
        let settings = testSettings()
        let probe = FakeProbe(.allowed)
        let store = await store(probe, settings: settings)
        store.presentOnboarding()
        store.finishOnboarding()
        #expect(!settings.appManagementExplained)
        #expect(probe.calls == 0) // nothing probes while the welcome is up
        store.showOnboardingIfFirstLaunch(allowed: true)
        #expect(store.toolSheet == nil)
        // 0.9.8: the launch no longer probes; the gate does, at the install.
        try? await Task.sleep(for: .milliseconds(100))
        #expect(probe.calls == 0)
        #expect(!settings.appManagementExplained)
        await store.startInstall(appCask)
        #expect(await waitUntil { store.upgrade != nil })
        #expect(store.appManagementPrompt == nil)
        #expect(settings.appManagementExplained)
        #expect(store.toolSheet == nil)
    }

    @Test func aSuccessfulCheckThenDoneStillSkipsTheExplainer() async throws {
        let settings = testSettings()
        let probe = FakeProbe(.allowed)
        let store = await store(probe, settings: settings, refreshes: false)
        store.presentOnboarding()
        let state = try #require(store.onboarding)
        store.checkAppManagement()
        #expect(await waitUntil { state.check != nil && !state.isChecking })
        store.finishOnboarding()
        #expect(settings.appManagementExplained)
        await store.startInstall(appCask)
        #expect(store.appManagementPrompt == nil)
        #expect(store.upgrade != nil)
        #expect(probe.calls == 1) // the Check only
    }

    @Test func theFirstLaunchShowsTheWelcomeWithoutProbing() async throws {
        let settings = testSettings()
        let probe = FakeProbe(.allowed)
        let store = await store(probe, settings: settings)
        store.showOnboardingIfFirstLaunch(allowed: true)
        #expect(store.toolSheet == .welcome)
        try? await Task.sleep(for: .milliseconds(100))
        #expect(probe.calls == 0)
        #expect(!settings.appManagementExplained)
    }

    @Test(arguments: [true, false])
    func installingBeforeWelcomeUsesTheExistingFlag(explained: Bool) async {
        let settings = testSettings()
        settings.onboardingDone = false
        settings.appManagementExplained = explained
        let probe = FakeProbe(explained ? .blocked : .allowed)
        let store = await store(probe, settings: settings)
        await store.startInstall(appCask)
        #expect((store.appManagementPrompt == nil) == explained)
        #expect((store.upgrade != nil) == explained)
        #expect(store.appManagementGrantCheck == nil)
        #expect(probe.calls == 0)
    }

    @Test func uninstallConfirmationStaysWhileTheInstallProbeRuns() async throws {
        let probe = HeldGrantProbe()
        let store = await store(probe)
        let package = try #require(store.packages.first { $0.name == "google-chrome" })
        store.requestUninstall(package)
        await store.startInstall(appCask)
        await probe.waitForFirstCall()

        #expect(store.isBusy)
        #expect(store.newRunBlocked)
        #expect(store.windowBrewActionsBlocked)
        await store.startUninstall(package)
        #expect(store.uninstallCandidate?.id == package.id)
        #expect(store.upgrade == nil)

        await probe.answer(.allowed)
        #expect(await waitUntil { store.upgrade != nil })
        #expect(store.upgrade?.action == .install)
        #expect(store.uninstallCandidate?.id == package.id)
        #expect(await probe.calls == 1)
    }

    @Test func anAllowedProbeRefreshesThePlanWhenAnotherAppOpens() async throws {
        let probe = HeldGrantProbe()
        let chrome = V085RunningAppsTests.chrome
        let canary = RunningApp(path: "/Applications/Google Chrome Canary.app", bundleID: "com.google.Chrome.canary")
        let store = await store(probe, running: [chrome])
        let conditions = try #require(store.autoUpdate.conditions as? FixedConditions)
        var report = try #require(store.report)
        let index = try #require(report.packages.firstIndex { $0.name == "google-chrome" && $0.isManualUpgradeTarget })
        report.packages[index].appPaths = ["/Applications/Google Chrome.app", "/Applications/Google Chrome Canary.app"]
        report.packages[index].quitBundleIDs = ["com.google.Chrome", "com.google.Chrome.canary"]
        store.report = report
        await store.requestUpgrade([report.packages[index]])
        try #require(store.upgradePlan?.runningAppsToRun == ["Google Chrome"])

        await store.confirmUpgradePlan()
        await probe.waitForFirstCall()
        conditions.apps.append(canary)
        await probe.answer(.allowed)

        #expect(await waitUntil { store.upgradePlan != nil })
        #expect(store.settings.appManagementExplained)
        #expect(store.upgrade == nil)
        #expect(store.appManagementPrompt == nil)
        #expect(store.showUpgradeSheet)
        #expect(Set(store.upgradePlan?.runningAppsToRun ?? []) == ["Google Chrome", "Google Chrome Canary"])
    }

    @Test func theGateProbeIsTheFirstProbeOfTheSession() async {
        let probe = HeldGrantProbe()
        let store = await store(probe)
        store.showOnboardingIfFirstLaunch(allowed: true)
        try? await Task.sleep(for: .milliseconds(100))
        #expect(await probe.calls == 0) // 0.9.8: nothing at launch

        await store.startInstall(appCask)
        await probe.waitForFirstCall()
        #expect(store.newRunBlocked)
        #expect(store.appManagementPrompt == nil)
        await probe.answer(.blocked)
        #expect(await waitUntil { store.appManagementPrompt != nil })
        #expect(await probe.calls == 1)
        #expect(store.appManagementPrompt?.reason == .firstUse)
        #expect(!store.settings.appManagementExplained)
        #expect(store.upgrade == nil)
    }

    @Test func aLaterLaunchDoesNotProbeOrSetTheFlag() async throws {
        let settings = closedSettings()
        let probe = FakeProbe(.allowed)
        let store = await store(probe, settings: settings)
        store.showOnboardingIfFirstLaunch(allowed: true)
        try? await Task.sleep(for: .milliseconds(100))
        #expect(probe.calls == 0)
        #expect(!settings.appManagementExplained)
        #expect(store.appManagementPrompt == nil) // the launch shows nothing
        #expect(!store.showUpgradeSheet)
        expectWelcomeClosed(store)
    }

    @Test func anAllowedProbeAtTheGateSkipsTheExplainer() async throws {
        let settings = closedSettings()
        let probe = FakeProbe(.allowed)
        let store = await store(probe, settings: settings)
        await store.startInstall(appCask)
        #expect(await waitUntil { store.upgrade != nil })
        #expect(probe.calls == 1)
        #expect(store.appManagementPrompt == nil)
        #expect(settings.appManagementExplained)
        #expect(store.upgrade?.items.first?.command.display == "brew install --cask homebrew/cask/anybar")
        expectWelcomeClosed(store)
    }

    @Test func aBlockedProbeKeepsTheExplainerAndTheWelcomeClosed() async throws {
        let settings = closedSettings()
        let probe = FakeProbe(.blocked)
        let store = await store(probe, settings: settings)
        store.showOnboardingIfFirstLaunch(allowed: true)
        try? await Task.sleep(for: .milliseconds(100))
        #expect(probe.calls == 0)
        expectWelcomeClosed(store)
        await store.startInstall(appCask)
        #expect(await waitUntil { store.appManagementPrompt != nil })
        #expect(probe.calls == 1)
        #expect(store.appManagementPrompt?.reason == .firstUse)
        #expect(store.appManagementPrompt?.action == .install)
        #expect(store.showUpgradeSheet)
        #expect(store.upgrade == nil)
        #expect(!settings.appManagementExplained)
        expectWelcomeClosed(store)
    }

    @Test func aBlockedProbeClearsTheFlagTheWelcomeRelaunchSet() async throws {
        let settings = testSettings()
        let probe = FakeProbe(.blocked)
        let first = await store(probe, settings: settings, relaunch: { true })
        first.presentOnboarding()
        first.onboardingRelaunch()
        #expect(settings.onboardingDone)
        #expect(settings.appManagementExplained) // set without a successful probe
        #expect(probe.calls == 0)

        let next = await store(probe, settings: settings)
        next.showOnboardingIfFirstLaunch(allowed: true)
        try? await Task.sleep(for: .milliseconds(100))
        #expect(probe.calls == 0) // 0.9.8: not at launch
        expectWelcomeClosed(next)
        await next.startInstall(appCask)
        #expect(await waitUntil { !settings.appManagementExplained })
        #expect(await waitUntil { next.appManagementPrompt != nil })
        #expect(next.appManagementPrompt?.reason == .firstUse)
        #expect(next.upgrade == nil)
        expectWelcomeClosed(next)
    }

    @Test func aRevokedGrantIsCaughtAtTheGate() async throws {
        let settings = closedSettings(explained: true)
        let probe = FakeProbe(.blocked)
        let store = await store(probe, settings: settings)
        await store.startInstall(appCask)
        #expect(await waitUntil { store.appManagementPrompt != nil })
        #expect(store.appManagementPrompt?.reason == .firstUse)
        #expect(!settings.appManagementExplained)
        #expect(store.upgrade == nil)
        // "Continue Without It" runs it, without another probe.
        await store.appManagementNotNow()
        #expect(store.upgrade != nil)
        #expect(probe.calls == 1)
        expectWelcomeClosed(store)
    }

    @Test func brewsBlockIsStillExplainedWithoutReopeningTheWelcome() async throws {
        let settings = closedSettings(explained: true)
        let probe = FakeProbe(.unknown) // the probe can't tell: the flag stays
        let store = await store(probe, settings: settings, fail: true)
        await store.startInstall(appCask)
        #expect(await waitUntil { store.upgrade != nil })
        let session = try #require(store.upgrade)
        #expect(await waitUntil { session.isFinished && store.appManagementPrompt != nil })
        #expect(store.appManagementPrompt?.reason == .blocked)
        #expect(probe.calls == 1)
        store.showOnboardingIfFirstLaunch(allowed: true)
        expectWelcomeClosed(store)
    }

    @Test(arguments: [true, false])
    func anUnknownAnswerLeavesTheFlag(explained: Bool) async throws {
        let settings = closedSettings(explained: explained)
        let probe = FakeProbe(.unknown)
        let store = await store(probe, settings: settings)
        store.showOnboardingIfFirstLaunch(allowed: true)
        try? await Task.sleep(for: .milliseconds(100))
        #expect(probe.calls == 0) // 0.9.8: not at launch
        #expect(settings.appManagementExplained == explained)
        await store.startInstall(appCask) // the gate probes; "unknown" leaves the flag
        #expect(await waitUntil { probe.calls == 1 })
        try? await Task.sleep(for: .milliseconds(100))
        #expect(settings.appManagementExplained == explained)
    }

    @Test(arguments: [true, false])
    func withNoAppToProbeTheGateIsAsBefore(explained: Bool) async throws {
        let settings = closedSettings(explained: explained)
        let probe = FakeProbe(explained ? .blocked : .allowed)
        let store = await store(probe, settings: settings, exists: false)
        store.showOnboardingIfFirstLaunch(allowed: true)
        await store.startInstall(appCask) // at once, as before
        #expect((store.appManagementPrompt == nil) == explained)
        #expect((store.upgrade != nil) == explained)
        #expect(probe.calls == 0)
        #expect(settings.appManagementExplained == explained)
    }

    /// `allowed: false` and no opt-in: demo, script, e2e and snapshot runs.
    @Test(arguments: [true, false])
    func demoScriptAndE2ERunsNeverProbe(explained: Bool) async throws {
        let probe = FakeProbe(explained ? .blocked : .allowed)
        // Not a real launch, even with the opt-in on.
        let launch = closedSettings(explained: explained)
        let notReal = await store(probe, settings: launch)
        notReal.showOnboardingIfFirstLaunch(allowed: false)
        try? await Task.sleep(for: .milliseconds(100))
        #expect(probe.calls == 0)
        #expect(launch.appManagementExplained == explained)
        // The opt-in off (the demo's default): the launch and the gate.
        #expect(!Demo.dependencies(.arm64, pace: 0).refreshesAppManagementGrant)
        let settings = closedSettings(explained: explained)
        let off = await store(probe, settings: settings, refreshes: false)
        off.showOnboardingIfFirstLaunch(allowed: false)
        await off.startInstall(appCask)
        #expect((off.appManagementPrompt == nil) == explained)
        #expect((off.upgrade != nil) == explained)
        try? await Task.sleep(for: .milliseconds(100))
        #expect(probe.calls == 0)
        #expect(settings.appManagementExplained == explained)
    }

    @Test func aSecondClickWhileProbingStartsNothingMore() async throws {
        let settings = closedSettings()
        let probe = FakeProbe(.allowed)
        let store = await store(probe, settings: settings)
        await store.startInstall(appCask)
        await store.startInstall(appCask)
        #expect(store.upgrade == nil)
        #expect(await waitUntil { store.upgrade != nil })
        #expect(store.upgrade?.items.count == 1)
        #expect(probe.calls == 1)
    }

    @Test func anAdoptWaitingOnTheProbeCountsAsStartedAndKeepsItsChoices() async throws {
        let settings = closedSettings()
        let probe = FakeProbe(.allowed)
        let store = await store(probe, settings: settings)
        let item = AdoptPlanItem(token: "anybar", qualifiedName: "homebrew/cask/anybar", appPath: "/Applications/AnyBar.app",
                                 appVersion: "1.0", caskVersion: "1.0", autoUpdates: true, policy: .app)
        #expect(await store.startAdopt([item])) // not "didn't start"
        #expect(store.adopt.policiesToSave["homebrew/cask/anybar"] == .app)
        #expect(!(await store.startAdopt([item]))) // one at a time
        #expect(await waitUntil { store.upgrade != nil })
        #expect(store.upgrade?.action == .adopt)
        #expect(store.appManagementPrompt == nil)
    }

    @Test func theWelcomeSaysAPasswordMayStillBeAsked() {
        let note = OnboardingCopy.passwordNote
        #expect(note.contains("may still ask for your administrator password"))
        #expect(note.contains("Tankard never stores it"))
        #expect(note.contains("this screen can't grant it ahead of time"))
    }

    /// Most upgrades work without the permission, so the page may not say otherwise.
    @Test func theExplanationSaysWhatNeedsIt() {
        #expect(AppManagement.why.contains("belong to another account"))
        #expect(AppManagement.why.contains("can usually change the apps you installed yourself without this"))
    }
}
