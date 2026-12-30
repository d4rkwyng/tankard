import Foundation
import Testing
import os
@testable import TankardCore
@testable import TankardAppModel

// Problems found in 0.9.21 by reading the code. Each test failed before its fix.

extension KeptAppsStoreTests {
    @Test func aCrashBannersPutBackShowsItsConfirmation() async throws {
        let (s, _) = try await upgradedSetup()
        s.store.reloadKeptApps()
        await s.store.keptAppsTask?.value
        s.store.upgradedApps = [UpgradedApp(id: s.foo.id, name: "Foo", executable: "Foo", version: "2.0", upgradedAt: Date(), crashedAt: Date())]
        s.store.putBackCrashed(try #require(s.store.crashNotices.first))
        #expect(s.store.pendingPutBack != nil)
        #expect(s.store.restorePoints.isShowing, "the only sheet that shows the confirmation is closed")
    }

    @Test func anInputHookAppOpenedDuringTheRunIsLeftAlone() async throws {
        let s = try await setup()
        var p = s.foo
        p.name = "hammerspoon"
        p.fullName = "homebrew/cask/hammerspoon"
        p.id = "cask:homebrew/cask/hammerspoon"
        p.quitBundleIDs = ["org.hammerspoon.Hammerspoon"]
        let app = RunningApp(path: s.rig.app, bundleID: "org.hammerspoon.Hammerspoon")
        let plan = AutoUpdateSafeMode.plan([p], classifier: s.store.deps.classifier, running: [app], dontQuitApps: true)
        try #require(plan.run.isEmpty, "control: skipped when it was open at planning time")
        s.conditions.apps = [app]
        #expect(s.store.autoUpdate.quitsOpenAppSkip(p, store: s.store) != nil, "nothing stops the step once planned")
    }
}

struct V0922PutBackTests {
    @Test func puttingBackNeverDeletesAnotherApp() async throws {
        let r = try KeptRig(), k = r.kept()
        try r.upgrade(k, from: "1.0", to: "2.0")
        let c = try #require(k.list().first)
        let plist: [String: Any] = ["CFBundleIdentifier": "other.vendor.app", "CFBundleShortVersionString": "9.9",
                                    "CFBundleVersion": "9.9", "CFBundleExecutable": "Foo"]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: URL(fileURLWithPath: r.app + "/Contents/Info.plist"))
        let outcome = await k.putBack(c, recorded: "2.0") { false }
        #expect(outcome == .unchanged(.otherApp))
        #expect(k.list().map(\.id) == [c.id] && r.apps == ["Foo.app"], "nothing moved")
        #expect(AppReplaceSafety.info(at: r.app)?.bundleID == "other.vendor.app", "\(outcome)")
    }

    /// Whatever else is failing: the other app is looked at first.
    @Test(arguments: KeptRig.Step.allCases) func anotherAppStaysWhateverFails(step: KeptRig.Step) async throws {
        let r = try KeptRig(), k = r.kept()
        try r.upgrade(k, from: "1.0", to: "2.0")
        let c = try #require(k.list().first)
        let plist: [String: Any] = ["CFBundleIdentifier": "other.vendor.app", "CFBundleShortVersionString": "9.9",
                                    "CFBundleVersion": "9.9", "CFBundleExecutable": "Foo"]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: URL(fileURLWithPath: r.app + "/Contents/Info.plist"))
        r.fail(step)
        _ = await k.putBack(c, recorded: "2.0") { false }
        #expect(AppReplaceSafety.info(at: r.app)?.bundleID == "other.vendor.app")
        #expect(r.version(c.path) == "1.0", "the copy is still there")
    }
}

