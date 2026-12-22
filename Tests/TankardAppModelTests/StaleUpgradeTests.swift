import Foundation
import os
import Testing
import TankardCore
@testable import TankardAppModel

/// 0.9.16: a cask upgrade brew exits 0 for can leave the old process (and
/// its system extension) running. The sheet says so and offers Restart.
/// Nothing here runs a real app, brew, or systemextensionsctl.
@MainActor
struct StaleRunningAppTests {
    static let path = "/Applications/Maccy.app"
    static let id = "org.p0deje.Maccy"
    static let changed = Date(timeIntervalSince1970: 2_000)
    static let before = Date(timeIntervalSince1970: 1_000)
    static let after = Date(timeIntervalSince1970: 3_000)

    func facts(version: String? = "63", short: String? = "2.8.0", changed: Date? = changed) -> InstalledBundleFacts {
        InstalledBundleFacts(path: Self.path, bundleID: Self.id, cfBundleVersion: version, shortVersion: short, changedAt: changed)
    }

    func running(version: String? = nil, launched: Date? = nil, id: String = id) -> RunningApp {
        RunningApp(path: Self.path, bundleID: id, launchDate: launched, loadedVersion: version)
    }

    func verdict(running: [RunningApp], bundles: [InstalledBundleFacts]) -> StaleAppVerdict {
        StaleRunningApp.verdict(appPaths: [Self.path], quitBundleIDs: [Self.id], running: running, bundles: bundles)
    }

    @Test func equalLoadedVersionsAreCurrentEvenIfTheProcessLaunchedEarlier() {
        let v = verdict(running: [running(version: "63", launched: Self.before)], bundles: [facts()])
        #expect(v == .current)
    }

    @Test func anOlderLoadedVersionIsStale() {
        #expect(verdict(running: [running(version: "62", launched: Self.after)], bundles: [facts()]) == .stale)
    }

    @Test func fileDatesNeverStandInForALoadedVersion() {
        // A cask's files keep the vendor's build dates (measured in the VM),
        // so a launch date older or newer than them proves nothing: unknown.
        #expect(verdict(running: [running(launched: Self.before)], bundles: [facts(version: nil, short: nil)]) == .unknown)
        #expect(verdict(running: [running(launched: Self.after)], bundles: [facts()]) == .unknown)
    }

    @Test func notRunningAndADifferentBundleAreNotThisApp() {
        #expect(verdict(running: [], bundles: [facts()]) == .notRunning)
        #expect(verdict(running: [running(version: "1", id: "com.other.App")], bundles: [facts()]) == .notRunning)
    }

    @Test func aMissingPlistIsUnknownNotStale() {
        let open = [running(version: nil, launched: nil)]
        #expect(verdict(running: open, bundles: []) == .unknown)
        #expect(verdict(running: open, bundles: [facts(version: nil, short: nil, changed: nil)]) == .unknown)
    }

    @Test func theMarkNamesTheAppAndNeverSaysItStaysConnected() {
        let p = maccy()
        let mark = StaleUpgrade.mark(package: p, running: [running(version: "62")], bundles: [facts()], extensions: .unknown)
        #expect(mark?.stale == true)
        #expect(mark?.appName == "Maccy")
        #expect(mark?.note == "Maccy is still running the old version.")
        #expect(mark?.restartLine == "Updated. Restart Maccy to finish updating.")
        #expect(mark?.note.localizedCaseInsensitiveContains("stays connected") == false)
    }

    /// The MINI capture (tabs are tab characters). Duplicated from the core
        /// parser tests: test targets don't see each other.
    static let miniExtensions = """
    2 extension(s)
    --- com.apple.system_extension.network_extension (Go to 'System Settings > General > Login Items & Extensions > Network Extensions' to modify these system extension(s))
    enabled\tactive\tteamID\tbundleID (version)\tname\t[state]
    *\t*\tW5364U7YZB\tio.tailscale.ipn.macsys.network-extension (1.106.5/101.106.5)\tTailscale Network Extension\t[activated enabled]
    \t\tW5364U7YZB\tio.tailscale.ipn.macsys.network-extension (1.106.4/101.106.4)\tTailscale Network Extension\t[terminated waiting to uninstall on reboot]
    """

    static let vmStaleExtensions = """
    1 extension(s)
    --- com.apple.system_extension.network_extension (Go to 'System Settings > General > Login Items & Extensions > Network Extensions' to modify these system extension(s))
    \t*\tW5364U7YZB\tio.tailscale.ipn.macsys.network-extension (1.106.3/101.106.3)\tTailscale Network Extension\t[activated waiting for user]
    """

    @Test func aCurrentAppWithOnlyARebootNoteIsNotAFailure() {
        let parsed = SystemExtensionList.parse(Self.miniExtensions)
        var p = maccy()
        p.quitBundleIDs = ["io.tailscale.ipn.macsys"]
        p.appPaths = ["/Applications/Tailscale.app"]
        p.displayName = "Tailscale"
        let bundles = [InstalledBundleFacts(path: "/Applications/Tailscale.app", bundleID: "io.tailscale.ipn.macsys",
                                            cfBundleVersion: "101.106.5", shortVersion: "1.106.5", changedAt: nil)]
        let running = [RunningApp(path: "/Applications/Tailscale.app", bundleID: "io.tailscale.ipn.macsys", loadedVersion: "101.106.5")]
        let mark = StaleUpgrade.mark(package: p, running: running, bundles: bundles, extensions: parsed)
        #expect(mark?.stale == false)
        #expect(mark?.extensionNote?.contains("1.106.4") == true)
    }

    @Test func aPendingExtensionIsStaleEvenWhenTheProcessIsGone() {
        let parsed = SystemExtensionList.parse(Self.vmStaleExtensions)
        var p = maccy()
        p.quitBundleIDs = ["io.tailscale.ipn.macsys"]
        p.appPaths = ["/Applications/Tailscale.app"]
        p.displayName = "Tailscale"
        let bundles = [InstalledBundleFacts(path: "/Applications/Tailscale.app", bundleID: "io.tailscale.ipn.macsys",
                                            cfBundleVersion: "101.106.6", shortVersion: "1.106.6", changedAt: nil)]
        let mark = StaleUpgrade.mark(package: p, running: [], bundles: bundles, extensions: parsed)
        #expect(mark?.stale == true)
        #expect(mark?.note.contains("system extension") == true)
        #expect(mark?.note.localizedCaseInsensitiveContains("stays connected") == false)
    }

