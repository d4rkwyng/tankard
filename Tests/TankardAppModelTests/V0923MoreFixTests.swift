import Foundation
import os
import Testing
@testable import TankardCore
@testable import TankardAppModel

// Smaller problems from the 0.9.21 review: Put Back, stops, automatic runs,
// Brewfile and what is read from Homebrew.

extension KeptAppsStoreTests {
    @Test func aStuckPutBackDoesNotPin() async throws {
        let (s, copy) = try await upgradedSetup()
        s.rig.fail(.write, after: 1)
        s.rig.fail(.swap, after: 1)
        s.store.requestPutBack(copy, of: s.foo)
        await s.store.confirmPutBack()
        try #require(s.store.keptAppNotices.contains { $0.message.contains("couldn't switch back") }, "control: not stuck")
        #expect(!s.runner.ran("pin"))
        #expect(s.store.pendingPutBack == nil)
    }

    /// Fault injection: Tankard ends after the swap, before `brew pin`.
    @Test func aPutBackWhosePinNeverRanIsToldOnce() async throws {
        let (s, copy) = try await upgradedSetup()
        #expect(await s.kept.putBack(copy, recorded: "2.0") { false } == .done(newerLeftAt: nil))
        s.store.reloadKeptApps()
        await s.store.keptAppsTask?.value
        let told = s.store.keptAppNotices.filter { $0.message.contains("isn't pinned") }
        #expect(told.count == 1, "\(s.store.keptAppNotices)")
        s.store.reloadKeptApps()
        await s.store.keptAppsTask?.value
        #expect(s.store.keptAppNotices.filter { $0.message.contains("isn't pinned") }.count == 1)
    }

    @Test func aPutBackThatWasPinnedSaysNothingLater() async throws {
        let (s, copy) = try await upgradedSetup()
        s.store.requestPutBack(copy, of: s.foo)
        await s.store.confirmPutBack()
        #expect(s.runner.ran("pin"))
        #expect(s.kept.list().first?.record.pinPending == nil)
    }
}

struct V0923KeptTests {
    /// The upgrade's app didn't check out; its copy was put back and must stay known.
    @Test func puttingBackAStrandedCopyKeepsItsRecord() async throws {
        let r = try KeptRig(), k = r.kept()
        _ = try k.prepare(r.request("1.0"))
        try r.install("2.0")
        r.sign(r.app, .invalid)
        k.release([r.request().packageID])
        _ = r.settle(k, "2.0")
        let c = try #require(k.list().first)
        try #require(c.record.state == .stranded, "control: \(c.record.state)")
        r.sign(r.app, .unsigned)
        try #require(await k.putBack(c, recorded: "2.0") { false } == .done(newerLeftAt: nil))
        _ = r.settle(k, "2.0")
        #expect(k.list().first?.isPutBack(recorded: "2.0") == true, "record gone: \(k.list().count) copies")
    }

    /// `settle` is deleting an older copy: Put Back waits for it, then finds it gone.
    @Test func putBackDoesNotUseACopyBeingDeleted() async throws {
        let r = try KeptRig(), deleting = Latch(), go = DispatchSemaphore(value: 0)
        let live = KeptAppFiles.live
        let k = KeptApps(root: r.root, files: KeptAppFiles(copy: live.copy, swap: live.swap, remove: { path in
            if !deleting.isOpen { deleting.release(); go.wait() }
            try live.remove(path)
        }, write: live.write, signature: { _ in .unsigned }))
        try r.upgrade(k, from: "1.0", to: "2.0")
        let old = try #require(k.list().first)
        _ = try k.prepare(r.request("2.0"))
        try r.install("3.0")
        k.release([r.request().packageID])
        let settling = Task.detached { r.settle(k, "3.0") }
        #expect(await waitUntil { deleting.isOpen })
        let back = Task.detached { await k.putBack(old, recorded: "3.0") { false } }
        try await Task.sleep(for: .milliseconds(300))
        go.signal()
        _ = await settling.value
        #expect(await back.value == .unchanged(.copyDamaged))
        #expect(r.version() == "3.0")
        #expect(k.list().map(\.record.version) == ["2.0"])
    }
}

