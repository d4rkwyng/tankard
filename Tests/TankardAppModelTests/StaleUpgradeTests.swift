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
            stillStale: { false },
            sleep: { _ in },
            timeout: .seconds(20),
            poll: .milliseconds(500))
        #expect(outcome == .restarted)
        #expect(spy.quit.count == 1)
        #expect(spy.forced.isEmpty)
        #expect(reopened)
    }

    @Test func aRefusalReportsDidntQuitWithoutReopening() async {
        let spy = StaleQuitSpy(apps: [RunningApp(path: "/Applications/Maccy.app", bundleID: "org.p0deje.Maccy")], dropOnQuit: false)
        var reopened = false
        let outcome = await AppRestart.run(
            requestQuit: { spy.apps.forEach { spy.requestQuit($0) } },
            isRunning: { !spy.apps.isEmpty },
            reopen: { reopened = true; return true },
            stillStale: { false },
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
               facts: @escaping @Sendable (Package) -> [InstalledBundleFacts] = { _ in [] }) async -> AppStore {
        var deps = Demo.dependencies(.arm64, pace: 0)
        deps.appManagementGate = false
        deps.remoteProbe = remote
        deps.remoteProbeTTL = 0
        deps.guiSession = { true }
        deps.bundleFacts = facts
        deps.systemExtensionList = { .unknown }
        deps.restartTimeout = .milliseconds(30)
        deps.restartPoll = .milliseconds(5)
        deps.reopenApp = { id in
            apps.apps.append(RunningApp(path: "/Applications/Google Chrome.app", bundleID: id, loadedVersion: "63"))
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
        store.requestUpgrade([chrome])
        let plan = try #require(store.upgradePlan)
        #expect(plan.keepsRunningNote == "Google Chrome keeps running during the upgrade and will keep running the old version until you restart it.")
        #expect(plan.needsConfirmation)
        #expect(store.runningCaskApps([chrome]).isEmpty, "the close-apps list stays empty while the setting is on")
        store.confirmUpgradePlan()
        let session = try #require(store.upgrade)
        #expect(await waitUntil { session.isFinished })
        #expect(session.needsRestart.count == 1)
        #expect(session.title == "Upgrade finished; restart needed")
        #expect(store.progressPanelTitle == "Upgrade finished; restart needed")
        let item = try #require(session.items.first { $0.package.name == "google-chrome" })
        #expect(store.restartOffer(for: item) == .button("Restart Google Chrome"))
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

    @Test func aQuitTheAppRefusesKeepsTheMarkerAndTheExactWords() async throws {
        let spy = StaleQuitSpy(apps: [RunningApp(path: "/Applications/Google Chrome.app", bundleID: "com.google.Chrome", loadedVersion: "62")],
                               dropOnQuit: false)
        let disk = chromeFacts()
        let store = await store(apps: spy, facts: { p in p.name == "google-chrome" ? disk : [] })
        store.insights.settings.dontQuitAppsDuringUpgrade = true
        let chrome = try #require(store.packages.first { $0.name == "google-chrome" })
        store.requestUpgrade([chrome])
        store.confirmUpgradePlan()
        let session = try #require(store.upgrade)
        #expect(await waitUntil { session.isFinished && session.needsRestart.count == 1 })
        let item = try #require(session.items.first { $0.package.name == "google-chrome" })
        await store.restartStaleApp(item.id)
        #expect(spy.forced.isEmpty)
        #expect(spy.quit.count == 1)
        #expect(session.needsRestart.contains(item.id))
        #expect(session.sessionNotes.map(\.text).contains("Google Chrome didn't quit; restart it yourself."))
    }

    @Test func restartAtClickTimeRefusesWhenTheMacIsRemote() async throws {
        let remote = OSAllocatedUnfairLock(initialState: false)
        let spy = StaleQuitSpy(apps: [RunningApp(path: "/Applications/Tailscale.app", bundleID: "io.tailscale.ipn.macsys", loadedVersion: "101.106.3")])
        let facts = [InstalledBundleFacts(path: "/Applications/Tailscale.app", bundleID: "io.tailscale.ipn.macsys",
                                          cfBundleVersion: "101.106.6", shortVersion: "1.106.6", changedAt: nil)]
        var deps = Demo.dependencies(.arm64, pace: 0)
        deps.appManagementGate = false
        deps.remoteProbe = { remote.withLock { $0 } ? Self.ssh : .none }
        deps.remoteProbeTTL = 0
        deps.guiSession = { true }
        deps.bundleFacts = { p in p.name == "tailscale-app" ? facts : [] }
        deps.systemExtensionList = { .unknown }
        deps.reopenApp = { _ in false }
        let settings = testSettings()
        settings.appManagementExplained = true
        InsightSettings(defaults: settings.defaults).includeSelfUpdatingApps = true
        let store = AppStore(deps: deps, settings: settings)
        store.autoUpdate.conditions = spy
        await store.start()
        let tailscale = try #require(store.packages.first { $0.name == "tailscale-app" })
        store.requestUpgrade([tailscale])
        if store.upgradePlan != nil { store.confirmUpgradePlan() }
        let session = try #require(store.upgrade)
        #expect(await waitUntil { session.isFinished && !session.needsRestart.isEmpty })
        let item = try #require(session.items.first { $0.package.name == "tailscale-app" })
        #expect(store.restartOffer(for: item) == .button("Restart Tailscale"))
        remote.withLock { $0 = true }
        #expect(store.restartOffer(for: item) == .remote("Restart Tailscale when you're at this Mac."))
        await store.restartStaleApp(item.id)
        #expect(spy.quit.isEmpty)
        #expect(spy.forced.isEmpty)
        #expect(session.needsRestart.contains(item.id))
        #expect(session.sessionNotes.map(\.text).contains("Restart Tailscale when you're at this Mac."))
    }

    @Test func thePlanWarnsWhenDontQuitLeavesARunningApp() async throws {
        let spy = StaleQuitSpy(apps: [V085RunningAppsTests.chrome])
        let store = await store(apps: spy)
        let chrome = try #require(store.packages.first { $0.name == "google-chrome" })
        store.insights.settings.dontQuitAppsDuringUpgrade = false
        store.requestUpgrade([chrome])
        #expect(store.upgradePlan?.keepsRunningNote == nil)
        #expect(store.upgradePlan?.runningAppsNote?.contains("Google Chrome") == true)
        store.cancelUpgradePlan()

        store.insights.settings.dontQuitAppsDuringUpgrade = true
        store.requestUpgrade([chrome])
        #expect(store.upgradePlan?.keepsRunningNote == "Google Chrome keeps running during the upgrade and will keep running the old version until you restart it.")
        store.cancelUpgradePlan()
    }

    @Test func thePlanSaysNothingWhenTheAppIsNotRunning() async throws {
        let store = await store(apps: StaleQuitSpy(apps: []))
        store.insights.settings.dontQuitAppsDuringUpgrade = true
        let chrome = try #require(store.packages.first { $0.name == "google-chrome" })
        store.requestUpgrade([chrome])
        #expect(store.upgradePlan?.keepsRunningNote == nil)
    }

    @Test func aRemoteClassAPlanSaysARestartMayBeNeededAfterwards() async throws {
        let spy = StaleQuitSpy(apps: [RunningApp(path: "/Applications/Tailscale.app", bundleID: "io.tailscale.ipn.macsys")])
        let store = await store(apps: spy, remote: { Self.ssh })
        store.insights.settings.dontQuitAppsDuringUpgrade = true
        let tailscale = try #require(store.packages.first { $0.name == "tailscale-app" })
        store.requestUpgrade([tailscale])
        let plan = try #require(store.upgradePlan)
        #expect(plan.remoteSafe.map(\.name) == ["tailscale-app"])
        #expect(plan.classARestartNote?.contains("may need a restart afterward") == true)
        #expect(plan.keepsRunningNote == nil)
        #expect(RemoteUpgrade.classANote == "Asks for your password first, while you're still connected. The app restarts briefly afterward; your remote session may drop for a moment and reconnect.")
        let words = (plan.classARestartNote ?? "") + RemoteUpgrade.classANote
        #expect(!words.localizedCaseInsensitiveContains("stays connected"))
    }
}
