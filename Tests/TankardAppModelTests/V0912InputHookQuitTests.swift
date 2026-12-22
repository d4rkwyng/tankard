import Foundation
import os
import Testing
import TankardCore
@testable import TankardAppModel

/// 0.9.12 (a Mac lockup, 2026-12-09): an input-hook app (dictation,
/// shortcut or key-remapping tool, `InputHookApps`) is quit by Tankard,
/// gracefully, before its upgrade, never force-quit, never reopened.
/// Nothing here quits a real app: the fake conditions only edit a list.

@MainActor
final class QuitFakeConditions: AutoUpdateConditions {
    var apps: [RunningApp]
    /// The app ignores the request to quit.
    var refusesToQuit = false
    var quitRequests: [RunningApp] = []
    /// Every call that changes anything, in order ("quit <bundle id>"): the
    /// protocol has no way to open an app, so a reopen could only show here
    /// as an entry that isn't a quit.
    var calls: [String] = []
    init(apps: [RunningApp]) { self.apps = apps }
    func onACPower() -> Bool? { nil }
    func idleSeconds() -> TimeInterval? { nil }
    func runningApps() -> [RunningApp] { apps }
    func requestQuit(_ app: RunningApp) {
        quitRequests.append(app)
        calls.append("quit \(app.bundleID ?? app.path ?? "?")")
        if !refusesToQuit { apps.removeAll { $0 == app } }
    }
}

let wisprApp = RunningApp(path: "/Applications/Wispr Flow.app", bundleID: "com.electron.wispr-flow")
let wisprHelper = RunningApp(path: "/Applications/Wispr Flow.app/Contents/Helper.app", bundleID: "com.electron.wispr-flow.helper")

/// A virtual clock: sleeping adds to the total and returns at once.
final class VirtualClock: @unchecked Sendable {
    private let total = OSAllocatedUnfairLock(initialState: 0.0)
    var elapsed: TimeInterval { total.withLock { $0 } }
    var timing: InputHookQuitTiming {
        InputHookQuitTiming(timeout: 15, poll: 1) { [total] s in total.withLock { $0 += s } }
    }
}

// MARK: the quit itself (tests 1 and 2, below the store)

@MainActor
struct V0912InputHookQuitRunTests {
    @Test func aRunningAppIsAskedToQuitAndReportedQuitWhenGone() async {
        let c = QuitFakeConditions(apps: [wisprApp])
        let r = await InputHookQuit.run([wisprApp], conditions: c, timing: VirtualClock().timing)
        #expect(c.quitRequests == [wisprApp])
        #expect(r == InputHookQuitResult(quit: [wisprApp], stillRunning: []))
        #expect(c.apps.isEmpty)
    }

    /// An app that never quits is asked once, waited for about 15 s, then
    /// reported as still running. There is no force-terminate to call.
    @Test func anAppThatWontQuitIsReportedAfterTheTimeoutAndNotForced() async {
        let c = QuitFakeConditions(apps: [wisprApp])
        c.refusesToQuit = true
        let clock = VirtualClock()
        let r = await InputHookQuit.run([wisprApp], conditions: c, timing: clock.timing)
        #expect(r == InputHookQuitResult(quit: [], stillRunning: [wisprApp]))
        #expect(clock.elapsed >= 15 && clock.elapsed <= 16, "waited \(clock.elapsed) s")
        #expect(c.calls == ["quit com.electron.wispr-flow"], "one polite request, nothing else: \(c.calls)")
        #expect(c.apps == [wisprApp])
    }

    @Test func aGoneCheckNeedsTheAppToBeAbsentNotJustTheRequestSent() async {
        // The request returns, but the app is still in the list for 3 polls.
        let c = SlowQuitConditions(apps: [wisprApp], polls: 3)
        let r = await InputHookQuit.run([wisprApp], conditions: c, timing: VirtualClock().timing)
        #expect(r.quit == [wisprApp] && r.stillRunning.isEmpty)
        #expect(c.listed >= 3)
    }
}

