import Foundation
import Testing
import TankardCore
@testable import TankardAppModel

/// 0.9.13 (sweep finding K1): 0.9.12 upgraded karabiner-elements while it
/// ran. Its cask is a pkg: no `app` artifact and no `uninstall quit`, so
/// Tankard had no path and no bundle ID to find the running app by, and the
/// no-quit setting let brew replace it open. A flagged cask whose app Tankard
/// can't confirm is closed (an app artifact, an ID to know it by, and none of
/// its processes running) is now HELD: never passed to brew.
///
/// Real data: Tests/TankardCoreTests/Fixtures/K1/<token>.json is the output
/// of `brew info --json=v2 --cask <token>` for every InputHookApps token,
/// captured in a throwaway VM on 2026-12-09 (never host brew).
let k1Tokens = Array(InputHookApps.caskTokens).sorted()
/// Casks whose JSON has an `uninstall quit` ID.
let k1QuitIDTokens = ["alfred", "bettertouchtool", "hammerspoon", "raycast", "superwhisper", "textexpander"]
/// Casks with an app artifact and no quit ID: the installed app's Info.plist is the only ID.
let k1NoQuitIDTokens = ["espanso", "homerow", "keyboard-maestro", "wispr-flow"]

extension V0912InputHookQuitStoreTests {
    static func k1Cask(_ token: String) throws -> BrewInfoJSON.Cask {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("TankardCoreTests/Fixtures/K1/\(token).json")
        let cask = try JSONDecoder().decode(BrewInfoJSON.self, from: Data(contentsOf: url)).casks.first
        return try #require(cask, "\(token): no cask in the fixture")
    }

    /// The rig's wispr-flow stand-in, replaced by the real cask's fields.
    func k1Rig(_ token: String, running: [RunningApp], resolver: (@Sendable (String) -> String?)? = { _ in nil },
               exit: Int32 = 0, askpass: Bool = false, block: Bool = false,
               makeRunner: ((Seen, QuitFakeConditions) -> StreamingCommandRunning)? = nil) async throws -> (Rig, Package) {
        let r = try await rig(running: running, exit: exit, askpass: askpass, block: block, makeRunner: makeRunner)
        let cask = try Self.k1Cask(token)
        var rep = try #require(r.store.report)
        let i = try #require(rep.packages.firstIndex { $0.name == "wispr-flow" })
        var np = StatusClassifier(platform: BottlePlatform(arch: .arm64, macOSVersion: "27", cellar: "/opt/homebrew/Cellar"), intelbrewMode: false).classify(cask: cask, outdated: true)
        let old = rep.packages[i]
        np.status = old.status
        np.statusLabel = old.statusLabel
        np.installedVersion = old.installedVersion
        np.installedVersions = old.installedVersions
        np.currentVersion = old.currentVersion
        rep.packages[i] = np
        r.store.report = rep
        r.store.bundleIDResolver = resolver ?? { Bundle(path: $0)?.bundleIdentifier }
        let p = try #require(r.store.packages.first { $0.name == token })
        try #require(p.isManualUpgradeTarget, "\(token) is not an upgrade target in the rig")
        return (r, p)
    }

    /// brew starts other than the prefetch (`brew fetch` only downloads).
    func k1BrewArgs(_ r: Rig) -> [[String]] {
        r.seen.starts.map(\.args).filter { $0.first != "fetch" }
    }

    // MARK: 4a: karabiner-elements with its menu app running is held

