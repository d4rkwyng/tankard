import Foundation
import os

/// Runs a command and hands its output over as it arrives. Used for
/// mutating commands (`brew update`, `brew upgrade`) whose progress the app
/// shows live. Injected so tests and demo mode can script the output.
public protocol StreamingCommandRunning: Sendable {
    /// Runs `executable` with literal `arguments` and exactly `environment`.
    /// stdout and stderr are merged, in the order the child wrote them, and
    /// passed to `output` in chunks (not split on lines). Returns the exit
    /// code. Cancelling the calling task stops the child's whole process
    /// group and throws `ProcessRunnerError.cancelled`.
    func stream(_ executable: String, _ arguments: [String], environment: [String: String],
                output: @escaping @Sendable (Data) -> Void) async throws -> Int32
}

/// posix_spawn streaming runner. Same rules as `ProcessRunner`: no shell,
/// no inherited environment, the child leads its own session, stdin is
/// /dev/null. 0.8.3: cancellation sends SIGINT to the group, then SIGTERM
/// after `interruptGrace` seconds if anything is still running, then
/// SIGKILL after `killGrace` more. Before 0.8.3 it was SIGTERM, then SIGKILL
/// after 2 s, which can cut brew's own rollback short.
///
/// 0.9.7: that is now only for commands that install nothing. For brew's
/// install, upgrade and reinstall (`StopPolicy.safePoints`) a cancel acts
/// only at a safe point (it cancels the password dialog, or SIGINTs a
/// formula's source build); anywhere else it holds, lets brew finish the
/// package, and waits for brew's whole process group before it returns
/// (StopSafety.swift lists the safe points). Round 2: a cancel that comes
/// before the spawn means nothing is spawned. brew rolls back only
/// what it can on SIGINT: a cask upgrade's rollback is in `rescue => e`,
/// which an Interrupt skips, and a pkg's root installer survives brew.
///
/// Output goes through one pipe (stdout and stderr both dup'd onto it), so
/// brew's interleaving of `==>` lines and errors is kept. A pty would make
/// brew draw its tty-only progress; pipes plus `LineAssembler` are the v1
/// choice (see the design notes).
public struct StreamingProcessRunner: StreamingCommandRunning {
    /// Seconds between SIGTERM and SIGKILL.
    public var killGrace: Double
    /// 0.8.3: seconds between SIGINT and SIGTERM. A real `brew upgrade`
    /// interrupted mid-build took 11 s to roll back and exit.
    public var interruptGrace: Double
    /// 0.8.6: sends a signal, `kill(2)`-style (a negative pid is a process
    /// group). Injected so tests can see which signals Stop Now sends.
    public var sendSignal: @Sendable (pid_t, Int32) -> Void
    /// 0.8.8 (security review #3): called with the child's pid and
    /// environment right after it is spawned; what it returns is called once
    /// the child has exited. The app issues the password helper's ticket
    /// here (AskpassTicket) for a step that may need sudo.
    public var onSpawn: (@Sendable (pid_t, [String: String]) -> (@Sendable () -> Void)?)?
    /// 0.9.7: the process table (sysctl, so root-owned children are seen).
    /// Injected so tests can model sudo's root children.
    public var processTable: ProcessTable
    /// 0.9.7: how often a held stop looks again (seconds).
    public var pollInterval: Double
    /// 0.9.7: seconds after the stop before "still running" is reported
    /// (once; nothing is killed, the watch goes on).
    public var softLimit: Double
    /// 0.9.7 (round 2): cancels the password dialog of the brew with this
    /// pid (the app marks the step's askpass ticket cancelled; the helper
    /// sees it and exits non-zero, as its own Cancel does). true: marked.
    /// nil: no dialog can be cancelled, so Stop Now holds there too.
    public var cancelPasswordDialog: (@Sendable (pid_t) -> Bool)?
    /// 0.9.7 (gate S3/B5): whether that request won, i.e. the helper's own
    /// cancel mark for brew `pid`'s step is there (the helper writes it,
    /// before it exits, only when its one decision was the cancel). nil
    /// (tests of the round-2 shape): the request counts as the cancel.
    public var passwordDialogCancelled: (@Sendable (pid_t, ProcessStart?) -> Bool)?
    /// 0.9.7 (gate S3/B5): the helper ended without a cancel (the user's OK
    /// came first): the request is withdrawn and the stop holds.
    public var withdrawPasswordStop: (@Sendable (pid_t, ProcessStart?) -> Void)?
    /// 0.9.7 (round 3), tests only: called under the run's lock after the
    /// cancel check and right before posix_spawn (forces the interleaving).
    var beforeSpawn: (@Sendable () -> Void)?