    private func maccy() -> Package {
        var p = pkg("maccy", kind: .cask, apps: [Self.path], quit: [Self.id])
        p.displayName = "Maccy"
        return p
    }
}

@MainActor
struct StaleUpgradeSessionTests {
    final class Calls: @unchecked Sendable {
        var n = 0
    }

    func session(_ packages: [Package], code: Int32 = 0, output: String = "==> Upgrading\n") -> (UpgradeSession, Latch) {
        let gate = Latch()
        let s = UpgradeSession(packages: packages, intelbrewMode: false, action: .upgrade,
                               queue: CommandQueue(runner: FakeStreamRunner(log: CallLog()) { _, out in
                                   await gate.wait()
                                   out(Data(output.utf8))
                                   return code
                               }),
                               makeCommand: { p in
                                   QueuedCommand(executable: "/x/brew", arguments: ["upgrade", "--cask", p.name],
                                                 environment: [:], display: "brew upgrade --cask \(p.name)")
                               },
                               logURL: nil, onFinish: { _ in })
        return (s, gate)
    }

    func maccy() -> Package {
        var p = pkg("maccy", kind: .cask, apps: ["/Applications/Maccy.app"], quit: ["org.p0deje.Maccy"])
        p.displayName = "Maccy"
        return p
    }

    func staleMark() -> StaleUpgradeMark {
        StaleUpgradeMark(appName: "Maccy", bundleID: "org.p0deje.Maccy", stale: true,
                         note: "Maccy is still running the old version.",
                         restartLine: "Updated. Restart Maccy to finish updating.",
                         extensionNote: nil)
    }

    @Test func aStaleAppNeedsARestartAndStillCountsAsUpgraded() async {
        let (s, gate) = session([maccy()])
        s.staleAfterStep = { _ in self.staleMark() }
        gate.release()
        #expect(await waitUntil { s.isFinished })
        #expect(s.items[0].state == .done)
        #expect(s.succeededCount == 1)
        #expect(s.needsRestart == Set([s.items[0].id]))
        #expect(!s.hasProblems)
        #expect(!s.finishedCleanly)
        #expect(s.title == "Upgrade finished; restart needed")
        #expect(s.restartLine(s.items[0]) == "Updated. Restart Maccy to finish updating.")
        #expect(s.statusLine.contains("1 upgraded"))
        #expect(s.statusLine.contains("1 needs a restart"))
        #expect(s.sessionNotes.map(\.text).contains("Maccy is still running the old version."))
        #expect(s.doneNotification == nil)
        #expect(s.resultsNotification?.title == "Upgrade finished; restart needed")
        #expect(!s.sessionNotes.map(\.text).joined(separator: " ").localizedCaseInsensitiveContains("stays connected"))
    }

    @Test func aCurrentAppIsAnOrdinaryUpgrade() async {
        let calls = Calls()
        let (s, gate) = session([maccy()])
        s.staleAfterStep = { _ in
            calls.n += 1
            return nil
        }
        gate.release()
        #expect(await waitUntil { s.isFinished })
        #expect(calls.n == 1)
        #expect(s.needsRestart.isEmpty)
        #expect(s.title == "Upgrade complete")
        #expect(s.restartLine(s.items[0]) == nil)
        #expect(s.finishedCleanly)
        #expect(s.succeededCount == 1)
    }

    @Test func anInformationalExtensionNoteDoesNotChangeTheTitle() async {
        let (s, gate) = session([maccy()])
        s.staleAfterStep = { _ in
            StaleUpgradeMark(appName: "Maccy", bundleID: "org.p0deje.Maccy", stale: false,
                             note: "", restartLine: "Updated. Restart Maccy to finish updating.",
                             extensionNote: "An older Tailscale Network Extension (1.106.4) is waiting to be removed on reboot.")
        }
        gate.release()
        #expect(await waitUntil { s.isFinished })
        #expect(s.needsRestart.isEmpty)
        #expect(s.title == "Upgrade complete")
        #expect(s.sessionNotes.map(\.text).contains { $0.contains("1.106.4") && $0.localizedCaseInsensitiveContains("reboot") })
    }

    @Test func aFailedStepIsUnaffected() async {
        let calls = Calls()
        let (s, gate) = session([maccy()], code: 1, output: "Error: boom\n")
        s.staleAfterStep = { _ in
            calls.n += 1
            return self.staleMark()
        }
        gate.release()
        #expect(await waitUntil { s.isFinished })
        #expect(calls.n == 0)
        #expect(s.needsRestart.isEmpty)
        #expect(s.title == "Upgrade finished with problems")
        #expect(s.restartLine(s.items[0]) == nil)
    }
}

/// Records which quit the restart used. Production must call `requestQuit`
/// and never `forceTerminate`.
final class StaleQuitSpy: AutoUpdateConditions, @unchecked Sendable {
    /// Nonisolated so a Sendable `reopenApp` closure can record the relaunch.
    nonisolated(unsafe) var apps: [RunningApp]
    nonisolated(unsafe) var quit: [RunningApp] = []
    nonisolated(unsafe) var forced: [RunningApp] = []
    nonisolated(unsafe) var dropOnQuit: Bool
    init(apps: [RunningApp], dropOnQuit: Bool = true) {
        self.apps = apps
        self.dropOnQuit = dropOnQuit
    }
    func onACPower() -> Bool? { nil }
    func idleSeconds() -> TimeInterval? { nil }
    func runningApps() -> [RunningApp] { apps }
    func requestQuit(_ app: RunningApp) {
        quit.append(app)
        if dropOnQuit { apps.removeAll { $0.bundleID == app.bundleID && $0.path == app.path } }
    }
    func forceTerminate(_ app: RunningApp) { forced.append(app) }
}

/// A clock the tests move by hand: sleeps and slow passes advance it.
@MainActor
final class FakeClock {
    private var t = ContinuousClock.Instant.now
    func now() -> ContinuousClock.Instant { t }
    func advance(_ d: Duration) { t = t.advanced(by: d) }
}

@MainActor
final class RestartProbe {
    var running = true
    var rechecks = 0
    var sleeps = 0
}

