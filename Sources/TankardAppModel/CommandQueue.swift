import AskpassSupport
import Foundation
import os
import TankardCore

/// A command for the queue: literal argv plus the exact environment.
public struct QueuedCommand: Sendable, Equatable {
    public var executable: String
    public var arguments: [String]
    public var environment: [String: String]
    /// What the user sees and can copy: `brew upgrade --formula homebrew/core/xz`.
    /// The environment Tankard always sets and internal flags are not part
    /// of it; a variable from a setting the user chose is (0.4:
    /// `HOMEBREW_NO_UPGRADE_QUIT_CASKS=1 brew upgrade --cask …`).
    public var display: String

    public init(executable: String, arguments: [String], environment: [String: String], display: String) {
        self.executable = executable
        self.arguments = arguments
        self.environment = environment
        self.display = display
    }
}

public enum CommandEvent: Sendable, Equatable {
    case started
    case output(Data)
    case finished(exitCode: Int32)
    /// Cancelled before it started, or stopped while running.
    case cancelled
    /// Could not be started (missing executable, ...).
    case failed(String)
    /// 0.8: not run because its skip check, made right before it would
    /// start, said so (the reason). Not a failure: a chain goes on.
    case skipped(String)
    /// 0.8.3: the command failed on brew's lock (another brew holds it) and
    /// waits for it (the holder, "pid command", or "" when not known); nil:
    /// the lock is free and the command runs again (its output starts over).
    case lockWait(String?)
    /// 0.9.7: what Stop Now is doing to the running command (held while
    /// brew changes a package, interrupted at a safe point, waiting for
    /// brew's process group, still running, ended). Before `.cancelled`.
    case stopProgress(StopProgress)
}

/// A strict FIFO queue for brew commands that change things (update,
/// upgrade). Exactly one runs at a time, in the order `enqueue` was called.
///
/// Why not just an actor: an actor is re-entrant, so two `await`ing callers
/// can interleave at every suspension point and nothing stops a second brew
/// from starting while the first is still running. Here `enqueue` is
/// synchronous (its order is the call order), jobs go into an `AsyncStream`,
/// and a single worker task runs each one to completion before taking the
/// next.
///
/// Read-only queries (`brew info`, git) do not use the queue.
public final class CommandQueue: Sendable {
    public typealias Handler = @Sendable (CommandEvent) -> Void
    /// 0.6: sees every command's events (History), before its handler.
    public typealias Observer = @Sendable (UUID, QueuedCommand, CommandEvent) -> Void

    /// 0.7: checked right before a command would start; a non-nil result
    /// is why it must not run (it ends as `.failed` with that message).
    public typealias Precondition = @Sendable () -> String?
    /// 0.8: checked right before a command would start, after everything
    /// before it finished; a non-nil result skips it (`.skipped`, with
    /// that reason). For checks that read brew again (they may take a while).
    public typealias SkipCheck = @Sendable () async -> String?

    struct Job: Sendable {
        var id: UUID
        var command: QueuedCommand
        var precondition: Precondition?
        /// 0.9.4: checked inside the step's task right before each start
        /// of the process (the first and every lock retry); a non-nil
        /// result stops it there and it ends as `.failed` with that message.
        var launchCheck: Precondition?
        var skipCheck: SkipCheck?
        var lockWait: BrewLockWait?
        /// 0.9.7: the plan builds this step's formula from source (Stop Now
        /// may interrupt its build, StopSafety.swift).
        var formulaBuild: (@Sendable () -> Bool)?
        var handler: Handler
    }

    struct State {
        var pending: [UUID] = []
        var cancelled: Set<UUID> = []
        var running: (id: UUID, task: Task<Int32, Error>)?
        /// 0.9.15 (tank-astra-98): every id the queue has begun, so Stop
        /// After Current can spare a rollback chain whose uninstall already
        /// started even after that uninstall has finished.
        var started: Set<UUID> = []
        /// 0.9.7: the running command's stop is held (brew is finishing a
        /// package) or waits for brew's process group.
        var holding = false
        /// 0.9.7 (round 3): the brew that stop watches.
        var heldBrew: HeldBrew?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let continuation: AsyncStream<Job>.Continuation
    private let worker: Task<Void, Never>
    private let observer: Observer?

