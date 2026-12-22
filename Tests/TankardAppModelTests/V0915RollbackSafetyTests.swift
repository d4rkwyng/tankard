import Foundation
import os
import Testing
import TankardCore
@testable import TankardAppModel

// 0.9.15 rollback safety: identity keg check, stale
// confirmation, failed reinstall barrier,
// Stop After Current finishing a begun chain, demo identities.

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

private func at(_ name: String, _ version: String, kegs: [String]? = nil) -> Package {
    var p = pkg(name, outdated: false)
    p.installedVersion = version
    p.installedVersions = kegs ?? [version]
    return p
}

private func safetyTempDir(_ tag: String = "keg") -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("tankard-\(tag)-\(UUID().uuidString)", isDirectory: true)
}

private func makeKeg(_ dir: URL, name: String, version: String, file: String = "INSTALL_RECEIPT.json") throws -> URL {
    let keg = dir.appendingPathComponent(name).appendingPathComponent(version)
    try FileManager.default.createDirectory(at: keg, withIntermediateDirectories: true)
    try Data("{}".utf8).write(to: keg.appendingPathComponent(file))
    return keg
}

@MainActor
struct KegFilesIdentityTests {
    @Test func realNonEmptyDirectoryHasAnIdentity() throws {
        let dir = safetyTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let keg = try makeKeg(dir, name: "xz", version: "5.8.2")
        let id = try #require(KegFiles.kegIdentity(keg.path))
        #expect(KegFiles.followedIdentity(keg.path) == id)
        #expect(KegFiles.kegIdentity(keg.path) == id)
    }

    @Test func emptyDirectoryIsNotAKeg() throws {
        let dir = safetyTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        #expect(KegFiles.kegIdentity(dir.path) == nil)
        #expect(KegFiles.followedIdentity(dir.path) != nil)
    }

    @Test func aFileIsNotAKeg() throws {
        let dir = safetyTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("not-a-keg")
        try Data("x".utf8).write(to: file)
        #expect(KegFiles.kegIdentity(file.path) == nil)
        #expect(KegFiles.followedIdentity(file.path) == nil)
    }

    @Test func aSymlinkIsNotAKegButFollowedIdentityResolvesIt() throws {
        let dir = safetyTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let keg = try makeKeg(dir, name: "xz", version: "5.8.2")
        let link = dir.appendingPathComponent("xz-link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: keg)
        #expect(KegFiles.kegIdentity(link.path) == nil)
        #expect(KegFiles.followedIdentity(link.path) == KegFiles.kegIdentity(keg.path))
    }

    @Test func aSymlinkedCellarOrPrefixStillIdentifiesTheRealKeg() throws {
        let real = safetyTempDir("cellar")
        let prefix = safetyTempDir("prefix")
        defer { try? FileManager.default.removeItem(at: real); try? FileManager.default.removeItem(at: prefix) }
        let keg = try makeKeg(real, name: "xz", version: "5.8.2")
        try FileManager.default.createDirectory(at: prefix, withIntermediateDirectories: true)
        let cellarLink = prefix.appendingPathComponent("Cellar")
        try FileManager.default.createSymbolicLink(at: cellarLink, withDestinationURL: real)
        let through = cellarLink.appendingPathComponent("xz").appendingPathComponent("5.8.2")
        #expect(KegFiles.kegIdentity(through.path) == KegFiles.kegIdentity(keg.path))
        let opt = prefix.appendingPathComponent("opt")
        try FileManager.default.createDirectory(at: opt, withIntermediateDirectories: true)
        let optLink = opt.appendingPathComponent("xz")
        try FileManager.default.createSymbolicLink(at: optLink, withDestinationURL: keg)
        #expect(KegFiles.followedIdentity(optLink.path) == KegFiles.kegIdentity(keg.path))
    }

    @Test func missingPathHasNoIdentity() {
        let missing = "/tmp/tankard-missing-\(UUID().uuidString)/xz/5.8.2"
        #expect(KegFiles.kegIdentity(missing) == nil)
        #expect(KegFiles.followedIdentity(missing) == nil)
    }

    @Test func kegVersionsListsRealKegsAndIgnoresEmptyFolders() throws {
        let dir = safetyTempDir("rack")
        defer { try? FileManager.default.removeItem(at: dir) }
        _ = try makeKeg(dir, name: "xz", version: "5.8.2")
        _ = try makeKeg(dir, name: "xz", version: "5.8.3")
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("xz").appendingPathComponent("empty"),
                                                withIntermediateDirectories: true)
        #expect(KegFiles.kegVersions(cellar: dir.path, name: "xz") == ["5.8.2", "5.8.3"])
        #expect(KegFiles.kegVersions(cellar: dir.path, name: "missing") == [])
    }
}

