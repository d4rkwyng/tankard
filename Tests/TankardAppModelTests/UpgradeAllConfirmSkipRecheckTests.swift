import Foundation
import os
import Testing
import TankardCore
@testable import TankardAppModel

// Upgrade All's Confirm hands the App Management first-use
// prompt the original list. A version skipped (or a cask left to its own
// updater) while that prompt was open must not be upgraded: the run-now
// buttons and the grant-refresh resume re-check the current flags, so the
// user's latest intent wins.

/// The first probe call suspends until the test answers it.
private actor HeldProbe128 {
    private let signal = AsyncStream<Void>.makeStream()
    private var pending: CheckedContinuation<AppManagementProbe.Result, Never>?
    private var calls = 0
    func run(_ path: String) async -> AppManagementProbe.Result {
        calls += 1
        guard calls == 1 else { return .allowed }
        return await withCheckedContinuation { c in
            pending = c
            signal.continuation.yield(())
        }
    }
    func waitForFirstCall() async {
        var it = signal.stream.makeAsyncIterator()
        _ = await it.next()
    }
    func answer(_ r: AppManagementProbe.Result) {
        pending?.resume(returning: r)
        pending = nil
    }
}

@MainActor
struct UpgradeAllConfirmSkipRecheckTests {
    enum Flag: CustomTestStringConvertible, Sendable {
        case skip, hold
        var testDescription: String { self == .skip ? "skip" : "hold" }
    }

    /// A store whose Upgrade All plan holds one formula and Chrome.
    struct Fixture {
        let s: AppStore
        let formula: Package
        let chrome: Package
    }

    func fixture(settings: AppSettings = testSettings(), deps: AppStore.Dependencies? = nil, only: [String]? = nil) async throws -> Fixture {
        var d = deps ?? Demo.dependencies(.arm64, pace: 0)
        d.remoteProbeTTL = 0
        InsightSettings(defaults: settings.defaults).includeSelfUpdatingApps = true
        let s = AppStore(deps: d, settings: settings)
        s.autoUpdate.conditions = FixedConditions(ac: nil, idle: nil, apps: [])
        await s.start()
        let chrome = try #require(s.packages.first { $0.name == "google-chrome" && $0.isManualUpgradeTarget })
        let formula = try #require(s.upgradable.first { $0.kind == .formula })
        return Fixture(s: s, formula: formula, chrome: chrome)
    }

    /// Opens an Upgrade All plan on `list` and returns the store once Confirm
    /// has put the first-use prompt up.
    func confirmToPrompt(_ f: Fixture, list: [Package]) async throws -> AppManagementPrompt {
        let s = f.s
        let plan = s.makeUpgradePlan(list, explicit: false)
        s.upgradePlan = plan
        s.showUpgradeSheet = true
        try #require(s.upgradePlan?.isUpgradeAll == true)
        await s.confirmUpgradePlan()
        let prompt = try #require(s.appManagementPrompt, "Confirm shows the first-use prompt")
        try #require(prompt.reason == .firstUse)
        try #require(prompt.origin.isUpgradeAll)
        try #require(s.upgrade == nil)
        return prompt
    }

    /// The user's click while the prompt (or the grant check) is up.
    func apply(_ flag: Flag, to p: Package, in s: AppStore) throws {
        switch flag {
        case .skip:
            s.setVersionSkipped(p, true)
            let now = try #require(s.packages.first { $0.id == p.id })
            try #require(now.versionSkipped == true)
        case .hold:
            s.setSelfUpdatePolicy(p, .app)
            let now = try #require(s.packages.first { $0.id == p.id })
            try #require(now.selfUpdateHeld == true, "the cask is left to its own updater")
        }
    }

    /// Skip flags go on a formula, holds on Chrome; the other one stays.
    func target(_ flag: Flag, _ f: Fixture) -> (hit: Package, stays: Package) {
        flag == .skip ? (f.formula, f.chrome) : (f.chrome, f.formula)
    }

    func expectNoRunWith(_ hit: Package, _ stays: Package, _ s: AppStore, _ flag: Flag) throws {
        #expect(s.upgrade == nil, "no run started: the plan shows what is left")
        let plan = try #require(s.upgradePlan, "the plan page shows what is left")
        let ids = plan.rows.map(\.package.id)
        #expect(!ids.contains(hit.id), "a package the user \(flag.testDescription)ped or held while the prompt was open is out")
        #expect(ids.contains(stays.id), "the rest stays")
        #expect(plan.changedNote?.contains("skipped or left to their own updater") == true)
    }

    @Test(arguments: [Flag.skip, .hold])
    func upgradeAllConfirmContinueDropsWhatGainedAFlagWhilePromptOpen_FIX(flag: Flag) async throws {
        let f = try await fixture()
        let t = target(flag, f)
        _ = try await confirmToPrompt(f, list: [f.formula, f.chrome])
        try apply(flag, to: t.hit, in: f.s)
        await f.s.appManagementContinue()
        try expectNoRunWith(t.hit, t.stays, f.s, flag)
    }