struct V0923ReadingTests {
    @Test func aBackupThatFailedIsNotCalledACopy() {
        let log = """
        ==> Upgrading foo
        ==> Backing up App 'Foo.app' to '/opt/homebrew/Caskroom/foo/1.0/Foo.app'
        Error: foo: Failure while executing; `/bin/cp -pR /Applications/Foo.app/. /opt/homebrew/Caskroom/foo/1.0/.homebrew-backup-x` exited with 1.
        cp: /opt/homebrew/Caskroom/foo/1.0/.homebrew-backup-x/Contents: No space left on device
        """.components(separatedBy: "\n")
        #expect(CaskUpgradeAppBackupParser.leftover(in: log, caskName: "foo") == nil)
        // The app was removed: still a warning, whatever failed after that.
        var removed = log
        removed.insert("==> Removing App '/Applications/Foo.app'", at: 2)
        #expect(CaskUpgradeAppBackupParser.leftover(in: removed, caskName: "foo") != nil)
    }

    @Test func brewfileLabelsOfCurrentHomebrew() {
        let e = BrewfileParser.missing(["→ Go Package golang.org/x/tools needs to be installed.",
                                        "→ VSCode Extension ms-python.python needs to be installed.",
                                        "→ uv Tool ruff needs to be installed.",
                                        "→ App Final Cut Pro needs to be installed or updated."])
        #expect(e.map(\.name) == ["golang.org/x/tools", "ms-python.python", "ruff", "Final Cut Pro"])
        #expect(e.map(\.kind) == [nil, .vscode, nil, .mas])
    }

    @Test func aTapAddressInAConstantIsUnreadable() throws {
        #expect(try #require(BrewfileTapScanner.parse("tap \"acme/tools\", Remotes::TOOLS")).1 == .unreadable)
        #expect(try #require(BrewfileTapScanner.parse("tap \"acme/tools\", force_auto_update: true")).1 == .standard)
    }

    @Test func caskPinsAreWatched() {
        #expect(HomebrewChanges.paths(prefix: "/p", cellar: "/p/Cellar").contains("/p/var/homebrew/pinned_casks"))
    }

    @Test func theRepositoryCellarDecidesTheBottle() {
        let c = BrewClient(installation: BrewInstallation(brewPath: "/usr/local/bin/brew", prefix: "/usr/local", repository: "/usr/local/Homebrew"),
                           fileExists: { $0.hasSuffix("/Homebrew/Cellar") })
        #expect(c.platform.cellar == c.cellar && c.cellar == "/usr/local/Homebrew/Cellar")
    }
}

@MainActor
struct V0923RollbackTests {
    /// 9.0 is from before the version scheme changed, 1.0 from after it:
    /// brew would link 1.0.
    @Test(arguments: [0, 1]) func aNewerVersionSchemeWins(scheme: Int) throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        for (v, s) in [("9.0", 0), ("1.0", scheme), ("10.0", scheme)] {
            let keg = dir.appendingPathComponent("Cellar/aaa/\(v)")
            try FileManager.default.createDirectory(at: keg, withIntermediateDirectories: true)
            try Data(#"{"source":{"versions":{"stable":"\#(v)","version_scheme":\#(s)}}}"#.utf8).write(to: keg.appendingPathComponent("INSTALL_RECEIPT.json"))
        }
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("opt"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: dir.path + "/opt/aaa", withDestinationPath: "../Cellar/aaa/10.0")
        var client = BrewClient(installation: BrewInstallation(brewPath: dir.path + "/bin/brew", prefix: dir.path, repository: dir.path),
                                sources: EnvironmentSources(process: ["HOME": "/Users/test"]))
        client.kegIdentity = KegFiles.kegIdentity
        client.followedIdentity = KegFiles.followedIdentity
        let cellar = client.cellar
        client.listKegs = { KegFiles.kegVersions(cellar: cellar, name: $0) }
        let step = RestoreStep(kind: .rollbackUninstall, package: "formula:homebrew/core/aaa", arguments: ["uninstall", "--formula", "aaa"],
                               environment: [:], keg: RestoreStep.Keg(name: "aaa", version: "9.0"), removing: "10.0")
        let check = try #require(AppStore.kegCheck(step, client: client))
        let refusal = check()
        #expect((refusal == nil) == (scheme == 0), "\(refusal ?? "allowed")")
    }