@MainActor
final class SlowQuitConditions: AutoUpdateConditions {
    var apps: [RunningApp]
    var polls: Int
    var listed = 0
    init(apps: [RunningApp], polls: Int) { self.apps = apps; self.polls = polls }
    func onACPower() -> Bool? { nil }
    func idleSeconds() -> TimeInterval? { nil }
    func runningApps() -> [RunningApp] {
        listed += 1
        if listed > polls { apps = [] }
        return apps
    }
    func requestQuit(_ app: RunningApp) {}
}

// MARK: the run through the store

@MainActor
struct V0912InputHookQuitStoreTests {
    /// What brew was started with, and whether the app was still running then.
    final class Seen: @unchecked Sendable {
        let lock = OSAllocatedUnfairLock(initialState: [(args: [String], env: [String: String], appRunning: Bool)]())
        var starts: [(args: [String], env: [String: String], appRunning: Bool)] { lock.withLock { $0 } }
        func caskStarts(_ token: String) -> [(args: [String], env: [String: String], appRunning: Bool)] {
            starts.filter { $0.args.first == "upgrade" && $0.args.contains { $0.hasSuffix("/" + token) || $0 == token } }
        }
    }

    struct Rig {
        let store: AppStore
        let conditions: QuitFakeConditions
        let seen: Seen
        let wispr: Package
        let clock: VirtualClock
    }

    /// A store whose google-chrome cask is replaced by wispr-flow (installed
    /// as /Applications/Wispr Flow.app, quit ID the wildcard its cask uses).
    func rig(running: [RunningApp], dontQuit: Bool = false, refuses: Bool = false,
             exit: Int32 = 0, askpass: Bool = false, block: Bool = false, variant: Demo.Variant = .arm64,
             makeRunner: ((Seen, QuitFakeConditions) -> StreamingCommandRunning)? = nil) async throws -> Rig {
        let conditions = QuitFakeConditions(apps: running)
        conditions.refusesToQuit = refuses
        let seen = Seen()
        var deps = Demo.dependencies(variant, pace: 0)
        deps.appManagementGate = false
        if askpass { deps.askpassHelper = "/Applications/Tankard.app/Contents/MacOS/tankard-askpass" }
        deps.streamRunner = makeRunner?(seen, conditions) ?? ConditionAwareRunner(seen: seen, conditions: conditions, exit: exit, block: block)
        let settings = testSettings()
        InsightSettings(defaults: settings.defaults).dontQuitAppsDuringUpgrade = dontQuit
        let store = AppStore(deps: deps, settings: settings)
        store.autoUpdate.conditions = conditions
        let clock = VirtualClock()
        store.inputHookQuitTiming = clock.timing
        await store.start()
        var r = try #require(store.report)
        let i = try #require(r.packages.firstIndex { $0.name == "google-chrome" && $0.isManualUpgradeTarget })
        r.packages[i].id = "cask:homebrew/cask/wispr-flow"
        r.packages[i].name = "wispr-flow"
        r.packages[i].fullName = "homebrew/cask/wispr-flow"
        r.packages[i].appPaths = ["/Applications/Wispr Flow.app"]
        r.packages[i].quitBundleIDs = ["com.electron.wispr-flow*"]
        store.report = r
        return Rig(store: store, conditions: conditions, seen: seen, wispr: r.packages[i], clock: clock)
    }

    func run(_ rig: Rig, _ packages: [Package]? = nil) async throws -> UpgradeSession {
        await rig.store.requestUpgrade(packages ?? [rig.wispr])
        if rig.store.upgradePlan != nil { await rig.store.confirmUpgradePlan() }
        let s = try #require(rig.store.upgrade)
        #expect(await waitUntil { s.isFinished })
        return s
    }

