import Foundation
import os
import Testing
import TankardCore
@testable import TankardAppModel

// 0.8.9 (confirm run on 15, MED): with the quit event's "Quit anyway?"
// alert open, cancelling hiddenbar's password dialog wasn't recorded (a
// plain ✓), and the sheet froze at "5 of 17" until the alert closed.

private let packageRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

/// Serialized: the nested loops would run inside each other, and the held
/// main actor would starve the loop test's count.
@MainActor
@Suite(.serialized)
struct V089QuitAlertTests {
    static let helper = AdminPasswordTests.helper

    /// The main actor is held for the whole step (as the alert's modal loop
    /// held it): the step's events wait, the dialog is cancelled and brew
    /// exits meanwhile. The Cancel still belongs to that step.
    @Test func cancelWhileTheMainActorIsHeldIsStillRecorded() async throws {
        let cancels = OSAllocatedUnfairLock(initialState: 3) // earlier runs' cancels
        let brewExited = OSAllocatedUnfairLock(initialState: false)
        let runner = FakeStreamRunner(log: CallLog()) { args, out in
            guard args.first == "upgrade" else { return 0 }
            out(Data("==> Upgrading google-chrome\n==> Removing launchctl service com.google.keystone.agent\n".utf8))
            cancels.withLock { $0 += 1 } // the helper's mark, counted as brew exits
            out(Data("🍺  google-chrome was successfully upgraded!\n".utf8))
            brewExited.withLock { $0 = true }
            return 0
        }
        var deps = Demo.dependencies(.arm64, pace: 0)
        deps.appManagementGate = false
        deps.askpassHelper = Self.helper
        deps.streamRunner = runner
        deps.askpassFocus = AskpassFocus(find: { nil }, yield: { _ in }, cancelCount: { cancels.withLock { $0 } })
        let store = AppStore(deps: deps, settings: testSettings())
        await store.start()
        let chrome = try #require(store.packages.first { $0.name == "google-chrome" })
        store.startUpgrade([chrome])
        let session = try #require(store.upgrade)
        // Hold the main actor (no await) until brew has exited and the
        // queue has had time to send `.finished`.
        let deadline = Date().addingTimeInterval(60)
        while !brewExited.withLock({ $0 }), Date() < deadline { usleep(2_000) }
        usleep(200_000)
        #expect(session.items.first?.state == .waiting, "the events were applied while the main actor was held")
        await #expect(waitUntil { session.isFinished })
        let item = try #require(session.items.first)
        #expect(item.state == .done)
        #expect(session.sudoSkipped[item.id] == ["com.google.keystone.agent"])
    }

    /// 0.9.2 (CI run 45241315816, macos runner, 3 cores): the test above
    /// failed with no `sudoSkipped`. The session enqueued its steps in its
    /// init and the store gave it `passwordFocus` (the cancel count) only
    /// after that: when the queue sent `.started` in between, the event
    /// carried no count and the Cancel went unrecorded. Forced here: the
    /// store's `upgrade` assignment (its init done, the steps enqueued)
    /// holds the main actor until brew has exited.
    @Test func aStepTheQueueStartsBeforeTheStoreReturnsStillHasItsCount() async throws {
        let cancels = OSAllocatedUnfairLock(initialState: 3)
        let brewExited = OSAllocatedUnfairLock(initialState: false)
        let runner = FakeStreamRunner(log: CallLog()) { args, out in
            guard args.first == "upgrade" else { return 0 }
            out(Data("==> Removing launchctl service com.google.keystone.agent\n".utf8))
            cancels.withLock { $0 += 1 }
            brewExited.withLock { $0 = true }
            return 0
        }
        var deps = Demo.dependencies(.arm64, pace: 0)
        deps.appManagementGate = false
        deps.askpassHelper = Self.helper
        deps.streamRunner = runner
        deps.askpassFocus = AskpassFocus(find: { nil }, yield: { _ in }, cancelCount: { cancels.withLock { $0 } })
        let store = AppStore(deps: deps, settings: testSettings())
        await store.start()
        let chrome = try #require(store.packages.first { $0.name == "google-chrome" })
        let held = OSAllocatedUnfairLock(initialState: false)
        // Called synchronously as `upgrade` is about to change: the new
        // session exists and its steps are in the queue.
        withObservationTracking { _ = store.upgrade } onChange: {
            let deadline = Date().addingTimeInterval(60)
            while !brewExited.withLock({ $0 }), Date() < deadline { usleep(2_000) }
            held.withLock { $0 = true }
        }
        store.startUpgrade([chrome])
        #expect(held.withLock { $0 } && brewExited.withLock { $0 }, "brew ran while the store was still setting up the session")
        let session = try #require(store.upgrade)
        await #expect(waitUntil { session.isFinished })
        let item = try #require(session.items.first)
        #expect(item.state == .done)
        #expect(session.sudoSkipped[item.id] == ["com.google.keystone.agent"])
    }

