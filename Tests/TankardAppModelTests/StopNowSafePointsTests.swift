import Foundation
import os
import Testing
import TankardCore
@testable import TankardAppModel

// Stop Now at safe points for upgrade, install, reinstall, uninstall and
// auto-update: downloads and brew update stop at once; a package already
// being changed finishes first; later packages do not start.

@MainActor
struct StopNowSafePointsTests {
    struct Rig {
        var store: AppStore
        var log: CallLog
        var settings: AppSettings
        var dir: URL
    }

    func rig(settings: AppSettings = testSettings(),
             stream: @escaping @Sendable ([String], @escaping @Sendable (Data) -> Void) async throws -> Int32) throws -> Rig {
        let dir = try tempDir()
        let log = CallLog()
        let info = FakeInfoRunner(log: log, info: demoIntelInfo())
        let client = makeClient(info)
        let cache = StatusCache(url: dir.appendingPathComponent("cache/status.json"))
        let runner = FakeStreamRunner(log: log, behaviour: stream)
        let deps = AppStore.Dependencies(makeClient: { client }, streamRunner: runner, cache: cache,
                                         logURL: dir.appendingPathComponent("Logs/upgrade.log"),
                                         ttl: 3600)
        return Rig(store: AppStore(deps: deps, settings: settings), log: log, settings: settings, dir: dir)
    }

    func upgrades(_ log: CallLog) -> [[String]] {
        log.calls.filter { $0.first == "upgrade" }
    }

    @Test(.timeLimit(.minutes(1))) func stopNowDuringDownloadTerminatesAndUpgradesNothing() async throws {
        let r = try rig { args, out in
            if args.first == "fetch" {
                out(Data("==> Fetching downloads for: xz\n".utf8))
                try await sleepUntilCancelled()
            }
            return 0
        }
        defer { try? FileManager.default.removeItem(at: r.dir) }
        await r.store.start()
        await r.store.startUpgrade()
        let session = try #require(r.store.upgrade)
        #expect(await waitUntil { session.isFetching })
        #expect(session.stopNowNeedsConfirmation == false)
        session.stopNow()
        #expect(await waitUntil { session.isFinished })
        #expect(r.log.count("upgrade") == 0)
        #expect(session.fetchStates.values.allSatisfy { $0 == .cancelled })
        #expect(session.items.allSatisfy { $0.state == .cancelled })
        #expect(session.title == "Upgrade stopped")
        #expect(session.log.lines.contains("tankard: Stopped."))
        #expect(r.settings.defaults.data(forKey: RunJournal.key) == nil, "a stop that ends in Tankard clears the journal")
    }

    @Test(.timeLimit(.minutes(1))) func stopNowBetweenPackageStepsSkipsTheRest() async throws {
        let gate = Latch()
        let started = OSAllocatedUnfairLock(initialState: 0)
        let r = try rig { args, _ in
            if args.first == "fetch" { return 0 }
            guard args.first == "upgrade" else { return 0 }
            let n = started.withLock { $0 += 1; return $0 }
            if n == 1 { return 0 }
            await gate.wait()
            return 0
        }
        defer { try? FileManager.default.removeItem(at: r.dir) }
        await r.store.start()
        let pkgs = Array(r.store.upgradable.filter(\.isManualUpgradeTarget).prefix(3))
        try #require(pkgs.count == 3)
        await r.store.startUpgrade(pkgs)
        let session = try #require(r.store.upgrade)
        #expect(await waitUntil { session.items[0].state == .done && session.current?.id == session.items[1].id })
        session.stopNow()
        gate.release()
        #expect(await waitUntil { session.isFinished })
        #expect(session.items[0].state == .done)
        #expect(session.items[1].state == .cancelled)
        #expect(session.items[2].state == .cancelled)
        #expect(upgrades(r.log).count == 2, "the third package never starts")
        #expect(session.title == "Upgrade stopped")
        #expect(r.settings.defaults.data(forKey: RunJournal.key) == nil)
    }