    /// One package was read, the other not.
    @Test func aPartialReadKeepsTheUnlinkedRecord() async throws {
        let (store, p) = try await RollbackLinkTests().launch(linked: false)
        let read = UnlinkedRollback(packageID: p.id, name: p.name, version: p.installedVersion, removed: "999")
        let missing = UnlinkedRollback(packageID: "formula:homebrew/core/zz", name: "zz", version: "1", removed: "2")
        store.settings.defaults.set(try JSONEncoder().encode([read, missing]), forKey: UnlinkedRollback.key)
        store.report?.inventoryComplete = false
        store.reportUnlinkedRollbacks()
        #expect(store.unlinkedRollbackLines == [read.line])
        let kept = try #require(store.settings.defaults.data(forKey: UnlinkedRollback.key))
        #expect(try JSONDecoder().decode([UnlinkedRollback].self, from: kept).map(\.name) == ["zz"])
        store.report?.inventoryComplete = true
        store.reportUnlinkedRollbacks()
        #expect(store.settings.defaults.data(forKey: UnlinkedRollback.key) == nil)
    }
}

extension V097StopNowSessionTests {
    @Test func aFormulaInstalledButNotLinkedIsNotDone() async {
        let p = formula("xz")
        let s = session([p], onStop: .hold(.installing, exit: 1),
                        check: { _ in ["formula:xz": InstalledNow(version: "1.1", linkedVersion: nil, kegOnly: false)] })
        await stopWhenRunning(s)
        #expect(await waitUntil { s.isFinished })
        #expect(s.items[0].state == .failed(1))
        #expect(s.stopOutcomeLines.contains { $0.contains("brew link xz") }, "\(s.stopOutcomeLines)")
        #expect(s.stopLeftProblems)
    }

    @Test func aKegOnlyFormulaNeedsNoLink() async {
        let p = formula("xz")
        let s = session([p], onStop: .hold(.installing, exit: 0),
                        check: { _ in ["formula:xz": InstalledNow(version: "1.1", linkedVersion: nil, kegOnly: true)] })
        await stopWhenRunning(s)
        #expect(await waitUntil { s.isFinished })
        #expect(s.items[0].state == .done)
    }
}

extension V097PasswordGroupTests {
    @Test func stopAfterCurrentDuringTheGroupStartsNoRetriesAndSaysSo() async {
        let calls = Calls(), started = Latch(), go = Latch()
        let s = session(calls: calls, brew: { args, out in
            guard args.count > 3 else { return 0 }
            started.release()
            await go.wait()
            out(Data("Error: Cask 'c' is not installed.\n".utf8))
            return 1
        }, found: { _ in nil })
        #expect(await waitUntil { started.isOpen })
        s.stopAfterCurrent()
        go.release()
        #expect(await waitUntil { s.isFinished })
        #expect(calls.brews.count == 2, "xz and the group")
        #expect(!s.log.lines.contains { $0.contains("running them one at a time") })
        #expect(s.items.dropFirst().allSatisfy { $0.state == .cancelled && s.stopOutcomeLine($0) != nil }, "\(s.items.map(\.state))")
    }
}