@MainActor
struct V0922AutomaticRunTests {
    /// Stop Now during the first upgrade, which brew then finishes.
    func stopped() async throws -> (AppStore, AutoUpdateRun, String) {
        var deps = Demo.dependencies(.intelbrew, pace: 0, pinned: ["ruby"])
        let demo = deps.streamRunner
        deps.streamRunner = FakeStreamRunner(log: CallLog()) { args, out in
            if args.first == "upgrade", args.last?.hasSuffix("/openssl@4") == true {
                while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(10)) }
                // As StreamingProcessRunner: brew ends well, the stop is reported.
                _ = try await Task.detached { try await demo.stream("/usr/local/bin/brew", args, environment: [:], output: out) }.value
                StopContext.current?.report(.ended(exitCode: 0, signalled: false))
                throw ProcessRunnerError.cancelled
            }
            return try await demo.stream("/usr/local/bin/brew", args, environment: [:], output: out)
        }
        let store = AppStore(deps: deps, settings: testSettings())
        await store.start()
        store.autoUpdate.calendar = utc
        store.autoUpdate.settings.enabled = true
        try #require(await store.runBackgroundUpdate(), "control: a background check works before Stop Now")
        let before = try #require(store.packages.first { $0.name == "openssl@4" }).installedVersion
        let task = Task { await store.autoUpdate.run(store: store, notifier: nil) }
        #expect(await waitUntil { store.autoUpdate.step?.name == "openssl@4" })
        store.stopAutoUpdateNow()
        return (store, try #require(await task.value), before)
    }

    @Test(.timeLimit(.minutes(1))) func backgroundChecksWorkAfterStopNow() async throws {
        let (store, _, _) = try await stopped()
        #expect(await waitUntil { !store.isBusy && store.refreshTask == nil })
        #expect(await store.runBackgroundUpdate(), "\(String(describing: store.lastScheduledUpdate))")
    }

    @Test(.timeLimit(.minutes(1))) func aPackageFinishedAfterStopNowCountsAsUpgraded() async throws {
        let (store, run, before) = try await stopped()
        _ = await store.refreshAfterChange()
        try #require(store.packages.first { $0.name == "openssl@4" }?.installedVersion != before, "control: it was upgraded")
        #expect(run.upgraded.map(\.name) == ["openssl@4"], "skipped: \(run.skipped.filter { $0.name == "openssl@4" })")
    }

    @Test func movingTheEndEarlierStopsTheRun() async throws {
        let clock = AutoUpdateEndTimeRunTests.Clock(at(5))
        let box = OSAllocatedUnfairLock<AppStore?>(uncheckedState: nil)
        let (store, calls) = await AutoUpdateEndTimeRunTests().rig(clock) { args in
            if args.first == "upgrade" {
                clock.now = at(5, 10)
                await MainActor.run { box.withLockUnchecked { $0 }?.autoUpdate.settings.end = 4 * 60 + 30 }
            }
        }
        box.withLockUnchecked { $0 = store }
        _ = await store.autoUpdate.run(store: store, notifier: nil, now: { clock.now })
        #expect(AutoUpdateEndTimeRunTests().upgrades(calls).count == 1, "\(AutoUpdateEndTimeRunTests().upgrades(calls))")
    }

    nonisolated static let leftBehind = """
    ==> Upgrading google-chrome
    ==> Backing up App 'Google Chrome.app' to '/opt/homebrew/Caskroom/google-chrome/1.0/Google Chrome.app'
    ==> Removing App '/Applications/Google Chrome.app'
    Error: google-chrome: download failed

    """

    /// Stopped, and brew ended with an error after it had moved the app away.
    @Test(.timeLimit(.minutes(1))) func aStoppedCaskWithoutItsAppIsReported() async throws {
        var deps = Demo.dependencies(.arm64, pace: 0)
        deps.appManagementGate = false
        let demo = deps.streamRunner
        deps.streamRunner = FakeStreamRunner(log: CallLog()) { args, out in
            guard args.first == "upgrade" else { return try await demo.stream("/opt/homebrew/bin/brew", args, environment: [:], output: out) }
            StopContext.current?.report(.spawned(pid: 7, start: nil))
            out(Data(Self.leftBehind.utf8))
            while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(10)) }
            StopContext.current?.report(.ended(exitCode: 1, signalled: false))
            throw ProcessRunnerError.cancelled
        }
        let store = AppStore(deps: deps, settings: testSettings())
        store.insights.settings.includeSelfUpdatingApps = true
        store.autoUpdate.conditions = QuitFakeConditions(apps: [])
        await store.start()
        store.autoUpdate.settings.enabled = true
        store.autoUpdate.settings.defaults.set(["google-chrome"], forKey: "autoUpdateOnly")
        let task = Task { await store.autoUpdate.run(store: store, notifier: nil) }
        #expect(await waitUntil { store.autoUpdate.step?.name == "google-chrome" })
        store.stopAutoUpdateNow()
        let run = try #require(await task.value)
        #expect(run.failed.map(\.name) == ["google-chrome"], "\(run)")
        #expect(run.failed.first?.detail.contains("may have been removed from Applications") == true)
    }

    /// Copying the app takes a while. The end time or a quit meanwhile starts no brew.
    @Test(.timeLimit(.minutes(1)), arguments: [false, true]) func nothingStartsAfterTheCopyOnceTheRunMustEnd(quit: Bool) async throws {
        let s = try await KeptAppsRunTests().setup()
        let updater = s.store.autoUpdate, clock = AutoUpdateEndTimeRunTests.Clock(at(5))
        updater.calendar = utc
        updater.settings.enabled = true
        updater.settings.hour = 3
        updater.settings.end = 6 * 60
        updater.settings.defaults.set(["google-chrome"], forKey: "autoUpdateOnly")
        let copying = Latch(), go = DispatchSemaphore(value: 0)
        s.rig.onCopy { copying.release(); go.wait() }
        let task = Task { await updater.run(store: s.store, notifier: nil, now: { clock.now }) }
        await copying.wait()
        if quit { updater.stopForQuit(.afterCurrent, queue: s.store.queue) } else { clock.now = at(6, 1) }
        go.signal()
        let run = try #require(await task.value)
        #expect(run.upgraded.isEmpty && run.skipped.contains { $0.name == "google-chrome" }, "\(run)")
        #expect(s.rig.version() == "1.0")
    }

    /// Two limits on one download: whichever comes first stops it, once.
    @Test func aDownloadsTwoLimitsStopItOnce() async {
        let flags = ScheduledRunFlags(), n = OSAllocatedUnfairLock(initialState: 0)
        flags.startTimer(0.02) { n.withLock { $0 += 1 } }
        flags.startTimer(0.02, continuous: true) { n.withLock { $0 += 1 } }
        #expect(await waitUntil { flags.timedOut })
        try? await Task.sleep(for: .milliseconds(100))
        #expect(n.withLock { $0 } == 1)
    }
}

