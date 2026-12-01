import Foundation
import os
import Testing
@testable import TankardCore

// 0.9.7 gate, S3/B5 (HK-47, option b): Stop Now cancels Tankard's own
// password dialog whenever it is up for the step, also after brew has
// started a package. One path, the lock-cancel's: the app's request goes
// through the helper's one decision (first wins); the helper's cancel mark
// is the answer. If the user's OK came first, the stop holds as usual.
struct V097GateFixStopTests {
    /// A process table that walks through `trees`, one per read of the whole
    /// tree below brew (100), and stays on the last.
    final class SequenceTable: ProcessTable, @unchecked Sendable {
        private let lock = NSLock()
        private var reads = 0
        let trees: [[ProcInfo]]
        init(_ trees: [[ProcInfo]]) { self.trees = trees }
        private func current() -> [ProcInfo] { lock.withLock { trees[min(max(reads - 1, 0), trees.count - 1)] } }
        func info(_ pid: pid_t) -> ProcInfo? { current().first { $0.pid == pid } }
        func children(of pid: pid_t) -> [pid_t] {
            if pid == 100 { lock.withLock { reads += 1 } }
            return current().filter { $0.ppid == pid }.map(\.pid)
        }
        func members(ofGroup pgid: pid_t) -> [pid_t] { current().filter { $0.pgid == pgid }.map(\.pid) }
        func group(_ pgid: pid_t) -> GroupLiveness { members(ofGroup: pgid).isEmpty ? .gone : .alive }
    }

    final class Hooks: @unchecked Sendable {
        private let lock = NSLock()
        private var requests: [pid_t] = []
        private var withdrawals: [pid_t] = []
        private var answerChecks = 0
        private var reported: [StopProgress] = []
        /// The helper's mark appears once the request has been seen this
        /// many times (nil: never, the user's OK came first).
        let markAfter: Int?
        init(markAfter: Int?) { self.markAfter = markAfter }
        func request(_ p: pid_t) -> Bool { lock.withLock { requests.append(p) }; return true }
        func cancelled(_ p: pid_t) -> Bool {
            lock.withLock {
                answerChecks += 1
                return markAfter.map { answerChecks >= $0 } ?? false
            }
        }
        func withdraw(_ p: pid_t) { lock.withLock { withdrawals.append(p) } }
        func report(_ p: StopProgress) { lock.withLock { reported.append(p) } }
        var allRequests: [pid_t] { lock.withLock { requests } }
        var allWithdrawals: [pid_t] { lock.withLock { withdrawals } }
        var reports: [StopProgress] { lock.withLock { reported } }
    }

    func watch(_ table: ProcessTable, polls: Int, phase: String, hooks: Hooks) -> [(pid: pid_t, sig: Int32)] {
        let sent = SentSignals()
        let state = OSAllocatedUnfairLock(initialState: StreamingProcessRunner.RunState())
        state.withLock {
            $0.pid = 100
            $0.cancelled = true
            $0.phase.feed(phase)
        }
        let context = StopContext(report: { hooks.report($0) })
        let settings = StreamingProcessRunner.StopSettings(
            policy: .safePoints, context: context, interruptGrace: 0, killGrace: 0,
            poll: 0.25, softLimit: 600, table: table, send: { sent.add($0, $1) }, helperPath: v097Helper,
            cancelPassword: { hooks.request($0) }, passwordCancelled: { p, _ in hooks.cancelled(p) },
            withdrawPassword: { p, _ in hooks.withdraw(p) })
        var n = 0
        StreamingProcessRunner.watchSafeStop(100, state: state, settings: settings) { _ in
            n += 1
            if n >= polls { state.withLock { $0.exited = true } }
        }
        return sent.all
    }

    static let upgrading = "==> Upgrading s0-c1\n  1 -> 2\n==> Uninstalling packages with `sudo` (which may request your password)...\n"