    @Test(arguments: [Flag.skip, .hold])
    func upgradeAllConfirmContinueWithoutItDropsWhatGainedAFlag_FIX(flag: Flag) async throws {
        let f = try await fixture()
        let t = target(flag, f)
        _ = try await confirmToPrompt(f, list: [f.formula, f.chrome])
        try apply(flag, to: t.hit, in: f.s)
        await f.s.appManagementNotNow()
        try expectNoRunWith(t.hit, t.stays, f.s, flag)
    }

    @Test(arguments: [Flag.skip, .hold])
    func upgradeAllConfirmGrantRefreshResumeDropsWhatGainedAFlag_FIX(flag: Flag) async throws {
        let probe = HeldProbe128()
        var deps = Demo.dependencies(.arm64, pace: 0)
        deps.refreshesAppManagementGrant = true
        deps.appManagementProbe = { await probe.run($0) }
        deps.appManagementProbeExists = { _ in true }
        let settings = testSettings()
        settings.onboardingDone = true
        settings.appManagementExplained = false
        let f = try await fixture(settings: settings, deps: deps)
        let s = f.s
        let t = target(flag, f)
        let plan = s.makeUpgradePlan([f.formula, f.chrome], explicit: false)
        s.upgradePlan = plan
        s.showUpgradeSheet = true
        try #require(s.upgradePlan?.isUpgradeAll == true)
        await s.confirmUpgradePlan()
        await probe.waitForFirstCall()
        try #require(s.appManagementGrantCheck != nil, "the grant check is running")
        try apply(flag, to: t.hit, in: s)
        await probe.answer(.allowed)
        // The check clears before the resumed Confirm has put the plan back:
        // wait for the whole probe task, which ends after both.
        await s.appManagementProbeTask?.value
        #expect(s.appManagementGrantCheck == nil)
        try expectNoRunWith(t.hit, t.stays, s, flag)
    }

    // Skip Apps runs the formulae only; one skipped meanwhile leaves nothing.
    @Test func upgradeAllConfirmSkipAppsDropsASkippedFormula_FIX() async throws {
        let f = try await fixture()
        _ = try await confirmToPrompt(f, list: [f.formula, f.chrome])
        try apply(.skip, to: f.formula, in: f.s)
        await f.s.appManagementSkipApps()
        #expect(f.s.upgrade == nil, "the skipped formula does not run")
        let plan = try #require(f.s.upgradePlan)
        #expect(!plan.rows.map(\.package.id).contains(f.formula.id))
    }

    // Every package gains a flag: nothing runs, the user is told why.
    @Test func upgradeAllConfirmNothingLeftRunsNothingAndSaysSo_FIX() async throws {
        let f = try await fixture()
        _ = try await confirmToPrompt(f, list: [f.chrome])
        try apply(.hold, to: f.chrome, in: f.s)
        await f.s.appManagementContinue()
        #expect(f.s.upgrade == nil)
        let plan = try #require(f.s.upgradePlan)
        #expect(plan.rows.isEmpty)
        #expect(plan.changedNote?.contains("skipped or left to their own updater") == true)
        #expect(f.s.showUpgradeSheet)
    }

    // A cask step macOS blocked in an Upgrade All run: the retry prompt keeps
    // the Upgrade All origin, so a skip or hold gained while it is up counts.
    @Test(arguments: [Flag.skip, .hold])
    func upgradeAllConfirmBlockedRetryPromptDropsWhatGainedAFlag_FIX(flag: Flag) async throws {
        let settings = testSettings()
        settings.appManagementExplained = true
        var deps = Demo.dependencies(.arm64, pace: 0.01, failAppManagement: true)
        deps.remoteProbeTTL = 0
        InsightSettings(defaults: settings.defaults).includeSelfUpdatingApps = true
        let s = AppStore(deps: deps, settings: settings)
        s.autoUpdate.conditions = FixedConditions(ac: nil, idle: nil, apps: [])
        await s.start()
        let chrome = try #require(s.packages.first { $0.name == "google-chrome" && $0.isManualUpgradeTarget })
        let formula = try #require(s.upgradable.first { $0.kind == .formula })
        let reads = s.refreshesCompleted
        s.upgradePlan = s.makeUpgradePlan([formula, chrome], explicit: false)
        s.showUpgradeSheet = true
        try #require(s.upgradePlan?.isUpgradeAll == true)
        await s.confirmUpgradePlan()
        let first = try #require(s.upgrade, "Confirm started the run")
        #expect(await waitUntil { first.isFinished })
        #expect(await waitUntil { s.refreshesCompleted > reads && !s.isRefreshing })
        let prompt = try #require(s.appManagementPrompt, "macOS blocked the cask step")
        try #require(prompt.reason == .blocked)
        try #require(prompt.packages.map(\.id) == [chrome.id])
        #expect(prompt.origin.isUpgradeAll, "the retry prompt carries the Upgrade All origin")
        let hit = try #require(s.packages.first { $0.id == chrome.id })
        try apply(flag, to: hit, in: s)
        await s.appManagementContinue()
        #expect(s.upgrade?.id == first.id, "no retry started")
        #expect(s.upgrade?.isRetry != true)
        let plan = try #require(s.upgradePlan, "the plan page shows what is left")
        #expect(plan.rows.isEmpty)
        #expect(plan.changedNote?.contains("skipped or left to their own updater") == true)
    }