    // The quit question's alert: a modal loop entered from a run-loop block
    // leaves the main actor free; entered from a main-actor task, it doesn't.

    /// Spins the main run loop for `seconds` (a modal loop's stand-in) and
    /// counts the main-actor jobs that ran meanwhile. With `stopAt`, it
    /// returns as soon as that many have run, so `seconds` is only a cap.
    static func nestedLoopCountsMainActorJobs(seconds: Double, stopAt: Int = .max) -> Int {
        let ran = OSAllocatedUnfairLock(initialState: 0)
        let end = Date().addingTimeInterval(seconds)
        // Produce hops until the same deadline (or cancellation), so the
        // `seconds` cap governs both the producer and the nested loop.
        let producer = Task.detached {
            while !Task.isCancelled, Date() < end {
                try? await Task.sleep(for: .milliseconds(10))
                await MainActor.run { ran.withLock { $0 += 1 } }
            }
        }
        while Date() < end, ran.withLock({ $0 }) < stopAt {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
        }
        producer.cancel()
        return ran.withLock { $0 }
    }

    @Test func aModalLoopFromARunLoopBlockLeavesTheMainActorFree() async throws {
        // Only meaningful when the main run loop is running (it is under
        // `swift test`); the block is the one the quit event now uses.
        // Runs until 5 jobs land (30 s cap), not a fixed 0.6 s: under the
        // full suite on GitHub's macos-15 runner (3 slow cores, Swift 6.1.2,
        // run 45036992170) only 4 hops landed in 0.6 s. A free main actor
        // still has to let 5 through; a held one (below) lets none.
        let result = OSAllocatedUnfairLock<Int?>(initialState: nil)
        RunLoopPerform.onMain { @MainActor in
            let n = Self.nestedLoopCountsMainActorJobs(seconds: 30, stopAt: 5)
            result.withLock { $0 = n }
        }
        await #expect(waitUntil { result.withLock { $0 } != nil })
        let n = try #require(result.withLock { $0 })
        #expect(n >= 5, "main-actor jobs during the nested loop: \(n)")
    }

    /// tank-astra-48: the test above calls `RunLoopPerform.onMain` itself, so
    /// changing the quit event's call site back to a main-actor Task would
    /// still pass it. This one pins the call site: the alert and its modal
    /// loop start from inside the run-loop block, never from a Task.
    @Test func theQuitEventStartsTheAlertFromARunLoopBlockNotATask() throws {
        let src = try String(contentsOf: packageRoot.appendingPathComponent("Sources/TankardApp/QuitGuardViews.swift"), encoding: .utf8)
        let begin = try #require(src.range(of: "static func handleQuitEvent(reasonCode: UInt32?) {"))
        let end = try #require(src.range(of: "/// Closes every sheet", range: begin.upperBound..<src.endIndex))
        let body = String(src[begin.upperBound..<end.lowerBound])
        let code = body.split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }.joined(separator: "\n")
        let call = try #require(code.range(of: "RunLoopPerform.onMain {"), "the quit event uses the run-loop block")
        // The block's own braces: where it ends.
        var depth = 1
        var i = call.upperBound
        while i < code.endIndex, depth > 0 {
            if code[i] == "{" { depth += 1 } else if code[i] == "}" { depth -= 1 }
            i = code.index(after: i)
        }
        try #require(depth == 0, "the block is closed")
        let block = String(code[call.upperBound..<i])
        let outside = String(code[code.startIndex..<call.lowerBound]) + String(code[i...])
        #expect(block.contains("quit(.appleEvent(reason))"), "the quit starts inside the run-loop block")
        #expect(!outside.contains("quit(.appleEvent"), "and nowhere outside it")
        let scheduled = try Regex(#"\bTask\b|DispatchQueue|MainActor\.run|\.async\b|\.sync\b"#)
        #expect(code.firstMatch(of: scheduled) == nil, "no Task or main-queue job around the alert")
    }

    /// The root cause, kept as a check: the same loop inside a main-actor
    /// Task (a main-queue job) lets no other main-actor job run.
    @Test func aModalLoopInsideAMainActorTaskHoldsTheMainActor() async throws {
        let n = await Task { @MainActor in Self.nestedLoopCountsMainActorJobs(seconds: 0.6) }.value
        #expect(n == 0, "main-actor jobs during the nested loop: \(n)")
    }
}