    public init(killGrace: Double = 15, interruptGrace: Double? = nil,
                sendSignal: @escaping @Sendable (pid_t, Int32) -> Void = { _ = kill($0, $1) },
                onSpawn: (@Sendable (pid_t, [String: String]) -> (@Sendable () -> Void)?)? = nil,
                processTable: ProcessTable = SystemProcessTable(),
                pollInterval: Double = 0.25, softLimit: Double = 600,
                cancelPasswordDialog: (@Sendable (pid_t) -> Bool)? = nil,
                passwordDialogCancelled: (@Sendable (pid_t, ProcessStart?) -> Bool)? = nil,
                withdrawPasswordStop: (@Sendable (pid_t, ProcessStart?) -> Void)? = nil) {
        self.cancelPasswordDialog = cancelPasswordDialog
        self.passwordDialogCancelled = passwordDialogCancelled
        self.withdrawPasswordStop = withdrawPasswordStop
        self.killGrace = killGrace
        self.interruptGrace = interruptGrace ?? killGrace
        self.sendSignal = sendSignal
        self.onSpawn = onSpawn
        self.processTable = processTable
        self.pollInterval = pollInterval
        self.softLimit = softLimit
    }

    /// The child's pid; whether the task was cancelled; whether the child
    /// has exited (set before it is reaped, under the same lock the stop's
    /// signals are sent under, so no signal is sent once its pid is free).
    struct RunState: Sendable {
        var pid: pid_t?
        var cancelled = false
        var exited = false
        /// 0.9.7: what brew's output says it is doing.
        var phase = PhaseDetector()
        /// 0.9.7: a signal was sent to the child's group.
        var signalled = false
        /// 0.9.7: when the stop was asked for.
        var stopAt: Date?
        /// 0.9.7: every process seen below the child since the stop.
        var seen: [pid_t: ProcInfo] = [:]
        /// 0.9.7 (round 2): the child's start time, read at spawn (binds
        /// the group wait to this brew, not a later group with its pgid).
        var start: ProcessStart?
        /// 0.9.7 (round 2): the password dialog was cancelled.
        var passwordCancelled = false
        /// 0.9.7 (gate S3/B5): the helper Stop Now asked to cancel, until
        /// its answer (the mark, or the helper gone without one).
        var passwordAsked: ProcInfo?
        /// Helpers whose user's OK came first: never asked again.
        var passwordDeclined: [ProcInfo] = []
    }

    /// The settings one stop works with.
    struct StopSettings: Sendable {
        var policy: StopPolicy
        var context: StopContext?
        var interruptGrace: Double
        var killGrace: Double
        var poll: Double
        var softLimit: Double
        var table: ProcessTable
        var send: @Sendable (pid_t, Int32) -> Void
        /// The step's SUDO_ASKPASS: Tankard's own helper, exactly.
        var helperPath: String?
        var cancelPassword: (@Sendable (pid_t) -> Bool)?
        /// Gate S3/B5: the request's answer (nil: the request is the cancel).
        var passwordCancelled: (@Sendable (pid_t, ProcessStart?) -> Bool)? = nil
        var withdrawPassword: (@Sendable (pid_t, ProcessStart?) -> Void)? = nil
        let stillRunningReported = OSAllocatedUnfairLock(initialState: false)

        func report(_ p: StopProgress) { context?.report(p) }
    }

