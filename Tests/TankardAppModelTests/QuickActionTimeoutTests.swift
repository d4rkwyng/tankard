import Foundation
import Testing
import TankardCore
@testable import TankardAppModel

// A hung quick action (`brew services restart` of a service that never
// exits, for example) used to leave `quickAction` set, so every later
// Homebrew command refused to start. Timeout and Stop both cancel the
// queued command, clear `quickAction`, and unlock the queue.
@MainActor
struct QuickActionTimeoutTests {
    func rig(timeout: TimeInterval,
             hang: @escaping @Sendable ([String]) -> Bool) -> (AppStore, CallLog, Latch) {
        let log = CallLog()
        let started = Latch()
        let client = makeClient(FakeInfoRunner(log: log, info: demoIntelInfo()))
        let runner = FakeStreamRunner(log: log) { args, output in
            if hang(args) {
                started.release()
                try await sleepUntilCancelled()
            }
            output(Data("ok\n".utf8))
            return 0
        }
        var deps = AppStore.Dependencies(makeClient: { client }, streamRunner: runner, cache: nil, logURL: nil)
        deps.quickActionTimeout = timeout
        return (AppStore(deps: deps), log, started)
    }

    @Test func hungQuickActionTimesOutAndUnlocksTheQueue() async throws {
        // Long enough that a loaded CI runner can observe `quickAction`
        // before the limit fires. 0.3 s timed out on GitHub's macos-15
        // runner while the rest of the suite was still running.
        let (store, log, started) = rig(timeout: 8) { $0.starts(with: ["services", "restart"]) }
        await store.start()
        let hung = Task { await store.runQuick(["services", "restart", "--", "php"]) }
        await started.wait()
        try #require(await waitUntil { store.quickAction?.hasPrefix("brew services restart") == true })
        #expect(store.isBusy)
        let blocked = await store.runQuick(["pin", "--formula", "homebrew/core/xz"])
        #expect(blocked == nil)
        #expect(store.busyNotice?.contains("still running") == true)

        let result = try #require(await hung.value)
        #expect(result.timedOut)
        #expect(result.failed)
        #expect(!result.stopped)
        #expect(result.lines.contains { $0.contains("timed out") })
        #expect(store.quickAction == nil)
        #expect(!store.isBusy)

        #expect(await waitUntil { store.history.entries.contains { $0.timedOut == true } })
        let entry = try #require(store.history.entries.first { $0.arguments.starts(with: ["services", "restart"]) })
        #expect(entry.timedOut == true)
        #expect(entry.outcome == .failed)
        #expect(entry.resultText == "timed out")
        #expect(entry.canRetry)
        #expect(entry.outputTail.contains { $0.contains("timed out") })

        let pin = try #require(await store.runQuick(["pin", "--formula", "homebrew/core/xz"]))
        #expect(!pin.failed)
        #expect(pin.exitCode == 0)
        #expect(log.calls.contains(["pin", "--formula", "homebrew/core/xz"]))
        #expect(store.quickAction == nil)
    }

    @Test func stopCancelsAHungQuickActionAndUnlocksTheQueue() async throws {
        let (store, log, started) = rig(timeout: 30) { $0.starts(with: ["services", "restart"]) }
        await store.start()
        let hung = Task { await store.runQuick(["services", "restart", "--", "php"]) }
        await started.wait()
        try #require(await waitUntil { store.quickAction?.hasPrefix("brew services restart") == true })
        store.stopQuickAction()

        let result = try #require(await hung.value)
        #expect(result.stopped)
        #expect(!result.timedOut)
        #expect(!result.failed)
        #expect(store.quickAction == nil)
        #expect(!store.isBusy)

        #expect(await waitUntil { store.history.entries.contains { $0.arguments.starts(with: ["services", "restart"]) } })
        let entry = try #require(store.history.entries.first { $0.arguments.starts(with: ["services", "restart"]) })
        #expect(entry.outcome == .cancelled)
        #expect(entry.resultText == "stopped")
        #expect(entry.timedOut != true)

        let pin = try #require(await store.runQuick(["pin", "--formula", "homebrew/core/xz"]))
        #expect(!pin.failed)
        #expect(log.calls.contains(["pin", "--formula", "homebrew/core/xz"]))
        #expect(store.quickAction == nil)
    }

    @Test func aQuickActionThatFinishesInTimeIsNotTimedOut() async throws {
        let (store, _, _) = rig(timeout: 5) { _ in false }
        await store.start()
        let result = try #require(await store.runQuick(["services", "restart", "--", "php"]))
        #expect(!result.timedOut)
        #expect(!result.stopped)
        #expect(!result.failed)
        #expect(store.quickAction == nil)
        #expect(await waitUntil { store.history.entries.contains { $0.arguments.starts(with: ["services", "restart"]) } })
        let entry = try #require(store.history.entries.first { $0.arguments.starts(with: ["services", "restart"]) })
        #expect(entry.outcome == .succeeded)
        #expect(entry.timedOut != true)
    }

    @Test func timeoutErrorNamesTheAction() {
        let args = ["services", "restart", "--", "php"]
        let result = QuickResult(exitCode: -1,
                                 lines: [AppStore.quickTimeoutMessage(BrewCommands.display(args))],
                                 arguments: args, timedOut: true)
        let error = AppStore.quickError(verb: "Restart", name: "php", args: args, result: result)
        #expect(error.title == "Restart php timed out")
        #expect(error.detail.contains("timed out"))
        #expect(error.terminalCommand == "brew services restart -- php")
    }
}