extension AutoUpdateEndTimeRunTests {
    /// brew upgraded xz along with the first package, then the end came.
    @Test func aDependencyUpgradedAlongTheWayIsNotListedAsSkipped() async throws {
        let clock = Clock(at(5))
        var deps = Demo.dependencies(.intelbrew, pace: 0, pinned: ["ruby"])
        let demo = deps.streamRunner
        deps.streamRunner = FakeStreamRunner(log: CallLog()) { args, out in
            let code = try await demo.stream("/usr/local/bin/brew", args, environment: [:], output: out)
            if args.first == "upgrade" {
                _ = try await demo.stream("/usr/local/bin/brew", args.dropLast() + ["homebrew/core/xz"], environment: [:], output: out)
                clock.now = at(6, 1)
            }
            return code
        }
        let store = AppStore(deps: deps, settings: testSettings())
        await store.start()
        store.autoUpdate.calendar = utc
        store.autoUpdate.settings.enabled = true
        store.autoUpdate.settings.hour = 3
        store.autoUpdate.settings.end = 6 * 60
        let run = try #require(await store.autoUpdate.run(store: store, notifier: nil, now: { clock.now }))
        #expect(run.note == "Stopped: the end time was reached")
        #expect(Set(run.upgraded.map(\.name)) == ["openssl@4", "xz"], "\(run.upgraded.map(\.name))")
        #expect(!run.skipped.contains { $0.name == "xz" } && run.failed.isEmpty)
        #expect(run.skipped.contains { $0.name == "sqlite" })
    }

    /// Runs from before the summary, in a log that can't be read at the first launch.
    @Test func anUnreadableLogDoesNotMakeOldRunsNews() throws {
        let dir = try tempDir()
        let url = dir.appendingPathComponent("auto-update-log.json")
        defer { try? FileManager.default.removeItem(at: dir) }
        try StatusReport.jsonEncoder().encode([AutoUpdateRun(startedAt: Date().addingTimeInterval(-86_400))]).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: url.path)
        let settings = AutoUpdateSettings(defaults: testSettings().defaults)
        _ = AutoUpdater(settings: settings, log: AutoUpdateLog(url: url))
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        let seen = try #require(settings.summarySeen)
        #expect(try #require(AutoUpdateLog(url: url).latest).startedAt < seen)
    }
}

extension CrashWatchNameTests {
    @Test func aCrashInTheSecondOfTheUpgradeCounts() {
        let app = UpgradedApp(id: "cask:x", name: "X", executable: "X", version: "2", upgradedAt: at(12).addingTimeInterval(0.7))
        #expect(CrashWatch.update([app], reports: ["X-2026-11-16-120000.ips"], now: at(13), timeZone: zone).first?.crashedAt == at(12))
    }
}

struct V0923CrashTests {
    /// Homebrew opens the new app again before it ends.
    @Test func theUpgradeCountsFromWhenTheNewAppWasInPlace() {
        let done = at(12), placed = done.addingTimeInterval(-20)
        #expect(CrashWatch.placedAt("/A.app", done: done) { $0 == "/A.app/Contents" ? placed : at(1) } == placed, "moved into the old app's folder")
        #expect(CrashWatch.placedAt("/A.app", done: done) { $0 == "/A.app" ? placed : at(1) } == placed)
        #expect(CrashWatch.placedAt("/A.app", done: done) { _ in at(1) } == done, "an old date says nothing")
        #expect(CrashWatch.placedAt("/A.app", done: done) { _ in done.addingTimeInterval(5) } == done)
        #expect(CrashWatch.placedAt("/A.app", done: done) { _ in nil } == done)
    }

    @Test func macOSKnowsWhenAnAppLanded() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let date = try #require(CrashWatch.addedToFolder(dir.path))
        #expect(abs(date.timeIntervalSinceNow) < 60)
    }
}

extension HalfRemovedTests {
    /// The tap renamed the app after its uninstall was cut off.
    @Test func aRenamedAppIsStillFound() throws {
        let d = try Disk()
        d.half()
        let half = try #require(d.find([(d.app as NSString).deletingLastPathComponent + "/New Name.app"]))
        #expect(half.apps.map(\.target) == [d.app])
    }
}