@MainActor
struct KegCheckFailClosedTests {
    func client(kegs: Set<String>, linked: String?, identities: Bool = true) -> BrewClient {
        var c = BrewClient(installation: intelInstall, platform: intelPlatform,
                           runner: FakeInfoRunner(log: CallLog(), info: demoIntelInfo()),
                           sources: EnvironmentSources(process: ["HOME": "/Users/test", "USER": "test"]),
                           fileExists: { kegs.contains($0) })
        if identities {
            c.kegIdentity = { kegs.contains($0) ? Demo.demoIdentity($0) : nil }
            c.followedIdentity = { path in
                guard path == "/usr/local/opt/xz", let linked, kegs.contains(linked) else { return nil }
                return Demo.demoIdentity(linked)
            }
            c.listKegs = { name in
                kegs.compactMap { path in
                    let prefix = "/usr/local/Cellar/\(name)/"
                    guard path.hasPrefix(prefix) else { return nil }
                    let rest = String(path.dropFirst(prefix.count))
                    return rest.contains("/") ? nil : rest
                }.sorted()
            }
        }
        return c
    }

    func step(keg: RestoreStep.Keg? = RestoreStep.Keg(name: "xz", version: "5.8.2"),
              removing: String? = "5.8.3") -> RestoreStep {
        RestoreStep(kind: .rollbackUninstall, package: "formula:homebrew/core/xz",
                    arguments: ["uninstall", "--formula", "homebrew/core/xz"],
                    environment: ["HOMEBREW_NO_AUTOREMOVE": "1"], keg: keg, removing: removing)
    }

    let kept = "/usr/local/Cellar/xz/5.8.2"
    let going = "/usr/local/Cellar/xz/5.8.3"

    @Test func missingKegOnTheStepRefuses() throws {
        let check = try #require(AppStore.kegCheck(step(keg: nil), client: client(kegs: [kept, going], linked: going)))
        let message = try #require(check())
        #expect(message.contains("does not say which version to keep"))
        #expect(message.contains("stays installed as it is"))
    }

    @Test func nilIdentityClosuresRefuse() throws {
        let check = try #require(AppStore.kegCheck(step(), client: client(kegs: [kept, going], linked: going, identities: false)))
        let message = try #require(check())
        #expect(message.contains("Can't read the Cellar"))
    }

    @Test func missingKeptKegRefuses() throws {
        let check = try #require(AppStore.kegCheck(step(), client: client(kegs: [going], linked: going)))
        let message = try #require(check())
        #expect(message.contains("5.8.2 is no longer in the Cellar"))
        #expect(message.contains("gone or is not a keg folder"))
    }

    @Test func missingRemovingVersionRefuses() throws {
        let check = try #require(AppStore.kegCheck(step(removing: nil), client: client(kegs: [kept, going], linked: going)))
        let message = try #require(check())
        #expect(message.contains("does not say which xz version the uninstall removes"))
    }

    @Test func missingRemovingKegRefuses() throws {
        let check = try #require(AppStore.kegCheck(step(), client: client(kegs: [kept], linked: going)))
        let message = try #require(check())
        #expect(message.contains("5.8.3 is no longer in the Cellar"))
        #expect(message.contains("only version left"))
    }

    @Test func removingSameAsKeptRefuses() throws {
        var c = client(kegs: [kept], linked: kept)
        c.kegIdentity = { _ in Demo.demoIdentity(self.kept) }
        let check = try #require(AppStore.kegCheck(step(removing: "5.8.2"), client: c))
        let message = try #require(check())
        #expect(message.contains("only version left"))
    }

    @Test func unreadableOptLinkRefuses() throws {
        let check = try #require(AppStore.kegCheck(step(), client: client(kegs: [kept, going], linked: nil)))
        let message = try #require(check())
        #expect(message.contains("Can't read where /usr/local/opt/xz points"))
    }

    @Test func optLinkPointingAtKeptKegRefuses() throws {
        let check = try #require(AppStore.kegCheck(step(), client: client(kegs: [kept, going], linked: kept)))
        let message = try #require(check())
        #expect(message.contains("the version being restored"))
    }

    @Test func optLinkPointingAtAnotherFolderRefuses() throws {
        let other = "/usr/local/Cellar/xz/5.8.1"
        let check = try #require(AppStore.kegCheck(step(), client: client(kegs: [kept, going, other], linked: other)))
        let message = try #require(check())
        #expect(message.contains("a folder the plan did not show"))
    }

    @Test func matchingIdentitiesAllowTheUninstall() throws {
        let check = try #require(AppStore.kegCheck(step(), client: client(kegs: [kept, going], linked: going)))
        #expect(check() == nil)
    }

    @Test func onlyTheTargetKegLeftRefuses() throws {
        let check = try #require(AppStore.kegCheck(step(), client: client(kegs: [kept], linked: kept)))
        let message = try #require(check())
        #expect(message.contains("only version left") || message.contains("the version being restored"))
        #expect(message.contains("stays installed as it is"))
    }