    func state(_ s: UpgradeSession, _ token: String) -> UpgradeSession.ItemState? {
        s.items.first { $0.package.name == token }?.state
    }

    // MARK: 1. quit before the step; the step does not start while the app runs

    @Test func aRunningFlaggedAppIsQuitBeforeItsStepStarts() async throws {
        let r = try await rig(running: [wisprApp])
        let s = try await run(r)
        #expect(r.conditions.quitRequests == [wisprApp])
        let starts = r.seen.caskStarts("wispr-flow")
        #expect(starts.count == 1, "\(starts)")
        #expect(starts.first?.appRunning == false, "brew started while the app was still running")
        #expect(state(s, "wispr-flow") == .done)
    }

    /// The wildcard quit ID finds the helper process the cask's app owns.
    @Test func aHelperMatchedByTheWildcardIsQuitToo() async throws {
        let r = try await rig(running: [wisprApp, wisprHelper])
        _ = try await run(r)
        #expect(Set(r.conditions.quitRequests.compactMap(\.bundleID)) == ["com.electron.wispr-flow", "com.electron.wispr-flow.helper"])
        #expect(r.seen.caskStarts("wispr-flow").first?.appRunning == false)
    }

    // MARK: 2. it won't quit: held, reported, never forced

    @Test func anAppThatWontQuitHoldsItsStepAndSaysSo() async throws {
        let r = try await rig(running: [wisprApp], refuses: true)
        let s = try await run(r)
        #expect(r.seen.caskStarts("wispr-flow").isEmpty, "brew must not start while the app runs")
        #expect(state(s, "wispr-flow") == .skipped)
        #expect(s.appNotices.contains { $0.contains("Wispr Flow") && $0.contains("didn't quit") }, "\(s.appNotices)")
        #expect(r.conditions.calls == ["quit com.electron.wispr-flow"], "asked once, never forced: \(r.conditions.calls)")
        #expect(r.clock.elapsed >= 15, "waited \(r.clock.elapsed) s")
    }

    /// "Don't quit running apps during upgrades" is the user's word: the app
    /// is not quit, and (it replaced under a live input hook is what
    /// locked a Mac) its step is held instead.
    @Test func dontQuitRunningAppsHoldsAFlaggedAppInsteadOfQuittingIt() async throws {
        let r = try await rig(running: [wisprApp], dontQuit: true)
        let s = try await run(r)
        #expect(r.conditions.quitRequests.isEmpty)
        #expect(r.seen.caskStarts("wispr-flow").isEmpty)
        #expect(state(s, "wispr-flow") == .skipped)
        #expect(s.appNotices.contains { $0.contains("Wispr Flow") }, "\(s.appNotices)")
    }

    // MARK: 3. after the step: never reopened; a notice

    @Test func afterSuccessTheAppStaysClosedAndTheNoticeSaysHow() async throws {
        let r = try await rig(running: [wisprApp])
        let s = try await run(r)
        #expect(r.conditions.apps.isEmpty, "the app was reopened")
        #expect(r.conditions.calls == ["quit com.electron.wispr-flow"])
        #expect(s.appNotices.contains { $0.contains("Wispr Flow") && $0.contains("updated and is closed") && $0.contains("Accessibility") }, "\(s.appNotices)")
    }

    @Test func afterAFailedStepTheAppIsNotReopenedEither() async throws {
        let r = try await rig(running: [wisprApp], exit: 1)
        let s = try await run(r)
        #expect(state(s, "wispr-flow") == .failed(1))
        #expect(r.conditions.apps.isEmpty)
        #expect(r.conditions.calls == ["quit com.electron.wispr-flow"])
        #expect(!s.appNotices.contains { $0.contains("updated and is closed") }, "a failed upgrade was reported as an update: \(s.appNotices)")
        #expect(s.appNotices.contains { $0.contains("Wispr Flow") && $0.contains("still closed") }, "\(s.appNotices)")
    }