extension V097PasswordGroupTests {
    /// The screen locked while brew removed b's background service: brew goes
    /// on and exits 0.
    @Test(arguments: [true, false]) func aGroupMemberWithoutItsPasswordStepIsNotAPlainTick(lock: Bool) async throws {
        let calls = Calls()
        let s = session(calls: calls, focus: Self.risingFocus(reason: lock ? .screenLocked : nil), brew: { args, out in
            guard args.count > 3 else { return 0 }
            out(Data("==> Upgrading a\n==> Upgrading b\n==> Removing launchctl service com.b.agent\n==> Upgrading c\n".utf8))
            return 0
        }, found: { _ in ["cask:a": "2", "cask:b": "2", "cask:c": "2"] })
        #expect(await waitUntil { s.isFinished })
        #expect(s.items.allSatisfy { $0.state == .done })
        let lines = s.items.compactMap { s.sudoSkippedLine($0) }
        #expect(lines == ["b upgraded, but brew couldn't remove its background service (com.b.agent) because the \(lock ? "screen locked" : "password dialog was cancelled")."])
    }
}

@MainActor
struct V0923StoreTests {
    @Test func aStandardUsersPlanLeavesOutWhatNeedsAPassword() async throws {
        // A cask with a background service to remove.
        var json = try #require(try JSONSerialization.jsonObject(with: demoIntelInfo()) as? [String: Any])
        json["casks"] = [["token": "x", "version": "2.0", "installed": "1.0", "outdated": true,
                          "artifacts": [["uninstall": [["launchctl": "com.x.agent"]]]]] as [String: Any]]
        let info = try JSONSerialization.data(withJSONObject: json)
        let client = makeClient(FakeInfoRunner(log: CallLog(), info: info))
        var deps = AppStore.Dependencies(makeClient: { client }, streamRunner: FakeStreamRunner(log: CallLog()) { _, _ in 0 },
                                         cache: nil, logURL: nil)
        let canned = AccountRunabilityStoreTests().result(user: .standard, prefix: .writable, path: "/Users/pat/homebrew")
        deps.accountRunability = AccountRunabilityStoreTests().probe(canned)
        let store = AppStore(deps: deps, settings: testSettings())
        await store.start()
        try #require(store.sudoOperationsBlocked)
        let needs = store.packages.filter { $0.upgradeAvailable && AdminPassword.required($0) }
        try #require(!needs.isEmpty, "control: the demo has a cask that needs the password")
        let others = store.packages.filter { $0.upgradeAvailable && !AdminPassword.required($0) && $0.isManualUpgradeTarget }
        try #require(!others.isEmpty)
        await store.requestUpgradeInActivity(needs + others, forceConfirmation: true)
        let plan = try #require(store.upgradePlan)
        #expect(!plan.rows.contains { AdminPassword.required($0.package) }, "\(plan.rows.map(\.package.name))")
        #expect(store.busyNotice != nil)
    }

    /// Intelbrew turned on in Terminal after the list was read.
    @Test func aRunWaitsForAFreshReadWhenThePackageSourceChanged() async throws {
        struct Origin: CommandRunning {
            var inner: FakeInfoRunner
            var intelbrew: Switch
            func run(_ executable: String, _ arguments: [String], environment: [String: String]) async throws -> ProcessResult {
                if !executable.hasSuffix("brew"), arguments.suffix(3) == ["config", "--get", "remote.origin.url"] {
                    let url = intelbrew.isOn ? "https://github.com/d4rkwyng/intelbrew-core" : "https://github.com/Homebrew/homebrew-core"
                    return ProcessResult(exitCode: 0, stdout: Data((url + "\n").utf8), stderr: Data())
                }
                return try await inner.run(executable, arguments, environment: environment)
            }
        }
        let intelbrew = Switch(), log = CallLog()
        let tap = intelInstall.coreTapPath + "/.git"
        let client = BrewClient(installation: intelInstall, platform: intelPlatform,
                                runner: Origin(inner: FakeInfoRunner(log: log, info: demoIntelInfo()), intelbrew: intelbrew),
                                sources: EnvironmentSources(process: ["HOME": "/Users/test", "USER": "test"]), fileExists: { $0 == tap })
        let store = AppStore(deps: AppStore.Dependencies(makeClient: { client }, streamRunner: FakeStreamRunner(log: log) { _, _ in 0 },
                                                         cache: nil, logURL: nil), settings: testSettings())
        await store.start()
        try #require(store.report?.intelbrew.detected == false)
        let p = try #require(store.packages.first { $0.upgradeAvailable })
        intelbrew.set(true)
        await store.startSession(.upgrade, packages: [p])
        #expect(store.upgrade == nil)
        #expect(await waitUntil { store.report?.intelbrew.detected == true && store.refreshTask == nil && !store.isRefreshing })
        await store.startSession(.upgrade, packages: [p])
        #expect(store.upgrade != nil)
    }

