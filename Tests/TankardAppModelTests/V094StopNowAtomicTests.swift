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
// These tests force that window with no reliance on load: the canceller
// is held right after it cancelled the running task, until another step's
// runner is called or a short bound passes (`CancelWindow`). With the ids
// marked one by one, the worker starts the next step in that time, every
// time. With all of them marked before the task is cancelled, no step can
// start and the bound passes. What is asserted is that no later step ran,
// never how the wait ended.
//
// Where the canceller is held: in `CommandQueue.afterRunningTaskCancel`
// (an internal hook, see there), or, for the one test that needs nothing
// from the queue, in the iterator of the id list it passes.
// (Not in the stopped step's `onCancel` handler: a task can't leave
// `withTaskCancellationHandler` while its handler runs, so the stopped
// step would not end and the worker would not move on.)

/// Holds a canceller until another step starts, for at most `bound`.
final class CancelWindow: Sendable {
    private let next = DispatchSemaphore(value: 0)
    private let entered = OSAllocatedUnfairLock(initialState: 0)
    /// How long the canceller is held when no step starts (the pass case).
    static let bound: DispatchTimeInterval = .seconds(2)

    /// How often a canceller was held.
    var holds: Int { entered.withLock { $0 } }

    /// Called on the canceller's thread, after the running task's cancel.
    func hold() {
        entered.withLock { $0 += 1 }
        _ = next.wait(timeout: .now() + Self.bound)
    }

    /// Another step's runner was called.
    func otherStepStarted() { next.signal() }

    /// Holds every cancel of `queue`'s running task.
    func install(on queue: CommandQueue) {
        queue.afterRunningTaskCancel.withLock { $0 = { [self] in hold() } }
    }
}

/// An id list whose iterator holds the canceller once, right after it
/// handed out `after` (the running id): what the caller does with that id
/// has happened by the time the next one is asked for.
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
            if last == after { window.hold() }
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
    }

    /// Enqueues `names` (the first one runs until it is stopped), then
    /// "bystander", and cancels `groups` in one call, in that order. The
    /// canceller is held after the running task's cancel: by the queue's
    /// hook, or with `hook` false by the id list itself.
    func stopRace(_ names: [String], cancel groups: [[String]], hook: Bool = true) async throws -> StopRace {
        let log = CallLog()
        let window = CancelWindow()
        let running = names[0]
        let runner = FakeStreamRunner(log: log) { args, _ in
            if args.last == running { try await sleepUntilCancelled() }
            window.otherStepStarted()
            return 0
        }
        let queue = CommandQueue(runner: runner)
        if hook { window.install(on: queue) }
        let events = Events()
        var enqueued: [String: UUID] = [:]
        for name in names + ["bystander"] {
            enqueued[name] = queue.enqueue(cmd(name)) { events.add(name, $0) }
        }
        let ids = enqueued
        // `.started` is sent from inside the running task.
        try await waitFor(timeout: .seconds(10)) { events.all.contains { $0.1 == .started } }
        try #require(queue.runningID == ids[running])
        let list = groups.flatMap { $0 }.map { ids[$0]! }
        if hook {
            queue.cancel(list)
        } else {
            queue.cancel(HoldingIDs(ids: list, after: ids[running]!, window: window))
        }
        try await waitFor(timeout: .seconds(10)) { events.terminal("bystander") != nil }
        return StopRace(events: events, ran: log.calls.map { $0.last! }, holds: window.holds)
    }

    func expectOnlyTheRunningStepRan(_ r: StopRace, _ names: [String]) {
        #expect(r.holds == 1, "the canceller was held once, after the running task's cancel")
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

    /// The running id first, as Stop Now lists a run's steps: the waiting
    /// ids after it are skipped although the worker moves on while the
    /// running task is being cancelled.
    @Test(.timeLimit(.minutes(1))) func cancelOfAListSkipsEveryWaitingIdWhenTheRunningIdIsFirst() async throws {
        let names = ["running", "w1", "w2"]
        let r = try await stopRace(names, cancel: [["running", "w1", "w2"]])
        expectOnlyTheRunningStepRan(r, names)
    }

    /// The same with nothing from the queue: the id list's own iterator
    /// holds the canceller after the running id. (Fails on a `cancel` that
    /// takes the ids one by one as it goes through the list.)
    @Test(.timeLimit(.minutes(1))) func cancelOfAListSkipsEveryWaitingIdWhenTheListIsSlowAfterTheRunningId() async throws {
        let names = ["running", "w1", "w2"]
        let r = try await stopRace(names, cancel: [["running", "w1", "w2"]], hook: false)
        expectOnlyTheRunningStepRan(r, names)
    }

    /// The running id between two waiting ones: the one listed after it is
    /// skipped too.
    @Test(.timeLimit(.minutes(1))) func cancelOfAListSkipsEveryWaitingIdWhenTheRunningIdIsInTheMiddle() async throws {
        let names = ["running", "w1", "w2"]
        let r = try await stopRace(names, cancel: [["w1", "running", "w2"]])
        expectOnlyTheRunningStepRan(r, names)
    }

    /// The running id last. (This order was never the bug: every waiting id
    /// is marked before the running task is cancelled. It guards the fix.)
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

    /// What `cancel(id)` promises holds for a list too: an id that is not
    /// enqueued yet is skipped when it arrives.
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

extension AppStoreTests {
    /// Stop Now during a run's first upgrade: the worker moves on while
    /// that step's task is being cancelled, and still no later step runs.
    /// (CI run 46210661019 saw the step after the stopped one end `.done`.)
    @Test(.timeLimit(.minutes(1))) func stopNowRunsNoLaterStepWhenTheQueueMovesOnDuringTheCancel() async throws {
        let window = CancelWindow()
        let upgrades = OSAllocatedUnfairLock(initialState: 0)
        let r = try rig { args, _ in
            guard args.first == "upgrade" else { return 0 }
            let n = upgrades.withLock { $0 += 1; return $0 }
            if n == 1 { try await sleepUntilCancelled() }
            window.otherStepStarted()
            return 0
        }
        defer { try? FileManager.default.removeItem(at: r.dir) }
        window.install(on: r.store.queue)
        await r.store.start()
        let pkgs = Array(r.store.upgradable.filter(\.isManualUpgradeTarget).prefix(3))
        try #require(pkgs.count == 3)
        r.store.startUpgrade(pkgs)
        let session = try #require(r.store.upgrade)
        // `.started` applied: the step's task is running.
        try #require(await waitUntil { session.current?.id == session.items[0].id })
        session.stopNow()

        #expect(await waitUntil { session.isFinished })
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
            if args.first == "upgrade" { window.otherStepStarted() }
            return 0
        }
        defer { try? FileManager.default.removeItem(at: r.dir) }
        window.install(on: r.store.queue)
        await r.store.start()
        r.store.startUpgrade()
        let session = try #require(r.store.upgrade)
        let fetchIDs = Set(session.fetchStates.keys)
        try #require(fetchIDs.count == 1)
        try #require(session.items.count > 1)
        // `.started` applied: the download's task is running.
        try #require(await waitUntil { session.fetchStates.values.contains(.running) })
        session.stopNow()

        #expect(await waitUntil { session.isFinished })
        #expect(window.holds == 1, "the running download was stopped")
        #expect(r.log.count("fetch") == 1)
        #expect(r.log.count("upgrade") == 0)
        #expect(session.fetchStates.values.allSatisfy { $0 == .cancelled })
        #expect(session.items.allSatisfy { $0.state == .cancelled })
        #expect(session.title == "Upgrade stopped")
    }
}