@MainActor
struct V0922CancelTests {
    @Test func cancelDuringTheFirstLookUninstallsNothing() async throws {
        let calls = CallLog()
        var deps = Demo.dependencies(.arm64, pace: 0)
        let demo = deps.streamRunner
        deps.streamRunner = FakeStreamRunner(log: calls) { args, out in try await demo.stream("/opt/homebrew/bin/brew", args, environment: [:], output: out) }
        deps.appManagementGate = false
        deps.halfRemoved = HalfRemovedApps(find: { _, _, _ in Thread.sleep(forTimeInterval: 0.3); return nil })
        let store = AppStore(deps: deps, settings: testSettings())
        await store.start()
        let p = try #require(store.packages.first { p in p.kind == .cask && !p.pinned && p.appPaths?.isEmpty == false && store.dependents(of: p).isEmpty })
        store.requestUninstall(p)
        try #require(store.uninstallCandidate?.id == p.id)
        let click = Task { await store.startUninstall(p) }
        try await Task.sleep(for: .milliseconds(100))
        store.dismissUninstallSheet()
        await click.value
        _ = await waitUntil { store.upgrade?.isFinished ?? false }
        #expect(calls.count("uninstall") == 0 && store.upgrade == nil)
    }

    @Test func withoutACancelItUninstalls() async throws {
        let calls = CallLog()
        var deps = Demo.dependencies(.arm64, pace: 0)
        let demo = deps.streamRunner
        deps.streamRunner = FakeStreamRunner(log: calls) { args, out in try await demo.stream("/opt/homebrew/bin/brew", args, environment: [:], output: out) }
        deps.appManagementGate = false
        let store = AppStore(deps: deps, settings: testSettings())
        await store.start()
        let p = try #require(store.packages.first { p in p.kind == .cask && !p.pinned && p.appPaths?.isEmpty == false && store.dependents(of: p).isEmpty })
        store.requestUninstall(p)
        await store.startUninstall(p)
        #expect(await waitUntil { calls.count("uninstall") > 0 })
    }