    /// Start clicked while the list was still being read.
    @Test func anOldServicesReadDoesNotReplaceTheOneAfterAnAction() async throws {
        final class Slow: CommandRunning, @unchecked Sendable {
            let first = Latch(), go = Latch(), reads = OSAllocatedUnfairLock(initialState: 0), hold = Switch()
            func run(_ executable: String, _ arguments: [String], environment: [String: String]) async throws -> ProcessResult {
                guard executable.hasSuffix("brew") else { return ProcessResult(exitCode: 128, stdout: Data(), stderr: Data()) }
                guard arguments == BrewServices.listArguments else {
                    return ProcessResult(exitCode: 0, stdout: arguments.first == "services" ? Data("[]".utf8) : demoIntelInfo(), stderr: Data())
                }
                let row = { (s: String) in Data(#"[{"name":"php","status":"\#(s)","user":"test","file":"/x.plist","exit_code":null}]"#.utf8) }
                guard hold.isOn else { return ProcessResult(exitCode: 0, stdout: row("none"), stderr: Data()) }
                if reads.withLock({ $0 += 1; return $0 }) == 1 {
                    first.release()
                    await go.wait()
                    return ProcessResult(exitCode: 0, stdout: row("none"), stderr: Data())
                }
                return ProcessResult(exitCode: 0, stdout: row("started"), stderr: Data())
            }
        }
        let runner = Slow()
        let client = makeClient(runner)
        let store = AppStore(deps: AppStore.Dependencies(makeClient: { client }, streamRunner: FakeStreamRunner(log: CallLog()) { _, _ in 0 },
                                                         cache: nil, logURL: nil), settings: testSettings())
        await store.start()
        let services = try #require(store.openServices())
        await services.load()
        let php = try #require(services.services.first)
        runner.hold.set(true)
        let old = Task { await services.load() }
        #expect(await waitUntil { runner.first.isOpen })
        await services.perform(.start, on: php, store: store)
        #expect(services.services.first?.status == .started)
        runner.go.release()
        await old.value
        #expect(services.services.first?.status == .started, "the old read replaced it")
        #expect(services.phase == .ready)
    }

    /// Why a dependency is there isn't known: it isn't offered for removal.
    @Test func aDependencyWithoutARecordedReasonIsKept() async throws {
        var client = makeClient(FakeInfoRunner(log: CallLog(), info: demoIntelInfo()))
        func store(_ c: BrewClient) async -> AppStore {
            let s = AppStore(deps: AppStore.Dependencies(makeClient: { c }, streamRunner: FakeStreamRunner(log: CallLog()) { _, _ in 0 },
                                                         cache: nil, logURL: nil), settings: testSettings())
            await s.start()
            return s
        }
        let before = await store(client)
        let p = try #require(before.packages.first { !before.uninstallOrphans(of: $0).isEmpty })
        client.kegLacksIntent = { _ in true }
        #expect(await store(client).uninstallOrphans(of: p).isEmpty)
        client.kegLacksIntent = { _ in false }
        #expect(await store(client).uninstallOrphans(of: p) == before.uninstallOrphans(of: p))
    }
}

extension FirstRunTests {
    /// Tankard opened for the first time in the middle of Homebrew's setup.
    @Test func openedDuringTheSetupItWaits() async {
        let mac = Mac()
        mac.found = true
        mac.busy = true
        let (store, log) = rig(mac)
        await store.start()
        #expect(store.homebrewState == .installing)
        #expect(!log.calls.contains { $0.first == "info" })
        mac.ruby = true
        mac.busy = false
        mac.now = mac.now.addingTimeInterval(AppStore.installerQuiet + 1)
        await store.lookForHomebrew()
        #expect(store.homebrewState == .ready)
    }
}