    #if DEBUG
    /// Test hook, debug builds only: called on the canceller's thread right
    /// after `cancel` cancelled the running command's task, with no lock
    /// held. Never set by the app. V094StopNowAtomicTests holds the
    /// canceller here until the worker has moved on, to show that every
    /// waiting id of the same `cancel` call was marked before. A release
    /// build has neither the property nor its call in `cancel`, so every
    /// use, in Sources and in Tests, must be under `#if DEBUG` too.
    let afterRunningTaskCancel = OSAllocatedUnfairLock<(@Sendable () -> Void)?>(initialState: nil)
    /// Test hook, debug builds only: called on the canceller's thread at
    /// the start of `cancelIfWaiting(_:sparingBegun:)`, before the queue
    /// state is read. Never set by the app.
    let beforeStopDecision = OSAllocatedUnfairLock<(@Sendable () -> Void)?>(initialState: nil)
    #endif

    /// 0.9.12 (g44 #1, structural gate): Tankard's own password helper (the
    /// path), to recognise a command that would ask through its dialog.
    let ownAskpass: String?
    /// 0.9.12 (g44 #1, structural gate): called with each command refused
    /// because it would ask for the password with no precondition. Tests
    /// install it to see the violation; with none installed, a debug build
    /// stops at an assertionFailure.
    let unguardedSudoHook = OSAllocatedUnfairLock<(@Sendable (QueuedCommand) -> Void)?>(initialState: nil)

    /// The refusal's words (the step ends `.failed` with them).
    static let unguardedSudoMessage = "Tankard didn't start this step: it would ask for your password without its last check of your Homebrew settings. Please report this."

    public init(runner: StreamingCommandRunning, observer: Observer? = nil, ownAskpass: String? = nil) {
        self.ownAskpass = ownAskpass
        self.observer = observer
        let (stream, continuation) = AsyncStream.makeStream(of: Job.self, bufferingPolicy: .unbounded)
        self.continuation = continuation
        let state = self.state
        worker = Task.detached(priority: .userInitiated) {
            for await job in stream {
                await Self.execute(job, runner: runner, state: state)
            }
        }
    }

    deinit {
        continuation.finish()
        worker.cancel()
    }

    /// Adds a command at the back of the queue and returns its id. Events
    /// for it arrive on `handler`, from a background thread.
    @discardableResult
    public func enqueue(_ command: QueuedCommand, id: UUID = UUID(), precondition: Precondition? = nil,
                        launchCheck: Precondition? = nil, skipCheck: SkipCheck? = nil, lockWait: BrewLockWait? = nil,
                        formulaBuild: (@Sendable () -> Bool)? = nil,
                        handler: @escaping Handler) -> UUID {
        var handler = handler
        // 0.9.12 (g44 #1, structural gate): a command that would ask for the
        // password through Tankard's own dialog runs only with a
        // precondition (its last look at brew.env right before it starts).
        // Without one it is refused as the job's precondition, so it ends
        // `.failed` in its turn and no process starts.
        var precondition = precondition
        if precondition == nil, asksThroughOwnDialog(command) {
            let hook = unguardedSudoHook.withLock { $0 }
            if let hook {
                hook(command)
            } else {
                assertionFailure("CommandQueue: \(command.display) would ask for the password with no precondition")
            }
            let message = Self.unguardedSudoMessage
            precondition = { message }
        }
        if let observer {
            let inner = handler
            handler = { event in
                observer(id, command, event)
                inner(event)
            }
        }
        // Append and yield under the lock, so the stream order is exactly
        // the order of enqueue calls even from different threads.
        state.withLockUnchecked { s in
            s.pending.append(id)
            continuation.yield(Job(id: id, command: command, precondition: precondition, launchCheck: launchCheck,
                                   skipCheck: skipCheck, lockWait: lockWait, formulaBuild: formulaBuild, handler: handler))
        }
        return id
    }