    @Test(.timeLimit(.minutes(1))) func stopNowDuringPourLetsThePackageFinishThenStops() async throws {
        let gate = Latch()
        let upgradesStarted = OSAllocatedUnfairLock(initialState: 0)
        let r = try rig { args, out in
            if args.first == "fetch" { return 0 }
            guard args.first == "upgrade" else { return 0 }
            let n = upgradesStarted.withLock { $0 += 1; return $0 }
            out(Data("==> Pouring \(args.last ?? "pkg")\n".utf8))
            if n == 1 {
                StopContext.current?.report(.spawned(pid: 4242, start: nil))
                while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(10)) }
                StopContext.current?.report(.holding(.installing))
                await gate.wait()
                StopContext.current?.report(.ended(exitCode: 0, signalled: false))
                throw ProcessRunnerError.cancelled
            }
            return 0
        }
        defer { try? FileManager.default.removeItem(at: r.dir) }
        await r.store.start()
        let pkgs = Array(r.store.upgradable.filter(\.isManualUpgradeTarget).prefix(3))
        try #require(pkgs.count == 3)
        await r.store.startUpgrade(pkgs)
        let session = try #require(r.store.upgrade)
        #expect(await waitUntil { session.current != nil && session.commandLines.contains { $0.hasPrefix("==> Pouring") } })
        #expect(session.stopNowNeedsConfirmation)
        session.stopNow()
        #expect(await waitUntil { session.finishingBeforeStop })
        #expect(session.statusLine.hasPrefix("Finishing "))
        #expect(!session.isFinished)
        #expect(upgradesStarted.withLock { $0 } == 1)
        gate.release()
        #expect(await waitUntil { session.isFinished })
        #expect(upgradesStarted.withLock { $0 } == 1, "nothing after the held package starts")
        #expect(session.items[1].state == .cancelled)
        #expect(session.items[2].state == .cancelled)
        #expect(session.log.lines.contains { $0.contains("Nothing was sent to brew") })
        #expect(r.settings.defaults.data(forKey: RunJournal.key) == nil)
    }

    @Test(.timeLimit(.minutes(1))) func repeatedStopNowClicksAreIdempotent() async throws {
        let r = try rig { args, _ in
            if args.first == "fetch" { try await sleepUntilCancelled() }
            return 0
        }
        defer { try? FileManager.default.removeItem(at: r.dir) }
        await r.store.start()
        await r.store.startUpgrade()
        let session = try #require(r.store.upgrade)
        #expect(await waitUntil { session.isFetching })
        session.stopNow()
        #expect(!session.canStopNow)
        session.stopNow()
        session.stopNow()
        #expect(session.stopNowRequested)
        #expect(await waitUntil { session.isFinished })
        #expect(r.log.count("fetch") == 1)
        #expect(r.log.count("upgrade") == 0)
        #expect(session.items.allSatisfy { $0.state == .cancelled })
        #expect(r.settings.defaults.data(forKey: RunJournal.key) == nil)
    }

    @Test(.timeLimit(.minutes(1))) func journalDropsFinishedPackagesDuringTheRun() async throws {
        let first = Latch()
        let later = Latch()
        let started = OSAllocatedUnfairLock(initialState: 0)
        let r = try rig { args, _ in
            if args.first == "fetch" { return 0 }
            guard args.first == "upgrade" else { return 0 }
            let n = started.withLock { $0 += 1; return $0 }
            if n == 1 { await first.wait() } else { await later.wait() }
            return 0
        }
        defer { try? FileManager.default.removeItem(at: r.dir) }
        await r.store.start()
        let pkgs = Array(r.store.upgradable.filter(\.isManualUpgradeTarget).prefix(3))
        try #require(pkgs.count == 3)
        await r.store.startUpgrade(pkgs)
        #expect(r.settings.defaults.data(forKey: RunJournal.key) != nil)
        let session = try #require(r.store.upgrade)
        #expect(await waitUntil { session.current != nil })
        first.release()
        #expect(await waitUntil { session.items[0].state == .done && session.current?.id == session.items[1].id })
        let mid = try #require(r.settings.defaults.data(forKey: RunJournal.key).flatMap(RunJournal.decode))
        #expect(mid.finished == 1)
        #expect(!mid.targets.contains(pkgs[0].fullName))
        #expect(Set(mid.targets) == Set(pkgs.dropFirst().map(\.fullName)))
        session.stopNow()
        later.release()
        #expect(await waitUntil { session.isFinished })
        #expect(session.items[0].state == .done)
        #expect(session.items.dropFirst().allSatisfy { $0.state == .cancelled })
        #expect(r.settings.defaults.data(forKey: RunJournal.key) == nil)
    }

    @Test(.timeLimit(.minutes(1))) func stopNowDuringReinstallHoldsThenSkipsTheRest() async throws {
        let gate = Latch()
        let started = OSAllocatedUnfairLock(initialState: 0)
        let r = try rig { args, out in
            if args.first == "fetch" { return 0 }
            guard args.first == "reinstall" else { return 0 }
            let n = started.withLock { $0 += 1; return $0 }
            out(Data("==> Reinstalling \(args.last ?? "")\n".utf8))
            if n == 1 {
                StopContext.current?.report(.spawned(pid: 7, start: nil))
                while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(10)) }
                StopContext.current?.report(.holding(.installing))
                await gate.wait()
                StopContext.current?.report(.ended(exitCode: 0, signalled: false))
                throw ProcessRunnerError.cancelled
            }
            return 0
        }
        defer { try? FileManager.default.removeItem(at: r.dir) }
        await r.store.start()
        let targets = r.store.packages.filter { $0.kind == .formula && $0.isReinstallTarget && !$0.reinstallCompiles }.prefix(2)
        try #require(targets.count == 2)
        await r.store.startReinstall(Array(targets))
        let session = try #require(r.store.upgrade)
        #expect(session.action == .reinstall)
        #expect(await waitUntil { session.current != nil })
        session.stopNow()
        #expect(await waitUntil { session.finishingBeforeStop })
        #expect(started.withLock { $0 } == 1)
        gate.release()
        #expect(await waitUntil { session.isFinished })
        #expect(started.withLock { $0 } == 1)
        #expect(session.items[1].state == .cancelled)
    }

    @Test(.timeLimit(.minutes(1))) func stopNowDuringUninstallHoldsUntilThePackageFinishes() async throws {
        let gate = Latch()
        let started = OSAllocatedUnfairLock(initialState: 0)
        let r = try rig { args, out in
            guard args.first == "uninstall" else { return 0 }
            started.withLock { $0 += 1 }
            out(Data("==> Uninstalling \(args.last ?? "")\n".utf8))
            StopContext.current?.report(.spawned(pid: 9, start: nil))
            while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(10)) }
            StopContext.current?.report(.holding(.installing))
            await gate.wait()
            StopContext.current?.report(.ended(exitCode: 0, signalled: false))
            throw ProcessRunnerError.cancelled
        }
        defer { try? FileManager.default.removeItem(at: r.dir) }
        await r.store.start()
        let leaves = r.store.packages.filter {
            $0.kind == .formula && $0.requested && !$0.pinned && r.store.dependents(of: $0).isEmpty
        }
        try #require(leaves.count >= 2)
        await r.store.startUninstall(Array(leaves.prefix(2)))
        #expect(await waitUntil { r.store.upgrade != nil || r.store.uninstallAutoremoveReview != nil })
        if r.store.uninstallAutoremoveReview != nil { r.store.confirmUninstallAutoremoveReview() }
        let session = try #require(r.store.upgrade)
        #expect(session.action == .uninstall)
        #expect(await waitUntil { session.current != nil })
        #expect(session.stopNowNeedsConfirmation)
        session.stopNow()
        #expect(await waitUntil { session.finishingBeforeStop })
        #expect(!session.isFinished)
        gate.release()
        #expect(await waitUntil { session.isFinished })
        #expect(started.withLock { $0 } == 1, "the second uninstall does not start")
        #expect(session.items.contains { $0.state == .cancelled })
    }

    @Test(.timeLimit(.minutes(1))) func autoUpdateStopNowDuringBrewUpdateStartsNothingElse() async throws {
        var deps = Demo.dependencies(.intelbrew, pace: 0, pinned: ["ruby"])
        let calls = CallLog()
        let demo = deps.streamRunner
        deps.streamRunner = FakeStreamRunner(log: calls) { args, out in
            if args.first == "update" { try await sleepUntilCancelled() }
            return try await demo.stream("/usr/local/bin/brew", args, environment: [:], output: out)
        }
        let store = AppStore(deps: deps, settings: testSettings())
        await store.start()
        store.autoUpdate.calendar = utc
        store.autoUpdate.settings.enabled = true
        let updater = store.autoUpdate
        let task = Task { await updater.run(store: store, notifier: nil) }
        #expect(await waitUntil { updater.activity == "Auto-update: brew update" && calls.calls.contains { $0.first == "update" } })
        #expect(updater.canStopNow)
        store.stopAutoUpdateNow()
        store.stopAutoUpdateNow()
        let run = try #require(await task.value)
        #expect(calls.calls.filter { $0.first == "fetch" }.isEmpty)
        #expect(calls.calls.filter { $0.first == "upgrade" }.isEmpty)
        #expect(run.upgraded.isEmpty)
        #expect(run.note == AutoUpdater.stopNowText)
        #expect(!updater.isRunning)
        #expect(!updater.canStopNow)
    }

    @Test(.timeLimit(.minutes(1))) func autoUpdateStopNowDuringDownloadStartsNoUpgrade() async throws {
        var deps = Demo.dependencies(.intelbrew, pace: 0, pinned: ["ruby"])
        let calls = CallLog()
        let demo = deps.streamRunner
        deps.streamRunner = FakeStreamRunner(log: calls) { args, out in
            if args.first == "fetch" { try await sleepUntilCancelled() }
            return try await demo.stream("/usr/local/bin/brew", args, environment: [:], output: out)
        }
        let store = AppStore(deps: deps, settings: testSettings())
        await store.start()
        store.autoUpdate.calendar = utc
        store.autoUpdate.settings.enabled = true
        let updater = store.autoUpdate
        let task = Task { await updater.run(store: store, notifier: nil) }
        #expect(await waitUntil { updater.activity?.hasPrefix("Auto-update: downloading") == true && calls.calls.contains { $0.first == "fetch" } })
        store.stopAutoUpdateNow()
        let run = try #require(await task.value)
        #expect(calls.calls.filter { $0.first == "upgrade" }.isEmpty)
        #expect(run.upgraded.isEmpty)
        #expect(run.note == AutoUpdater.stopNowText)
    }

    @Test(.timeLimit(.minutes(1))) func autoUpdateStopNowDuringUpgradeLetsItFinishThenStops() async throws {
        let gate = Latch()
        var deps = Demo.dependencies(.intelbrew, pace: 0, pinned: ["ruby"])
        let calls = CallLog()
        let demo = deps.streamRunner
        deps.streamRunner = FakeStreamRunner(log: calls) { args, out in
            if args.first == "upgrade", args.last?.hasSuffix("/openssl@4") == true {
                out(Data("==> Pouring openssl@4\n".utf8))
                while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(10)) }
                await gate.wait()
                throw ProcessRunnerError.cancelled
            }
            return try await demo.stream("/usr/local/bin/brew", args, environment: [:], output: out)
        }
        let store = AppStore(deps: deps, settings: testSettings())
        await store.start()
        store.autoUpdate.calendar = utc
        store.autoUpdate.settings.enabled = true
        let updater = store.autoUpdate
        let task = Task { await updater.run(store: store, notifier: nil) }
        #expect(await waitUntil { updater.step?.name == "openssl@4" })
        store.stopAutoUpdateNow()
        #expect(updater.finishingBeforeStop)
        #expect(updater.isRunning)
        gate.release()
        let run = try #require(await task.value)
        let upgrades = calls.calls.filter { $0.first == "upgrade" }
        #expect(upgrades.map { $0.last ?? "" } == ["homebrew/core/openssl@4"])
        #expect(run.note == AutoUpdater.stopNowText)
        #expect(calls.calls.filter { $0.first == "upgrade" && ($0.last ?? "").hasSuffix("/python@3.15") }.isEmpty)
    }
}