    @Test(arguments: [false, true]) func cancelWhileThePlanIsConfirmedStartsNothing(cancel: Bool) async throws {
        let calls = CallLog()
        var deps = Demo.dependencies(.arm64, pace: 0)
        let demo = deps.streamRunner
        deps.streamRunner = FakeStreamRunner(log: calls) { args, out in try await demo.stream("/opt/homebrew/bin/brew", args, environment: [:], output: out) }
        deps.appManagementGate = false
        deps.remoteProbe = { Thread.sleep(forTimeInterval: 0.3); return RemoteSession.none }
        deps.remoteProbeTTL = 0
        let store = AppStore(deps: deps, settings: testSettings())
        await store.start()
        await store.requestUpgradeAllPlan()
        try #require(store.upgradePlan != nil, "control: no plan")
        let click = Task { await store.confirmUpgradePlan() }
        try await Task.sleep(for: .milliseconds(100))
        if cancel { store.cancelUpgradePlan() }
        await click.value
        #expect((store.upgrade != nil) == !cancel)
        store.upgrade?.stopNow()
        _ = await waitUntil { store.upgrade?.isFinished ?? true }
    }
}

@MainActor
struct V0922StopResultTests {
    /// Stop Now waited and brew ended by itself: the step ends as brew did.
    @Test(.timeLimit(.minutes(1)), arguments: [SessionAction.reinstall, .uninstall], [Int32(0), 1])
    func aStepBrewFinishedCountsAsBrewSaid(action: SessionAction, code: Int32) async throws {
        let t = V097StopNowSessionTests()
        let s = t.session([t.formula("xz"), t.formula("jq")], action: action, onStop: .hold(.installing, exit: code), check: { _ in nil })
        await t.stopWhenRunning(s)
        #expect(await waitUntil { s.isFinished })
        #expect(s.items[0].state == (code == 0 ? .done : .failed(1)))
        #expect(s.items[1].state == .cancelled)
        #expect(!s.finishingBeforeStop)
    }

    @Test(.timeLimit(.minutes(1))) func anInterruptedReinstallIsStillStopped() async throws {
        let t = V097StopNowSessionTests()
        let s = t.session([t.formula("xz")], action: .reinstall, onStop: .interrupt(.sourceBuild), check: { _ in nil })
        await t.stopWhenRunning(s)
        #expect(await waitUntil { s.isFinished })
        #expect(s.items[0].state == .cancelled)
    }

    @Test(.timeLimit(.minutes(1)), arguments: [Int32(0), 1]) func aStoppedUpgradeWithoutItsAppWarns(code: Int32) async throws {
        let t = V097StopNowSessionTests()
        let runner = FakeStreamRunner(log: CallLog()) { _, out in
            StopContext.current?.report(.spawned(pid: 7, start: nil))
            out(Data(V0922AutomaticRunTests.leftBehind.utf8))
            while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(10)) }
            StopContext.current?.report(.ended(exitCode: code, signalled: false))
            throw ProcessRunnerError.cancelled
        }
        let s = UpgradeSession(packages: [t.cask("google-chrome")], intelbrewMode: false, action: .upgrade, queue: CommandQueue(runner: runner),
                               makeCommand: { p in QueuedCommand(executable: "/x/brew", arguments: ["upgrade", p.name], environment: [:],
                                                                 display: "brew upgrade \(p.name)") },
                               logURL: nil, upgradeCheck: { _ in ["cask:google-chrome": "1"] }, onFinish: { _ in })
        await t.stopWhenRunning(s)
        #expect(await waitUntil { s.isFinished })
        #expect(s.missingAppBackups.isEmpty == (code == 0))
        #expect(s.sessionNotes.contains { $0.text.contains("may have been removed from Applications") } == (code != 0))
        #expect((s.nextStep == CaskUpgradeAppBackup.recoveryStep) == (code != 0))
    }

    @Test func removingUnusedDependenciesAsksBeforeItStops() async {
        let t = V097StopNowSessionTests()
        let s = t.session([t.formula("brew autoremove")], action: .autoremove, onStop: .hold(.installing, exit: 0), check: { _ in nil })
        #expect(await waitUntil { s.current != nil })
        #expect(s.stopNowNeedsConfirmation)
        s.stopNow()
        #expect(await waitUntil { s.isFinished })
    }
}

@MainActor
struct V0922BrewfileAndAdoptTests {
    @Test func aBrewfileLinkLineIsNotAnInstall() {
        let e = BrewfileParser.missing(["→ Formula openssl@3 needs to be linked."])
        #expect(BrewfileRestorePlan(missing: e, path: "/x/Brewfile").queued.isEmpty)
    }

