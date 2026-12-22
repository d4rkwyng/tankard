import Foundation
import Testing
import TankardCore
@testable import TankardAppModel

// Auto-update prefetch (`brew fetch`) used to have no deadline: a stalled
// download could hold the automatic run, and the command queue, until
// Tankard quit. The fetch now uses the same start-timer and queue cancel
// as an upgrade step.

@MainActor
struct AutoUpdateFetchTimeoutTests {
    /// Intelbrew demo with ruby pinned, so the other four formulae upgrade
    /// and prefetch runs one `brew fetch`.
    func rig(logURL: URL? = nil,
             hangFetch: @escaping @Sendable () -> Bool,
             onFetchStart: (@Sendable () -> Void)? = nil,
             fetchCancelled: (@Sendable () -> Void)? = nil)
        async -> (AppStore, CallLog) {
        var deps = Demo.dependencies(.intelbrew, pace: 0, pinned: ["ruby"])
        deps.logURL = logURL
        let calls = CallLog()
        let demo = deps.streamRunner
        deps.streamRunner = FakeStreamRunner(log: calls) { args, out in
            if args.first == "fetch", hangFetch() {
                onFetchStart?()
                do {
                    try await sleepUntilCancelled()
                } catch {
                    fetchCancelled?()
                    throw error
                }
            }
            return try await demo.stream("/usr/local/bin/brew", args, environment: [:], output: out)
        }
        let store = AppStore(deps: deps, settings: testSettings())
        await store.start()
        store.autoUpdate.calendar = utc
        store.autoUpdate.settings.enabled = true
        return (store, calls)
    }

    @Test(.timeLimit(.minutes(1)))
    func aStalledBrewFetchTimesOutCancelsAndLetsTheRunContinue() async throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let logURL = dir.appendingPathComponent("upgrade.log")
        let started = Latch()
        let cancelled = Latch()
        let hang = HangOnce()
        let (store, calls) = await rig(logURL: logURL, hangFetch: { hang.take() },
                                       onFetchStart: { started.release() },
                                       fetchCancelled: { cancelled.release() })
        let updater = store.autoUpdate
        // Long enough that a loaded runner can observe the download before
        // the limit fires; short enough that a hung fetch cannot sit out
        // `sleepUntilCancelled`'s 60 seconds.
        updater.fetchTimeoutOverride = 2
        let begin = ContinuousClock.now
        let task = Task { await updater.run(store: store, notifier: nil) }
        await started.wait()
        #expect(await waitUntil { updater.activity?.hasPrefix("Auto-update: downloading") == true })
        let run = try #require(await task.value)
        #expect(ContinuousClock.now - begin < .seconds(30))
        #expect(cancelled.isOpen, "the time limit must cancel the hung brew fetch")
        #expect(calls.calls.contains { $0.first == "fetch" })
        #expect(calls.calls.contains { $0.first == "upgrade" },
                "each upgrade still downloads what's missing after a fetch timeout")
        #expect(run.upgraded.map(\.name) == ["openssl@4", "python@3.15", "sqlite", "xz"])
        #expect(run.failed.isEmpty)
        #expect(run.note == AutoUpdater.fetchTimedOutText)
        #expect(run.finishedAt != nil)
        #expect(!updater.isRunning)
        #expect(updater.activity == nil)
        #expect(store.queue.runningID == nil)
        #expect(!store.isBusy)
        let text = try String(contentsOf: logURL, encoding: .utf8)
        #expect(text.contains("tankard: brew fetch took too long and was stopped; each upgrade downloads what's missing itself"))
        #expect(!text.contains("tankard: brew fetch stopped"))

        // The queue is free: a later automatic run and a later refresh both start.
        updater.settings.lastRun = nil
        let second = try #require(await updater.run(store: store, notifier: nil))
        #expect(second.note != AutoUpdater.fetchTimedOutText)
        #expect(second.finishedAt != nil)
        #expect(!updater.isRunning)
        #expect(store.queue.runningID == nil)
        await store.refresh(manual: false)
        #expect(!store.isRefreshing)
        #expect(store.queue.runningID == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func stopNowDuringAHungFetchIsNotReportedAsATimeout() async throws {
        let started = Latch()
        let cancelled = Latch()
        let (store, calls) = await rig(hangFetch: { true },
                                       onFetchStart: { started.release() },
                                       fetchCancelled: { cancelled.release() })
        let updater = store.autoUpdate
        updater.fetchTimeoutOverride = 30
        let task = Task { await updater.run(store: store, notifier: nil) }
        await started.wait()
        #expect(await waitUntil { updater.activity?.hasPrefix("Auto-update: downloading") == true })
        store.stopAutoUpdateNow()
        let run = try #require(await task.value)
        #expect(cancelled.isOpen)
        #expect(calls.calls.filter { $0.first == "upgrade" }.isEmpty)
        #expect(run.upgraded.isEmpty)
        #expect(run.note == AutoUpdater.stopNowText)
        #expect(run.note != AutoUpdater.fetchTimedOutText)
        #expect(!updater.isRunning)
        #expect(store.queue.runningID == nil)
    }

    @Test func aFetchThatFinishesInTimeIsNotTimedOut() async throws {
        let (store, calls) = await rig(hangFetch: { false })
        let updater = store.autoUpdate
        updater.fetchTimeoutOverride = 5
        let run = try #require(await updater.run(store: store, notifier: nil))
        #expect(calls.calls.contains { $0.first == "fetch" })
        #expect(run.upgraded.map(\.name) == ["openssl@4", "python@3.15", "sqlite", "xz"])
        #expect(run.note != AutoUpdater.fetchTimedOutText)
        #expect(run.failed.isEmpty)
        #expect(!updater.isRunning)
        #expect(store.queue.runningID == nil)
    }
}

/// First `brew fetch` hangs; later ones run normally.
private final class HangOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var hung = false

    func take() -> Bool {
        lock.withLock {
            if hung { return false }
            hung = true
            return true
        }
    }
}