@MainActor
struct AppRestartTests {
    @Test func aNormalQuitIsRequestedAndForceIsNeverCalled() async {
        let spy = StaleQuitSpy(apps: [RunningApp(path: "/Applications/Maccy.app", bundleID: "org.p0deje.Maccy", loadedVersion: "62")],
                               dropOnQuit: true)
        var reopened = false
        let outcome = await AppRestart.run(
            requestQuit: { spy.apps.forEach { spy.requestQuit($0) } },
            isRunning: { !spy.apps.isEmpty },
            reopen: {
                reopened = true
                spy.apps = [RunningApp(path: "/Applications/Maccy.app", bundleID: "org.p0deje.Maccy", loadedVersion: "63")]
                return true
            },
            recheck: { .current },
            sleep: { _ in },
            timeout: .seconds(20),
            poll: .milliseconds(500))
        #expect(outcome == .restarted)
        #expect(spy.quit.count == 1)
        #expect(spy.forced.isEmpty)
        #expect(reopened)
    }

    @Test func anUnverifiedRecheckIsNotARestartedApp() async {
        let spy = StaleQuitSpy(apps: [RunningApp(path: "/Applications/Maccy.app", bundleID: "org.p0deje.Maccy", loadedVersion: "62")])
        let clock = FakeClock()
        let outcome = await AppRestart.run(
            requestQuit: { spy.apps.forEach { spy.requestQuit($0) } },
            isRunning: { !spy.apps.isEmpty },
            reopen: {
                spy.apps = [RunningApp(path: "/Applications/Maccy.app", bundleID: "org.p0deje.Maccy")]
                return true
            },
            recheck: { .unverified },
            sleep: { clock.advance($0) },
            timeout: .seconds(20),
            poll: .milliseconds(500),
            now: { clock.now() })
        #expect(outcome == .unverified)
    }

    @Test func aStaleRecheckIsStillStale() async {
        let spy = StaleQuitSpy(apps: [RunningApp(path: "/Applications/Maccy.app", bundleID: "org.p0deje.Maccy", loadedVersion: "62")])
        let clock = FakeClock()
        let outcome = await AppRestart.run(
            requestQuit: { spy.apps.forEach { spy.requestQuit($0) } },
            isRunning: { !spy.apps.isEmpty },
            reopen: {
                spy.apps = [RunningApp(path: "/Applications/Maccy.app", bundleID: "org.p0deje.Maccy")]
                return true
            },
            recheck: { .stale },
            sleep: { clock.advance($0) },
            timeout: .seconds(20),
            poll: .milliseconds(500),
            now: { clock.now() })
        #expect(outcome == .stillStale)
    }

    /// Runs a restart whose re-check answers from `answers` (the last one repeats) and counts the waits after the app is back.
    private func settle(_ answers: [RestartRecheck], window: Duration = .seconds(10), poll: Duration = .milliseconds(500))
        async -> (AppRestart.Outcome, rechecks: Int, waits: Int, slept: Duration) {
        let clock = FakeClock()
        var slept = Duration.zero
        let spy = StaleQuitSpy(apps: [RunningApp(path: "/Applications/Maccy.app", bundleID: "org.p0deje.Maccy", loadedVersion: "62")])
        var rechecks = 0
        var waits = 0
        var back = false
        let outcome = await AppRestart.run(
            requestQuit: { spy.apps.forEach { spy.requestQuit($0) } },
            isRunning: { !spy.apps.isEmpty },
            reopen: {
                spy.apps = [RunningApp(path: "/Applications/Maccy.app", bundleID: "org.p0deje.Maccy")]
                back = true
                return true
            },
            recheck: {
                rechecks += 1
                return answers[min(rechecks - 1, answers.count - 1)]
            },
            sleep: { d in
                if back { waits += 1; slept += d }
                clock.advance(d)
            },
            timeout: .seconds(20),
            poll: poll,
            recheckWindow: window,
            now: { clock.now() })
        return (outcome, rechecks, waits, slept)
    }

    @Test func aRecheckThatIsUnverifiedTwiceThenCurrentIsRestarted() async {
        let r = await settle([.unverified, .unverified, .current])
        #expect(r.0 == .restarted)
        #expect(r.rechecks == 3)
        #expect(r.waits == 2)
    }

    @Test func aRecheckThatIsStaleThenCurrentIsRestarted() async {
        let r = await settle([.stale, .current])
        #expect(r.0 == .restarted)
        #expect(r.rechecks == 2)
    }

    @Test func aRecheckThatStaysStaleIsStillStaleAfterTheWindow() async {
        let r = await settle([.stale], window: .seconds(10))
        #expect(r.0 == .stillStale)
        #expect(r.waits == 20, "10 s at a 500 ms poll")
        #expect(r.rechecks == 21)
        #expect(r.slept == .seconds(10), "the sleeps add up to the window, not to a count of polls")
    }

    @Test func aRecheckThatStaysUnverifiedIsUnverifiedAfterTheWindow() async {
        let r = await settle([.unverified], window: .seconds(10))
        #expect(r.0 == .unverified)
        #expect(r.waits == 20)
        #expect(r.rechecks == 21)
    }

    @Test func aWindowThatIsNotAMultipleOfThePollEndsOnTheWindow() async {
        let r = await settle([.stale], window: .milliseconds(1200), poll: .milliseconds(500))
        #expect(r.0 == .stillStale)
        #expect(r.slept == .milliseconds(1200), "the last sleep is cut to what is left of the window")
        #expect(r.rechecks == 4)
    }

    @Test func aRecheckThatIsCurrentAtOnceWaitsNoLonger() async {
        let r = await settle([.current])
        #expect(r.0 == .restarted)
        #expect(r.rechecks == 1)
        #expect(r.waits == 0)
    }

    @Test func aWindowIsBoundedByTheClockNotByTheSleeps() async {
        // Each pass takes 4 s (three tools with timeouts). 21 passes would be minutes.
        let clock = FakeClock()
        let start = clock.now()
        let probe = RestartProbe()
        var starts: [Duration] = []
        var slept = Duration.zero
        let outcome = await AppRestart.run(
            requestQuit: { probe.running = false },
            isRunning: { probe.running },
            reopen: { probe.running = true; return true },
            recheck: {
                starts.append(clock.now() - start)
                clock.advance(.seconds(4))
                return .unverified
            },
            sleep: { d in slept += d; clock.advance(d) },
            timeout: .seconds(20),
            poll: .milliseconds(500),
            recheckWindow: .seconds(10),
            now: { clock.now() })
        #expect(outcome == .unverified)
        #expect(starts.allSatisfy { $0 <= .seconds(10) }, "no pass starts after the deadline: \(starts)")
        #expect(starts.count == 3, "passes at 0 s, 4.5 s and 9 s: \(starts)")
        #expect(slept <= .seconds(10))
        #expect(clock.now() - start <= .seconds(14), "the window plus one pass at most")
    }