    /// Homebrew's own wordings (Homebrew/bundle).
    @Test func onlyAnInstallIsAnInstall() {
        let e = BrewfileParser.missing(["→ Formula jq needs to be installed.", "→ Formula wget needs to be installed or updated.",
                                        "→ Tap a/b needs to be tapped.", "→ Formula curl needs to be unlinked.", "→ Service redis needs to be started."])
        #expect(e.map(\.kind) == [.formula, .formula, .tap, nil, nil])
        #expect(e.map(\.name) == ["jq", "wget", "a/b", "curl", "redis"])
    }

    @Test func aQualifiedPastedCaskNameMeansTheCask() async throws {
        let store = AppStore(deps: Demo.dependencies(.arm64, pace: 0), settings: testSettings())
        await store.start()
        let f = try #require(store.packages.first { $0.kind == .formula })
        let i = try #require(store.report?.packages.firstIndex { $0.kind == .cask })
        store.report?.packages[i].id = "cask:homebrew/cask/" + f.name
        store.report?.packages[i].name = f.name
        store.report?.packages[i].fullName = f.name
        #expect(store.installedPackage(named: "homebrew/cask/" + f.name, cask: nil)?.kind == .cask)
    }

    @Test func aCasksAppsAreTickedTogether() throws {
        let apps = [BrewInfoJSON.Cask.AdoptArtifacts.App(source: "Foo.app", target: "/Applications/Foo.app"),
                    BrewInfoJSON.Cask.AdoptArtifacts.App(source: "Foo Helper.app", target: "/Applications/Foo Helper.app")]
        let c = AdoptCask(token: "foo", version: "1.0", apps: apps, bundleIDs: ["com.foo.foo", "com.foo.helper"])
        let t = V08AdoptAppTests()
        let a = t.adoptStore([c], [V08AdoptAppTests.app("Foo.app", "com.foo.foo", "1.0"), V08AdoptAppTests.app("Foo Helper.app", "com.foo.helper", "1.0")])
        let helper = try #require(a.rows(.ready).first { $0.app.path.contains("Helper") })
        a.setTicked(helper, false)
        #expect(!a.rows(.ready).contains(where: a.isTicked))
        #expect(a.plan.isEmpty)
        a.setTicked(helper, true)
        #expect(a.rows(.ready).allSatisfy(a.isTicked))
        let text = AdoptStore.appsText(a.plan)
        #expect(text.contains("Helper"), "the confirmation leaves out the helper")
    }

    @Test func anExportWhoseCountFailedSaysSo() async throws {
        let (dir, file) = try BrewfileExportTests.setUp()
        defer { try? FileManager.default.removeItem(at: dir) }
        let s = BrewfileStore()
        s.run = { args in
            if args.starts(with: ["bundle", "dump"]), let path = BrewfileExportTests.fileArg(args) {
                try Data("brew \"new\"\n".utf8).write(to: URL(fileURLWithPath: path))
                return BrewfileExportTests.ok()
            }
            if args.starts(with: ["bundle", "list"]) { return ProcessResult(exitCode: 1, stdout: Data(), stderr: Data("Error: no".utf8)) }
            return BrewfileExportTests.ok()
        }
        s.export(to: file.path, force: true)
        await s.waitForIdle()
        guard case .failed = s.page else { Issue.record("reported as saved: \(s.page)"); return }
    }

    /// Each of the three counts, and nothing is written over the old file.
    @Test(arguments: ["--tap", "--formula", "--cask"]) func aFailedCountLeavesTheOldBrewfile(kind: String) async throws {
        let (dir, file) = try BrewfileExportTests.setUp()
        defer { try? FileManager.default.removeItem(at: dir) }
        let before = try Data(contentsOf: file), names = try BrewfileExportTests.names(dir)
        let s = BrewfileStore()
        s.run = { args in
            if args.starts(with: ["bundle", "dump"]), let path = BrewfileExportTests.fileArg(args) {
                try Data("brew \"new\"\n".utf8).write(to: URL(fileURLWithPath: path))
            }
            if args.starts(with: ["bundle", "list"]), args.contains(where: { $0.hasPrefix(kind) }) {
                return ProcessResult(exitCode: 1, stdout: Data(), stderr: Data("Error: no".utf8))
            }
            return BrewfileExportTests.ok()
        }
        s.export(to: file.path, force: true)
        await s.waitForIdle()
        guard case .failed(let why) = s.page else { Issue.record("reported as saved: \(s.page)"); return }
        #expect(why.contains("Error: no"))
        #expect(try Data(contentsOf: file) == before)
        #expect(try BrewfileExportTests.names(dir) == names)
    }
}

