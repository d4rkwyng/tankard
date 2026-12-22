import Foundation
import os
import Testing
import TankardCore
@testable import TankardAppModel

// 0.9.4 (CI run 46210661019): Stop Now cancelled its ids one lock
// acquisition at a time (and the session in two calls), so the queue's
// worker could finish the stopped step and start the next one before that
// one's id was marked. A short next step then ran to the end.
//
// These tests force that window with no reliance on load. The canceller
// is held right after it cancelled the running task (`CancelWindow`),
// and the hold is a handshake: it ends only when the worker starts a job
// after the stopped one. Behind the cancelled ids there is always an
// uncancelled job (the queue tests' "bystander", the session tests'
// "sentinel") whose runner signals too. With the ids marked one by one,
// the worker starts the next cancelled step first and ends the hold; with
// all of them marked before the task is cancelled, it skips them and the
// sentinel ends the hold. Either way the hold ends by a signal, quickly.
// What tells the bug from the fix is the assertion that no cancelled
// step's command ran. A hold that reaches its bound (10 s) is recorded and
// fails the test, so a slow worker fails loudly instead of letting the
// canceller mark the remaining ids late and pass on the bug.
//
// Where the canceller is held: in `CommandQueue.afterRunningTaskCancel`
// (an internal hook of debug builds only, see there), or, for the one test
// that needs nothing from the queue, in the iterator of the id list it
// passes. That iterator
// holds only if the running task was already cancelled when the next id
// is asked for (its cancel handler notes it), so a `cancel` that reads
// the whole list first is never held, and one that cancels the task
// mid-list is held until the worker starts a later job, as above.
// (Not in the stopped step's `onCancel` handler: a task can't leave
// `withTaskCancellationHandler` while its handler runs, so the stopped
// step would not end and the worker would not move on.)
//
// The hook is compiled only `#if DEBUG` (a release build has no such
// symbol), so everything here that names it is under the same condition:
// `CancelWindow.install`, the queue tests that use the hook and both
// session tests. `swift test` is a debug build and runs all of them. The
// iterator test and the test below need no hook and are always compiled.
//
// One test has no hold and no sentinel: `cancelOfAListStillSkipsAnIdEnqueuedLater`
// checks a promise of `cancel(id)` (an id not enqueued yet is skipped
// when it arrives) and has no window to force.

/// Holds a canceller until the worker starts a job after the stopped one.
final class CancelWindow: Sendable {
    private struct Counts {
        var holds = 0
        var timeouts = 0
        var runningEntered = false
        var runningCancelled = false
    }
    private let next = DispatchSemaphore(value: 0)
    private let counts = OSAllocatedUnfairLock(initialState: Counts())
    /// Only a failure reaches this: every hold of a passing test ends by a
    /// signal.
    static let bound: DispatchTimeInterval = .seconds(30)

    /// How often a canceller was held.
    var holds: Int { counts.withLock { $0.holds } }
    /// How many holds reached `bound` (must be 0).
    var timeouts: Int { counts.withLock { $0.timeouts } }
    /// The stopped step's body is running inside its cancel handler.
    var runningEntered: Bool { counts.withLock { $0.runningEntered } }
    /// The stopped step's task was cancelled (its handler ran).
    var runningCancelled: Bool { counts.withLock { $0.runningCancelled } }

    /// Called on the canceller's thread, after the running task's cancel.
    func hold() {
        counts.withLock { $0.holds += 1 }
        if next.wait(timeout: .now() + Self.bound) == .timedOut {
            counts.withLock { $0.timeouts += 1 }
        }
    }

    /// A job after the stopped one started (a cancelled step or the sentinel).
    func laterJobStarted() { next.signal() }

    /// The stopped step's body: sleeps until its task is cancelled. Its
    /// cancel handler runs on the canceller's thread, inside `task.cancel()`.
    func runUntilStopped() async throws {
        try await withTaskCancellationHandler {
            counts.withLock { $0.runningEntered = true }
            try await sleepUntilCancelled()
        } onCancel: {
            counts.withLock { $0.runningCancelled = true }
        }
    }