    @Test func unlistedNewerKegRefuses() throws {
        let newer = "/usr/local/Cellar/xz/5.8.4"
        let check = try #require(AppStore.kegCheck(step(), client: client(kegs: [kept, going, newer], linked: going)))
        let message = try #require(check())
        #expect(message.contains("5.8.4"))
        #expect(message.contains("would not restore"))
        #expect(message.contains("stays installed as it is"))
    }

    @Test func unreadableCellarListingRefuses() throws {
        var c = client(kegs: [kept, going], linked: going)
        c.listKegs = { _ in nil }
        let check = try #require(AppStore.kegCheck(step(), client: c))
        let message = try #require(check())
        #expect(message.contains("Can't list the kegs"))
    }

    @Test func lockWaitRecheckRefusesWhenTheKeptKegDisappears() async throws {
        let kegs = KegSet()
        kegs.insert(kept)
        kegs.insert(going)
        let linked = LinkedVersions()
        linked.set("xz", "5.8.3")
        var client = BrewClient(installation: intelInstall, platform: intelPlatform,
                                runner: FakeInfoRunner(log: CallLog(), info: demoIntelInfo()),
                                sources: EnvironmentSources(process: ["HOME": "/Users/test", "USER": "test",
                                                                      "HOMEBREW_CORE_GIT_REMOTE": Intelbrew.coreRemote]),
                                fileExists: { kegs.contains($0) })
        wireRollbackIdentities(&client, exists: { kegs.contains($0) }, linkedVersion: { linked.version(of: $0) },
                               versions: { name in
                                   let listed = kegs.versions(of: name)
                                   return listed.isEmpty ? nil : listed
                               })
        let ready = client
        let log = CallLog()
        let runs = OSAllocatedUnfairLock(initialState: 0)
        let runner = FakeStreamRunner(log: log) { args, out in
            guard args.first == "uninstall" else { return 0 }
            if runs.withLock({ $0 += 1; return $0 }) == 1 {
                out(Data("Error: A `brew upgrade` process has already locked /usr/local/Cellar/xz.\n".utf8))
                return 1
            }
            return 0
        }
        let looks = OSAllocatedUnfairLock(initialState: 0)
        let wait = BrewLockWait(interval: .milliseconds(10), limit: .seconds(5), maxAttempts: 5, holders: { _ in
            let n = looks.withLock { $0 += 1; return $0 }
            if n == 1 { kegs.remove(kept); return ["4242 brew"] }
            return []
        })
        var deps = AppStore.Dependencies(makeClient: { ready }, streamRunner: runner, cache: nil, logURL: nil)
        deps.lockWait = wait
        let store = AppStore(deps: deps, settings: testSettings())
        await store.start()
        store.restorePoints.pendingPlan = RestorePlan(steps: [
            step(),
            RestoreStep(kind: .rollbackLink, package: "formula:homebrew/core/xz",
                        arguments: ["link", "--formula", "homebrew/core/xz"], environment: [:]),
        ])
        store.confirmRestore()
        let session = try #require(store.upgrade)
        #expect(await waitUntil { session.isFinished })
        #expect(session.items.first?.state == .failed(-1))
        #expect(session.items.last?.state == .cancelled)
        #expect(runs.withLock { $0 } == 1)
        let text = session.log.lines.joined(separator: "\n")
        #expect(text.contains("5.8.2 is no longer in the Cellar"))
    }

    @Test func lockWaitRetryRefusesWhenOnlyTheTargetKegRemains() async throws {
        let going = self.going
        try await lockWaitCellarChange(during: { kegs, linked in
            kegs.remove(going)
            linked.set("xz", "5.8.2")
        }, expect: "only version left")
    }

    @Test func lockWaitRetryRefusesWhenOptPointsAtTheTarget() async throws {
        try await lockWaitCellarChange(during: { _, linked in
            linked.set("xz", "5.8.2")
        }, expect: "the version being restored")
    }

    @Test func lockWaitRetryRefusesWhenANewerKegAppears() async throws {
        try await lockWaitCellarChange(during: { kegs, _ in
            kegs.insert("/usr/local/Cellar/xz/5.8.4")
        }, expect: "5.8.4")
    }

