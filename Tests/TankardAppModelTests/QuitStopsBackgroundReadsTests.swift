import Foundation
import Testing
import os
import TankardCore
@testable import TankardAppModel

// A quit during a vulnerability scan (or the sizes read) left that brew
// running: the next launch said "Homebrew is busy", waited for it and read
// every package again (e2e settings/2-relaunch, 13 of 18 runs).
@MainActor
struct QuitStopsBackgroundReadsTests {
    /// Holds the scan and the sizes read until they are cancelled, and
    /// records each cancellation the moment it arrives.
    final class HeldReads: CommandRunning, @unchecked Sendable {
        let fallback: FakeInfoRunner
        let started = CallLog(), cancelled = CallLog()
        init(fallback: FakeInfoRunner) { self.fallback = fallback }
        func run(_ executable: String, _ arguments: [String], environment: [String: String]) async throws -> ProcessResult {
            guard arguments == BrewClient.vulnsArguments || arguments == BrewClient.sizesArguments else {
                return try await fallback.run(executable, arguments, environment: environment)
            }
            return try await withTaskCancellationHandler {
                started.add(arguments)
                try await Task.sleep(for: .seconds(600))
                throw ProcessRunnerError.cancelled
            } onCancel: {
                cancelled.add(arguments)
            }
        }
    }

    @Test func quittingSignalsTheScanAndTheSizesReadBeforeItReturns() async throws {
        let info = FakeInfoRunner(log: CallLog(), info: demoIntelInfo())
        let held = HeldReads(fallback: info)
        let client = makeClient(held)
        let deps = AppStore.Dependencies(makeClient: { client }, streamRunner: FakeStreamRunner(log: CallLog()) { _, _ in 0 },
                                         cache: nil, logURL: nil, ttl: 3600, now: { Date() })
        let store = AppStore(deps: deps, settings: testSettings())
        await store.start()
        store.scanVulnerabilitiesNow()
        #expect(await waitUntil { held.started.calls.count == 2 })
        #expect(held.cancelled.calls.isEmpty)
        store.stopBackgroundReadsForQuit()
        // No await in between: the app exits right after this call.
        let ended = Set(held.cancelled.calls)
        #expect(ended == [BrewClient.vulnsArguments, BrewClient.sizesArguments])
        await store.insights.waitForIdle()
    }
}