    #if DEBUG
    /// Holds every cancel of `queue`'s running task.
    func install(on queue: CommandQueue) {
        queue.afterRunningTaskCancel.withLock { $0 = { [self] in hold() } }
    }
    #endif
}

/// An id list whose iterator, once the running id `after` was handed out
/// and that task was cancelled, holds the canceller before handing out
/// the next id.
struct HoldingIDs: Sequence {
    var ids: [UUID]
    var after: UUID
    var window: CancelWindow

    struct Iterator: IteratorProtocol {
        var rest: ArraySlice<UUID>
        var after: UUID
        var window: CancelWindow
        var last: UUID?
        mutating func next() -> UUID? {
            if last == after, window.runningCancelled { window.hold() }
            last = rest.popFirst()
            return last
        }
    }

    func makeIterator() -> Iterator { Iterator(rest: ids[...], after: after, window: window) }
}

extension CommandQueueTests {
    struct StopRace {
        var events: Events
        var ran: [String]
        var holds: Int
        var timeouts: Int
    }

    /// Enqueues `names` (the first one runs until it is stopped), then
    /// "bystander" (the sentinel: never cancelled, so the worker always
    /// reaches it), and cancels `groups` in one call, in that order. The
    /// canceller is held after the running task's cancel, by the queue's
    /// hook, or with `hook` false by the id list itself, until the worker
    /// starts any later job.
    func stopRace(_ names: [String], cancel groups: [[String]], hook: Bool = true) async throws -> StopRace {
        let log = CallLog()
        let window = CancelWindow()
        let running = names[0]
        let runner = FakeStreamRunner(log: log) { args, _ in
            if args.last == running { try await window.runUntilStopped() }
            window.laterJobStarted()
            return 0
        }
        let queue = CommandQueue(runner: runner)
        #if DEBUG
        if hook { window.install(on: queue) }
        #else
        try #require(!hook, "the queue's hook exists in debug builds only")
        #endif
        let events = Events()
        var enqueued: [String: UUID] = [:]
        for name in names + ["bystander"] {
            enqueued[name] = queue.enqueue(cmd(name)) { events.add(name, $0) }
        }
        let ids = enqueued
        // Its body is inside its cancel handler, so `task.cancel()` runs
        // that handler on the canceller's thread.
        try await waitFor(timeout: .seconds(10)) { window.runningEntered }
        try #require(queue.runningID == ids[running])
        let list = groups.flatMap { $0 }.map { ids[$0]! }
        if hook {
            queue.cancel(list)
        } else {
            queue.cancel(HoldingIDs(ids: list, after: ids[running]!, window: window))
        }
        try await waitFor(timeout: .seconds(10)) { events.terminal("bystander") != nil }
        return StopRace(events: events, ran: log.calls.map { $0.last! }, holds: window.holds, timeouts: window.timeouts)
    }

    /// `holds`: 1 for the hook (the running task is cancelled once).
    func expectOnlyTheRunningStepRan(_ r: StopRace, _ names: [String], holds: Int = 1) {
        #expect(r.timeouts == 0, "every hold ended because the worker started a later job, not by its bound")
        #expect(r.holds == holds, "the canceller was held \(holds) time(s), after the running task's cancel")
        #expect(r.ran == [names[0], "bystander"], "no cancelled step's command ran")
        for name in names {
            #expect(r.events.terminal(name) == .cancelled, "\(name)")
        }
        for name in names.dropFirst() {
            #expect(!r.events.all.contains { $0.0 == name && $0.1 == .started }, "\(name) never started")
        }
        // A step that was not in the list is not touched.
        #expect(r.events.terminal("bystander") == .finished(exitCode: 0))
    }

    #if DEBUG
    /// The running id first, as Stop Now lists a run's steps: the waiting
    /// ids after it are skipped although the worker moves on while the
    /// running task is being cancelled.
    @Test(.timeLimit(.minutes(1))) func cancelOfAListSkipsEveryWaitingIdWhenTheRunningIdIsFirst() async throws {
        let names = ["running", "w1", "w2"]
        let r = try await stopRace(names, cancel: [["running", "w1", "w2"]])
        expectOnlyTheRunningStepRan(r, names)
    }
    #endif