    /// 0.9.12 (g44 #1, structural gate): a cask change (it may run sudo)
    /// whose environment carries Tankard's own password helper: its
    /// SUDO_ASKPASS is `ownAskpass` (symlinks resolved, as
    /// ForeignAskpass.detect compares them), or it has the dialog's context
    /// variable, which only Tankard's own environment sets
    /// (Askpass.environment). Automatic updates carry neither.
    func asksThroughOwnDialog(_ command: QueuedCommand) -> Bool {
        guard AdminPassword.mayNeedSudo(command.arguments),
              let helper = command.environment[Askpass.askpassKey], !helper.isEmpty else { return false }
        if command.environment[Askpass.contextKey] != nil { return true }
        guard let own = ownAskpass, !own.isEmpty else { return false }
        let resolve = { (p: String) in URL(fileURLWithPath: p).resolvingSymlinksInPath().path }
        return helper == own || resolve(helper) == resolve(own)
    }

    /// Runs `command` through the queue and waits for it. The output
    /// arrives on `output`. Returns the exit code; throws on cancel or spawn
    /// failure.
    public func run(_ command: QueuedCommand, output: @escaping @Sendable (Data) -> Void = { _ in }) async throws -> Int32 {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Int32, Error>) in
            enqueue(command) { event in
                switch event {
                case .started: break
                case .output(let d): output(d)
                case .finished(let code): cont.resume(returning: code)
                case .cancelled: cont.resume(throwing: ProcessRunnerError.cancelled)
                case .failed(let message): cont.resume(throwing: CommandQueueError.failed(message))
                case .skipped: cont.resume(throwing: ProcessRunnerError.cancelled)
                case .lockWait, .stopProgress: break
                }
            }
        }
    }

    /// Cancels one command: skipped if still waiting, its process group
    /// stopped if running. 0.8.6: also when it hasn't been enqueued yet: a
    /// chain's first step can fail (a precondition refusal is instant)
    /// while its later steps are still being enqueued, and that cancel
    /// must still skip them. An id that never arrives costs one set entry.
    public func cancel(_ id: UUID) {
        cancel(CollectionOfOne(id))
    }

    /// Cancels several commands as one step. 0.9.4 (CI run 46210661019):
    /// every waiting id is marked in the same lock acquisition that picks
    /// the running one's task, and that task is cancelled only after. Taken
    /// one id at a time, the worker could end the stopped command and start
    /// the next id before it was marked: a short step ran to the end after
    /// Stop Now. Ids of several groups (a run's downloads and its steps)
    /// go in one call for the same reason.
    public func cancel(_ ids: some Sequence<UUID>) {
        // Read outside the lock: a sequence may run the caller's code.
        let ids = Array(ids)
        let task: Task<Int32, Error>? = state.withLockUnchecked { s in
            var task: Task<Int32, Error>?
            for id in ids {
                if s.running?.id == id { task = s.running?.task } else { s.cancelled.insert(id) }
            }
            return task
        }
        guard let task else { return }
        task.cancel()
        #if DEBUG
        afterRunningTaskCancel.withLock { $0 }?()
        #endif
    }

    /// 0.9.2: skips a command that hasn't started; one the queue is
    /// running already runs to the end. For Stop After Current, whose
    /// "waiting" comes from the main actor's copy of the states: the queue
    /// may have started that command before its `.started` arrived there.
    public func cancelIfWaiting(_ ids: some Sequence<UUID>) {
        state.withLockUnchecked { s in
            for id in ids where s.running?.id != id { s.cancelled.insert(id) }
        }
    }

    /// 0.9.15 (tank-astra-98): Stop After Current for a restore. A rollback
    /// chain that has already begun (any of its ids is running or has
    /// started) is spared, so a finished uninstall is not left without its
    /// link. Every other waiting id is cancelled. The spare-or-cancel
    /// decision is one lock acquisition.
    public func cancelIfWaiting(_ ids: some Sequence<UUID>, sparingBegun chains: [[UUID]]) {
        let ids = Array(ids)
        #if DEBUG
        beforeStopDecision.withLock { $0 }?()
        #endif
        state.withLockUnchecked { s in
            var begun = s.started
            if let running = s.running?.id { begun.insert(running) }
            var spared: Set<UUID> = []
            for chain in chains where chain.contains(where: { begun.contains($0) }) {
                spared.formUnion(chain)
            }
            for id in ids where s.running?.id != id && !spared.contains(id) {
                s.cancelled.insert(id)
            }
        }
    }

    /// Ids waiting to run, in order (not including the running one).
    public var pendingIDs: [UUID] { state.withLockUnchecked { $0.pending } }
    public var runningID: UUID? { state.withLockUnchecked { $0.running?.id } }
    /// 0.9.7: Stop Now is letting the running brew finish its package (or
    /// waits for what it started). Quit waits for it instead of giving up
    /// after its limit: Tankard gone, brew's next write to its closed pipe
    /// would end it mid-install.
    public var isHoldingStop: Bool { state.withLockUnchecked { $0.holding } }
    /// 0.9.7 (round 3): the brew a held stop waits for (pid + start time).
    public var heldBrew: HeldBrew? { state.withLockUnchecked { $0.holding ? $0.heldBrew : nil } }

    private static func execute(_ job: Job, runner: StreamingCommandRunning, state: OSAllocatedUnfairLock<State>) async {
        let handler = job.handler
        let command = job.command
        // Checked now, when everything before it in the queue has finished
        // (outside the lock: it may touch the disk).
        let refusal = job.precondition?()
        // A skip check only for a job still meant to run (it may run brew).
        let skip: String?
        if refusal == nil, let check = job.skipCheck, !state.withLockUnchecked({ $0.cancelled.contains(job.id) }) {
            skip = await check()
        } else {
            skip = nil
        }
        // Decide skip-or-start under one lock, so a cancel can't fall
        // between the check and the task being registered as running.
        var refused = false
        var skipped = false
        let task: Task<Int32, Error>? = state.withLockUnchecked { s in
            s.pending.removeAll { $0 == job.id }
            if s.cancelled.remove(job.id) != nil { return nil }
            if refusal != nil {
                refused = true
                return nil
            }
            if skip != nil {
                skipped = true
                return nil
            }
            let lockWait = job.lockWait
            let launchCheck = job.launchCheck
            let precondition = job.precondition
            let context = Self.stopContext(formulaBuild: job.formulaBuild, state: state, handler: handler)
            let t = Task<Int32, Error> {
                // Sent from inside the task so it always precedes any output.
                handler(.started)
                return try await StopContext.$current.withValue(context) {
                    guard let lockWait else {
                        try Self.checkLaunch(launchCheck)
                        return try await runner.stream(command.executable, command.arguments, environment: command.environment) { data in
                            handler(.output(data))
                        }
                    }
                    return try await Self.runWaitingForLock(command, runner: runner, wait: lockWait, precondition: precondition,
                                                            launchCheck: launchCheck, handler: handler)
                }
            }
            s.running = (job.id, t)
            s.started.insert(job.id)
            return t
        }
        guard let task else {
            if refused, let refusal {
                handler(.failed(refusal))
            } else if skipped, let skip {
                handler(.skipped(skip))
            } else {
                handler(.cancelled)
            }
            return
        }
        let result = await task.result
        state.withLockUnchecked {
            $0.running = nil
            $0.holding = false
            $0.heldBrew = nil
        }
        switch result {
        case .success(let code):
            handler(task.isCancelled ? .cancelled : .finished(exitCode: code))
        case .failure(let error):
            if task.isCancelled || error is CancellationError || (error as? ProcessRunnerError).map({ if case .cancelled = $0 { true } else { false } }) == true {
                handler(.cancelled)
            } else {
                handler(.failed(String(describing: error)))
            }
        }
    }
}