@MainActor
struct V0922OtherHomebrewTests {
    struct Broken: CommandRunning {
        func run(_ executable: String, _ arguments: [String], environment: [String: String]) async throws -> ProcessResult {
            ProcessResult(exitCode: 1, stdout: Data(), stderr: Data("Error: Homebrew's Ruby is missing\n".utf8))
        }
    }

    @Test(arguments: [UInt32(501), 502]) func aBrokenHomebrewOfAnotherAccountIsNotReinstalled(owner: UInt32) async {
        let client = makeClient(Broken())
        var deps = AppStore.Dependencies(makeClient: { client }, streamRunner: FakeStreamRunner(log: CallLog()) { _, _ in 0 },
                                         cache: nil, logURL: nil)
        deps.accountRunability = AccountRunabilityProbe(
            userKind: { .administrator }, pathAccess: { _ in owner == 501 ? .writable : .notWritable }, ownerUID: { _ in owner },
            currentUID: { 501 }, fileExists: { _ in false }, accountName: { _ in "Pat Jones" })
        let store = AppStore(deps: deps, settings: testSettings())
        await store.start()
        guard case .broken = store.homebrewState else { Issue.record("\(store.homebrewState)"); return }
        #expect(store.offersHomebrewInstaller == (owner == 501))
    }

    /// The saved list of the other Homebrew on this Mac isn't shown.
    @Test(arguments: ["/usr/local", "/opt/homebrew"]) func theSavedListIsForItsHomebrew(prefix: String) async throws {
        let now = Date(), t = AppStoreTests()
        let r = try t.rig(now: now)
        defer { try? FileManager.default.removeItem(at: r.dir) }
        var saved = try await t.cachedReport(at: now.addingTimeInterval(-600))
        saved.host.prefix = prefix
        try r.cache.save(saved)
        await r.store.start()
        #expect(r.store.reportFromCache == (prefix == "/usr/local"))
        #expect((r.log.count("info") == 0) == (prefix == "/usr/local"))
        #expect(r.store.packages.count == 20)
    }

    @Test func uninstallKeepsWhatTheKeepListNames() async throws {
        let client = BrewClient(installation: intelInstall, platform: intelPlatform, runner: FakeInfoRunner(log: CallLog(), info: demoIntelInfo()),
                                sources: EnvironmentSources(process: ["HOME": "/Users/test", "HOMEBREW_NO_CLEANUP_FORMULAE": "lib, other"]),
                                fileExists: { _ in false })
        let store = AppStore(deps: AppStore.Dependencies(makeClient: { client }, streamRunner: FakeStreamRunner(log: CallLog()) { _, _ in 0 },
                                                         cache: nil, logURL: nil), settings: testSettings())
        await store.start()
        func pkg(_ name: String, _ deps: [String] = [], requested: Bool = false) -> Package {
            var p = Package.command(name)
            p.id = "formula:homebrew/core/\(name)"
            p.dependencies = deps
            p.requested = requested
            return p
        }
        let app = pkg("app", ["lib", "base", "loose"], requested: true)
        store.report?.packages = [app, pkg("lib", ["base"]), pkg("base"), pkg("loose")]
        #expect(store.uninstallOrphans(of: app).map(\.name) == ["loose"])
        #expect(store.uninstallSelection([app.id]).orphans.map(\.name) == ["loose"])
    }

    /// The core clone's origin alone means Intelbrew, so the revert moves it.
    @Test(arguments: [false, true]) func revertingMovesTheCoreClone(fork: Bool) async throws {
        let client = makeClient(FakeInfoRunner(log: CallLog(), info: demoIntelInfo()))
        let store = AppStore(deps: AppStore.Dependencies(makeClient: { client }, streamRunner: FakeStreamRunner(log: CallLog()) { _, _ in 0 },
                                                         cache: nil, logURL: nil), settings: testSettings())
        await store.start()
        store.report?.fork.coreIsFork = fork
        let c = try #require(store.revertPlan()).commands
        let move = "git -C /usr/local/Homebrew/Library/Taps/homebrew/homebrew-core remote set-url origin https://github.com/Homebrew/homebrew-core"
        #expect(c.contains(move) == fork)
        #expect(c.last == "/usr/local/bin/brew update")
        #expect(!IntelbrewDetector.detect(coreOrigin: "https://github.com/Homebrew/homebrew-core", sources: EnvironmentSources(process: [:])).detected)
    }
}