    // MARK: 4. a flagged app that isn't running is never touched

    @Test func aFlaggedAppThatIsNotRunningIsNeverQuitOrOpened() async throws {
        let r = try await rig(running: [])
        let s = try await run(r)
        #expect(r.conditions.calls.isEmpty)
        #expect(r.seen.caskStarts("wispr-flow").count == 1)
        #expect(s.appNotices.isEmpty, "\(s.appNotices)")
    }

    // MARK: 5. NO_UPGRADE_QUIT_CASKS for the managed-quit steps only

    @Test func onlyAFlaggedCasksStepGetsNoQuit() async throws {
        let r = try await rig(running: [wisprApp])
        // iterm2, by name: an ordinary cask that is explicitly not one of the no-quit set
        // (not on the input-hook list, not Tankard's own cask, and no setting turns it on).
        // The demo's iterm2 is up to date: make it outdated like the wispr stand-in.
        var rep = try #require(r.store.report)
        let k = try #require(rep.packages.firstIndex { $0.kind == .cask && $0.name == "iterm2" })
        rep.packages[k].upgradeAvailable = true
        rep.packages[k].installedVersion = r.wispr.installedVersion
        rep.packages[k].installedVersions = r.wispr.installedVersions
        rep.packages[k].currentVersion = r.wispr.currentVersion
        r.store.report = rep
        let other = try #require(r.store.packages.first { $0.kind == .cask && $0.name == "iterm2" && $0.isManualUpgradeTarget })
        #expect(!InputHookApps.isFlagged(cask: other.name, quitBundleIDs: other.quitBundleIDs) && !SelfInstall.isTankardCask(other))
        #expect(InsightSettings.extraEnvironment(.upgrade, other, dontQuitApps: false).isEmpty)
        let s = try await run(r, [r.wispr, other])
        let wispr = r.seen.caskStarts("wispr-flow")
        #expect(wispr.first?.env[InsightSettings.noQuitKey] == "1")
        // Upgrade steps only: the `brew fetch` that runs first names both casks too.
        let others = r.seen.starts.filter { $0.args.first == "upgrade" && $0.args.contains { $0.hasSuffix("/" + other.name) } }
        #expect(others.count == 1 && others.first?.env[InsightSettings.noQuitKey] == nil, "\(others.map { ($0.args, $0.env[InsightSettings.noQuitKey]) })")
        _ = s
    }

    @Test func extraEnvironmentSetsNoQuitForFlaggedCasksOnlyAndOnlyForUpgrades() async throws {
        let r = try await rig(running: [])
        let chrome = try #require(r.store.packages.first { $0.kind == .cask && $0.name != "wispr-flow" })
        let formula = try #require(r.store.packages.first { $0.kind == .formula })
        #expect(InsightSettings.extraEnvironment(.upgrade, r.wispr, dontQuitApps: false) == [InsightSettings.noQuitKey: "1"])
        #expect(InsightSettings.extraEnvironment(.upgrade, chrome, dontQuitApps: false).isEmpty)
        #expect(InsightSettings.extraEnvironment(.upgrade, formula, dontQuitApps: false).isEmpty)
        #expect(InsightSettings.extraEnvironment(.install, r.wispr, dontQuitApps: false).isEmpty)
    }

    // MARK: 8. the notice only for flagged apps (plan page)

    @Test func thePlanNamesAFlaggedAppAndSaysMacOSMayAskAgain() async throws {
        let r = try await rig(running: [wisprApp])
        await r.store.requestUpgrade([r.wispr])
        let plan = try #require(r.store.upgradePlan, "a running input-hook app needs the plan page")
        let note = try #require(plan.inputHookNote)
        #expect(note.contains("Wispr Flow") && note.contains("Privacy & Security"), "\(note)")
        #expect(plan.inputHookCaskAppsToRun.map(\.name) == ["Wispr Flow"])
        // Not the generic "opened again afterwards" line: it is never reopened.
        #expect(plan.runningAppsNote == nil, "\(String(describing: plan.runningAppsNote))")
    }