    // Guard: a hand-picked upgrade's blocked retry still keeps a skipped package
    // (a hand-picked request may upgrade a skipped version).
    @Test func upgradeAllConfirmHandPickedBlockedRetryKeepsASkip_GUARD() async throws {
        let settings = testSettings()
        settings.appManagementExplained = true
        var deps = Demo.dependencies(.arm64, pace: 0.01, failAppManagement: true)
        deps.remoteProbeTTL = 0
        let s = AppStore(deps: deps, settings: settings)
        s.autoUpdate.conditions = FixedConditions(ac: nil, idle: nil, apps: [])
        await s.start()
        let chrome = try #require(s.packages.first { $0.name == "google-chrome" && $0.isManualUpgradeTarget })
        let reads = s.refreshesCompleted
        await s.startUpgrade([chrome])
        let first = try #require(s.upgrade)
        #expect(await waitUntil { first.isFinished })
        #expect(await waitUntil { s.refreshesCompleted > reads && !s.isRefreshing })
        let prompt = try #require(s.appManagementPrompt)
        try #require(prompt.reason == .blocked)
        #expect(!prompt.origin.isUpgradeAll)
        s.setVersionSkipped(chrome, true)
        let skippedNow = try #require(s.packages.first { $0.id == chrome.id })
        try #require(skippedNow.versionSkipped == true, "the live package is skipped")
        await s.appManagementContinue()
        #expect(s.upgrade?.id != first.id, "the hand-picked retry runs")
        #expect(s.upgrade?.isRetry == true)
        #expect(s.upgrade?.items.map(\.package.id) == [chrome.id], "the skipped package is the retry's exact target")
    }

    // Guard: nothing changed, so Continue still runs the whole Upgrade All.
    @Test func upgradeAllConfirmContinueWithNoChangeStillRuns_GUARD() async throws {
        let f = try await fixture()
        _ = try await confirmToPrompt(f, list: [f.formula, f.chrome])
        await f.s.appManagementContinue()
        #expect(f.s.upgrade != nil, "unchanged flags run as before")
    }

    // Guard: a package already skipped when Upgrade All opened keeps its place
    // (the plan holds it by design); one skipped while the prompt is up goes.
    // Asserts WHICH packages run, not only that something does.
    @Test func upgradeAllConfirmAlreadySkippedWhenOpenedStillRuns_GUARD() async throws {
        let f = try await fixture()
        let formulas = f.s.upgradable.filter { $0.kind == .formula }
        try #require(formulas.count >= 2)
        let baseline = formulas[0]
        let late = formulas[1]
        f.s.setVersionSkipped(baseline, true)
        let skipped = try #require(f.s.packages.first { $0.id == baseline.id })
        _ = try await confirmToPrompt(f, list: [skipped, late, f.chrome])
        try apply(.skip, to: late, in: f.s)
        await f.s.appManagementContinue()
        let shown = try #require(f.s.upgradePlan, "the dropped package shows the plan first")
        #expect(f.s.upgrade == nil)
        #expect(Set(shown.rows.map(\.package.id)) == [baseline.id, f.chrome.id])
        await f.s.confirmUpgradePlan()
        if f.s.appManagementPrompt != nil { await f.s.appManagementContinue() }
        let run = try #require(f.s.upgrade, "the rest runs")
        #expect(Set(run.items.map(\.package.id)) == [baseline.id, f.chrome.id],
                "the baseline-skipped package runs; the one skipped while the prompt was up does not")
    }

    // Guard: a hand-picked first-use prompt keeps a package skipped while it is
    // up (Continue, Continue Without It). Pins the hand-picked default.
    @Test(arguments: [false, true])
    func upgradeAllConfirmHandPickedFirstUseKeepsASkip_GUARD(notNow: Bool) async throws {
        let f = try await fixture()
        await f.s.startUpgrade([f.chrome])
        let prompt = try #require(f.s.appManagementPrompt, "the first-use prompt")
        try #require(prompt.reason == .firstUse)
        #expect(!prompt.origin.isUpgradeAll)
        f.s.setVersionSkipped(f.chrome, true)
        let skippedNow = try #require(f.s.packages.first { $0.id == f.chrome.id })
        try #require(skippedNow.versionSkipped == true)
        if notNow { await f.s.appManagementNotNow() } else { await f.s.appManagementContinue() }
        #expect(f.s.upgrade?.items.map(\.package.id) == [f.chrome.id], "a hand-picked request may upgrade a skipped version")
    }
}