    @Test func k1KarabinerWithItsMenuAppRunningIsHeldAndNeverReachesBrew() async throws {
        let menu = RunningApp(path: "/Applications/Karabiner-Elements.app/Contents/Library/Karabiner-Menu.app",
                              bundleID: "org.pqrs.Karabiner-Menu")
        let (r, p) = try await k1Rig("karabiner-elements", running: [menu])
        let s = try await run(r, [p])
        #expect(!k1BrewArgs(r).contains { $0.contains { $0.hasSuffix("karabiner-elements") } },
                "brew was given the held token: \(k1BrewArgs(r))")
        #expect(r.seen.caskStarts("karabiner-elements").isEmpty)
        #expect(state(s, "karabiner-elements") == .skipped)
        #expect(r.conditions.calls.isEmpty, "a held step sends nothing to the app, no quit and no signal: \(r.conditions.calls)")
        #expect(s.appNotices.contains { $0.contains("brew upgrade --cask karabiner-elements") }, "\(s.appNotices)")
    }

    // MARK: 4b: no app artifact and nothing running: can't tell, so held

    @Test func k1AFlaggedCaskWithNoAppArtifactAndNothingRunningIsHeld() async throws {
        let (r, p) = try await k1Rig("karabiner-elements", running: [])
        #expect(p.appPaths?.isEmpty == true, "the real cask has no app artifact")
        let s = try await run(r, [p])
        #expect(!k1BrewArgs(r).contains { $0.contains { $0.hasSuffix("karabiner-elements") } },
                "brew was given the held token: \(k1BrewArgs(r))")
        #expect(state(s, "karabiner-elements") == .skipped)
        #expect(s.appNotices.count == 1, "\(s.appNotices)")
        #expect(s.appNotices.first?.contains("Karabiner Elements") == true, "\(s.appNotices)")
        #expect(s.appNotices.first?.contains("brew upgrade --cask karabiner-elements") == true, "\(s.appNotices)")
        #expect(s.failedItems.isEmpty, "a held step is not a failure")
    }

    // MARK: 8a: every listed token, real data, never upgraded open

    /// Each token's real cask JSON, its app running (by path, or for the pkg
    /// cask by its signal-listed menu app): brew is never started while the
    /// app is open, and a step that is held says so.
    @Test(arguments: k1Tokens)
    func k1EveryListedTokenIsNeverUpgradedOpen(token: String) async throws {
        let cask = try Self.k1Cask(token)
        let path = try #require(cask.appPaths?.first ?? (token == "karabiner-elements"
            ? "/Applications/Karabiner-Elements.app/Contents/Library/Karabiner-Menu.app" : nil))
        let id = cask.quitBundleIDs?.first ?? (token == "karabiner-elements" ? "org.pqrs.Karabiner-Menu" : "stub.\(token)")
        let app = RunningApp(path: path, bundleID: id)
        let (r, p) = try await k1Rig(token, running: [app], resolver: { _ in "stub.\(token)" })
        #expect(InputHookApps.isFlagged(cask: p.name, quitBundleIDs: p.quitBundleIDs))
        let s = try await run(r, [p])
        let starts = r.seen.caskStarts(token)
        #expect(starts.allSatisfy { !$0.appRunning }, "\(token): brew started while the app was open")
        if starts.isEmpty {
            #expect(state(s, token) == .skipped)
            #expect(!s.appNotices.isEmpty, "\(token): held with no notice")
        } else {
            #expect(!r.conditions.quitRequests.isEmpty, "\(token): upgraded without a quit")
            #expect(state(s, token) == .done)
        }
    }

    // MARK: guards: pass before and after the fix

    /// An app artifact, an ID to know it by, not running: upgraded as ever.
    @Test func k1AFlaggedCaskWithAnAppAndAnIDThatIsNotRunningUpgradesNormally() async throws {
        let (r, p) = try await k1Rig("alfred", running: [])
        let s = try await run(r, [p])
        #expect(r.seen.caskStarts("alfred").count == 1, "\(k1BrewArgs(r))")
        #expect(r.conditions.calls.isEmpty)
        #expect(state(s, "alfred") == .done)
        #expect(s.appNotices.isEmpty, "\(s.appNotices)")
    }

    /// The four casks whose JSON names no quit ID, with the installed app's
    /// ID resolved (stubbed): quit, then upgraded.
    @Test(arguments: k1NoQuitIDTokens)
    func k1NoQuitIDTokensWithAResolvedIDAreQuitThenUpgraded(token: String) async throws {
        let cask = try Self.k1Cask(token)
        let app = RunningApp(path: try #require(cask.appPaths?.first), bundleID: "stub.\(token)")
        let (r, p) = try await k1Rig(token, running: [app], resolver: { _ in "stub.\(token)" })
        let s = try await run(r, [p])
        #expect(r.conditions.quitRequests == [app])
        let starts = r.seen.caskStarts(token)
        #expect(starts.count == 1 && starts.first?.appRunning == false, "\(starts)")
        #expect(state(s, token) == .done)
    }

    /// The six casks whose JSON has a quit ID keep their result.
    @Test(arguments: k1QuitIDTokens)
    func k1QuitIDTokensKeepTheirResult(token: String) async throws {
        let cask = try Self.k1Cask(token)
        let app = RunningApp(path: nil, bundleID: try #require(cask.quitBundleIDs?.first))
        let (r, p) = try await k1Rig(token, running: [app])
        let s = try await run(r, [p])
        #expect(r.conditions.quitRequests == [app])
        let starts = r.seen.caskStarts(token)
        #expect(starts.count == 1 && starts.first?.appRunning == false, "\(starts)")
        #expect(state(s, token) == .done)
    }

    // MARK: 8b: the held line, in every outcome a session can end in

    /// The held notice in a session where another step succeeds, one fails,
    /// and the held one stays held: it is never worded as an update, a close
    /// or a failure, and brew never gets its token.
    @Test(arguments: [Int32(0), Int32(1)])
    func k1HeldNoticeInEveryOutcome(exit: Int32) async throws {
        let (r, p) = try await k1Rig("karabiner-elements", running: [], exit: exit)
        // iterm2, made outdated like the stand-in (see aFlaggedAppThatIsNotRunning...).
        var rep = try #require(r.store.report)
        let k = try #require(rep.packages.firstIndex { $0.kind == .cask && $0.name == "iterm2" })
        rep.packages[k].upgradeAvailable = true
        rep.packages[k].installedVersion = p.installedVersion
        rep.packages[k].installedVersions = p.installedVersions
        rep.packages[k].currentVersion = p.currentVersion
        r.store.report = rep
        let other = try #require(r.store.packages.first { $0.kind == .cask && $0.name == "iterm2" && $0.isManualUpgradeTarget })
        let s = try await run(r, [p, other])
        #expect(state(s, "iterm2") == (exit == 0 ? .done : .failed(1)), "the other step's own outcome: exit \(exit)")
        #expect(state(s, "karabiner-elements") == .skipped)
        #expect(s.failedItems.map(\.package.name) == (exit == 0 ? [] : ["iterm2"]), "a held step is not a failure")
        let notice = try #require(s.appNotices.first { $0.contains("karabiner-elements") }, "\(s.appNotices)")
        #expect(!notice.contains("updated") && !notice.contains("closed") && !notice.contains("failed"), "\(notice)")
        #expect(notice.contains("Quit") && notice.contains("brew upgrade --cask karabiner-elements"), "\(notice)")
        #expect(s.appNotices.filter { $0.contains("karabiner-elements") }.count == 1, "not repeated: \(s.appNotices)")
        #expect(!k1BrewArgs(r).contains { $0.contains { $0.hasSuffix("karabiner-elements") } }, "exit \(exit)")
    }

    // MARK: 8b, the rest of the matrix: stopped, cancelled, auto-update

    /// A second outdated cask (iterm2), in the same shape as the stand-in.
    /// `after`: renamed so it sorts after karabiner-elements (steps run in the report's order).
    func k1Other(_ r: Rig, like p: Package, after: Bool = false, pkgInstaller: Bool = false) throws -> Package {
        var rep = try #require(r.store.report)
        let k = try #require(rep.packages.firstIndex { $0.kind == .cask && $0.name == "iterm2" })
        rep.packages[k].upgradeAvailable = true
        rep.packages[k].installedVersion = p.installedVersion
        rep.packages[k].installedVersions = p.installedVersions
        rep.packages[k].currentVersion = p.currentVersion
        // karabiner's pkg needs a password, and such steps run last (AdminPassword.runOrder):
        // for it to be held first, the other step must be one too.
        if pkgInstaller { rep.packages[k].installsPkg = true }
        if after {
            rep.packages[k].id = "cask:homebrew/cask/zz-other"
            rep.packages[k].name = "zz-other"
            rep.packages[k].fullName = "homebrew/cask/zz-other"
            // Steps run in the report's order: move it behind the stand-in.
            rep.packages.append(rep.packages.remove(at: k))
        }
        r.store.report = rep
        let name = after ? "zz-other" : "iterm2"
        return try #require(r.store.packages.first { $0.kind == .cask && $0.name == name && $0.isManualUpgradeTarget })
    }

    func k1Started(_ r: Rig, _ packages: [Package]) async throws -> UpgradeSession {
        await r.store.requestUpgrade(packages)
        if r.store.upgradePlan != nil { await r.store.confirmUpgradePlan() }
        return try #require(r.store.upgrade)
    }

    /// Held first, then another step that is running when the user presses
    /// Stop Now: the hold already happened, so its notice is true and stays;
    /// the held step is skipped (not stopped, not failed); the other is stopped.
    @Test func k1HeldNoticeSurvivesAStopNowOfALaterStep() async throws {
        let (r, p) = try await k1Rig("karabiner-elements", running: [], block: true)
        let other = try k1Other(r, like: p, after: true, pkgInstaller: true)
        let s = try await k1Started(r, [p, other])
        #expect(await waitUntil { s.current != nil && state(s, "zz-other") == .running })
        s.stopNow()
        #expect(await waitUntil { s.isFinished })
        #expect(state(s, "karabiner-elements") == .skipped, "\(s.items.map { ($0.package.name, $0.state) }) \(s.appNotices)")
        #expect(s.failedItems.isEmpty, "a held step is not a failure: \(s.failedItems.map(\.package.name))")
        #expect(s.appNotices.filter { $0.contains("brew upgrade --cask karabiner-elements") }.count == 1, "\(s.appNotices)")
        #expect(s.title.contains("stopped"), "\(s.title)")
        #expect(!k1BrewArgs(r).contains { $0.contains { $0.hasSuffix("karabiner-elements") } })
    }

    /// Stop Now while an earlier step runs: the held step is never reached,
    /// so it is stopped, not held, and no notice claims otherwise.
    @Test func k1AStepStoppedBeforeItsHoldIsReachedGetsNoHeldNotice() async throws {
        let (r, p) = try await k1Rig("karabiner-elements", running: [], block: true)
        let other = try k1Other(r, like: p)
        let s = try await k1Started(r, [other, p])
        #expect(await waitUntil { s.current != nil && state(s, "iterm2") == .running })
        s.stopNow()
        #expect(await waitUntil { s.isFinished })
        #expect(state(s, "karabiner-elements") == .cancelled)
        #expect(s.failedItems.isEmpty)
        #expect(!s.appNotices.contains { $0.contains("karabiner") || $0.contains("Karabiner") }, "\(s.appNotices)")
        #expect(!k1BrewArgs(r).contains { $0.contains { $0.hasSuffix("karabiner-elements") } })
    }

    /// The password dialog cancelled on a later step: that step fails
    /// ("cancelled" run), the held step stays skipped and its notice stays true.
    @Test func k1HeldNoticeWhenALaterStepsPasswordIsCancelled() async throws {
        let lines = ["==> Running installer for zz-other with `sudo` (which may request your password)...",
                     "Sorry, try again.", "sudo: no password was provided", "sudo: 1 incorrect password attempt",
                     "Error: Failure while executing; `/usr/bin/sudo -u root -A -E -- /usr/sbin/installer` exited with 1."]
        let (r, p) = try await k1Rig("karabiner-elements", running: [], askpass: true) { seen, conditions in
            K1SudoCancelRunner(seen: seen, conditions: conditions, lines: lines)
        }
        let other = try k1Other(r, like: p, after: true)
        let s = try await k1Started(r, [p, other])
        #expect(await waitUntil { s.isFinished })
        #expect(s.sudoOutcome == .cancelled)
        #expect(s.title == "Upgrade cancelled", "\(s.title)")
        #expect(state(s, "karabiner-elements") == .skipped)
        #expect(s.failedItems.map(\.package.name) == ["zz-other"], "only the step that asked for a password failed")
        #expect(s.appNotices.filter { $0.contains("brew upgrade --cask karabiner-elements") }.count == 1, "\(s.appNotices)")
        #expect(!k1BrewArgs(r).contains { $0.contains { $0.hasSuffix("karabiner-elements") } })
    }

    /// The user cancels the plan sheet: nothing starts, nothing is held,
    /// nothing is said.
    @Test func k1CancellingThePlanStartsNothingAndHoldsNothing() async throws {
        let (r, p) = try await k1Rig("karabiner-elements", running: [])
        await r.store.requestUpgrade([p])
        if r.store.upgradePlan != nil { r.store.cancelUpgradePlan() } else { r.store.upgrade?.stopNow() }
        #expect(await waitUntil { r.store.upgrade == nil || r.store.upgrade?.isFinished == true })
        #expect(!k1BrewArgs(r).contains { $0.contains { $0.hasSuffix("karabiner-elements") } })
        if let s = r.store.upgrade { #expect(s.failedItems.isEmpty) }
    }

    // MARK: automatic (unattended) runs

    func k1Packages(_ token: String) throws -> Package {
        var p = StatusClassifier(platform: BottlePlatform(arch: .arm64, macOSVersion: "27", cellar: "/opt/homebrew/Cellar"), intelbrewMode: false)
            .classify(cask: try Self.k1Cask(token), outdated: true)
        p.installedVersion = "1.0"; p.installedVersions = ["1.0"]; p.currentVersion = "2.0"
        return p
    }

    /// The real karabiner-elements cask is never in an automatic run's list,
    /// running or not, every time the plan is made (so nothing retries it).
    @Test func k1AutoUpdateNeverRunsTheRealKarabinerCask() throws {
        let p = try k1Packages("karabiner-elements")
        let menu = RunningApp(path: nil, bundleID: "org.pqrs.Karabiner-Menu")
        for running in [[], [menu]] {
            for _ in 0..<2 {
                let plan = AutoUpdateSafeMode.plan([p], classifier: CompileClassifier(), running: running, dontQuitApps: false)
                #expect(plan.run.isEmpty, "running=\(running.count)")
                #expect(plan.skipped.map(\.package.name) == ["karabiner-elements"], "\(plan.skipped.map(\.reason))")
            }
        }
    }

    /// A flagged cask with no app artifact (not a pkg that asks for a password),
    /// or an app with no ID to know it by, is left out of an automatic run.
    @Test func k1AutoUpdateLeavesOutAFlaggedCaskItCannotConfirmIsClosed() {
        let noApp = pkg("wispr-flow", kind: .cask, apps: [], quit: [])
        let noID = pkg("wispr-flow", kind: .cask, apps: ["/Applications/Wispr Flow.app"], quit: [])
        for p in [noApp, noID] {
            let plan = AutoUpdateSafeMode.plan([p], classifier: CompileClassifier(), running: [], dontQuitApps: false)
            #expect(plan.run.isEmpty)
            #expect(plan.skipped.contains { $0.reason == .appUnknown }, "\(plan.skipped.map(\.reason))")
        }
        // With the installed app's ID read, the same cask runs when it is closed.
        let plan = AutoUpdateSafeMode.plan([noID], classifier: CompileClassifier(), running: [], dontQuitApps: false,
                                           resolveBundleID: { _ in "com.electron.wispr-flow" })
        #expect(plan.run.map(\.name) == ["wispr-flow"])
    }

    /// A process its `uninstall signal` stanza names, running: left out as running.
    @Test func k1AutoUpdateLeavesOutACaskWhoseSignalListedProcessRuns() {
        var p = pkg("wispr-flow", kind: .cask, apps: ["/Applications/Wispr Flow.app"], quit: ["com.electron.wispr-flow*"])
        p.signalBundleIDs = ["com.electron.wispr-flow.daemon"]
        let running = [RunningApp(path: nil, bundleID: "com.electron.wispr-flow.daemon")]
        let plan = AutoUpdateSafeMode.plan([p], classifier: CompileClassifier(), running: running, dontQuitApps: false)
        #expect(plan.run.isEmpty)
        #expect(plan.skipped.contains { if case .inputHookRunning = $0.reason { true } else { false } }, "\(plan.skipped.map(\.reason))")
    }
}

/// brew whose upgrade step ends as a cancelled password dialog.
final class K1SudoCancelRunner: StreamingCommandRunning, @unchecked Sendable {
    let seen: V0912InputHookQuitStoreTests.Seen
    let conditions: QuitFakeConditions
    let lines: [String]
    init(seen: V0912InputHookQuitStoreTests.Seen, conditions: QuitFakeConditions, lines: [String]) {
        self.seen = seen; self.conditions = conditions; self.lines = lines
    }
    func stream(_ executable: String, _ arguments: [String], environment: [String: String],
                output: @escaping @Sendable (Data) -> Void) async throws -> Int32 {
        let running = await MainActor.run { !conditions.apps.isEmpty }
        seen.lock.withLock { $0.append((arguments, environment, running)) }
        guard arguments.first == "upgrade" else { return 0 }
        output(Data((lines.joined(separator: "\n") + "\n").utf8))
        return 1
    }
}