    // 0.9.12 (VM, 2026-12-10): with "Don't quit running apps during upgrades"
    // on, the run holds a flagged app that is open instead of quitting it, so
    // the plan page must not say Tankard will quit it.
    @Test func thePlanMakesNoQuitClaimWhileDontQuitRunningAppsIsOn() async throws {
        let r = try await rig(running: [wisprApp], dontQuit: true)
        await r.store.requestUpgrade([r.wispr])
        let plan = try #require(r.store.upgradePlan, "the held app still shows the plan page")
        #expect(plan.inputHookNote == nil, "\(String(describing: plan.inputHookNote))")
        // Nor the generic "closed ... and opened again" line.
        #expect(plan.runningAppsNote == nil, "\(String(describing: plan.runningAppsNote))")
    }

    @Test func thePlanStillSaysTankardWillQuitAFlaggedAppWhenTheSettingIsOff() async throws {
        let r = try await rig(running: [wisprApp], dontQuit: false)
        await r.store.requestUpgrade([r.wispr])
        let plan = try #require(r.store.upgradePlan)
        let note = try #require(plan.inputHookNote)
        #expect(note.contains("will quit") && note.contains("Wispr Flow"), "\(note)")
    }

    @Test func anOrdinaryRunningAppGetsTheOrdinaryNoteAndNoInputHookNotice() async throws {
        let r = try await rig(running: [RunningApp(path: "/Applications/Google Chrome.app", bundleID: "com.google.Chrome")])
        let chrome = try #require(r.store.packages.first { $0.kind == .cask && $0.name != "wispr-flow" && $0.isManualUpgradeTarget })
        var plan = UpgradePlan(packages: [chrome], classifier: r.store.deps.classifier)
        plan.runningApps = [RunningCaskApp(packageID: chrome.id, name: "Google Chrome", identity: "/Applications/Google Chrome.app")]
        #expect(plan.inputHookNote == nil)
        #expect(plan.inputHookCaskAppsToRun.isEmpty)
        #expect(plan.runningAppsNote != nil)
    }

    // MARK: 7 (store level): detection through the wildcard

    @Test func theWildcardQuitIDMatchesRunningBundleIDsAndNoUnrelatedOne() async throws {
        let r = try await rig(running: [])
        let p = r.wispr
        var onlyID = p
        onlyID.appPaths = nil
        let unrelated = [RunningApp(path: "/Applications/Other.app", bundleID: "com.electron.other"),
                         RunningApp(path: "/Applications/X.app", bundleID: "com.electron.wispr-flowx-unrelated")]
        #expect(AutoUpdateSafeMode.runningApps(onlyID, running: unrelated).isEmpty)
        #expect(AutoUpdateSafeMode.runningApps(onlyID, running: [wisprApp, wisprHelper]).count == 2)
        #expect(AutoUpdateSafeMode.runningApp(onlyID, running: [wisprHelper]) != nil)
        #expect(AutoUpdateSafeMode.runningApp(onlyID, running: unrelated) == nil)
    }

    // MARK: the password group never carries a flagged cask

    /// With "Don't quit" on every step's environment is the same, which alone
    /// would let the group form: the guard is what keeps the flagged cask out.
    @Test func aFlaggedCaskIsNeverPartOfAPasswordGroup() async throws {
        let r = try await rig(running: [wisprApp], dontQuit: true, askpass: true)
        r.store.demoRequirePassword("wispr-flow")
        let others = r.store.packages.filter { $0.kind == .cask && $0.name != "wispr-flow" && $0.isManualUpgradeTarget }
        try #require(others.count >= 2)
        for o in others.prefix(2) { r.store.demoRequirePassword(o.name) }
        let pw = r.store.packages.filter { $0.kind == .cask && AdminPassword.required($0) && $0.isManualUpgradeTarget }
        // Control: without the flagged cask, two password casks do form a group.
        let control = r.store.passwordGroupPlan(.upgrade, pw.filter { $0.name != "wispr-flow" },
                                                env: [:], brew: "/opt/homebrew/bin/brew", foreign: nil)
        try #require(control != nil, "the control group must form, or this test proves nothing")
        let plan = r.store.passwordGroupPlan(.upgrade, pw, env: [:], brew: "/opt/homebrew/bin/brew", foreign: nil)
        #expect(plan == nil, "a flagged cask in a password group would skip its quit step: \(String(describing: plan?.packageIDs))")
    }
}