    /// First uninstall hits brew's lock; `during` changes the Cellar while
    /// the step waits; the retry must not start brew uninstall again.
    func lockWaitCellarChange(during: @escaping @Sendable (KegSet, LinkedVersions) -> Void,
                              expect: String) async throws {
        let kegs = KegSet()
        kegs.insert(kept)
        kegs.insert(going)
        let linked = LinkedVersions()
        linked.set("xz", "5.8.3")
        var client = BrewClient(installation: intelInstall, platform: intelPlatform,
                                runner: FakeInfoRunner(log: CallLog(), info: demoIntelInfo()),
                                sources: EnvironmentSources(process: ["HOME": "/Users/test", "USER": "test",
                                                                      "HOMEBREW_CORE_GIT_REMOTE": Intelbrew.coreRemote]),
                                fileExists: { kegs.contains($0) })
        wireRollbackIdentities(&client, exists: { kegs.contains($0) }, linkedVersion: { linked.version(of: $0) },
                               versions: { name in
                                   let listed = kegs.versions(of: name)
                                   return listed.isEmpty ? nil : listed
                               })
        let ready = client
        let log = CallLog()
        let runs = OSAllocatedUnfairLock(initialState: 0)
        let runner = FakeStreamRunner(log: log) { args, out in
            guard args.first == "uninstall" else { return 0 }
            if runs.withLock({ $0 += 1; return $0 }) == 1 {
                out(Data("Error: A `brew upgrade` process has already locked /usr/local/Cellar/xz.\n".utf8))
                return 1
            }
            return 0
        }
        let looks = OSAllocatedUnfairLock(initialState: 0)
        let wait = BrewLockWait(interval: .milliseconds(10), limit: .seconds(5), maxAttempts: 5, holders: { _ in
            let n = looks.withLock { $0 += 1; return $0 }
            if n == 1 { during(kegs, linked); return ["4242 brew"] }
            return []
        })
        var deps = AppStore.Dependencies(makeClient: { ready }, streamRunner: runner, cache: nil, logURL: nil)
        deps.lockWait = wait
        let store = AppStore(deps: deps, settings: testSettings())
        await store.start()
        store.restorePoints.pendingPlan = RestorePlan(steps: [
            step(),
            RestoreStep(kind: .rollbackLink, package: "formula:homebrew/core/xz",
                        arguments: ["link", "--formula", "homebrew/core/xz"], environment: [:]),
        ])
        store.confirmRestore()
        let session = try #require(store.upgrade)
        #expect(await waitUntil { session.isFinished })
        #expect(session.items.first?.state == .failed(-1))
        #expect(session.items.last?.state == .cancelled)
        #expect(runs.withLock { $0 } == 1)
        #expect(log.calls.filter { $0.first == "uninstall" }.count == 1)
        let text = session.log.lines.joined(separator: "\n")
        #expect(text.contains(expect), "retry log: \(text)")
    }
}

/// Confirm-time live Cellar: a stale package list must not uninstall the
/// restore target or the last remaining keg.
@MainActor
struct LiveCellarRollbackConfirmTests {
    func xzStore(kegs: KegSet, linked: LinkedVersions, runner: FakeStreamRunner) async throws -> (AppStore, RestorePoint) {
        let log = CallLog()
        var client = BrewClient(installation: intelInstall, platform: intelPlatform,
                                runner: FakeInfoRunner(log: log, info: demoIntelInfo()),
                                sources: EnvironmentSources(process: ["HOME": "/Users/test", "USER": "test",
                                                                      "HOMEBREW_CORE_GIT_REMOTE": Intelbrew.coreRemote]),
                                fileExists: { kegs.contains($0) })
        wireRollbackIdentities(&client, exists: { kegs.contains($0) }, linkedVersion: { linked.version(of: $0) },
                               versions: { name in
                                   let listed = kegs.versions(of: name)
                                   return listed.isEmpty ? nil : listed
                               })
        let ready = client
        let store = AppStore(deps: AppStore.Dependencies(makeClient: { ready }, streamRunner: runner, cache: nil, logURL: nil))
        await store.start()
        var report = try #require(store.report)
        let i = try #require(report.packages.firstIndex { $0.name == "xz" })
        let current = report.packages[i].installedVersion
        let older = Demo.olderVersion(current)
        report.packages[i].installedVersions = [older, current]
        store.report = report
        kegs.insert("/usr/local/Cellar/xz/\(older)")
        kegs.insert("/usr/local/Cellar/xz/\(current)")
        linked.set("xz", current)
        var point = RestorePoint.capture(report.packages, at: t0, reason: .upgrade)
        let p = try #require(point.packages.firstIndex { $0.name == "xz" })
        point.packages[p].version = older
        store.restorePoints.seed([point])
        store.restorePoints.selection = point.id
        return (store, point)
    }

    @Test func staleConfirmationWhenOnlyTheTargetKegRemainsDoesNotUninstall() async throws {
        let kegs = KegSet()
        let linked = LinkedVersions()
        let log = CallLog()
        let runner = FakeStreamRunner(log: log) { _, _ in 0 }
        let (store, point) = try await xzStore(kegs: kegs, linked: linked, runner: runner)
        store.requestRestore(point, pinAfter: false)
        let shown = try #require(store.restorePoints.pendingPlan)
        #expect(shown.steps.contains { $0.kind == .rollbackUninstall })
        let xz = try #require(store.packages.first { $0.name == "xz" })
        kegs.remove("/usr/local/Cellar/xz/\(xz.installedVersion)")
        linked.set("xz", Demo.olderVersion(xz.installedVersion))
        store.confirmRestore()
        #expect(log.calls.filter { $0.first == "uninstall" }.isEmpty)
        if store.upgrade != nil {
            #expect(await waitUntil { store.upgrade?.isFinished == true })
            #expect(log.calls.filter { $0.first == "uninstall" }.isEmpty)
        } else {
            #expect(store.restorePoints.pendingPlan != nil)
        }
    }