    public func stream(_ executable: String, _ arguments: [String], environment: [String: String],
                       output: @escaping @Sendable (Data) -> Void) async throws -> Int32 {
        // The child's pid, and whether the task was cancelled. Whichever of
        // the two comes second starts the stop: a cancel that arrives before
        // posix_spawn has returned (Stop Now right after the step started)
        // used to find no pid and do nothing, and the child ran to the end.
        let state = OSAllocatedUnfairLock<RunState>(initialState: RunState())
        let context = StopContext.current
        let settings = StopSettings(policy: context?.policy ?? StopPolicy.of(executable: executable, arguments: arguments),
                                    context: context, interruptGrace: interruptGrace, killGrace: killGrace,
                                    poll: pollInterval, softLimit: softLimit, table: processTable, send: sendSignal,
                                    helperPath: environment["SUDO_ASKPASS"], cancelPassword: cancelPasswordDialog,
                                    passwordCancelled: passwordDialogCancelled, withdrawPassword: withdrawPasswordStop)
        let onSpawn = onSpawn
        let beforeSpawn = beforeSpawn
        let afterExit = OSAllocatedUnfairLock<(@Sendable () -> Void)?>(initialState: nil)
        let watchPhase = settings.policy == .safePoints
        let code: Int32 = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    do {
                        let c = try Self.spawnAndStream(executable, arguments, environment, spawnGate: { spawn in
                            // 0.9.7 (round 3): the cancel flag and the spawn
                            // under one lock. A cancel either came first (no
                            // spawn, no signal) or finds the pid set (the
                            // ordinary stop rules); there is no window between.
                            state.withLockUnchecked { s -> (rc: Int32, pid: pid_t)? in
                                if s.cancelled { return nil }
                                beforeSpawn?()
                                let r = spawn()
                                if r.rc == 0 {
                                    s.pid = r.pid
                                    s.start = settings.table.info(r.pid)?.start
                                    // Round 2b: "it ran", under the same lock.
                                    settings.report(.spawned(pid: r.pid, start: s.start))
                                }
                                return r
                            }
                        }, output: { data in
                            if watchPhase { state.withLock { $0.phase.feed(data) } }
                            output(data)
                        }, started: { pid in
                            if let cleanup = onSpawn?(pid, environment) { afterExit.withLock { $0 = cleanup } }
                        }, exited: {
                            state.withLock { $0.exited = true }
                            // Re-gate H1/H2: before the ticket's cleanup
                            // removes the helper's mark.
                            Self.noteExitAfterPasswordStop(state: state, settings: settings)
                            afterExit.withLock { c -> (@Sendable () -> Void)? in defer { c = nil }; return c }?()
                        })
                        // 0.9.7: after a held or safe-point stop, wait for
                        // brew's whole group (a root installer outlives
                        // brew, S0-e) before the queue may start anything.
                        let (stopped, signalled, stopAt) = state.withLock { ($0.cancelled, $0.signalled, $0.stopAt) }
                        if stopped, settings.policy == .safePoints, let pid = state.withLock({ $0.pid }) {
                            let (snapshot, start) = state.withLock { (Array($0.seen.values), $0.start) }
                            let wait = GroupWait(pgid: pid, brewStart: start, snapshot: snapshot, table: settings.table,
                                                 poll: settings.poll, softLimit: settings.softLimit)
                            let elapsed = stopAt.map { Date().timeIntervalSince($0) } ?? 0
                            wait.run(elapsed: elapsed, stillRunningReported: settings.stillRunningReported,
                                     report: { settings.report($0) })
                            settings.report(.ended(exitCode: c, signalled: signalled || state.withLock { $0.signalled }))
                        }
                        continuation.resume(returning: c)
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        } onCancel: {
            let pid = state.withLock { s -> pid_t? in
                s.cancelled = true
                return s.pid
            }
            if let pid { Self.beginStop(pid, state: state, settings: settings) }
        }
        if Task.isCancelled { throw ProcessRunnerError.cancelled }
        return code
    }

    /// Starts the stop the policy calls for. Called once per run.
    static func beginStop(_ pid: pid_t, state: OSAllocatedUnfairLock<RunState>, settings: StopSettings) {
        state.withLock { if $0.stopAt == nil { $0.stopAt = Date() } }
        switch settings.policy {
        case .interruptAtOnce:
            stop(pid, state: state, interruptGrace: settings.interruptGrace, killGrace: settings.killGrace,
                 table: settings.table, send: settings.send)
        case .safePoints:
            // 0.9.7 (round 3): who is being waited for (pid + start time), for
            // a quit that leaves the install running (the next launch checks it).
            settings.report(.brewProcess(pid: pid, start: state.withLock { $0.start }))
            DispatchQueue.global(qos: .userInitiated).async {
                watchSafeStop(pid, state: state, settings: settings)
            }
        }
    }