/// brew as the tests run it: records every start with whether the app was
/// still in the running list at that moment, then exits `exit`.
final class ConditionAwareRunner: StreamingCommandRunning, @unchecked Sendable {
    let seen: V0912InputHookQuitStoreTests.Seen
    let conditions: QuitFakeConditions
    let exit: Int32
    /// brew that never finishes on its own (a Stop ends it).
    let block: Bool
    init(seen: V0912InputHookQuitStoreTests.Seen, conditions: QuitFakeConditions, exit: Int32, block: Bool = false) {
        self.block = block
        self.seen = seen
        self.conditions = conditions
        self.exit = exit
    }
    func stream(_ executable: String, _ arguments: [String], environment: [String: String],
                output: @escaping @Sendable (Data) -> Void) async throws -> Int32 {
        let running = await MainActor.run { !conditions.apps.isEmpty }
        seen.lock.withLock { $0.append((arguments, environment, running)) }
        if block, arguments.first == "upgrade" { try await sleepUntilCancelled() }
        return arguments.first == "upgrade" ? exit : 0
    }
}

// MARK: 6. automatic runs

@MainActor
struct V0912InputHookAutoTests {
    func cask(_ name: String, app: String, quit: [String]) -> Package {
        pkg(name, kind: .cask, apps: [app], quit: quit)
    }

    func plan(_ p: Package, running: [RunningApp], dontQuit: Bool) -> AutoUpdatePlan {
        AutoUpdateSafeMode.plan([p], classifier: CompileClassifier(), running: running, dontQuitApps: dontQuit)
    }

    func isHookSkip(_ plan: AutoUpdatePlan) -> Bool {
        plan.skipped.contains { if case .inputHookRunning = $0.reason { true } else { false } }
    }

    @Test func aRunningFlaggedCaskIsSkippedNotQuit() {
        let p = cask("wispr-flow", app: "/Applications/Wispr Flow.app", quit: ["com.electron.wispr-flow*"])
        for dontQuit in [false, true] {
            let r = plan(p, running: [wisprApp], dontQuit: dontQuit)
            #expect(r.run.isEmpty, "dontQuit=\(dontQuit): it must wait for the app to be closed")
            #expect(isHookSkip(r), "dontQuit=\(dontQuit): \(r.skipped.map(\.reason))")
        }
    }

    @Test func aFlaggedCaskWhoseAppIsNotRunningRuns() {
        let p = cask("wispr-flow", app: "/Applications/Wispr Flow.app", quit: ["com.electron.wispr-flow*"])
        #expect(plan(p, running: [], dontQuit: false).run.map(\.name) == ["wispr-flow"])
        #expect(plan(p, running: [], dontQuit: true).run.map(\.name) == ["wispr-flow"])
    }

    @Test func anOrdinaryCaskStillRunsWithDontQuitOn() {
        let p = cask("some-editor", app: "/Applications/Some Editor.app", quit: ["com.example.editor"])
        let running = [RunningApp(path: "/Applications/Some Editor.app", bundleID: "com.example.editor")]
        #expect(plan(p, running: running, dontQuit: true).run.map(\.name) == ["some-editor"])
        #expect(plan(p, running: running, dontQuit: false).run.isEmpty)
    }
}