    /// The same with nothing from the queue: the id list's own iterator
    /// holds the canceller after the running id if that task is cancelled
    /// already. (Fails on a `cancel` that takes the ids one by one as it
    /// goes through the list.) A correct `cancel` has read the whole list
    /// before it cancels the task, so it is never held here.
    @Test(.timeLimit(.minutes(1))) func cancelOfAListSkipsEveryWaitingIdWhenTheListIsSlowAfterTheRunningId() async throws {
        let names = ["running", "w1", "w2"]
        let r = try await stopRace(names, cancel: [["running", "w1", "w2"]], hook: false)
        expectOnlyTheRunningStepRan(r, names, holds: 0)
    }

    #if DEBUG
    /// The running id between two waiting ones: the one listed after it is
    /// skipped too.
    @Test(.timeLimit(.minutes(1))) func cancelOfAListSkipsEveryWaitingIdWhenTheRunningIdIsInTheMiddle() async throws {
        let names = ["running", "w1", "w2"]
        let r = try await stopRace(names, cancel: [["w1", "running", "w2"]])
        expectOnlyTheRunningStepRan(r, names)
    }

    /// The running id last. (This order was never the bug: every waiting id
    /// is marked before the running task is cancelled, so the old code
    /// passes too, its hold ended by the bystander. It guards the fix.)
    @Test(.timeLimit(.minutes(1))) func cancelOfAListSkipsEveryWaitingIdWhenTheRunningIdIsLast() async throws {
        let names = ["running", "w1", "w2"]
        let r = try await stopRace(names, cancel: [["w1", "w2", "running"]])
        expectOnlyTheRunningStepRan(r, names)
    }

    /// Two groups in one call, as Stop Now passes a run's downloads and its
    /// steps: the running download is stopped and no id of either group
    /// starts.
    @Test(.timeLimit(.minutes(1))) func cancelOfTwoGroupsInOneCallSkipsEveryWaitingIdOfBoth() async throws {
        let names = ["fetch1", "fetch2", "step1", "step2"]
        let r = try await stopRace(names, cancel: [["fetch1", "fetch2"], ["step1", "step2"]])
        expectOnlyTheRunningStepRan(r, names)
    }
    #endif

    /// What `cancel(id)` promises holds for a list too: an id that is not
    /// enqueued yet is skipped when it arrives. (No hold: nothing runs
    /// between the cancel and the enqueue to force, so no sentinel.)
    @Test(.timeLimit(.minutes(1))) func cancelOfAListStillSkipsAnIdEnqueuedLater() async throws {
        let log = CallLog()
        let runner = FakeStreamRunner(log: log) { args, _ in
            if args.last == "running" { try await sleepUntilCancelled() }
            return 0
        }
        let queue = CommandQueue(runner: runner)
        let events = Events()
        let running = queue.enqueue(cmd("running")) { events.add("running", $0) }
        let later = UUID()
        try await waitFor(timeout: .seconds(10)) { queue.runningID == running }
        queue.cancel([running, later])
        queue.enqueue(cmd("later"), id: later) { events.add("later", $0) }
        queue.enqueue(cmd("after")) { events.add("after", $0) }
        try await waitFor(timeout: .seconds(10)) { events.terminal("after") != nil }
        #expect(events.terminal("running") == .cancelled)
        #expect(events.terminal("later") == .cancelled)
        #expect(events.terminal("after") == .finished(exitCode: 0))
        #expect(log.calls.map { $0.last! } == ["running", "after"])
    }
}