    @Test func optPointingAtTheTargetDoesNotUninstall() async throws {
        let kegs = KegSet()
        let linked = LinkedVersions()
        let log = CallLog()
        let runner = FakeStreamRunner(log: log) { _, _ in 0 }
        let (store, point) = try await xzStore(kegs: kegs, linked: linked, runner: runner)
        store.requestRestore(point, pinAfter: false)
        #expect(store.restorePoints.pendingPlan?.steps.contains { $0.kind == .rollbackUninstall } == true)
        let xz = try #require(store.packages.first { $0.name == "xz" })
        linked.set("xz", Demo.olderVersion(xz.installedVersion))
        store.confirmRestore()
        if store.upgrade != nil {
            #expect(await waitUntil { store.upgrade?.isFinished == true })
        }
        #expect(log.calls.filter { $0.first == "uninstall" }.isEmpty)
    }

    @Test func unlistedNewerKegAfterRefreshDoesNotUninstall() async throws {
        let kegs = KegSet()
        let linked = LinkedVersions()
        let log = CallLog()
        let runner = FakeStreamRunner(log: log) { _, _ in 0 }
        let (store, point) = try await xzStore(kegs: kegs, linked: linked, runner: runner)
        store.requestRestore(point, pinAfter: false)
        #expect(store.restorePoints.pendingPlan?.steps.contains { $0.kind == .rollbackUninstall } == true)
        kegs.insert("/usr/local/Cellar/xz/9.9.9")
        store.confirmRestore()
        if store.upgrade != nil {
            #expect(await waitUntil { store.upgrade?.isFinished == true })
        }
        #expect(log.calls.filter { $0.first == "uninstall" }.isEmpty)
    }
}

@MainActor
struct RestorePlanRemovalNoticeTests {
    @Test func removalLinesNameTheVersionThatGoesAndTheOneThatStays() {
        let xz = at("xz", "5.8.3", kegs: ["5.8.2", "5.8.3"])
        let point = RestorePoint.capture([at("xz", "5.8.2")], at: t0, reason: .upgrade)
        let plan = RestorePlan.make(RestoreDiff.between(point, [xz]), installed: [xz], pinAfter: false)
        #expect(plan.removalLines == ["xz 5.8.3 will be uninstalled; 5.8.2 stays."])
    }

    @Test func recheckNoticeWhenTheVersionToUninstallChanged() {
        let xz = at("xz", "5.8.3", kegs: ["5.8.2", "5.8.3"])
        let point = RestorePoint.capture([at("xz", "5.8.2")], at: t0, reason: .upgrade)
        var plan = RestorePlan.make(RestoreDiff.between(point, [xz]), installed: [xz], pinAfter: false)
        plan.source = RestorePlan.Source(point: point, pinAfter: false, keepPrevious: false)
        let bumped = at("xz", "5.8.3_1", kegs: ["5.8.2", "5.8.3_1"])
        let again = plan.rechecked(installed: [bumped]) { _ in true }
        #expect(again.steps.first { $0.kind == .rollbackUninstall }?.removing == "5.8.3_1")
        #expect(again.notice?.contains("the version to uninstall is now 5.8.3_1, it was 5.8.3") == true)
        #expect(again.notice?.contains("Nothing has run yet. Check the commands and click Restore again.") == true)
    }
}

@MainActor
struct StaleRestoreConfirmationTests {
    func store() async throws -> (AppStore, RestorePoint, RestorePoint) {
        var deps = Demo.dependencies(.intelbrew, pace: 0)
        deps.streamRunner = FakeStreamRunner(log: CallLog()) { _, _ in 0 }
        let store = AppStore(deps: deps, settings: testSettings())
        await store.start()
        Demo.seedRestorePoints(store, now: t0)
        let a = store.restorePoints.points[0]
        let b = store.restorePoints.points[1]
        store.restorePoints.selection = a.id
        store.requestRestore(a, pinAfter: false)
        #expect(store.restorePoints.pendingPlan != nil)
        return (store, a, b)
    }

    @Test func explicitSelectionChangeKeepsThePinnedConfirmation() async throws {
        let (store, a, b) = try await store()
        store.restorePoints.selection = b.id
        #expect(store.restorePoints.pendingPlan?.source?.point.id == a.id)
        #expect(store.restorePoints.selection == a.id)
    }

    @Test func implicitSelectionChangeKeepsThePinnedConfirmation() async throws {
        let (store, a, _) = try await store()
        store.restorePoints.selection = nil
        store.requestRestore(a, pinAfter: false)
        #expect(store.restorePoints.pendingPlan != nil)
        let newer = RestorePoint.capture(store.packages, at: t0.addingTimeInterval(10), reason: .manual)
        store.restorePoints.seed([newer] + store.restorePoints.points)
        #expect(store.restorePoints.pendingPlan?.source?.point.id == a.id)
        #expect(store.restorePoints.selection == a.id)
        #expect(store.restorePoints.selected?.id == a.id)
    }

