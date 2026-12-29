import Foundation
import os
import Testing
@testable import TankardCore
@testable import TankardAppModel

// 0.9.7 (round 3): quitting while Stop Now holds, and the next launch.
final class ToggleTable: ProcessTable, @unchecked Sendable {
    private let lock = NSLock()
    private var procs: [pid_t: ProcInfo] = [:]
    func set(_ p: ProcInfo?) { lock.withLock { procs = p.map { [$0.pid: $0] } ?? [:] } }
    func info(_ pid: pid_t) -> ProcInfo? { lock.withLock { procs[pid] } }
    func children(of pid: pid_t) -> [pid_t] { [] }
    func members(ofGroup pgid: pid_t) -> [pid_t] { [] }
    func group(_ pgid: pid_t) -> GroupLiveness { .gone }
}

@MainActor
struct V097QuitWhileHeldTests {
    static let brewStart = ProcessStart(sec: 1_790_000_000, usec: 7)

    /// A store whose upgrade step holds on Stop Now until `gate` opens.
    func heldStore(_ gate: Latch, settings: AppSettings = testSettings(), handOff: Bool = true) async throws
        -> (AppStore, UpgradeSession, Package) {
        var deps = Demo.dependencies(.intelbrew, pace: 0)
        // The fake brew has no pipe to hand on: the handoff's result is set here.
        deps.handOffHeldRun = { _, _ in handOff }
        let me = getpid()
        let start = SystemProcessTable().info(me)?.start
        deps.streamRunner = FakeStreamRunner(log: CallLog()) { args, _ in
            guard args.first == "upgrade" else { return 0 }
            StopContext.current?.report(.spawned(pid: me, start: start))
            while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(10)) }
            StopContext.current?.report(.brewProcess(pid: me, start: start))
            StopContext.current?.report(.holding(.rootWorker))
            await gate.wait()
            StopContext.current?.report(.ended(exitCode: 0, signalled: false))
            throw ProcessRunnerError.cancelled
        }
        let store = AppStore(deps: deps, settings: settings)
        await store.start()
        let p = try #require(store.upgradable.first { $0.kind == .formula && store.deps.classifier.upgradeWarning($0) == nil })
        await store.startUpgrade([p])
        let s = try #require(store.upgrade)
        #expect(await waitUntil { s.current != nil })
        s.stopNow()
        #expect(await waitUntil { s.finishingBeforeStop })
        return (store, s, p)
    }

    @Test func quitAnywayIsOfferedAsSoonAsStopNowWaits() async throws {
        let gate = Latch()
        defer { gate.release() }
        let (store, s, _) = try await heldStore(gate)
        #expect(!s.stillRunningAfterStop, "offered before the 10-minute soft limit")
        #expect(store.quitAnywayOffered)
        #expect(store.quitPrompt?.held == true)
        #expect(AppStore.quitAnywayExplanation == "The install keeps running, and Tankard checks it next launch.")
    }

    @Test func quitAnywayWritesTheMarkerAndQuitsAtOnce() async throws {
        let gate = Latch()
        defer { gate.release() }
        let settings = testSettings()
        let (store, _, p) = try await heldStore(gate, settings: settings)
        var quit = false
        store.prepareToQuit(.anyway) { quit = true }
        #expect(quit, "no wait for the held install")
        let data = try #require(settings.defaults.data(forKey: HeldInstallMarker.key))
        let m = try #require(HeldInstallMarker.decode(data))
        #expect(m.brew.pid == getpid())
        #expect(m.brew.start == SystemProcessTable().info(getpid())?.start)
        #expect(m.packages.map(\.name) == [p.name])
        #expect(m.packages.first?.before == p.installedVersion)
        #expect(m.packages.first?.isCask == false)
        // Whether the step asked for the password is recorded for the next launch.
        #expect(m.packages.first?.needsPassword == AdminPassword.required(p))
        #expect(m.packages.first?.needsPassword == false)
    }

    /// Round 4: the handoff failed: Tankard doesn't quit while the stop
    /// holds, writes no marker, says why, and quits once the install ends.
    @Test func aFailedHandoffKeepsTankardOpenUntilTheInstallEnds() async throws {
        let gate = Latch()
        defer { gate.release() }
        let settings = testSettings()
        let (store, s, _) = try await heldStore(gate, settings: settings, handOff: false)
        var quit = false
        store.prepareToQuit(.anyway) { quit = true }
        // The failed handoff is the event to wait for (not a fixed 300 ms); the short
        // sleep after it is only the grace in which a wrongly early quit would show.
        #expect(await waitUntil { store.handoffFailed })
        try await Task.sleep(for: .milliseconds(300))
        #expect(!quit, "no quit while brew depends on Tankard's pipe")
        #expect(store.handoffFailed)
        #expect(AppStore.handoffFailedText == "Tankard couldn't hand the install off, so it will stay open until the install finishes.")
        #expect(settings.defaults.data(forKey: HeldInstallMarker.key) == nil, "no marker: nothing was left running")
        gate.release()
        #expect(await waitUntil { s.isFinished })
        #expect(await waitUntil { quit }, "quits once the install has ended")
    }

    /// Round 4: the marker-independent gate. `busy` is the lock/brew check.
    func launchUnmarked(markerData: Data?, busy: OSAllocatedUnfairLock<Bool>) async -> (AppStore, Task<Void, Never>, AppSettings) {
        let settings = testSettings()
        if let markerData { settings.defaults.set(markerData, forKey: HeldInstallMarker.key) }
        var deps = Demo.dependencies(.intelbrew, pace: 0)
        deps.streamRunner = FakeStreamRunner(log: CallLog()) { _, _ in 0 }
        deps.processTable = ToggleTable()
        deps.lastSessionPoll = .milliseconds(20)
        deps.homebrewBusy = { _ in busy.withLock { $0 } }
        let store = AppStore(deps: deps, settings: settings)
        return (store, Task { await store.start() }, settings)
    }

    @Test func noMarkerButHomebrewBusyGatesTheLaunch() async throws {
        let busy = OSAllocatedUnfairLock(initialState: true)
        let (store, task, _) = await launchUnmarked(markerData: nil, busy: busy)
        #expect(await waitUntil { store.lastSessionInstall == .running([]) }, "A Homebrew command is still running")
        try await Task.sleep(for: .milliseconds(200))
        #expect(store.refreshesCompleted == 0)
        #expect(store.newRunBlocked)
        #expect(await store.autoUpdate.run(store: store, notifier: nil) == nil)
        busy.withLock { $0 = false }
        await task.value
        #expect(store.lastSessionInstall == nil, "nothing to report: the launch read re-reads everything")
        #expect(store.refreshesCompleted >= 1)
    }

    @Test func aCorruptMarkerIsGatedByTheFallbackAndCleared() async throws {
        let busy = OSAllocatedUnfairLock(initialState: true)
        let (store, task, settings) = await launchUnmarked(markerData: Data("{not json".utf8), busy: busy)
        #expect(await waitUntil { store.lastSessionInstall == .running([]) })
        #expect(settings.defaults.data(forKey: HeldInstallMarker.key) == nil, "a corrupt marker is dropped")
        #expect(store.refreshesCompleted == 0)
        busy.withLock { $0 = false }
        await task.value
        #expect(store.lastSessionInstall == nil)
        #expect(store.refreshesCompleted >= 1)
    }

    /// Round 4b: a fresh cache isn't trusted after the gate waited or a
    /// marker was corrupt: the launch read runs; idle, it doesn't.
    func launchWithFreshCache(markerData: Data?, busy: OSAllocatedUnfairLock<Bool>) async throws
        -> (AppStore, Task<Void, Never>, CallLog, URL) {
        let now = Date()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("v097-gate-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let cache = StatusCache(url: dir.appendingPathComponent("status.json"))
        var report = try await makeClient(FakeInfoRunner(log: CallLog(), info: Demo.fixtureInfo(.intelbrew))).status()
        report.generatedAt = now.addingTimeInterval(-60)
        try cache.save(report)
        let log = CallLog()
        let client = makeClient(FakeInfoRunner(log: log, info: demoIntelInfo()))
        var deps = AppStore.Dependencies(makeClient: { client }, streamRunner: FakeStreamRunner(log: log) { _, _ in 0 },
                                         cache: cache, logURL: nil, ttl: 3600, now: { now })
        deps.processTable = ToggleTable()
        deps.lastSessionPoll = .milliseconds(20)
        deps.homebrewBusy = { _ in busy.withLock { $0 } }
        let settings = testSettings()
        if let markerData { settings.defaults.set(markerData, forKey: HeldInstallMarker.key) }
        let store = AppStore(deps: deps, settings: settings)
        return (store, Task { await store.start() }, log, dir)
    }

    @Test func afterAnUnmarkedWaitTheLaunchReadRunsDespiteAFreshCache() async throws {
        let busy = OSAllocatedUnfairLock(initialState: true)
        let (store, task, log, dir) = try await launchWithFreshCache(markerData: nil, busy: busy)
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(await waitUntil { store.lastSessionInstall == .running([]) })
        #expect(log.count("info") == 0, "nothing read while it waits")
        busy.withLock { $0 = false }
        await task.value
        #expect(log.count("info") >= 1, "a full read, the fresh cache notwithstanding")
        #expect(!store.reportFromCache)
    }

    /// 4c: while gated, the window works (the cached list, search,
    /// details); brew actions wait (refused, nothing reaches brew).
    @Test func whileGatedBrowsingWorksAndBrewActionsWait() async throws {
        let busy = OSAllocatedUnfairLock(initialState: true)
        let (store, task, log, dir) = try await launchWithFreshCache(markerData: nil, busy: busy)
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(await waitUntil { store.lastSessionInstall == .running([]) })
        #expect(store.report != nil, "the cached list is on screen while it waits")
        let p = try #require(store.packages.first)
        store.search = p.name
        #expect(store.visiblePackages.contains { $0.id == p.id }, "search works")
        store.selection = p.id
        #expect(store.selectedPackage?.id == p.id, "details work")
        await store.startUpgrade([p])
        #expect(store.upgrade == nil, "an upgrade waits (refused while Homebrew is busy)")
        await store.refresh(manual: true)
        #expect(log.count("info") == 0 && log.count("upgrade") == 0, "nothing reached brew")
        #expect(AppStore.homebrewBusyText.hasPrefix("Homebrew is busy (for example a Terminal brew or an install from your last session)."))
        busy.withLock { $0 = false }
        await task.value
        #expect(log.count("info") >= 1)
    }

    @Test func aCorruptMarkerForcesTheLaunchRead() async throws {
        let (store, task, log, dir) = try await launchWithFreshCache(markerData: Data("{x".utf8), busy: OSAllocatedUnfairLock(initialState: false))
        defer { try? FileManager.default.removeItem(at: dir) }
        await task.value
        #expect(log.count("info") >= 1)
        #expect(store.settings.defaults.data(forKey: HeldInstallMarker.key) == nil)
    }

    @Test func idleWithoutAMarkerKeepsTheFreshCache() async throws {
        let (store, task, log, dir) = try await launchWithFreshCache(markerData: nil, busy: OSAllocatedUnfairLock(initialState: false))
        defer { try? FileManager.default.removeItem(at: dir) }
        await task.value
        #expect(log.count("info") == 0, "unchanged: a fresh cache is shown without asking brew")
        #expect(store.reportFromCache)
    }

    @Test func homebrewIdleDoesNotGate() async throws {
        let (store, task, _) = await launchUnmarked(markerData: nil, busy: OSAllocatedUnfairLock(initialState: false))
        await task.value
        #expect(store.lastSessionInstall == nil)
    }

    @Test func aBrewOfThisUserCountsAsBusy() {
        final class ListTable: ProcessTable, @unchecked Sendable {
            let procs: [ProcInfo]
            init(_ procs: [ProcInfo]) { self.procs = procs }
            func info(_ pid: pid_t) -> ProcInfo? { procs.first { $0.pid == pid } }
            func children(of pid: pid_t) -> [pid_t] { [] }
            func members(ofGroup pgid: pid_t) -> [pid_t] { [] }
            func group(_ pgid: pid_t) -> GroupLiveness { .gone }
            func allPids() -> [pid_t] { procs.map(\.pid) }
        }
        let t0 = ProcessStart(sec: 1, usec: 0)
        let ruby = ProcInfo(pid: 10, ppid: 1, pgid: 10, uid: 501, start: t0,
                            path: "/opt/homebrew/Library/Homebrew/vendor/portable-ruby/current/bin/ruby")
        #expect(HomebrewProcesses.running(prefix: "/opt/homebrew", table: ListTable([ruby]), uid: 501, me: 1))
        #expect(!HomebrewProcesses.running(prefix: "/opt/homebrew", table: ListTable([ruby]), uid: 502, me: 1), "another user's brew")
        #expect(!HomebrewProcesses.running(prefix: "/usr/local", table: ListTable([ruby]), uid: 501, me: 1), "another prefix")
        let other = ProcInfo(pid: 11, ppid: 1, pgid: 11, uid: 501, start: t0, path: "/usr/bin/ruby")
        #expect(!HomebrewProcesses.running(prefix: "/opt/homebrew", table: ListTable([other]), uid: 501, me: 1))
        // On an Intel Mac brew's code is one folder down from the prefix.
        let intel = BrewInstallation(brewPath: "/usr/local/bin/brew", prefix: "/usr/local", repository: "/usr/local/Homebrew")
        let intelRuby = ProcInfo(pid: 12, ppid: 1, pgid: 12, uid: 501, start: t0,
                                 path: "/usr/local/Homebrew/Library/Homebrew/vendor/portable-ruby/current/bin/ruby")
        #expect(HomebrewProcesses.running(intel, table: ListTable([intelRuby]), uid: 501, me: 1), "an Intel Mac's brew")
        #expect(!HomebrewProcesses.running(intel, table: ListTable([ruby, other]), uid: 501, me: 1))
    }

    func marker(_ p: Package, password: Bool? = nil, cask: Bool? = nil) -> HeldInstallMarker {
        HeldInstallMarker(brew: HeldBrew(pid: 4242, start: Self.brewStart),
                          packages: [.init(id: p.id, name: p.name, isCask: cask ?? (p.kind == .cask), before: p.installedVersion,
                                           receiptIDs: [], startedAt: Date(timeIntervalSince1970: 1_790_000_000),
                                           needsPassword: password)],
                          savedAt: Date())
    }

    /// A launch with the marker: what it ran, and the store.
    func launch(table: ToggleTable, lockHeld: OSAllocatedUnfairLock<Bool>? = nil,
                sudoReset: (@Sendable () async -> Bool)? = nil, heldPassword: Bool? = nil, heldCask: Bool? = nil) async throws
        -> (AppStore, CallLog, Task<Void, Never>, Package) {
        // The package to name: one the demo lists as upgradable.
        let probe = AppStore(deps: Demo.dependencies(.intelbrew, pace: 0), settings: testSettings())
        await probe.start()
        let p = try #require(probe.upgradable.first { $0.kind == .formula })
        let settings = testSettings()
        settings.defaults.set(marker(p, password: heldPassword, cask: heldCask).encoded(), forKey: HeldInstallMarker.key)
        var deps = Demo.dependencies(.intelbrew, pace: 0)
        let log = CallLog()
        deps.streamRunner = FakeStreamRunner(log: log) { _, _ in 0 }
        deps.processTable = table
        deps.lastSessionPoll = .milliseconds(20)
        if let lockHeld { deps.brewLockHeld = { _ in lockHeld.withLock { $0 } } }
        deps.sudoReset = sudoReset
        let store = AppStore(deps: deps, settings: settings)
        let task = Task { await store.start() }
        return (store, log, task, p)
    }

    /// Quit Anyway skipped the group's final `sudo -k`. The
    /// next launch runs it once the held install is over, never before.
    @Test func theNextLaunchEndsTheSudoAccessOnceTheHeldInstallIsOver() async throws {
        let resets = OSAllocatedUnfairLock(initialState: 0)
        let table = ToggleTable()
        table.set(ProcInfo(pid: 4242, ppid: 1, pgid: 4242, uid: 501, start: Self.brewStart, path: "/opt/homebrew/bin/brew"))
        let (store, _, task, p) = try await launch(table: table, sudoReset: { resets.withLock { $0 += 1 }; return true }, heldPassword: true, heldCask: true)
        #expect(await waitUntil { store.lastSessionInstall == .running([p.name]) })
        try await Task.sleep(for: .milliseconds(200))
        #expect(resets.withLock { $0 } == 0, "not while the install may still need its credentials")
        table.set(nil)
        await task.value
        #expect(resets.withLock { $0 } == 1, "once it is over")
    }

    @Test func aMarkerWhoseInstallAlreadyEndedStillEndsTheSudoAccess() async throws {
        let resets = OSAllocatedUnfairLock(initialState: 0)
        let (store, _, task, _) = try await launch(table: ToggleTable(), sudoReset: { resets.withLock { $0 += 1 }; return true }, heldPassword: true, heldCask: true)
        await task.value
        _ = store
        #expect(resets.withLock { $0 } == 1)
    }

    /// A held run of formulae never called
    /// sudo; under a global sudoers `sudo -k` would end the Terminal's ticket.
    @Test func aHeldRunOfFormulaeLeavesSudoAlone() async throws {
        let resets = OSAllocatedUnfairLock(initialState: 0)
        let (_, _, task, _) = try await launch(table: ToggleTable(), sudoReset: { resets.withLock { $0 += 1 }; return true }, heldPassword: false, heldCask: false)
        await task.value
        #expect(resets.withLock { $0 } == 0)
    }

    /// A cask with no pkg, sudo installer or sudo uninstall
    /// never asked for the password either.
    @Test func aHeldCaskThatNeededNoPasswordLeavesSudoAlone() async throws {
        let resets = OSAllocatedUnfairLock(initialState: 0)
        let (_, _, task, _) = try await launch(table: ToggleTable(), sudoReset: { resets.withLock { $0 += 1 }; return true },
                                               heldPassword: false, heldCask: true)
        await task.value
        #expect(resets.withLock { $0 } == 0)
    }

    /// A marker an older build wrote has no `needsPassword`: nothing is reset.
    @Test func anOlderMarkerWithoutThePasswordFlagLeavesSudoAlone() async throws {
        let resets = OSAllocatedUnfairLock(initialState: 0)
        let (_, _, task, _) = try await launch(table: ToggleTable(), sudoReset: { resets.withLock { $0 += 1 }; return true },
                                               heldPassword: nil, heldCask: true)
        await task.value
        #expect(resets.withLock { $0 } == 0)
    }

    @Test func noMarkerMeansNoSudoReset() async throws {
        let resets = OSAllocatedUnfairLock(initialState: 0)
        var deps = Demo.dependencies(.intelbrew, pace: 0)
        deps.processTable = ToggleTable()
        deps.lastSessionPoll = .milliseconds(20)
        deps.sudoReset = { resets.withLock { $0 += 1 }; return true }
        let store = AppStore(deps: deps, settings: testSettings())
        await store.start()
        #expect(resets.withLock { $0 } == 0)
    }

    @Test func aLiveMarkerBrewGatesTheLaunchThenItsTruthIsReported() async throws {
        let table = ToggleTable()
        table.set(ProcInfo(pid: 4242, ppid: 1, pgid: 4242, uid: 501, start: Self.brewStart, path: "/opt/homebrew/bin/brew"))
        let (store, log, task, p) = try await launch(table: table)
        #expect(await waitUntil { store.lastSessionInstall == .running([p.name]) })
        try await Task.sleep(for: .milliseconds(200))
        #expect(store.refreshesCompleted == 0, "no read while it runs")
        #expect(log.calls.isEmpty, "nothing queued")
        #expect(store.newRunBlocked)
        #expect(await store.autoUpdate.run(store: store, notifier: nil) == nil, "no automatic update")
        #expect(await store.runBackgroundUpdate() == false)
        #expect(store.settings.defaults.data(forKey: HeldInstallMarker.key) != nil)
        table.set(nil)
        await task.value
        #expect(store.lastSessionInstall == .report(["Stopped before anything changed. \(p.name) is still \(p.installedVersion)."]))
        #expect(store.settings.defaults.data(forKey: HeldInstallMarker.key) == nil, "cleared")
        #expect(!store.newRunBlocked)
    }

    @Test func homebrewsLockHeldGatesTooEvenWithTheBrewGone() async throws {
        let lock = OSAllocatedUnfairLock(initialState: true)
        let (store, _, task, p) = try await launch(table: ToggleTable(), lockHeld: lock)
        #expect(await waitUntil { store.lastSessionInstall == .running([p.name]) })
        try await Task.sleep(for: .milliseconds(150))
        #expect(store.refreshesCompleted == 0)
        lock.withLock { $0 = false }
        await task.value
        if case .report = store.lastSessionInstall {} else { Issue.record("not reported: \(String(describing: store.lastSessionInstall))") }
    }

    @Test func aReusedPidIsNotTheMarkersBrew() async throws {
        // pid 4242 exists, but started later: another process.
        let table = ToggleTable()
        table.set(ProcInfo(pid: 4242, ppid: 1, pgid: 4242, uid: 501, start: ProcessStart(sec: 1_790_009_999, usec: 0), path: "/usr/libexec/x"))
        let (store, _, task, p) = try await launch(table: table)
        await task.value
        #expect(store.lastSessionInstall == .report(["Stopped before anything changed. \(p.name) is still \(p.installedVersion)."]))
        #expect(store.settings.defaults.data(forKey: HeldInstallMarker.key) == nil)
    }

    @Test func heldBrewIdentity() {
        let table = ToggleTable()
        let b = HeldBrew(pid: 4242, start: Self.brewStart)
        #expect(!b.isAlive(in: table))
        table.set(ProcInfo(pid: 4242, ppid: 1, pgid: 4242, uid: 501, start: Self.brewStart, path: nil))
        #expect(b.isAlive(in: table))
        table.set(ProcInfo(pid: 4242, ppid: 1, pgid: 4242, uid: 501, start: ProcessStart(sec: 1, usec: 0), path: nil))
        #expect(!b.isAlive(in: table))
    }
}