    @Test func anAppThatQuitsBetweenPassesIsNotReportedAsRestarted() async {
        let clock = FakeClock()
        let probe = RestartProbe()
        let outcome = await AppRestart.run(
            requestQuit: { probe.running = false },
            isRunning: { probe.running },
            reopen: { probe.running = true; return true },
            recheck: {
                probe.rechecks += 1
                if probe.rechecks == 2 { probe.running = false }
                return .unverified
            },
            sleep: { clock.advance($0) },
            timeout: .seconds(20),
            poll: .milliseconds(500),
            now: { clock.now() })
        #expect(outcome == .notRunning)
        #expect(probe.rechecks == 2, "no pass starts for a process that is gone")
    }

    @Test func anAppThatQuitsDuringTheRecheckIsNotReportedAsRestartedEvenIfTheAnswerIsCurrent() async {
        let probe = RestartProbe()
        let outcome = await AppRestart.run(
            requestQuit: { probe.running = false },
            isRunning: { probe.running },
            reopen: { probe.running = true; return true },
            recheck: { probe.running = false; return .current },
            sleep: { _ in },
            timeout: .seconds(20),
            poll: .milliseconds(500))
        #expect(outcome == .notRunning)
    }

    @Test func aPollOfZeroStillEnds() async {
        // Old code added the poll to a counter and never reached the timeout. The app is "gone" every
        // other sleep after 5000 so that code terminates (and the test fails) instead of hanging.
        let probe = RestartProbe()
        let outcome = await AppRestart.run(
            requestQuit: {},
            isRunning: { probe.sleeps > 5000 ? probe.sleeps % 2 == 1 : true },
            reopen: { true },
            recheck: { .current },
            sleep: { _ in probe.sleeps += 1 },
            timeout: .milliseconds(20),
            poll: .zero,
            recheckWindow: .zero)
        #expect(outcome == .didntQuit)
        #expect(probe.sleeps <= 25, "a poll below a millisecond counts as a millisecond")
    }

    @Test func aRestartCancelledWhileWaitingForTheQuitStopsWithoutBlamingTheApp() async {
        let probe = RestartProbe()
        let outcome = await Task { @MainActor in
            await AppRestart.run(
                requestQuit: {},
                isRunning: { true },
                reopen: { true },
                recheck: { .current },
                sleep: { _ in probe.sleeps += 1; withUnsafeCurrentTask { $0?.cancel() } },
                timeout: .seconds(20),
                poll: .milliseconds(500))
        }.value
        #expect(outcome == .cancelled)
        #expect(probe.sleeps == 1)
    }

    @Test func aRestartCancelledDuringTheRecheckDoesNotClaimItRestarted() async {
        let probe = RestartProbe()
        let outcome = await Task { @MainActor in
            await AppRestart.run(
                requestQuit: { probe.running = false },
                isRunning: { probe.running },
                reopen: { probe.running = true; return true },
                recheck: { withUnsafeCurrentTask { $0?.cancel() }; return .current },
                sleep: { _ in },
                timeout: .seconds(20),
                poll: .milliseconds(500))
        }.value
        #expect(outcome == .cancelled)
    }

    @Test func aRefusalReportsDidntQuitWithoutReopening() async {
        let spy = StaleQuitSpy(apps: [RunningApp(path: "/Applications/Maccy.app", bundleID: "org.p0deje.Maccy")], dropOnQuit: false)
        var reopened = false
        let outcome = await AppRestart.run(
            requestQuit: { spy.apps.forEach { spy.requestQuit($0) } },
            isRunning: { !spy.apps.isEmpty },
            reopen: { reopened = true; return true },
            recheck: { .current },
            sleep: { _ in },
            timeout: .zero,
            poll: .milliseconds(1))
        #expect(outcome == .didntQuit)
        #expect(spy.quit.count == 1)
        #expect(spy.forced.isEmpty)
        #expect(!reopened)
        #expect(RestartCopy.didntQuit("Maccy") == "Maccy didn't quit; restart it yourself.")
    }
}

@MainActor
struct RestartNoteTests {
    func session() -> UpgradeSession {
        let runner = FakeStreamRunner(log: CallLog()) { _, _ in 0 }
        return UpgradeSession(packages: [], intelbrewMode: false, action: .upgrade, queue: CommandQueue(runner: runner),
                              makeCommand: { p in QueuedCommand(executable: "/x/brew", arguments: ["upgrade", p.name], environment: [:],
                                                                display: "brew upgrade \(p.name)") },
                              logURL: nil, onFinish: { _ in })
    }

    @Test func aNewRestartOutcomeReplacesThatItemsEarlierNoteAndLeavesOthers() {
        let s = session()
        let maccy = UUID(), tailscale = UUID()
        s.addNote("Homebrew said something else.")
        s.setRestartNote("Maccy is still running the old version.", for: maccy)
        s.setRestartNote("Tailscale didn't quit; restart it yourself.", for: tailscale)
        s.setRestartNote("Maccy didn't quit; restart it yourself.", for: maccy)
        s.setRestartNote("Maccy restarted.", for: maccy)
        #expect(s.sessionNotes.map(\.text) == ["Homebrew said something else.",
                                              "Tailscale didn't quit; restart it yourself.",
                                              "Maccy restarted."])
        #expect(Set(s.sessionNotes.map(\.id)).count == s.sessionNotes.count, "note ids stay unique")
    }
}

@MainActor
struct StaleRestartAndPlanTests {
    nonisolated static let ssh = RemoteSession(peers: [.init(service: .ssh, address: "192.168.64.1", viaTailscale: false)])
    nonisolated static let viaTailscale = RemoteSession(peers: [.init(service: .ssh, address: "100.101.2.3", viaTailscale: true)])

    func cask(_ name: String, display: String) -> Package {
        var p = pkg(name, kind: .cask, apps: ["/Applications/\(display).app"], quit: ["id.\(name)"])
        p.displayName = display
        return p
    }