    @Test func saveNowKeepsAConfirmationPinnedToTheInitiatingPoint() async throws {
        var deps = Demo.dependencies(.intelbrew, pace: 0)
        deps.restorePointsURL = safetyTempDir("rp")
        defer { try? FileManager.default.removeItem(at: deps.restorePointsURL!) }
        let store = AppStore(deps: deps, settings: testSettings())
        await store.start()
        Demo.seedRestorePoints(store, now: t0)
        for point in store.restorePoints.points { store.restorePoints.save(point) }
        store.restorePoints.selection = nil
        let first = try #require(store.restorePoints.selected)
        store.requestRestore(first, pinAfter: false)
        #expect(store.restorePoints.pendingPlan != nil)
        store.saveRestorePoint(.manual)
        #expect(store.restorePoints.points.contains { $0.id == first.id })
        #expect(store.restorePoints.pendingPlan?.source?.point.id == first.id)
        #expect(store.restorePoints.selection == first.id)
    }

    @Test func deleteOfTheSelectedPointClosesTheConfirmation() async throws {
        let (store, a, _) = try await store()
        store.restorePoints.delete(a.id)
        #expect(store.restorePoints.pendingPlan == nil)
    }

    @Test func pruneOfTheSelectedPointClosesTheConfirmation() async throws {
        let dir = safetyTempDir("rp")
        defer { try? FileManager.default.removeItem(at: dir) }
        var deps = Demo.dependencies(.intelbrew, pace: 0)
        deps.restorePointsURL = dir
        let store = AppStore(deps: deps, settings: testSettings())
        await store.start()
        var oldest: RestorePoint?
        let past = Date().addingTimeInterval(-10_000)
        for i in 0..<RestorePointStore.maxPoints {
            let saved = store.restorePoints.save(RestorePoint.capture(store.packages, at: past.addingTimeInterval(Double(i)),
                                                                      reason: .manual))
            if oldest == nil { oldest = saved }
        }
        let victim = try #require(oldest)
        store.restorePoints.selection = victim.id
        store.requestRestore(victim, pinAfter: false)
        #expect(store.restorePoints.pendingPlan != nil)
        store.saveRestorePoint(.manual)
        #expect(!store.restorePoints.points.contains { $0.id == victim.id })
        #expect(store.restorePoints.pendingPlan == nil)
    }

    @Test func diskReloadThatDropsTheSourcePointClosesTheConfirmation() async throws {
        let dir = safetyTempDir("rp")
        defer { try? FileManager.default.removeItem(at: dir) }
        let settings = RollbackSettings(defaults: freshDefaults())
        let disk = RestorePointStore(directory: dir, settings: settings)
        let a = disk.save(RestorePoint.capture([at("xz", "5.8.2")], at: t0, reason: .upgrade))
        let b = disk.save(RestorePoint.capture([at("xz", "5.8.3")], at: t0.addingTimeInterval(1), reason: .manual))
        disk.selection = a.id
        var plan = RestorePlan()
        plan.source = RestorePlan.Source(point: a, pinAfter: false, keepPrevious: false)
        disk.pendingPlan = plan
        disk.delete(a.id)
        #expect(disk.pendingPlan == nil)
        #expect(disk.points.map(\.id) == [b.id])
        let reloaded = RestorePointStore(directory: dir, settings: settings)
        #expect(reloaded.points.map(\.id) == [b.id])
    }

    @Test func confirmRestoreRunsThePinnedPlanAfterASelectionChange() async throws {
        let (store, a, b) = try await store()
        var plan = try #require(store.restorePoints.pendingPlan)
        plan.source = RestorePlan.Source(point: a, pinAfter: false, keepPrevious: false)
        store.restorePoints.selection = b.id
        store.restorePoints.pendingPlan = plan
        #expect(store.restorePoints.selection == a.id)
        store.confirmRestore()
        #expect(store.restorePoints.pendingPlan == nil)
        #expect(store.upgrade?.action == .restore)
        #expect(store.restorePoints.pendingPlan?.source?.point.id != b.id)
    }
}