    /// 0.9.7 (round 3): each running brew's pid -> the read end of its
    /// output pipe.
    static let liveReads = OSAllocatedUnfairLock<[pid_t: Int32]>(initialState: [:])

    /// 0.9.7 (round 3): Quit Anyway while a stop is held. brew leads its own
    /// session (POSIX_SPAWN_SETSID), so Tankard's exit sends it no signal;
    /// but once nothing reads its output pipe, its next write fails (EPIPE)
    /// and brew aborts mid-step. So each running brew's pipe is handed to a
    /// `/bin/cat` in a session of its own, which keeps reading (appending to
    /// `log`, or to /dev/null) until brew and everything it started have
    /// closed it, then exits. Nothing is signalled. Returns the brew pids
    /// handed on, with the reader's pid.
    @discardableResult
    public static func detachForQuit(pids: Set<pid_t>? = nil, log: String? = nil) -> [(brew: pid_t, reader: pid_t)] {
        liveReads.withLock { reads in
            var out: [(brew: pid_t, reader: pid_t)] = []
            for (brew, fd) in reads where pids?.contains(brew) ?? true {
                if let reader = spawnReader(fd: fd, log: log) { out.append((brew, reader)) }
            }
            return out
        }
    }

    /// The reader leaves nothing behind: it is `/bin/cat`, which starts no
    /// child; it gets only fds 0, 1 and 2 (POSIX_SPAWN_CLOEXEC_DEFAULT; the
    /// pipe's read end as 0, the log or /dev/null as 1, /dev/null as 2); it
    /// exits at EOF, when brew and everything that holds its stdout have
    /// closed it. Tankard's own copy of the read end stays with the running
    /// read loop (closing it there would let the fd number be reused under
    /// that loop) and is closed when Tankard exits, right after the handoff.
    /// Tankard holds no write end (closed right after posix_spawn), so it
    /// can't keep the reader alive.
    /// 0.9.7 (round 4): hands one brew's pipe on; true only when its reader
    /// was spawned (with the read end as its stdin) and is running now.
    public static func handOff(pid: pid_t, log: String?, table: ProcessTable = SystemProcessTable()) -> Bool {
        guard let reader = detachForQuit(pids: [pid], log: log).first(where: { $0.brew == pid })?.reader,
              let info = table.info(reader) else { return false }
        return info.name == readerName(log: log)
    }

    /// 0.9.12 (tank-astra-12): with a log, the reader is `/usr/bin/sed -E`
    /// running `CredentialMask.sedArguments` (no in-place flag; stdin to
    /// stdout), so what brew prints after Tankard quits reaches upgrade.log
    /// masked, as LogFile masks it while Tankard runs. Like cat it starts
    /// no child and exits at EOF. Without a log, `/bin/cat` to /dev/null.
    static let maskingReaderPath = "/usr/bin/sed"

    static func readerName(log: String?) -> String { log == nil ? "cat" : "sed" }

    static func readerArguments(log: String?) -> [String] {
        log == nil ? ["/bin/cat"] : [maskingReaderPath] + CredentialMask.sedArguments
    }