    @Test func restartIsOfferedOnlyWhenNobodyIsRemoteForACriticalCask() {
        let tailscale = cask("tailscale-app", display: "Tailscale")
        let anydesk = cask("anydesk", display: "AnyDesk")
        let nord = cask("nordvpn", display: "NordVPN")
        let maccy = cask("maccy", display: "Maccy")
        let local = RemotePolicy(remote: .none, userTokens: [], guiSession: true)
        let remote = RemotePolicy(remote: Self.ssh, userTokens: [], guiSession: true)
        let overTailscale = RemotePolicy(remote: Self.viaTailscale, userTokens: [], guiSession: true)
        #expect(RestartOffer.offer(appName: "Tailscale", package: tailscale, policy: remote, needsRestart: true)
                 == .remote("Restart Tailscale when you're at this Mac."))
        #expect(RestartOffer.offer(appName: "Tailscale", package: tailscale, policy: overTailscale, needsRestart: true)
                 == .remote("Restart Tailscale when you're at this Mac."))
        // Class A, and the peer is ordinary SSH, not a Tailscale address.
        #expect(RestartOffer.offer(appName: "AnyDesk", package: anydesk, policy: remote, needsRestart: true)
                 == .remote("Restart AnyDesk when you're at this Mac."))
        // Class B, any remote session.
        #expect(RestartOffer.offer(appName: "NordVPN", package: nord, policy: remote, needsRestart: true)
                 == .remote("Restart NordVPN when you're at this Mac."))
        #expect(RestartOffer.offer(appName: "Tailscale", package: tailscale, policy: local, needsRestart: true)
                 == .button("Restart Tailscale"))
        // A cask the connection does not run on can be restarted while remote.
        #expect(RestartOffer.offer(appName: "Maccy", package: maccy, policy: remote, needsRestart: true)
                 == .button("Restart Maccy"))
        #expect(RestartOffer.offer(appName: "Maccy", package: maccy, policy: remote, needsRestart: false) == .none)
        let sentence = RestartOffer.offer(appName: "Tailscale", package: tailscale, policy: remote, needsRestart: true)
        if case .remote(let text) = sentence {
            #expect(!text.localizedCaseInsensitiveContains("stays connected"))
        }
    }

    func store(apps: StaleQuitSpy, remote: @escaping @Sendable () -> RemoteSession = { .none },
               facts: @escaping @Sendable (Package) -> [InstalledBundleFacts] = { _ in [] },
               relaunchedVersion: String? = "63",
               reopenAs: String? = nil,
               extensions: @escaping @Sendable () async -> SystemExtensionList.Parsed = { .entries([]) },
               recheckWindow: Duration = .milliseconds(30)) async -> AppStore {
        var deps = Demo.dependencies(.arm64, pace: 0)
        deps.appManagementGate = false
        deps.remoteProbe = remote
        deps.remoteProbeTTL = 0
        deps.guiSession = { true }
        deps.bundleFacts = facts
        deps.systemExtensionList = extensions
        deps.restartTimeout = .milliseconds(30)
        deps.restartPoll = .milliseconds(5)
        deps.restartRecheckWindow = recheckWindow
        deps.reopenApp = { id in
            apps.apps.append(RunningApp(path: "/Applications/Google Chrome.app", bundleID: reopenAs ?? id, loadedVersion: relaunchedVersion))
            return true
        }
        let settings = testSettings()
        settings.appManagementExplained = true
        InsightSettings(defaults: settings.defaults).includeSelfUpdatingApps = true
        let store = AppStore(deps: deps, settings: settings)
        store.autoUpdate.conditions = apps
        await store.start()
        return store
    }

    func chromeFacts() -> [InstalledBundleFacts] {
        [InstalledBundleFacts(path: "/Applications/Google Chrome.app", bundleID: "com.google.Chrome",
                              cfBundleVersion: "63", shortVersion: "2.8.0", changedAt: nil)]
    }

    @Test func theSheetOffersRestartAndClearsItWhenTheAppComesBack() async throws {
        let spy = StaleQuitSpy(apps: [RunningApp(path: "/Applications/Google Chrome.app", bundleID: "com.google.Chrome", loadedVersion: "62")])
        let disk = chromeFacts()
        let store = await store(apps: spy, facts: { p in p.name == "google-chrome" ? disk : [] })
        store.insights.settings.dontQuitAppsDuringUpgrade = true
        let chrome = try #require(store.packages.first { $0.name == "google-chrome" && $0.isManualUpgradeTarget })
        await store.requestUpgrade([chrome])
        let plan = try #require(store.upgradePlan)
        #expect(plan.keepsRunningNote == "Google Chrome keeps running during the upgrade and will keep running the old version until you restart it.")
        #expect(plan.needsConfirmation)
        #expect(store.runningCaskApps([chrome]).isEmpty, "the close-apps list stays empty while the setting is on")
        await store.confirmUpgradePlan()
        let session = try #require(store.upgrade)
        #expect(await waitUntil { session.isFinished })
        #expect(session.needsRestart.count == 1)
        #expect(session.title == "Upgrade finished; restart needed")
        #expect(store.progressPanelTitle == "Upgrade finished; restart needed")
        let item = try #require(session.items.first { $0.package.name == "google-chrome" })
        #expect(await store.restartOffer(for: item) == .button("Restart Google Chrome"))
        await store.restartStaleApp(item.id)
        #expect(spy.quit.count == 1)
        #expect(spy.forced.isEmpty)
        #expect(session.needsRestart.isEmpty)
        #expect(session.sessionNotes.map(\.text).contains("Google Chrome restarted."))
        // brew's operand is the qualified name (`homebrew/cask/google-chrome`).
        #expect(await waitUntil { store.history.entries.contains { $0.arguments.contains { $0.contains("google-chrome") } } })
        let entry = try #require(store.history.entries.first { $0.arguments.contains { $0.contains("google-chrome") } })
        #expect(entry.outcome == .succeeded)
    }

    @Test func aSuccessfulRestartReplacesTheEarlierDidntQuitNote() async throws {
        let spy = StaleQuitSpy(apps: [RunningApp(path: "/Applications/Google Chrome.app", bundleID: "com.google.Chrome", loadedVersion: "62")],
                               dropOnQuit: false)
        let disk = chromeFacts()
        let store = await store(apps: spy, facts: { p in p.name == "google-chrome" ? disk : [] })
        store.insights.settings.dontQuitAppsDuringUpgrade = true
        let chrome = try #require(store.packages.first { $0.name == "google-chrome" })
        await store.requestUpgrade([chrome])
        await store.confirmUpgradePlan()
        let session = try #require(store.upgrade)
        #expect(await waitUntil { session.isFinished && session.needsRestart.count == 1 })
        let item = try #require(session.items.first { $0.package.name == "google-chrome" })
        // The upgrade-time "still running the old version" note, then a refused quit, then a good restart.
        #expect(session.sessionNotes.map(\.text).contains("Google Chrome is still running the old version."))
        await store.restartStaleApp(item.id)
        #expect(session.sessionNotes.map(\.text) == ["Google Chrome didn't quit; restart it yourself."])
        spy.dropOnQuit = true
        await store.restartStaleApp(item.id)
        #expect(session.needsRestart.isEmpty)
        #expect(session.sessionNotes.map(\.text) == ["Google Chrome restarted."])
    }

    @Test func aRestartWhoseRecheckCantReadTheVersionKeepsTheMarker() async throws {
        let spy = StaleQuitSpy(apps: [RunningApp(path: "/Applications/Google Chrome.app", bundleID: "com.google.Chrome", loadedVersion: "62")])
        let disk = chromeFacts()
        // The relaunched app's loaded version can't be read (nil, and no pid to ask lsappinfo about).
        let store = await store(apps: spy, facts: { p in p.name == "google-chrome" ? disk : [] }, relaunchedVersion: nil)
        store.insights.settings.dontQuitAppsDuringUpgrade = true
        let chrome = try #require(store.packages.first { $0.name == "google-chrome" })
        await store.requestUpgrade([chrome])
        await store.confirmUpgradePlan()
        let session = try #require(store.upgrade)
        #expect(await waitUntil { session.isFinished && session.needsRestart.count == 1 })
        let item = try #require(session.items.first { $0.package.name == "google-chrome" })
        await store.restartStaleApp(item.id)
        #expect(spy.quit.count == 1)
        #expect(spy.forced.isEmpty)
        #expect(session.needsRestart.contains(item.id), "only a positively current re-check clears the marker")
        let notes = session.sessionNotes.map(\.text)
        #expect(notes.contains("Couldn't check whether Google Chrome restarted after the update."))
        #expect(!notes.contains("Google Chrome restarted."))
    }

    @Test func aQuitTheAppRefusesKeepsTheMarkerAndTheExactWords() async throws {
        let spy = StaleQuitSpy(apps: [RunningApp(path: "/Applications/Google Chrome.app", bundleID: "com.google.Chrome", loadedVersion: "62")],
                               dropOnQuit: false)
        let disk = chromeFacts()
        let store = await store(apps: spy, facts: { p in p.name == "google-chrome" ? disk : [] })
        store.insights.settings.dontQuitAppsDuringUpgrade = true
        let chrome = try #require(store.packages.first { $0.name == "google-chrome" })
        await store.requestUpgrade([chrome])
        await store.confirmUpgradePlan()
        let session = try #require(store.upgrade)
        #expect(await waitUntil { session.isFinished && session.needsRestart.count == 1 })
        let item = try #require(session.items.first { $0.package.name == "google-chrome" })
        await store.restartStaleApp(item.id)
        #expect(spy.forced.isEmpty)
        #expect(spy.quit.count == 1)
        #expect(session.needsRestart.contains(item.id))
        #expect(session.sessionNotes.map(\.text).contains("Google Chrome didn't quit; restart it yourself."))
    }

    /// Opens the Chrome upgrade sheet with the app still running the old version, ready for Restart.
    private func staleChrome(_ spy: StaleQuitSpy, facts: @escaping @Sendable (Package) -> [InstalledBundleFacts],
                             relaunchedVersion: String? = "63", reopenAs: String? = nil,
                             extensions: @escaping @Sendable () async -> SystemExtensionList.Parsed = { .entries([]) },
                             recheckWindow: Duration = .milliseconds(30))
        async throws -> (AppStore, UpgradeSession, UpgradeSession.Item) {
        let store = await store(apps: spy, facts: facts, relaunchedVersion: relaunchedVersion, reopenAs: reopenAs,
                                extensions: extensions, recheckWindow: recheckWindow)
        store.insights.settings.dontQuitAppsDuringUpgrade = true
        let chrome = try #require(store.packages.first { $0.name == "google-chrome" })
        await store.requestUpgrade([chrome])
        await store.confirmUpgradePlan()
        let session = try #require(store.upgrade)
        #expect(await waitUntil { session.isFinished && session.needsRestart.count == 1 })
        let item = try #require(session.items.first { $0.package.name == "google-chrome" })
        return (store, session, item)
    }

    @Test func anAppThatQuitsDuringTheRecheckWindowIsNotReportedAsRestarted() async throws {
        let spy = StaleQuitSpy(apps: [RunningApp(path: "/Applications/Google Chrome.app", bundleID: "com.google.Chrome", loadedVersion: "62")])
        let disk = chromeFacts()
        let armed = Armed()
        // The relaunched app never reports a version (unverified every pass) and quits while the first pass reads the bundle.
        let (store, session, item) = try await staleChrome(spy, facts: { p in
            guard p.name == "google-chrome" else { return [] }
            if armed.on { spy.apps.removeAll() }
            return disk
        }, relaunchedVersion: nil)
        armed.on = true
        await store.restartStaleApp(item.id)
        let notes = session.sessionNotes.map(\.text)
        #expect(!notes.contains("Google Chrome restarted."))
        #expect(notes == ["Google Chrome quit before Tankard could confirm the update. Open it again."])
        #expect(session.needsRestart.contains(item.id), "the marker stays: nothing proved it current")
        #expect(spy.forced.isEmpty)
    }

    @Test func anAppTheQuitCheckSeesButTheStaleCheckDoesNotIsUnverifiedNotRestarted() async throws {
        // Relaunched from the cask's path under a bundle id the cask does not quit: the running-app check
        // (path or id) finds it, the stale check (id when the cask has ids) does not.
        let spy = StaleQuitSpy(apps: [RunningApp(path: "/Applications/Google Chrome.app", bundleID: "com.google.Chrome", loadedVersion: "62")])
        let disk = chromeFacts()
        let (store, session, item) = try await staleChrome(spy, facts: { p in p.name == "google-chrome" ? disk : [] },
                                                           reopenAs: "com.example.Helper")
        await store.restartStaleApp(item.id)
        let notes = session.sessionNotes.map(\.text)
        #expect(!notes.contains("Google Chrome restarted."))
        #expect(notes.contains("Couldn't check whether Google Chrome restarted after the update."))
        #expect(session.needsRestart.contains(item.id))
    }

    @Test func theBundleIsReadOnceAndOffTheMainThreadAcrossThePasses() async throws {
        let spy = StaleQuitSpy(apps: [RunningApp(path: "/Applications/Google Chrome.app", bundleID: "com.google.Chrome", loadedVersion: "62")])
        let disk = chromeFacts()
        let reads = Reads()
        // The helper's 30 ms window is shorter than one off-main plist read can
        // take on a busy Mac, so the deadline would expire after a single pass.
        // This check needs several passes: keep a window long enough for that.
        let (store, session, item) = try await staleChrome(spy, facts: { p in
            guard p.name == "google-chrome" else { return [] }
            if reads.armed {
                reads.count += 1
                if Thread.isMainThread { reads.onMain = true }
            }
            return disk
        }, relaunchedVersion: nil, extensions: {
            if reads.armed { reads.passes += 1 }
            return .entries([])
        }, recheckWindow: .seconds(2))
        reads.armed = true
        await store.restartStaleApp(item.id)
        #expect(reads.passes >= 3, "the window ran several passes: \(reads.passes)")
        #expect(reads.count == 1, "what cannot change between passes is read once: \(reads.count)")
        #expect(!reads.onMain, "the plist is read off the main thread")
        #expect(session.needsRestart.contains(item.id))
    }

    @Test func aStaleExtensionAfterRestartIsNotCalledAStaleApp() async throws {
        let spy = StaleQuitSpy(apps: [RunningApp(path: "/Applications/Google Chrome.app", bundleID: "com.google.Chrome", loadedVersion: "63")])
        let disk = chromeFacts()
        let old = SystemExtensionEntry(enabled: true, active: true, teamID: "TEAM", bundleID: "com.google.Chrome.ext",
                                       version: "1.0/60", shortVersion: "1.0", buildVersion: "60", name: "Chrome Ext",
                                       state: "[activated enabled]")
        let (store, session, item) = try await staleChrome(spy, facts: { p in p.name == "google-chrome" ? disk : [] },
                                                           extensions: { .entries([old]) })
        await store.restartStaleApp(item.id)
        #expect(session.sessionNotes.map(\.text) == ["Google Chrome's system extension is still the old version."])
        #expect(session.needsRestart.contains(item.id))
    }

    @Test func restartAtClickTimeRefusesWhenTheMacIsRemote() async throws {
        let remote = OSAllocatedUnfairLock(initialState: false)
        let spy = StaleQuitSpy(apps: [RunningApp(path: "/Applications/Tailscale.app", bundleID: "io.tailscale.ipn.macsys", loadedVersion: "101.106.3")])
        let facts = [InstalledBundleFacts(path: "/Applications/Tailscale.app", bundleID: "io.tailscale.ipn.macsys",
                                          cfBundleVersion: "101.106.6", shortVersion: "1.106.6", changedAt: nil)]
        var deps = Demo.dependencies(.arm64, pace: 0)
        deps.appManagementGate = false
        deps.remoteProbe = { remote.withLock { $0 } ? Self.ssh : .none }
        deps.autoRemoteProbe = { remote.withLock { $0 } ? Self.ssh : .none }
        deps.remoteProbeTTL = 0
        deps.guiSession = { true }
        deps.bundleFacts = { p in p.name == "tailscale-app" ? facts : [] }
        deps.systemExtensionList = { .entries([]) }
        deps.reopenApp = { _ in false }
        let settings = testSettings()
        settings.appManagementExplained = true
        InsightSettings(defaults: settings.defaults).includeSelfUpdatingApps = true
        let store = AppStore(deps: deps, settings: settings)
        store.autoUpdate.conditions = spy
        await store.start()
        let tailscale = try #require(store.packages.first { $0.name == "tailscale-app" })
        await store.requestUpgrade([tailscale])
        if store.upgradePlan != nil { await store.confirmUpgradePlan() }
        let session = try #require(store.upgrade)
        #expect(await waitUntil { session.isFinished && !session.needsRestart.isEmpty })
        let item = try #require(session.items.first { $0.package.name == "tailscale-app" })
        #expect(await store.restartOffer(for: item) == .button("Restart Tailscale"))
        remote.withLock { $0 = true }
        #expect(await store.restartOffer(for: item) == .remote("Restart Tailscale when you're at this Mac."))
        await store.restartStaleApp(item.id)
        #expect(spy.quit.isEmpty)
        #expect(spy.forced.isEmpty)
        #expect(session.needsRestart.contains(item.id))
        #expect(session.sessionNotes.map(\.text).contains("Restart Tailscale when you're at this Mac."))
    }

    /// A real `netstat`-shaped program the real probe (`RemoteSessionProbe.run`)
    /// executes and parses. `nil` content: a path that does not exist (unreadable).
    static func fakeNetstat(_ output: String?) throws -> String {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("stale-netstat-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let path = dir.appendingPathComponent("netstat").path
        guard let output else { return path }
        try "#!/bin/sh\ncat <<'END'\n\(output)\nEND\n".write(toFile: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
        return path
    }

    /// A finished Tailscale upgrade (stale app) on a console-driven GUI session,
    /// with the live wiring around one fake `netstat`: `remoteProbe` is what
    /// live uses, `RemoteSessionProbe.runForConsole` (plain SSH dropped by
    /// `consoleDriven`; unreadable is nil, which the store reads as nobody);
    /// `autoRemoteProbe` is the full reading `RemoteSessionProbe.run`.
    func staleTailscale(netstat: String, spy: StaleQuitSpy) async throws
        -> (AppStore, UpgradeSession, UpgradeSession.Item) {
        let console = GUISession.Facts(uid: 501, euid: 501, consoleUID: 501, hasGraphicAccess: true)
        let facts = [InstalledBundleFacts(path: "/Applications/Tailscale.app", bundleID: "io.tailscale.ipn.macsys",
                                          cfBundleVersion: "101.106.6", shortVersion: "1.106.6", changedAt: nil)]
        var deps = Demo.dependencies(.arm64, pace: 0)
        deps.appManagementGate = false
        deps.remoteProbe = { RemoteSessionProbe.run(netstat: netstat).map { RemoteSessionProbe.consoleDriven($0, gui: console) } }
        deps.autoRemoteProbe = { RemoteSessionProbe.run(netstat: netstat) }
        deps.remoteProbeTTL = 0
        deps.guiSession = { true }
        deps.bundleFacts = { p in p.name == "tailscale-app" ? facts : [] }
        deps.systemExtensionList = { .entries([]) }
        deps.restartTimeout = .milliseconds(30)
        deps.restartPoll = .milliseconds(5)
        deps.restartRecheckWindow = .milliseconds(30)
        deps.reopenApp = { _ in false }
        let settings = testSettings()
        settings.appManagementExplained = true
        InsightSettings(defaults: settings.defaults).includeSelfUpdatingApps = true
        let store = AppStore(deps: deps, settings: settings)
        store.autoUpdate.conditions = spy
        await store.start()
        let tailscale = try #require(store.packages.first { $0.name == "tailscale-app" })
        await store.requestUpgrade([tailscale])
        if store.upgradePlan != nil { await store.confirmUpgradePlan() }
        let session = try #require(store.upgrade)
        #expect(await waitUntil { session.isFinished && !session.needsRestart.isEmpty })
        let item = try #require(session.items.first { $0.package.name == "tailscale-app" })
        return (store, session, item)
    }

    static func tailscaleSpy() -> StaleQuitSpy {
        StaleQuitSpy(apps: [RunningApp(path: "/Applications/Tailscale.app", bundleID: "io.tailscale.ipn.macsys", loadedVersion: "101.106.3")])
    }

    @Test func anSSHSessionBlocksATailscaleRestartThroughTheRealProbe() async throws {
        let netstat = try Self.fakeNetstat("tcp4       0      0  192.168.64.4.22        192.168.64.1.50122     ESTABLISHED")
        let spy = Self.tailscaleSpy()
        let (store, session, item) = try await staleTailscale(netstat: netstat, spy: spy)
        // The old wiring (plans, and the Restart offer before 0.9.16) read nobody here.
        #expect(!store.remotePolicyNow().isRemote)
        #expect(await store.restartOffer(for: item) == .remote("Restart Tailscale when you're at this Mac."))
        await store.restartStaleApp(item.id)
        #expect(spy.quit.isEmpty)
        #expect(spy.forced.isEmpty)
        #expect(session.needsRestart.contains(item.id))
        #expect(session.sessionNotes.map(\.text).contains("Restart Tailscale when you're at this Mac."))
    }

    @Test func anUnreadableProbeBlocksATailscaleRestart() async throws {
        let netstat = try Self.fakeNetstat(nil)
        let spy = Self.tailscaleSpy()
        let (store, session, item) = try await staleTailscale(netstat: netstat, spy: spy)
        // The old wiring (plans, and the Restart offer before 0.9.16) read nobody here.
        #expect(!store.remotePolicyNow().isRemote)
        #expect(await store.restartOffer(for: item) == .remote("Restart Tailscale when you're at this Mac."))
        await store.restartStaleApp(item.id)
        #expect(spy.quit.isEmpty)
        #expect(session.needsRestart.contains(item.id))
    }

    @Test func aQuietMacStillOffersTheTailscaleRestartAndAnUnreadableProbeLeavesOtherCasksAlone() async throws {
        let quiet = try Self.fakeNetstat("tcp4       0      0  192.168.64.4.50301     17.253.144.10.443      ESTABLISHED")
        let (store, _, item) = try await staleTailscale(netstat: quiet, spy: Self.tailscaleSpy())
        #expect(await store.restartOffer(for: item) == .button("Restart Tailscale"))
        // Not a connection-critical cask: an unreadable probe does not take its button away.
        let chrome = cask("google-chrome", display: "Google Chrome")
        #expect(RestartOffer.offer(appName: "Google Chrome", package: chrome,
                                   policy: RemotePolicy(remote: RemoteSessionProbe.restartGuard(nil), userTokens: [], guiSession: true),
                                   needsRestart: true) == .button("Restart Google Chrome"))
    }

    @Test func thePlanWarnsWhenDontQuitLeavesARunningApp() async throws {
        let spy = StaleQuitSpy(apps: [V085RunningAppsTests.chrome])
        let store = await store(apps: spy)
        let chrome = try #require(store.packages.first { $0.name == "google-chrome" })
        store.insights.settings.dontQuitAppsDuringUpgrade = false
        await store.requestUpgrade([chrome])
        #expect(store.upgradePlan?.keepsRunningNote == nil)
        #expect(store.upgradePlan?.runningAppsNote?.contains("Google Chrome") == true)
        store.cancelUpgradePlan()

        store.insights.settings.dontQuitAppsDuringUpgrade = true
        await store.requestUpgrade([chrome])
        #expect(store.upgradePlan?.keepsRunningNote == "Google Chrome keeps running during the upgrade and will keep running the old version until you restart it.")
        store.cancelUpgradePlan()
    }

    @Test func thePlanSaysNothingWhenTheAppIsNotRunning() async throws {
        let store = await store(apps: StaleQuitSpy(apps: []))
        store.insights.settings.dontQuitAppsDuringUpgrade = true
        let chrome = try #require(store.packages.first { $0.name == "google-chrome" })
        await store.requestUpgrade([chrome])
        #expect(store.upgradePlan?.keepsRunningNote == nil)
    }

    @Test func aRemoteClassAPlanSaysARestartMayBeNeededAfterwards() async throws {
        let spy = StaleQuitSpy(apps: [RunningApp(path: "/Applications/Tailscale.app", bundleID: "io.tailscale.ipn.macsys")])
        let store = await store(apps: spy, remote: { Self.ssh })
        store.insights.settings.dontQuitAppsDuringUpgrade = true
        let tailscale = try #require(store.packages.first { $0.name == "tailscale-app" })
        await store.requestUpgrade([tailscale])
        let plan = try #require(store.upgradePlan)
        #expect(plan.remoteSafe.map(\.name) == ["tailscale-app"])
        #expect(plan.classARestartNote?.contains("may need a restart afterward") == true)
        #expect(plan.keepsRunningNote == nil)
        #expect(RemoteUpgrade.classANote == "Asks for your password first, while you're still connected. The app restarts briefly afterward; your remote session may drop for a moment and reconnect.")
        let words = (plan.classARestartNote ?? "") + RemoteUpgrade.classANote
        #expect(!words.localizedCaseInsensitiveContains("stays connected"))
    }
}

final class Armed: @unchecked Sendable {
    nonisolated(unsafe) var on = false
}

final class Reads: @unchecked Sendable {
    nonisolated(unsafe) var armed = false
    nonisolated(unsafe) var count = 0
    nonisolated(unsafe) var passes = 0
    nonisolated(unsafe) var onMain = false
}

struct OffPoolTests {
    @Test func blockingWorkRunsOffTheCooperativePool() async {
        let label = await OffPool.run { String(cString: __dispatch_queue_get_label(nil)) }
        let onMain = await OffPool.run { Thread.isMainThread }
        #expect(!label.contains("cooperative"), "ran on \(label)")
        #expect(!onMain)
    }
}