#if DEBUG
extension AppStoreTests {
    /// The sentinel: enqueued on the store's queue after every step of the
    /// run (a run enqueues its downloads and steps at once, at start),
    /// never cancelled. Its runner ends the canceller's hold when Stop Now
    /// skipped every later step.
    func enqueueSentinel(_ queue: CommandQueue, after steps: [UUID]) throws {
        try #require(Set(steps).isSubset(of: Set(queue.pendingIDs + [queue.runningID].compactMap { $0 })),
                     "the run's steps are all in the queue before the sentinel")
        queue.enqueue(QueuedCommand(executable: "/usr/local/bin/brew", arguments: ["sentinel"],
                                    environment: [:], display: "brew sentinel")) { _ in }
    }

    /// Stop Now during a run's first upgrade: the worker moves on while
    /// that step's task is being cancelled, and still no later step runs.
    /// (CI run 46210661019 saw the step after the stopped one end `.done`.)
    @Test(.timeLimit(.minutes(1))) func stopNowRunsNoLaterStepWhenTheQueueMovesOnDuringTheCancel() async throws {
        let window = CancelWindow()
        let upgrades = OSAllocatedUnfairLock(initialState: 0)
        let r = try rig { args, _ in
            if args.first == "sentinel" { window.laterJobStarted() }
            guard args.first == "upgrade" else { return 0 }
            let n = upgrades.withLock { $0 += 1; return $0 }
            if n == 1 { try await sleepUntilCancelled() }
            window.laterJobStarted()
            return 0
        }
        defer { try? FileManager.default.removeItem(at: r.dir) }
        window.install(on: r.store.queue)
        await r.store.start()
        let pkgs = Array(r.store.upgradable.filter(\.isManualUpgradeTarget).prefix(3))
        try #require(pkgs.count == 3)
        await r.store.startUpgrade(pkgs)
        let session = try #require(r.store.upgrade)
        try enqueueSentinel(r.store.queue, after: session.items.map(\.id))
        // `.started` applied: the step's task is running.
        try #require(await waitUntil { session.current?.id == session.items[0].id })
        session.stopNow()

        #expect(await waitUntil { session.isFinished })
        #expect(await waitUntil { r.log.count("sentinel") == 1 })
        #expect(window.timeouts == 0, "the hold ended because the worker started a later job, not by its bound")
        #expect(window.holds == 1, "the running step was stopped")
        #expect(session.items.map(\.state) == [.cancelled, .cancelled, .cancelled])
        #expect(upgrades.withLock { $0 } == 1)
        #expect(session.title == "Upgrade stopped")
    }

    /// Stop Now during the run's download: the download's id and the
    /// steps' ids are two groups. The download is stopped and no upgrade
    /// starts, although the worker moves on while the download's task is
    /// being cancelled.
    @Test(.timeLimit(.minutes(1))) func stopNowDuringTheDownloadRunsNoUpgrade() async throws {
        let window = CancelWindow()
        let r = try rig { args, _ in
            if args.first == "fetch" { try await sleepUntilCancelled() }
            if args.first == "upgrade" || args.first == "sentinel" { window.laterJobStarted() }
            return 0
        }
        defer { try? FileManager.default.removeItem(at: r.dir) }
        window.install(on: r.store.queue)
        await r.store.start()
        await r.store.startUpgrade()
        let session = try #require(r.store.upgrade)
        let fetchIDs = Set(session.fetchStates.keys)
        try #require(fetchIDs.count == 1)
        try #require(session.items.count > 1)
        try enqueueSentinel(r.store.queue, after: session.items.map(\.id))
        // `.started` applied: the download's task is running.
        try #require(await waitUntil { session.fetchStates.values.contains(.running) })
        session.stopNow()

        #expect(await waitUntil { session.isFinished })
        #expect(await waitUntil { r.log.count("sentinel") == 1 })
        #expect(window.timeouts == 0, "the hold ended because the worker started a later job, not by its bound")
        #expect(window.holds == 1, "the running download was stopped")
        #expect(r.log.count("fetch") == 1)
        #expect(r.log.count("upgrade") == 0)
        #expect(session.fetchStates.values.allSatisfy { $0 == .cancelled })
        #expect(session.items.allSatisfy { $0.state == .cancelled })
        #expect(session.title == "Upgrade stopped")
    }
}
#endif