extension CommandQueue {
    /// 0.8.3: runs `command`; while it fails on brew's lock, waits for the
    /// lock to be free (cancellable: the wait is the running task's) and
    /// runs it again. The last run's exit code.
    /// 0.9.4: `launchCheck` runs right before every start, the retries too.
    /// 0.9.12: so does the job's `precondition` before every retry (the
    /// queue checked it before the first start): what changed during the
    /// wait (brew.env, Tankard replaced on disk, a keg gone) refuses the
    /// retry as it would have refused the first start, and the step ends
    /// `.failed` with exactly that message, brew not started again.
    static func runWaitingForLock(_ command: QueuedCommand, runner: StreamingCommandRunning, wait: BrewLockWait,
                                  precondition: Precondition? = nil, launchCheck: Precondition? = nil,
                                  handler: @escaping Handler) async throws -> Int32 {
        let start = ContinuousClock.now
        let prefix = BrewLock.prefix(ofBrew: command.executable)
        var attempts = 0
        while true {
            let tail = OutputTail()
            if attempts > 0 { try checkLaunch(precondition) }
            try checkLaunch(launchCheck)
            let code = try await runner.stream(command.executable, command.arguments, environment: command.environment) { data in
                tail.add(data)
                handler(.output(data))
            }
            guard code != 0, attempts < wait.maxAttempts else { return code }
            let lines = tail.lines
            guard BrewFailure.classify(lines) == .locked else { return code }
            attempts += 1
            let free = try await wait.waitUntilFree(BrewLock.lockFile(lines, prefix: prefix), since: start) { holder in
                handler(.lockWait(holder))
            }
            guard free else { return code }
            try Task.checkCancellation()
            handler(.lockWait(nil))
        }
    }
}