    @Test func theDialogIsASafePointAfterAPackageStarted() {
        #expect(StopSafety.decide(tree: v097PasswordTree, phase: .installing, helperPath: v097Helper, formulaBuild: false)
                == .cancelPassword(helper: v097PasswordTree[1]))
        // Still never with a root worker below brew.
        #expect(StopSafety.decide(tree: v097PasswordTree + [fakeProc(103, parent: 101, uid: 0, "/usr/sbin/installer")],
                                  phase: .installing, helperPath: v097Helper, formulaBuild: false) == .hold(.rootWorker))
        // Without our dialog, a started package still holds.
        #expect(StopSafety.decide(tree: [], phase: .installing, helperPath: v097Helper, formulaBuild: false) == .hold(.installing))
    }

    @Test func stopWithTheDialogUpAfterAPackageStartedCancelsItAndSignalsNothing() {
        let hooks = Hooks(markAfter: 2)
        let sent = watch(FakeProcessTable(v097PasswordTree), polls: 6, phase: Self.upgrading, hooks: hooks)
        #expect(sent.isEmpty, "no signal to brew, sudo or the helper")
        #expect(hooks.allRequests == [100], "one request, for brew 100's step")
        #expect(hooks.reports.filter { $0 == .interrupted(.passwordDialog) }.count == 1, "reported once, after the helper's mark")
        #expect(!hooks.reports.contains { if case .holding = $0 { true } else { false } }, "not a hold")
        #expect(hooks.allWithdrawals.isEmpty)
    }

    @Test func notReportedAsCancelledBeforeTheHelperDecides() {
        // The helper is still up and hasn't marked: the stop waits for its answer.
        let hooks = Hooks(markAfter: nil)
        let sent = watch(FakeProcessTable(v097PasswordTree), polls: 5, phase: Self.upgrading, hooks: hooks)
        #expect(sent.isEmpty)
        #expect(hooks.allRequests == [100])
        #expect(!hooks.reports.contains(.interrupted(.passwordDialog)))
        #expect(hooks.allWithdrawals.isEmpty, "the helper is still up: nothing decided yet")
    }

    @Test func theUsersOKFirstFallsBackToTheHold() {
        // The dialog was up at the request; then the helper is gone with no
        // mark (OK won), and sudo runs the installer as root.
        let hooks = Hooks(markAfter: nil)
        let table = SequenceTable([v097PasswordTree, v097PasswordTree, v097InstallerTree])
        let sent = watch(table, polls: 6, phase: Self.upgrading, hooks: hooks)
        #expect(sent.isEmpty, "never a signal")
        #expect(hooks.allRequests == [100], "asked once")
        #expect(hooks.allWithdrawals == [100], "the request is withdrawn: no later sudo of the step is refused")
        #expect(!hooks.reports.contains(.interrupted(.passwordDialog)))
        #expect(hooks.reports.contains(.holding(.rootWorker)), "the normal hold")
    }

    @Test func aDialogTheUserAnsweredIsNotAskedAgainButANewOneIs() {
        // Same helper lingering after the OK (asked, then gone, then the same
        // process seen again): no second request. A NEW helper (a later
        // sudo of the group) is asked.
        let hooks = Hooks(markAfter: nil)
        let later = [fakeProc(111, parent: 100, uid: 0, "/usr/bin/sudo"), fakeProc(112, parent: 111, v097Helper)]
        let table = SequenceTable([v097PasswordTree, v097PasswordTree, [], v097PasswordTree, v097PasswordTree, later, later])
        _ = watch(table, polls: 8, phase: Self.upgrading, hooks: hooks)
        #expect(hooks.allRequests == [100, 100], "the first helper once, the new one once")
        #expect(hooks.allWithdrawals == [100])
    }

    // MARK: re-gate H1/H2: the mark seen before vs after brew's exit

    func exitState(asked: Bool) -> OSAllocatedUnfairLock<StreamingProcessRunner.RunState> {
        let state = OSAllocatedUnfairLock(initialState: StreamingProcessRunner.RunState())
        state.withLock {
            $0.pid = 100
            $0.cancelled = true
            $0.exited = true
            if asked { $0.passwordAsked = v097PasswordTree[1] }
        }
        return state
    }

    func exitSettings(_ hooks: Hooks) -> StreamingProcessRunner.StopSettings {
        StreamingProcessRunner.StopSettings(
            policy: .safePoints, context: StopContext(report: { hooks.report($0) }), interruptGrace: 0, killGrace: 0,
            poll: 0.25, softLimit: 600, table: FakeProcessTable([]), send: { _, _ in }, helperPath: v097Helper,
            cancelPassword: { hooks.request($0) }, passwordCancelled: { p, _ in hooks.cancelled(p) },
            withdrawPassword: { p, _ in hooks.withdraw(p) })
    }

    @Test func theMarkWrittenAfterTheLastPollIsSeenAtTheExit() {
        // The watch asked; the helper's mark came after its last poll, and
        // brew exited before the next one. The exit decides from the mark.
        let hooks = Hooks(markAfter: 1)
        let state = exitState(asked: true)
        #expect(StreamingProcessRunner.noteExitAfterPasswordStop(state: state, settings: exitSettings(hooks)))
        #expect(hooks.reports == [.interrupted(.passwordDialog)])
        #expect(state.withLock { $0.passwordCancelled })
        // Once only (the watch, if it runs again, sees it decided).
        #expect(!StreamingProcessRunner.noteExitAfterPasswordStop(state: state, settings: exitSettings(hooks)))
        #expect(hooks.reports.count == 1)
    }

    @Test func theMarkSeenBeforeTheExitIsReportedOnceByTheWatch() {
        // The watch saw the mark first; the exit adds nothing.
        let hooks = Hooks(markAfter: 2)
        _ = watch(FakeProcessTable(v097PasswordTree), polls: 4, phase: Self.upgrading, hooks: hooks)
        #expect(hooks.reports.filter { $0 == .interrupted(.passwordDialog) }.count == 1)
    }

    @Test func noMarkAtTheExitMeansNoStopCancel() {
        // OK came first (no mark), or nothing was asked: no report.
        let hooks = Hooks(markAfter: nil)
        #expect(!StreamingProcessRunner.noteExitAfterPasswordStop(state: exitState(asked: true), settings: exitSettings(hooks)))
        let hooks2 = Hooks(markAfter: 1)
        #expect(!StreamingProcessRunner.noteExitAfterPasswordStop(state: exitState(asked: false), settings: exitSettings(hooks2)))
        #expect(hooks.reports.isEmpty && hooks2.reports.isEmpty)
    }
}