    static func spawnReader(fd: Int32, log: String?) -> pid_t? {
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_adddup2(&actions, fd, 0)
        if let log {
            posix_spawn_file_actions_addopen(&actions, 1, log, O_WRONLY | O_APPEND | O_CREAT, 0o600)
        } else {
            posix_spawn_file_actions_addopen(&actions, 1, "/dev/null", O_WRONLY, 0)
        }
        posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0)
        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSID) | Int16(POSIX_SPAWN_CLOEXEC_DEFAULT))
        let args = readerArguments(log: log)
        let argv: [UnsafeMutablePointer<CChar>?] = args.map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        let envp: [UnsafeMutablePointer<CChar>?] = [nil]
        var pid: pid_t = 0
        guard posix_spawn(&pid, args[0], &actions, &attr, argv, envp) == 0 else { return nil }
        return pid
    }

    /// 0.9.7 (re-gate H1/H2): brew has exited (still a zombie, before the
    /// askpass ticket's cleanup). If Stop Now's request to the dialog is
    /// still unanswered for the watch, the helper's mark decides now: the
    /// helper writes it before it exits, sudo fails after that, and brew
    /// exits after sudo, so a cancel that won is always on disk here. Then
    /// `.interrupted(.passwordDialog)` is reported, before `.ended`. Without
    /// this, a brew that failed fast after the cancel (a small group, a
    /// dialog late in a held group) ended between two polls of the watch,
    /// and the stop was reported as a plain cancel or a failure.
    /// true: reported here.
    @discardableResult
    static func noteExitAfterPasswordStop(state: OSAllocatedUnfairLock<RunState>, settings: StopSettings) -> Bool {
        let acted: Bool = state.withLockUnchecked { s in
            guard s.passwordAsked != nil, !s.passwordCancelled, let pid = s.pid,
                  settings.passwordCancelled?(pid, s.start) == true else { return false }
            s.passwordAsked = nil
            s.passwordCancelled = true
            return true
        }
        if acted { settings.report(.interrupted(.passwordDialog)) }
        return acted
    }

    /// 0.9.7: the stop of an install step (StopSafety.swift lists the safe
    /// points). Every `poll` seconds while brew runs: cancel the password
    /// dialog (no signal), or SIGINT a formula's source build once, or hold
    /// and send nothing. Never SIGTERM or SIGKILL. Each action re-reads the
    /// process table right before it acts, under the run's lock.
    static func watchSafeStop(_ pid: pid_t, state: OSAllocatedUnfairLock<RunState>, settings: StopSettings,
                              sleep: (Double) -> Void = { usleep(useconds_t(max(0, $0) * 1_000_000)) }) {
        let started = Date()
        var reportedHold: HoldReason?
        while true {
            let tree = settings.table.tree(below: pid)
            let formulaBuild = settings.context?.formulaBuild() ?? false
            enum Step { case done, held(HoldReason), acted(StopSafePoint), waiting, declined }
            let step: Step = state.withLockUnchecked { s in
                guard !s.exited else { return .done }
                for p in tree { s.seen[p.pid] = p }
                if s.signalled || s.passwordCancelled { return .waiting }
                // Gate S3/B5: Stop Now's request is out. The helper decides
                // (AskpassDecision, first wins): its cancel mark means the
                // dialog was cancelled; the helper gone without one (`tree`
                // was read before the mark, and the helper writes the mark
                // before it exits) means the user's OK came first: the
                // request is withdrawn and the stop holds as usual.
                if let asked = s.passwordAsked {
                    if settings.passwordCancelled?(pid, s.start) == true {
                        s.passwordAsked = nil
                        s.passwordCancelled = true
                        return .acted(.passwordDialog)
                    }
                    if StopSafety.passwordHelper(tree, helperPath: settings.helperPath) == asked { return .waiting }
                    settings.withdrawPassword?(pid, s.start)
                    s.passwordAsked = nil
                    s.passwordDeclined.append(asked)
                    return .declined
                }
                switch StopSafety.decide(tree: tree, phase: s.phase.phase, helperPath: settings.helperPath,
                                         formulaBuild: formulaBuild) {
                case .cancelPassword(let helper):
                    // A dialog the user already answered with OK: hold.
                    if s.passwordDeclined.contains(helper) { return .held(.installing) }
                    // The helper is still the same process, still below a
                    // sudo of this brew, and nothing root has started.
                    let now = settings.table.tree(below: pid)
                    guard let cancel = settings.cancelPassword,
                          StopSafety.passwordHelper(now, helperPath: settings.helperPath) == helper,
                          StopSafety.rootWorkers(now).isEmpty, cancel(pid) else { return .held(.unknownPhase) }
                    guard settings.passwordCancelled != nil else {
                        s.passwordCancelled = true
                        return .acted(.passwordDialog)
                    }
                    s.passwordAsked = helper
                    return .waiting
                case .interruptBuild:
                    let now = settings.table.tree(below: pid)
                    guard StopSafety.decide(tree: now, phase: s.phase.phase, helperPath: settings.helperPath,
                                            formulaBuild: formulaBuild) == .interruptBuild else { return .held(.installing) }
                    let groups = outsideGroups(pid, tree: now, table: settings.table)
                    settings.send(-pid, SIGINT)
                    for g in groups { settings.send(-g.pgid, SIGINT) }
                    s.signalled = true
                    return .acted(.sourceBuild)
                case .hold(let reason):
                    return .held(reason)
                }
            }
            switch step {
            case .done:
                return
            case .acted(let point):
                settings.report(.interrupted(point))
            case .held(let reason):
                if reportedHold == nil {
                    reportedHold = reason
                    settings.report(.holding(reason))
                }
            case .waiting:
                break
            case .declined:
                // The next hold is reported again (the sheet goes back to
                // "Finishing … before stopping").
                reportedHold = nil
            }
            if Date().timeIntervalSince(started) >= settings.softLimit,
               settings.stillRunningReported.withLock({ r in defer { r = true }; return !r }) {
                settings.report(.stillRunning)
            }
            sleep(settings.poll)
        }
    }

    /// SIGINT to the group; SIGTERM after `interruptGrace` s if anything is
    /// still running; SIGKILL after `killGrace` more. 0.9.7: only for
    /// commands that install nothing (`StopPolicy.interruptAtOnce`).
    ///
    /// 0.8.6 (walkthrough L6): and to the process groups of descendants that
    /// left the group. brew's sandboxed build runs in a session of its own
    /// (sandbox.rb: `Process.setsid` in the forked child, a PTY as its
    /// terminal), so the SIGINT missed the build; brew waited for it, and
    /// Stop Now took ~16 s and ended in SIGTERM, cutting brew's rollback.
    ///
    /// 0.8.6 (HK-47 review): those groups are found once, at the SIGINT
    /// (once brew has exited its build is launchd's child, and a later walk
    /// from brew's pid misses it), each with one member and that member's
    /// start time. Every later signal is sent under the run's lock and only
    /// while the child has not exited (after it is reaped its pid can be
    /// reused); an outside group is signalled only while its recorded member
    /// is still the same process, in that group.
    static func stop(_ pid: pid_t, state: OSAllocatedUnfairLock<RunState>,
                     interruptGrace: Double, killGrace: Double, table: ProcessTable = SystemProcessTable(),
                     send: @escaping @Sendable (pid_t, Int32) -> Void) {
        let groups: [OutsideGroup]? = state.withLock { s in
            guard !s.exited else { return nil }
            let groups = outsideGroups(pid, tree: table.tree(below: pid), table: table)
            send(-pid, SIGINT)
            s.signalled = true
            for g in groups { send(-g.pgid, SIGINT) }
            return groups
        }
        guard let groups else { return }
        DispatchQueue.global().asyncAfter(deadline: .now() + interruptGrace) {
            let going: Bool = state.withLock { s in
                guard !s.exited else { return false }
                let live = groups.filter { $0.isStillThere(table) }
                // 0.9.7: `kill(-pid, 0) == 0` read a group of root members
                // (EPERM) as gone; GroupLiveness reads EPERM as alive.
                guard table.group(pid) == .alive || !live.isEmpty else { return false }
                send(-pid, SIGTERM)
                for g in live { send(-g.pgid, SIGTERM) }
                return true
            }
            guard going else { return }
            DispatchQueue.global().asyncAfter(deadline: .now() + killGrace) {
                state.withLock { s in
                    guard !s.exited else { return }
                    send(-pid, SIGKILL)
                    for g in groups where g.isStillThere(table) { send(-g.pgid, SIGKILL) }
                }
            }
        }
    }

    /// A process group one of the child's descendants leads or belongs to,
    /// other than the child's own, with one member that identifies it later.
    struct OutsideGroup: Sendable, Equatable {
        var pgid: pid_t
        var member: pid_t
        var memberStart: ProcessStart

        /// The member is the same process (same start time) and still in
        /// the group: the group still exists, so its id has not been reused.
        /// 0.9.7: read with sysctl (`ProcessTable.info`). The libproc read
        /// before it (`proc_pidinfo`) failed with EPERM for a root member,
        /// so a root group always looked gone.
        func isStillThere(_ table: ProcessTable = SystemProcessTable()) -> Bool {
            guard let now = table.info(member) else { return false }
            return now.start == memberStart && now.pgid == pgid
        }
    }

    /// The process groups of the descendants in `tree` other than the
    /// child's own, each with a member (the leader, when it is one of the
    /// descendants). 0.9.7: from sysctl info, so root members count (they
    /// were dropped when their start time couldn't be read).
    static func outsideGroups(_ pid: pid_t, tree: [ProcInfo], table: ProcessTable = SystemProcessTable()) -> [OutsideGroup] {
        var members: [pid_t: ProcInfo] = [:]
        var order: [pid_t] = []
        for d in tree {
            let g = d.pgid
            guard g > 1, g != pid else { continue }
            if members[g] == nil { order.append(g) }
            if members[g] == nil || d.pid == g { members[g] = d }
        }
        return order.compactMap { g in
            guard let m = members[g] else { return nil }
            return OutsideGroup(pgid: g, member: m.pid, memberStart: m.start)
        }
    }

    static func spawnAndStream(_ executable: String, _ arguments: [String], _ environment: [String: String],
                               spawnGate: (() -> (rc: Int32, pid: pid_t)) -> (rc: Int32, pid: pid_t)? = { $0() },
                               output: (Data) -> Void, started: (pid_t) -> Void,
                               exited: () -> Void = {}) throws -> Int32 {
        var fds: [Int32] = [0, 0]
        guard pipe(&fds) == 0 else { throw ProcessRunnerError.spawnFailed(executable, errno) }

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&actions, fds[1], 1)
        posix_spawn_file_actions_adddup2(&actions, fds[1], 2)
        posix_spawn_file_actions_addclose(&actions, fds[0])
        posix_spawn_file_actions_addclose(&actions, fds[1])

        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        // 0.8: POSIX_SPAWN_CLOEXEC_DEFAULT: the child gets only the descriptors
        // the file actions set up (stdin, stdout, stderr). Without it, a child
        // spawned while another thread's pipes were open inherited their write
        // ends, and that other read saw end-of-file only when this child
        // exited: concurrent reads finished together, as slow as the slowest
        // (`brew info` waited for `brew info --sizes`, git probes for brew).
        let flags = Int16(POSIX_SPAWN_SETSID) | Int16(POSIX_SPAWN_SETSIGMASK) | Int16(POSIX_SPAWN_SETSIGDEF)
            | Int16(POSIX_SPAWN_CLOEXEC_DEFAULT)
        posix_spawnattr_setflags(&attr, flags)
        var noSignals = sigset_t()
        sigemptyset(&noSignals)
        posix_spawnattr_setsigmask(&attr, &noSignals)
        var defaults = sigset_t()
        sigfillset(&defaults)
        posix_spawnattr_setsigdefault(&attr, &defaults)

        let argv = ([executable] + arguments).map { strdup($0) } + [nil]
        let envp = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            argv.forEach { free($0) }
            envp.forEach { free($0) }
        }

        // 0.9.7 (round 3): `spawnGate` decides and spawns as one step (the
        // runner holds its cancel lock around it); nil: cancelled first.
        let spawned = spawnGate {
            var pid: pid_t = 0
            let rc = posix_spawn(&pid, executable, &actions, &attr, argv, envp)
            return (rc, pid)
        }
        close(fds[1])
        guard let spawned else {
            close(fds[0])
            throw ProcessRunnerError.cancelled
        }
        let pid = spawned.pid
        guard spawned.rc == 0 else {
            close(fds[0])
            throw ProcessRunnerError.spawnFailed(executable, spawned.rc)
        }
        // 0.9.7 (round 3): while it runs, the read end is known, so a quit
        // that leaves a held install running can hand it on (`detachForQuit`).
        let readEnd = fds[0]
        Self.liveReads.withLock { $0[pid] = readEnd }
        started(pid)

        var buffer = [UInt8](repeating: 0, count: 16 * 1024)
        while true {
            let n = buffer.withUnsafeMutableBytes { read(fds[0], $0.baseAddress, $0.count) }
            if n > 0 {
                output(Data(buffer[0..<n]))
            } else if n == 0 || errno != EINTR {
                break
            }
        }
        Self.liveReads.withLock { _ = $0.removeValue(forKey: pid) }
        close(fds[0])

        // 0.8.6: wait without reaping, mark the run exited (under the stop's
        // lock), then reap: a stop timer either signals before this, while
        // the pid is still the child's (a zombie keeps it), or not at all.
        var info = siginfo_t()
        while waitid(P_PID, id_t(pid), &info, WEXITED | WNOWAIT) == -1 && errno == EINTR {}
        exited()
        var status: Int32 = 0
        while waitpid(pid, &status, 0) == -1 && errno == EINTR {}
        let low = status & 0x7f
        return low == 0 ? (status >> 8) & 0xff : 128 + low
    }
}