extension CommandQueue {
    /// 0.9.7: the stop context for one job's run: whether the plan builds
    /// its formula from source, and stop progress as events (and
    /// `isHoldingStop`).
    static func stopContext(formulaBuild: (@Sendable () -> Bool)?, state: OSAllocatedUnfairLock<State>,
                            handler: @escaping Handler) -> StopContext {
        StopContext(formulaBuild: formulaBuild ?? { false }, report: { progress in
            state.withLockUnchecked { s in
                switch progress {
                case .holding, .waitingForGroup, .stillRunning: s.holding = true
                case .interrupted, .ended: s.holding = false
                case .brewProcess(let pid, let start): s.heldBrew = HeldBrew(pid: pid, start: start)
                case .spawned: break
                }
            }
            handler(.stopProgress(progress))
        })
    }
}

extension CommandQueue {
    /// Throws the launch check's refusal, if it has one (the step then ends
    /// as `.failed` with exactly that message).
    static func checkLaunch(_ check: Precondition?) throws {
        if let refusal = check?() { throw CommandQueueError.failed(refusal) }
    }
}

public enum CommandQueueError: Error, CustomStringConvertible {
    case failed(String)
    public var description: String {
        switch self {
        case .failed(let m): return m
        }
    }
}

/// 0.9.7 (round 3): a brew process by identity (a later process with the
/// same pid has another start time).
public struct HeldBrew: Sendable, Equatable, Codable {
    public var pid: Int32
    public var startSec: UInt64?
    public var startUsec: UInt64?

    public init(pid: pid_t, start: ProcessStart?) {
        self.pid = pid
        self.startSec = start?.sec
        self.startUsec = start?.usec
    }

    public var start: ProcessStart? { startSec.map { ProcessStart(sec: $0, usec: startUsec ?? 0) } }

    /// Still that process. Without a recorded start time it can't be told
    /// from a reused pid, so it counts as running while the pid exists.
    public func isAlive(in table: ProcessTable) -> Bool {
        guard let now = table.info(pid) else { return false }
        guard let start else { return true }
        return now.start == start
    }
}
