import Foundation
import Testing
import TankardCore
@testable import TankardAppModel

// Snooze pauses automatic updates. An in-flight run must stop starting
// further downloads and upgrades at the next safe boundary: the command
// already underway finishes, matching turning auto-update off mid-run.

@MainActor
struct AutoUpdateSnoozeStopsRunTests {
    /// Intelbrew demo with ruby pinned, so the other four formulae upgrade.
    func rig(hold: (@Sendable ([String]) async -> Void)? = nil)
        async -> (AppStore, CallLog) {
        var deps = Demo.dependencies(.intelbrew, pace: 0, pinned: ["ruby"])
        let calls = CallLog()
        let demo = deps.streamRunner
        deps.streamRunner = FakeStreamRunner(log: calls) { args, out in
            if let hold { await hold(args) }
            return try await demo.stream("/usr/local/bin/brew", args, environment: [:], output: out)
        }
        let store = AppStore(deps: deps, settings: testSettings())
        await store.start()
        store.autoUpdate.calendar = utc
        store.autoUpdate.settings.enabled = true
        return (store, calls)
    }

    func upgrades(_ calls: CallLog) -> [[String]] {
        calls.calls.filter { $0.first == "upgrade" }
    }

    @Test func snoozeDuringDownloadStartsNoUpgrade() async throws {
        let gate = Latch()
        let (store, calls) = await rig { args in
            if args.first == "fetch" { await gate.wait() }
        }
        let updater = store.autoUpdate
        let task = Task { await updater.run(store: store, notifier: nil) }
        #expect(await waitUntil { updater.activity?.hasPrefix("Auto-update: downloading") == true })
        updater.rules.snooze(.untilResumed, now: Date())
        #expect(updater.rules.isSnoozed(now: Date()))
        gate.release()
        let run = try #require(await task.value)
        #expect(upgrades(calls).isEmpty, "snooze during the download must not start any upgrade")
        #expect(run.upgraded.isEmpty)
        #expect(run.note == "Stopped: auto-update was snoozed during the run")
        #expect(updater.settings.lastRun == run.startedAt, "the slot stays run, as when auto-update is turned off")
        #expect(!updater.quitRequested)
        #expect(!updater.isRunning)
    }

    @Test func snoozeBetweenUpgradeStepsStartsNoFurtherUpgrade() async throws {
        let gate = Latch()
        let (store, calls) = await rig { args in
            if args.first == "upgrade", args.last?.hasSuffix("/openssl@4") == true { await gate.wait() }
        }
        let updater = store.autoUpdate
        let task = Task { await updater.run(store: store, notifier: nil) }
        #expect(await waitUntil { updater.step?.name == "openssl@4" })
        updater.rules.snooze(.day, now: Date())
        gate.release()
        let run = try #require(await task.value)
        #expect(upgrades(calls).map { $0.last ?? "" } == ["homebrew/core/openssl@4"],
                "the upgrade underway finishes; later steps must not start")
        #expect(run.upgraded.map(\.name) == ["openssl@4"])
        #expect(run.failed.isEmpty)
        #expect(run.note == "Stopped: auto-update was snoozed during the run")
        #expect(calls.calls.filter { $0.first == "upgrade" && ($0.last ?? "").hasSuffix("/python@3.15") }.isEmpty)
        #expect(calls.calls.filter { $0.first == "upgrade" && ($0.last ?? "").hasSuffix("/sqlite") }.isEmpty)
        #expect(calls.calls.filter { $0.first == "upgrade" && ($0.last ?? "").hasSuffix("/xz") }.isEmpty)
        #expect(updater.settings.lastRun == run.startedAt)
        #expect(!updater.quitRequested)
    }

    @Test func snoozeDuringBrewUpdateStartsNoDownloadOrUpgrade() async throws {
        let gate = Latch()
        let (store, calls) = await rig { args in
            if args.first == "update" { await gate.wait() }
        }
        let updater = store.autoUpdate
        let task = Task { await updater.run(store: store, notifier: nil) }
        #expect(await waitUntil { updater.activity == "Auto-update: brew update" })
        updater.rules.snooze(.untilResumed, now: Date())
        gate.release()
        let run = try #require(await task.value)
        #expect(calls.calls.filter { $0.first == "fetch" }.isEmpty, "snooze during brew update must not start a download")
        #expect(upgrades(calls).isEmpty, "snooze during brew update must not start any upgrade")
        #expect(run.upgraded.isEmpty)
        #expect(run.note == "Stopped: auto-update was snoozed during the run")
    }
}