@MainActor
struct FailedReinstallCancelsRollbacksTests {
    @Test func aFailedReinstallCancelsLaterRollbacksAndSetsTheSubtitle() async throws {
        let log = CallLog()
        var client = makeClient(FakeInfoRunner(log: log, info: demoIntelInfo()))
        client.fileExists = { $0.contains("/Cellar/xz/") }
        wireRollbackIdentities(&client, exists: { $0.contains("/Cellar/xz/") }, linkedVersion: { $0 == "xz" ? "5.8.3" : nil },
                               versions: { $0 == "xz" ? ["5.8.2", "5.8.3"] : nil })
        let ready = client
        let runner = FakeStreamRunner(log: log) { args, out in
            if args.first == "install" {
                out(Data("Error: wget failed\n".utf8))
                return 1
            }
            return 0
        }
        let store = AppStore(deps: AppStore.Dependencies(makeClient: { ready }, streamRunner: runner, cache: nil, logURL: nil))
        await store.start()
        store.restorePoints.pendingPlan = RestorePlan(steps: [
            RestoreStep(kind: .reinstall, package: "formula:homebrew/core/wget",
                        arguments: ["install", "--formula", "homebrew/core/wget"], environment: [:]),
            RestoreStep(kind: .rollbackUninstall, package: "formula:homebrew/core/xz",
                        arguments: ["uninstall", "--formula", "homebrew/core/xz"],
                        environment: ["HOMEBREW_NO_AUTOREMOVE": "1"],
                        keg: RestoreStep.Keg(name: "xz", version: "5.8.2"), removing: "5.8.3"),
            RestoreStep(kind: .rollbackLink, package: "formula:homebrew/core/xz",
                        arguments: ["link", "--formula", "homebrew/core/xz"], environment: [:]),
        ])
        store.confirmRestore()
        let session = try #require(store.upgrade)
        #expect(await waitUntil { session.isFinished })
        #expect(session.items.map(\.state) == [.failed(1), .cancelled, .cancelled])
        #expect(log.calls.filter { $0.first == "uninstall" }.isEmpty)
        let blocked = try #require(session.blockedRestoreSteps)
        #expect(!blocked.failed.isEmpty)
        #expect(blocked.steps.count == 2)
        #expect(session.subtitle.contains("could not be put back"))
        #expect(session.subtitle.contains("Restore again from Restore Points to retry."))
        #expect(session.log.lines.joined().contains("Skipped the rollback steps: a package could not be put back first"))
    }
}

@MainActor
struct StopAfterCurrentSparesBegunRollbackTests {
    @Test func cancelIfWaitingSparesABegunChainAndCancelsUnstartedOnes() async throws {
        let first = Latch()
        let log = CallLog()
        let queue = CommandQueue(runner: FakeStreamRunner(log: log) { args, _ in
            if args.last == "homebrew/core/aaa" { await first.wait() }
            return 0
        })
        let cmd = { (name: String) in
            QueuedCommand(executable: "/usr/local/bin/brew", arguments: ["uninstall", "--formula", name],
                          environment: [:], display: "brew uninstall --formula \(name)")
        }
        let a1 = UUID(), a2 = UUID(), b1 = UUID(), b2 = UUID()
        let done = OSAllocatedUnfairLock(initialState: Set<UUID>())
        for (id, name) in [(a1, "homebrew/core/aaa"), (a2, "homebrew/core/aaa-link"),
                           (b1, "homebrew/core/bbb"), (b2, "homebrew/core/bbb-link")] {
            queue.enqueue(cmd(name), id: id) { event in
                if case .finished = event { done.withLock { _ = $0.insert(id) } }
                if case .cancelled = event { done.withLock { _ = $0.insert(id) } }
            }
        }
        #expect(await waitUntil { queue.runningID == a1 })
        queue.cancelIfWaiting([a1, a2, b1, b2], sparingBegun: [[a1, a2], [b1, b2]])
        first.release()
        #expect(await waitUntil { done.withLock { $0 }.isSuperset(of: [a1, a2, b1, b2]) })
        #expect(log.calls.contains { $0.last == "homebrew/core/aaa" })
        #expect(log.calls.contains { $0.last == "homebrew/core/aaa-link" })
        #expect(!log.calls.contains { $0.last == "homebrew/core/bbb" })
        #expect(!log.calls.contains { $0.last == "homebrew/core/bbb-link" })
    }

    #if DEBUG
    @Test func beforeStopDecisionRaceStillSparesAChainThatStartsDuringTheHook() async throws {
        let holdFirst = Latch()
        let holdAaa = Latch()
        let entered = Latch()
        let log = CallLog()
        let queue = CommandQueue(runner: FakeStreamRunner(log: log) { args, _ in
            if args.last == "hold" { await holdFirst.wait() }
            if args.last == "aaa" { await holdAaa.wait() }
            return 0
        })
        let hold = UUID(), a1 = UUID(), a2 = UUID(), b1 = UUID()
        let done = OSAllocatedUnfairLock(initialState: Set<UUID>())
        func mark(_ id: UUID) -> CommandQueue.Handler {
            { event in
                switch event {
                case .finished, .cancelled, .failed: done.withLock { _ = $0.insert(id) }
                default: break
                }
            }
        }
        queue.enqueue(QueuedCommand(executable: "/bin/echo", arguments: ["hold"], environment: [:], display: "hold"),
                      id: hold, handler: mark(hold))
        queue.enqueue(QueuedCommand(executable: "/bin/echo", arguments: ["aaa"], environment: [:], display: "aaa"),
                      id: a1, handler: mark(a1))
        queue.enqueue(QueuedCommand(executable: "/bin/echo", arguments: ["aaa-link"], environment: [:], display: "aaa-link"),
                      id: a2, handler: mark(a2))
        queue.enqueue(QueuedCommand(executable: "/bin/echo", arguments: ["bbb"], environment: [:], display: "bbb"),
                      id: b1, handler: mark(b1))
        #expect(await waitUntil { queue.runningID == hold })
        queue.beforeStopDecision.withLock { hook in
            hook = {
                holdFirst.release()
                let deadline = Date().addingTimeInterval(5)
                while queue.runningID != a1, Date() < deadline { usleep(1_000) }
                entered.release()
            }
        }
        // Stop After Current while `hold` is still running: the hook lets
        // the queue start aaa before the spare-or-cancel decision.
        DispatchQueue.global().async {
            queue.cancelIfWaiting([a1, a2, b1], sparingBegun: [[a1, a2], [b1]])
        }
        await entered.wait()
        holdAaa.release()
        #expect(await waitUntil { done.withLock { $0 }.isSuperset(of: [hold, a1, a2, b1]) })
        #expect(log.calls.contains { $0 == ["aaa"] })
        #expect(log.calls.contains { $0 == ["aaa-link"] })
        #expect(!log.calls.contains { $0 == ["bbb"] })
    }
    #endif

    @Test func sessionStopAfterCurrentFinishesABegunRollbackChain() async throws {
        let hold = Latch()
        let log = CallLog()
        var client = makeClient(FakeInfoRunner(log: log, info: demoIntelInfo()))
        client.fileExists = { $0.contains("/Cellar/") }
        wireRollbackIdentities(&client, exists: { $0.contains("/Cellar/") }, linkedVersion: { name in
            name == "aaa" || name == "bbb" ? "2.0" : nil
        }, versions: { name in
            name == "aaa" || name == "bbb" ? ["1.0", "2.0"] : nil
        })
        let ready = client
        let runner = FakeStreamRunner(log: log) { args, _ in
            if args.first == "uninstall", args.last == "homebrew/core/aaa" { await hold.wait() }
            return 0
        }
        let store = AppStore(deps: AppStore.Dependencies(makeClient: { ready }, streamRunner: runner, cache: nil, logURL: nil))
        await store.start()
        func uninstall(_ pkg: String, _ name: String) -> RestoreStep {
            RestoreStep(kind: .rollbackUninstall, package: pkg, arguments: ["uninstall", "--formula", "homebrew/core/\(name)"],
                        environment: ["HOMEBREW_NO_AUTOREMOVE": "1"],
                        keg: RestoreStep.Keg(name: name, version: "1.0"), removing: "2.0")
        }
        store.restorePoints.pendingPlan = RestorePlan(steps: [
            uninstall("a", "aaa"),
            RestoreStep(kind: .rollbackLink, package: "a", arguments: ["link", "--formula", "homebrew/core/aaa"], environment: [:]),
            uninstall("b", "bbb"),
            RestoreStep(kind: .rollbackLink, package: "b", arguments: ["link", "--formula", "homebrew/core/bbb"], environment: [:]),
        ])
        store.confirmRestore()
        let session = try #require(store.upgrade)
        #expect(await waitUntil { session.items.first?.state == .running })
        session.stopAfterCurrent()
        hold.release()
        #expect(await waitUntil { session.isFinished })
        #expect(session.items.map(\.state) == [.done, .done, .cancelled, .cancelled])
        #expect(log.calls.contains { $0.first == "link" && $0.last == "homebrew/core/aaa" })
        #expect(!log.calls.contains { $0.last == "homebrew/core/bbb" })
    }
}

@MainActor
struct DemoRollbackIdentityTests {
    @Test func demoRollbackPassesTheKegCheckAndRunsLink() async throws {
        let store = AppStore(deps: Demo.dependencies(.intelbrew, pace: 0), settings: testSettings())
        await store.start()
        Demo.seedRestorePoints(store, now: t0)
        let point = store.restorePoints.points[0]
        store.requestRestore(point, pinAfter: false)
        let plan = try #require(store.restorePoints.pendingPlan)
        #expect(plan.steps.contains { $0.kind == .rollbackUninstall && $0.removing != nil })
        #expect(!plan.removalLines.isEmpty)
        let client = try store.resolvedClient()
        #expect(client.kegIdentity != nil)
        #expect(client.followedIdentity != nil)
        store.confirmRestore()
        let session = try #require(store.upgrade)
        #expect(await waitUntil { session.isFinished })
        #expect(session.items.contains { $0.command.arguments.first == "uninstall" && $0.state == .done })
        #expect(session.items.contains { $0.command.arguments.first == "link" && $0.state == .done })
        #expect(Demo.demoNewestVersions(Demo.currentInfo(.intelbrew, base: Demo.fixtureInfo(.intelbrew), upgraded: []))["xz"] != nil)
        #expect(Demo.demoIdentity("/usr/local/Cellar/xz/5.8.2") != Demo.demoIdentity("/usr/local/Cellar/xz/5.8.3"))
    }
}
