import Foundation
import os
import Testing
@testable import TankardCore

// 0.9.7: Stop Now at safe points (StopSafety.swift, scratch
// tankard-stopnow-design.md + "Addendum: safe points"). A test can't make a
// root-owned process, so a fake process table models sudo's root children:
// sysctl answers for them (uid 0), `kill(-pgid, 0)` answers EPERM.

/// A process table from a list. Groups whose members are all root answer
/// `kill(-pgid, 0)` with EPERM, as the kernel does for this user.
final class FakeProcessTable: ProcessTable, @unchecked Sendable {
    private let lock = NSLock()
    private var procs: [pid_t: ProcInfo] = [:]
    /// Polls of `group(_:)` so far.
    private(set) var groupPolls = 0

    init(_ procs: [ProcInfo] = []) { for p in procs { self.procs[p.pid] = p } }

    func set(_ p: ProcInfo) { lock.withLock { procs[p.pid] = p } }
    func remove(_ pid: pid_t) { lock.withLock { _ = procs.removeValue(forKey: pid) } }

    func info(_ pid: pid_t) -> ProcInfo? { lock.withLock { procs[pid] } }
    func children(of pid: pid_t) -> [pid_t] { lock.withLock { procs.values.filter { $0.ppid == pid }.map(\.pid).sorted() } }
    func members(ofGroup pgid: pid_t) -> [pid_t] { lock.withLock { procs.values.filter { $0.pgid == pgid }.map(\.pid).sorted() } }
    func group(_ pgid: pid_t) -> GroupLiveness {
        lock.withLock {
            groupPolls += 1
            let members = procs.values.filter { $0.pgid == pgid }
            if members.isEmpty { return GroupLiveness.from(killResult: -1, errno: ESRCH) }
            // Only root members: this user may not signal them (EPERM).
            if members.allSatisfy({ $0.uid == 0 }) { return GroupLiveness.from(killResult: -1, errno: EPERM) }
            return GroupLiveness.from(killResult: 0, errno: 0)
        }
    }
}

let v097Start = ProcessStart(sec: 1_790_000_000, usec: 1)
func fakeProc(_ pid: pid_t, parent: pid_t, group: pid_t = 100, uid: uid_t = 501, _ path: String, start: ProcessStart = v097Start) -> ProcInfo {
    ProcInfo(pid: pid, ppid: parent, pgid: group, uid: uid, start: start, path: path)
}

/// brew (100) -> sudo (101, setuid root) -> askpass helper (102, the user).
let v097PasswordTree = [
    fakeProc(101, parent: 100, uid: 0, "/usr/bin/sudo"),
    fakeProc(102, parent: 101, "/Applications/Tankard.app/Contents/Helpers/Tankard Password.app/Contents/MacOS/tankard-askpass"),
]
/// brew (100) -> sudo (101) -> installer (103, root) -> postinstall (104, root).
let v097InstallerTree = [
    fakeProc(101, parent: 100, uid: 0, "/usr/bin/sudo"),
    fakeProc(103, parent: 101, uid: 0, "/usr/sbin/installer"),
    fakeProc(104, parent: 103, uid: 0, "/bin/sh"),
]
let v097CurlTree = [fakeProc(105, parent: 100, "/usr/bin/curl")]
/// brew (100) -> its sandboxed build (106, own session) -> clang (107).
let v097ClangTree = [
    fakeProc(106, parent: 100, group: 106, "/opt/homebrew/Library/Homebrew/vendor/portable-ruby/current/bin/ruby"),
    fakeProc(107, parent: 106, group: 106, "/usr/bin/clang"),
]

let v097Helper = "/Applications/Tankard.app/Contents/Helpers/Tankard Password.app/Contents/MacOS/tankard-askpass"

struct V097StopDecisionTests {
    func decide(_ tree: [ProcInfo], _ phase: BrewPhase = .idle, build: Bool = false, buildsMayStop: Bool = true) -> StopDecision {
        StopSafety.decide(tree: tree, phase: phase, helperPath: v097Helper, formulaBuild: build, buildsMayStop: buildsMayStop)
    }

    @Test func aRootInstallerAlwaysHolds() {
        #expect(decide(v097InstallerTree) == .hold(.rootWorker))
        #expect(decide(v097InstallerTree + v097CurlTree, .fetching) == .hold(.rootWorker))
        #expect(decide(v097InstallerTree + v097ClangTree, build: true) == .hold(.rootWorker))
        #expect(StopSafety.rootWorkers(v097InstallerTree).map(\.pid) == [103, 104])
    }

    @Test func ourPasswordDialogIsCancelledNotSignalled() {
        #expect(decide(v097PasswordTree) == .cancelPassword(helper: v097PasswordTree[1]))
        #expect(decide(v097PasswordTree, .fetching) == .cancelPassword(helper: v097PasswordTree[1]))
        // Gate S3/B5 (HK-47, option b, superseding round 2 (d)): also once
        // brew has started a package, the dialog is cancelled.
        #expect(decide(v097PasswordTree, .installing) == .cancelPassword(helper: v097PasswordTree[1]))
    }

    @Test func onlyTankardsOwnHelperCounts() {
        // Another SUDO_ASKPASS program (or none) under sudo: not ours, hold.
        let foreign = [fakeProc(101, parent: 100, uid: 0, "/usr/bin/sudo"), fakeProc(102, parent: 101, "/usr/local/bin/other-askpass")]
        #expect(decide(foreign) == .hold(.unknownPhase))
        #expect(StopSafety.decide(tree: v097PasswordTree, phase: .idle, helperPath: nil, formulaBuild: false) == .hold(.unknownPhase))
        // Our helper's path, but not a child of sudo: not a dialog sudo waits on.
        let loose = [fakeProc(102, parent: 100, v097Helper)]
        #expect(decide(loose) == .hold(.unknownPhase))
    }

    @Test func sudoAloneIsNotTheDialogAndNotAWorker() {
        let sudoOnly = [fakeProc(101, parent: 100, uid: 0, "/usr/bin/sudo")]
        #expect(StopSafety.rootWorkers(sudoOnly).isEmpty)
        #expect(decide(sudoOnly) == .hold(.unknownPhase))
    }

    @Test func aDownloadInsideAnInstallStepIsNoLongerASafePoint() {
        #expect(decide(v097CurlTree, .fetching) == .hold(.unknownPhase))
        #expect(decide([], .fetching) == .hold(.unknownPhase))
        #expect(decide(v097CurlTree, .installing) == .hold(.installing))
        #expect(decide([]) == .hold(.unknownPhase), "an empty tree proves nothing")
    }

    @Test func aFormulaBuildMayBeInterruptedOnlyWhileABuildToolRuns() {
        #expect(decide(v097ClangTree, .installing, build: true) == .interruptBuild)
        #expect(decide(v097ClangTree, .installing, build: false) == .hold(.installing), "not a planned source build (a cask, a bottle)")
        #expect(decide([], .installing, build: true) == .hold(.installing), "no build tool now (pour, link, post_install)")
        #expect(decide(v097ClangTree, .installing, build: true, buildsMayStop: false) == .hold(.installing), "the switch off: it waits")
        #expect(StopSafety.interruptSourceBuilds)
    }

    @Test func policyFromTheCommand() {
        #expect(StopPolicy.of(executable: "/opt/homebrew/bin/brew", arguments: ["upgrade", "--cask", "x"]) == .safePoints)
        #expect(StopPolicy.of(executable: "/usr/local/bin/brew", arguments: ["install", "--formula", "xz"]) == .safePoints)
        #expect(StopPolicy.of(executable: "/usr/local/bin/brew", arguments: ["--verbose", "reinstall", "xz"]) == .safePoints)
        #expect(StopPolicy.of(executable: "/opt/homebrew/bin/brew", arguments: ["fetch", "--retry", "xz"]) == .interruptAtOnce)
        #expect(StopPolicy.of(executable: "/opt/homebrew/bin/brew", arguments: ["uninstall", "xz"]) == .interruptAtOnce)
        #expect(StopPolicy.of(executable: "/opt/homebrew/bin/brew", arguments: ["update"]) == .interruptAtOnce)
        #expect(StopPolicy.of(executable: "/bin/sh", arguments: ["-c", "upgrade"]) == .interruptAtOnce)
    }
}

// The detector with real brew output, delivered as a pipe delivers it:
// stderr (the fetch heading, Error:, Warning:) at once, stdout in
// block-buffered bursts that can arrive late and cut lines anywhere.
struct V097PhaseDetectorTests {
    /// brew 7.0.12 `brew upgrade --cask s0-c1 s0-c2 s0-c3` (scratch
    /// tankard-sudo-S0.md, S0-b), the stdout part.
    static let s0bStdout = """
    ==> Upgrading s0-c1
      1 -> 2
    ==> Uninstalling packages with `sudo` (which may request your password)...
    com.s0.c1
    ==> Running installer for s0-c1 with `sudo` (which may request your password)...
    🍺  s0-c1 was successfully upgraded!
    ==> Upgrading s0-c2
      1 -> 2

    """
    static let s0bStderr = "==> Fetching downloads for: s0/t/s0-c1, s0/t/s0-c2 and s0/t/s0-c3\n"

    /// brew's real output of `brew upgrade aws-c-auth` (0.8.8 VM log,
    /// V088UpgradedNamesTests), from its first package line.
    static let awsStdout = """
    ==> Upgrading aws-c-auth
      1.0.3_1 -> 1.1.0
    ==> Installing dependencies for aws-c-auth: s2n and aws-c-http
    ==> Upgrading aws-c-auth dependency: s2n (1.7.13 -> 1.7.14)
    ==> Pouring s2n--1.7.14.arm64_sequoia.bottle.tar.gz
    🍺  /opt/homebrew/Cellar/s2n/1.7.14: 28 files, 3MB

    """

    func chunks(_ s: String, size: Int) -> [Data] {
        let d = Data(s.utf8)
        return stride(from: 0, to: d.count, by: size).map { d.subdata(in: $0..<min($0 + size, d.count)) }
    }

    @Test func stderrFetchFirstThenALateStdoutBurst() {
        var p = PhaseDetector()
        p.feed(Data(Self.s0bStderr.utf8))
        #expect(p.phase == .fetching)
        // brew has long started s0-c1, but its stdout block hasn't come:
        // the phase alone never makes it safe.
        #expect(StopSafety.decide(tree: [], phase: p.phase, helperPath: v097Helper, formulaBuild: false) == .hold(.unknownPhase))
        // Its password dialog (rule a) is cancelled, not signalled.
        #expect(StopSafety.decide(tree: v097PasswordTree, phase: p.phase, helperPath: v097Helper, formulaBuild: false)
                == .cancelPassword(helper: v097PasswordTree[1]))
        // The burst arrives: installing, and it stays so.
        p.feed(Data(Self.s0bStdout.utf8))
        #expect(p.phase == .installing)
        p.feed(Data("==> Fetching downloads for: later\n".utf8))
        #expect(p.phase == .installing)
    }

    @Test func burstsCutMidLine() {
        for size in [1, 3, 7, 16, 64, 4096] {
            var p = PhaseDetector()
            var phases: [BrewPhase] = []
            for c in chunks(Self.s0bStderr + Self.awsStdout, size: size) {
                p.feed(c)
                phases.append(p.phase)
            }
            #expect(p.phase == .installing, "chunk size \(size)")
            // Never back to fetching or idle once installing.
            if let first = phases.firstIndex(of: .installing) {
                #expect(phases[first...].allSatisfy { $0 == .installing }, "chunk size \(size)")
            }
        }
    }

    @Test func anUnfinishedLineCountsOnceItIsAWholeHeading() {
        var p = PhaseDetector()
        p.feed("==> Fetching downloads for: xz\n==> Pour")
        #expect(p.phase == .fetching, "\"==> Pour\" isn't a heading yet")
        p.feed("ing xz--5.8.3")
        #expect(p.phase == .installing, "the heading is whole before the line ends")
    }

    @Test func thePlanLineIsNotAPackage() {
        var p = PhaseDetector()
        p.feed("==> Upgrading 2 outdated packages:\nxz 5.8.2 -> 5.8.3\n")
        #expect(p.phase == .idle)
        p.feed("==> Upgrading 2 outd")
        #expect(p.phase == .idle)
        p.feed("ated packages:\n==> Fetching downloads for: xz\n")
        #expect(p.phase == .fetching)
        p.feed("==> Upgrading 1 dependent of upgraded formulae:\n")
        #expect(p.phase == .installing)
    }

    @Test func aFetchOnlyRunStaysFetching() {
        // `brew fetch` (prefetch, 0.8.3): its lines from V083PrefetchTests.
        var p = PhaseDetector()
        for line in ["==> Fetching hugo from homebrew/core", "==> Downloading https://ghcr.io/v2/homebrew/core/hugo/manifests/0.170.1",
                     "==> Downloading https://ghcr.io/v2/homebrew/core/hugo/blobs/sha256:8322"] {
            p.feed(line + "\n")
        }
        #expect(p.phase == .fetching)
    }

    @Test func carriageReturnsEndLines() {
        var p = PhaseDetector()
        p.feed("######## 40.0%\r==> Pouring x--1.bottle.tar.gz\r")
        #expect(p.phase == .installing)
    }
}

struct V097ProcessTrackingTests {
    @Test func epermMeansAliveEsrchMeansGone() {
        #expect(GroupLiveness.from(killResult: 0, errno: 0) == .alive)
        #expect(GroupLiveness.from(killResult: -1, errno: EPERM) == .alive)
        #expect(GroupLiveness.from(killResult: -1, errno: ESRCH) == .gone)
        #expect(GroupLiveness.from(killResult: -1, errno: EINVAL) == .alive, "never gone without proof")
    }

    /// The old libproc read returned nothing for root, so a root member's
    /// group looked gone. Now the sysctl info is enough.
    @Test func anOutsideGroupWithARootMemberIsStillThere() {
        let table = FakeProcessTable([fakeProc(200, parent: 100, group: 200, uid: 0, "/usr/sbin/installer")])
        let groups = StreamingProcessRunner.outsideGroups(100, tree: table.tree(below: 100), table: table)
        #expect(groups.map(\.pgid) == [200])
        #expect(groups.first?.isStillThere(table) == true)
        table.set(fakeProc(200, parent: 1, group: 200, uid: 0, "/usr/sbin/installer", start: ProcessStart(sec: 1_790_000_999, usec: 0)))
        #expect(groups.first?.isStillThere(table) == false, "same pid, another process")
    }

    /// The real kernel: sysctl reads a root process, and a group of root
    /// processes answers EPERM, which is alive.
    @Test func realSysctlReadsRootProcesses() throws {
        let table = SystemProcessTable()
        var root: ProcInfo?
        for pid in pid_t(2)..<pid_t(3000) {
            if let p = table.info(pid), p.uid == 0, p.pgid == pid { root = p; break }
        }
        let r = try #require(root, "a root group leader exists on any Mac")
        #expect(r.start.sec > 0)
        #expect(table.group(r.pgid) == .alive)
        // The libproc read this replaces fails for it (EPERM).
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        #expect(proc_pidinfo(r.pid, PROC_PIDTBSDINFO, 0, &info, size) != size)
    }

    @Test func realGroupGoesFromAliveToGone() async throws {
        // CI #42 (Swift 6.1.2): with `sleep 0.4` as the child, a loaded
        // runner sampled the group 2.6 s after the start, when it had already
        // ended. The child now lives until the test has sampled it: `cat`
        // reads a FIFO the test opens for writing (and closes) only after
        // the asserts, as b6be51d did for the runner's stop tests.
        let table = SystemProcessTable()
        let sink = TextSink()
        let runner = StreamingProcessRunner()
        let fifo = FileManager.default.temporaryDirectory.appendingPathComponent("v097-group-\(UUID().uuidString)").path
        #expect(mkfifo(fifo, 0o600) == 0)
        defer { unlink(fifo) }
        let task = Task { try await runner.stream("/bin/sh", ["-c", "cat \"$1\" >/dev/null & echo PG $$; wait", "sh", fifo], environment: [:]) { sink.add($0) } }
        let deadline = ContinuousClock.now + .seconds(30)
        while !sink.text.contains("\n"), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        let pgid = pid_t(sink.text.split(separator: "\n").first?.dropFirst(3) ?? "") ?? 0
        #expect(pgid > 1)
        // cat is started before the echo (`&`), but may not have been
        // exec'd yet: wait (bounded) for both members to be visible.
        while table.members(ofGroup: pgid).count < 2, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        #expect(table.group(pgid) == .alive)
        #expect(table.members(ofGroup: pgid).count == 2, "sh and its cat")
        // Release the child: a non-blocking open for writing succeeds once
        // cat has opened the FIFO (ENXIO before; bounded, never hangs); the
        // close is cat's EOF.
        var fd: Int32 = -1
        while fd < 0, ContinuousClock.now < deadline + .seconds(10) {
            fd = open(fifo, O_WRONLY | O_NONBLOCK)
            if fd < 0 { try await Task.sleep(for: .milliseconds(10)) }
        }
        #expect(fd >= 0, "cat opened the FIFO")
        if fd >= 0 { close(fd) } else { task.cancel() }
        _ = try await task.value
        #expect(table.group(pgid) == .gone)
    }
}

struct V097GroupWaitTests {
    final class Reports: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [StopProgress] = []
        func add(_ p: StopProgress) { lock.withLock { list.append(p) } }
        var all: [StopProgress] { lock.withLock { list } }
    }

    /// brew (100) exited; its installer (root, still in group 100, seen
    /// below brew while it ran) runs on.
    @Test func waitsForARootOnlyGroup() {
        let installer = fakeProc(103, parent: 1, uid: 0, "/usr/sbin/installer")
        let table = FakeProcessTable([installer])
        let wait = GroupWait(pgid: 100, brewStart: v097Start, snapshot: [installer], table: table, poll: 0.25, softLimit: 600)
        let reports = Reports()
        var polls = 0
        wait.run(elapsed: 0, stillRunningReported: OSAllocatedUnfairLock(initialState: false), report: { reports.add($0) }) { _ in
            polls += 1
            if polls == 3 { table.remove(103) }
        }
        #expect(polls == 3)
        #expect(reports.all == [.waitingForGroup(["installer"])])
    }

    @Test func softLimitReportsOnceAndNeverEnds() {
        let installer = fakeProc(103, parent: 1, uid: 0, "/usr/sbin/installer")
        let table = FakeProcessTable([installer])
        let wait = GroupWait(pgid: 100, brewStart: v097Start, snapshot: [installer], table: table, poll: 1, softLimit: 5)
        let reports = Reports()
        var polls = 0
        wait.run(elapsed: 2, stillRunningReported: OSAllocatedUnfairLock(initialState: false), report: { reports.add($0) }) { _ in
            polls += 1
            if polls == 20 { table.remove(103) }
        }
        // Past the limit it kept watching (20 polls) and said so once.
        #expect(polls == 20)
        #expect(reports.all == [.waitingForGroup(["installer"]), .stillRunning])
    }

    @Test func aWorkerThatLeftTheGroupStillCounts() {
        let worker = fakeProc(300, parent: 1, group: 300, uid: 0, "/usr/sbin/installer")
        let table = FakeProcessTable([worker])
        let wait = GroupWait(pgid: 100, snapshot: [worker], table: table)
        #expect(wait.anythingLeft())
        #expect(wait.leftNames() == ["installer"])
        // Its pid reused by another process: not ours, nothing left.
        table.set(fakeProc(300, parent: 1, group: 300, uid: 0, "/usr/sbin/installer", start: ProcessStart(sec: 1_790_000_500, usec: 0)))
        #expect(!wait.anythingLeft())
    }

    // Round 2 (pgid reuse): brew 100 started at v097Start and is gone.
    static let later = ProcessStart(sec: 1_790_000_900, usec: 0)

    @Test func aReusedPgidIsNotBrews() {
        // An unrelated group later got leader pid 100 (so pgid 100) and a child.
        let table = FakeProcessTable([fakeProc(100, parent: 1, uid: 0, "/usr/libexec/somed", start: Self.later),
                                      fakeProc(400, parent: 100, uid: 0, "/bin/sh", start: Self.later)])
        let sudo = fakeProc(101, parent: 100, uid: 0, "/usr/bin/sudo")
        let wait = GroupWait(pgid: 100, brewStart: v097Start, snapshot: [sudo], table: table)
        #expect(table.group(100) == .alive, "kill(-100, 0) alone would wait on it forever")
        #expect(!wait.anythingLeft())
        #expect(wait.leftNames().isEmpty)
    }

    @Test func aMemberStartedBeforeBrewIsNotBrews() {
        let older = ProcessStart(sec: 1_789_000_000, usec: 0)
        let table = FakeProcessTable([fakeProc(500, parent: 1, uid: 0, "/usr/sbin/installer", start: older)])
        let wait = GroupWait(pgid: 100, brewStart: v097Start, snapshot: [fakeProc(500, parent: 101, uid: 0, "/usr/sbin/installer", start: older)], table: table)
        #expect(!wait.anythingLeft())
    }

    @Test func aChildOfAnAcceptedProcessCounts() {
        // sudo (seen while brew ran) outlived brew and started the installer
        // after the last look: accepted through its parent.
        let sudo = fakeProc(101, parent: 1, uid: 0, "/usr/bin/sudo")
        let installer = fakeProc(103, parent: 101, uid: 0, "/usr/sbin/installer", start: Self.later)
        let table = FakeProcessTable([sudo, installer])
        let wait = GroupWait(pgid: 100, brewStart: v097Start, snapshot: [sudo], table: table)
        #expect(wait.leftNames() == ["sudo", "installer"])
        // A process in the group that nothing accepted leads to: not brew's.
        table.remove(101)
        #expect(!wait.anythingLeft())
    }
}

/// The runner with real processes. A table that wraps the real one
/// simulates what a test can't create: processes named `sleep` are shown
/// as root (and their group answers EPERM), or as a build tool.
struct V097RunnerSafeStopTests {
    struct WrappedTable: ProcessTable {
        let real = SystemProcessTable()
        /// `sleep` counts as root.
        var sleepIsRoot = false
        /// `sleep` is shown with this path instead (a build tool).
        var sleepPath: String?
        func info(_ pid: pid_t) -> ProcInfo? {
            guard var p = real.info(pid) else { return nil }
            if p.name == "sleep" {
                if sleepIsRoot { p.uid = 0 }
                if let sleepPath { p.path = sleepPath }
            }
            return p
        }
        func children(of pid: pid_t) -> [pid_t] { real.children(of: pid) }
        func members(ofGroup pgid: pid_t) -> [pid_t] { real.members(ofGroup: pgid) }
        func group(_ pgid: pid_t) -> GroupLiveness {
            let m = members(ofGroup: pgid)
            if !m.isEmpty, m.allSatisfy({ info($0)?.uid == 0 }) { return GroupLiveness.from(killResult: -1, errno: EPERM) }
            return real.group(pgid)
        }
    }

    final class Reports: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [StopProgress] = []
        func add(_ p: StopProgress) { lock.withLock { list.append(p) } }
        var all: [StopProgress] { lock.withLock { list } }
    }

    struct Run {
        var sent: [(pid: pid_t, sig: Int32)]
        /// What the stop did (round 3: without `.brewProcess`, the report
        /// of which brew it watches, which comes first).
        var reports: [StopProgress]
        var all: [StopProgress]
        var elapsed: Duration
        var threw: Bool
    }

    /// Runs `script` under `policy`, cancels at its READY line.
    func run(_ script: String, policy: StopPolicy = .safePoints, table: WrappedTable = WrappedTable(),
             formulaBuild: Bool = false, softLimit: Double = 600, grace: Double = 0.2) async throws -> Run {
        let sent = SentSignals()
        let runner = StreamingProcessRunner(killGrace: grace, interruptGrace: grace, sendSignal: { pid, sig in
            sent.add(pid, sig)
            _ = kill(pid, sig)
        }, processTable: table, pollInterval: 0.05, softLimit: softLimit)
        let reports = Reports()
        let context = StopContext(policy: policy, formulaBuild: { formulaBuild }, report: { reports.add($0) })
        let sink = TextSink()
        // CI fix (PR #40, run 46691733083): the timed part of a script must
        // not start before the stop. Scripts that read "$GO" (a FIFO) block
        // there, with no child process, until the test has cancelled; on a
        // loaded runner the test's cancel came 0.3-0.8 s after READY, after
        // brew's stand-in had already done its timed work or exited.
        let go = FileManager.default.temporaryDirectory.appendingPathComponent("v097-go-\(UUID().uuidString)").path
        guard mkfifo(go, 0o600) == 0 else { throw CocoaError(.fileWriteUnknown) }
        defer { unlink(go) }
        let task = Task {
            try await StopContext.$current.withValue(context) {
                try await runner.stream("/bin/sh", ["-c", script], environment: ["GO": go]) { sink.add($0) }
            }
        }
        let deadline = ContinuousClock.now + .seconds(20)
        while !sink.text.contains("READY"), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        try await Task.sleep(for: .milliseconds(100))
        let start = ContinuousClock.now
        task.cancel()
        // Then let the script go on (a script without `read < "$GO"` has no
        // reader: nothing to open, nothing to wait for).
        if script.contains("\"$GO\"") {
            let until = ContinuousClock.now + .seconds(10)
            while ContinuousClock.now < until {
                let fd = open(go, O_WRONLY | O_NONBLOCK)
                if fd >= 0 {
                    _ = "go\n".withCString { write(fd, $0, 3) }
                    close(fd)
                    break
                }
                try await Task.sleep(for: .milliseconds(10))
            }
        }
        var threw = false
        do { _ = try await task.value } catch ProcessRunnerError.cancelled { threw = true }
        let all = reports.all
        let actions = all.filter {
            switch $0 {
            case .brewProcess, .spawned: return false
            default: return true
            }
        }
        return Run(sent: sent.all, reports: actions, all: all, elapsed: ContinuousClock.now - start, threw: threw)
    }

    /// Round 2b: `.spawned` comes only after posix_spawn succeeded (and
    /// before any stop report); none when nothing was spawned
    /// (`aCancelBeforeTheSpawnSpawnsNothing` sees no reports at all).
    @Test func spawnedIsReportedOnceAfterTheSpawn() async throws {
        let r = try await run("trap 'exit 130' INT TERM; echo '==> Pouring x'; echo READY; sleep 0.3; exit 0")
        let spawned = r.all.filter { if case .spawned = $0 { return true }; return false }
        #expect(spawned.count == 1)
        #expect(r.all.first.map { if case .spawned = $0 { return true }; return false } == true)
    }

    @Test func aRootInstallerIsNeverSignalled() async throws {
        // brew's stand-in prints a package line and waits for its "root"
        // installer (sleep); INT and TERM would end it at once.
        let r = try await run("trap 'exit 130' INT TERM; echo '==> Running installer for x with `sudo`'; sleep 30 & W=$!; trap 'kill $W 2>/dev/null' EXIT; echo READY; read x < \"$GO\"; sleep 1.2; kill $W; exit 0",
                              table: WrappedTable(sleepIsRoot: true))
        #expect(r.sent.isEmpty, "no SIGINT, and no SIGTERM/SIGKILL after the graces (0.2 s each)")
        #expect(r.reports.first == .holding(.rootWorker))
        #expect(r.reports.last == .ended(exitCode: 0, signalled: false))
        #expect(r.elapsed >= .milliseconds(900), "the stream waited for brew to finish")
        #expect(r.threw, "still a cancel for the queue (the session reads the truth)")
        #expect(r.all.dropFirst().first.map { if case .brewProcess = $0 { return true }; return false } == true,
                "round 3: which brew, right after `.spawned` (round 2b)")
    }

    @Test func aPackageLineAloneHoldsWithoutEscalation() async throws {
        let r = try await run("trap 'exit 130' INT TERM; echo '==> Pouring xz--5.8.3.bottle.tar.gz'; echo READY; read x < \"$GO\"; i=0; while [ $i -lt 12 ]; do sleep 0.1; i=$((i+1)); done; exit 0")
        #expect(r.sent.isEmpty)
        #expect(r.reports.first == .holding(.installing))
        #expect(r.reports.last == .ended(exitCode: 0, signalled: false))
    }

    @Test func aDownloadInsideAnInstallStepHolds() async throws {
        // Round 2: the download safe point inside an install step is gone.
        let r = try await run("trap 'exit 130' INT TERM; echo '==> Fetching downloads for: xz'; echo READY; read x < \"$GO\"; i=0; while [ $i -lt 10 ]; do sleep 0.1; i=$((i+1)); done; exit 0")
        #expect(r.sent.isEmpty)
        #expect(r.reports.last == .ended(exitCode: 0, signalled: false))
    }

    @Test func theGroupIsWaitedForAfterBrewExits() async throws {
        // brew exits 0.3 s after the stop; its "root" sleep runs 1.5 s more
        // in brew's group (S0-e: sudo + installer outlived brew). The sleep
        // doesn't hold brew's output pipe (a pipe kept open makes the read
        // itself wait), so only the group wait can hold the stream.
        let r = try await run("trap '' INT; echo READY; read x < \"$GO\"; sleep 1.8 >/dev/null 2>&1 & sleep 0.3; exit 0",
                              table: WrappedTable(sleepIsRoot: true))
        #expect(r.sent.isEmpty)
        #expect(r.reports.contains(.waitingForGroup(["sleep"])))
        #expect(r.reports.last == .ended(exitCode: 0, signalled: false))
        #expect(r.elapsed >= .milliseconds(1200), "returned only once the group was gone")
    }

    @Test func aFetchStepIsInterruptedAtOnce() async throws {
        // `brew fetch` (the prefetch step) installs nothing: SIGINT.
        let r = try await run("trap 'exit 130' INT; echo '==> Fetching downloads for: xz'; echo READY; while :; do sleep 0.05; done",
                              policy: .interruptAtOnce)
        #expect(r.sent.map(\.sig) == [SIGINT])
        #expect(r.threw)
    }

    @Test func aSourceBuildGetsOneSigintNeverMore() async throws {
        // The "build tool" ignores SIGINT here: still no SIGTERM/SIGKILL.
        let r = try await run("trap '' INT; trap 'exit 143' TERM; echo '==> Installing xz'; sleep 30 & W=$!; trap 'kill $W 2>/dev/null' EXIT; echo READY; read x < \"$GO\"; sleep 1.0; kill $W; exit 0",
                              table: WrappedTable(sleepPath: "/usr/bin/clang"), formulaBuild: true, grace: 0.2)
        #expect(r.sent.map(\.sig) == [SIGINT])
        #expect(r.reports.first == .interrupted(.sourceBuild))
        #expect(r.reports.last == .ended(exitCode: 0, signalled: true))
    }

    @Test func aBuildToolWithoutAPlannedSourceBuildHolds() async throws {
        let r = try await run("trap 'exit 130' INT TERM; echo '==> Installing xz'; sleep 30 & W=$!; trap 'kill $W 2>/dev/null' EXIT; echo READY; read x < \"$GO\"; sleep 0.8; kill $W; exit 0",
                              table: WrappedTable(sleepPath: "/usr/bin/clang"), formulaBuild: false)
        #expect(r.sent.isEmpty)
    }

    @Test func pastTheSoftLimitItSaysSoAndStillKillsNothing() async throws {
        let r = try await run("trap 'exit 130' INT TERM; echo '==> Running installer for x'; sleep 30 & W=$!; trap 'kill $W 2>/dev/null' EXIT; echo READY; read x < \"$GO\"; sleep 1.0; kill $W; exit 0",
                              table: WrappedTable(sleepIsRoot: true), softLimit: 0.3)
        #expect(r.sent.isEmpty)
        #expect(r.reports.filter { $0 == .stillRunning }.count == 1)
        #expect(r.reports.last == .ended(exitCode: 0, signalled: false))
    }

    @Test func aCancelBeforeTheSpawnSpawnsNothing() async throws {
        let marker = FileManager.default.temporaryDirectory.appendingPathComponent("v097-nospawn-\(UUID().uuidString)").path
        for policy in [StopPolicy.safePoints, .interruptAtOnce] {
            let sent = SentSignals()
            let runner = StreamingProcessRunner(sendSignal: { sent.add($0, $1) })
            let reports = Reports()
            let context = StopContext(policy: policy, report: { reports.add($0) })
            let task = Task {
                withUnsafeCurrentTask { $0?.cancel() }
                return try await StopContext.$current.withValue(context) {
                    try await runner.stream("/usr/bin/touch", [marker], environment: [:]) { _ in }
                }
            }
            var threw = false
            do { _ = try await task.value } catch ProcessRunnerError.cancelled { threw = true }
            #expect(threw)
            #expect(sent.all.isEmpty, "no signal")
            #expect(reports.all.isEmpty)
            #expect(!FileManager.default.fileExists(atPath: marker), "never spawned")
        }
    }

    @Test func noContextKeepsTheOldStopForOtherCommands() async throws {
        // /bin/sh isn't brew install/upgrade/reinstall: SIGINT at once.
        let sent = SentSignals()
        let runner = StreamingProcessRunner(killGrace: 0.3, interruptGrace: 0.3) { pid, sig in
            sent.add(pid, sig)
            _ = kill(pid, sig)
        }
        let sink = TextSink()
        let task = Task { try await runner.stream("/bin/sh", ["-c", "trap 'exit 130' INT; echo READY; while :; do sleep 0.05; done"], environment: [:]) { sink.add($0) } }
        let deadline = ContinuousClock.now + .seconds(20)
        while !sink.text.contains("READY"), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        task.cancel()
        _ = try? await task.value
        #expect(sent.all.map(\.sig) == [SIGINT])
    }
}

struct V097StopTruthTests {
    let start = Date(timeIntervalSince1970: 1_790_000_000)
    var before: Date { start.addingTimeInterval(-86_400) }
    var during: Date { start.addingTimeInterval(20) }

    @Test func formulae() {
        #expect(StopTruth.classify(before: "1.0", now: "1.1", evidence: .notApplicable, runStart: start, stillRunning: false) == .finished(version: "1.1"))
        #expect(StopTruth.classify(before: "1.0", now: "1.0", evidence: .notApplicable, runStart: start, stillRunning: false) == .unchanged(version: "1.0"))
        #expect(StopTruth.classify(before: "1.0", now: nil, evidence: .notApplicable, runStart: start, stillRunning: false) == .unknown(version: "1.0"))
        #expect(StopTruth.classify(before: "1.0", now: "1.0", evidence: .notApplicable, runStart: start, stillRunning: true) == .stillRunning)
    }

    @Test func pkgCasks() {
        let fresh: ReceiptEvidence = .receipts(["com.s0.c2": .present(installTime: during)])
        let old: ReceiptEvidence = .receipts(["com.s0.c2": .present(installTime: before)])
        let gone: ReceiptEvidence = .receipts(["com.s0.c2": .absent])
        // G1: held, the installer finished, brew recorded 2.
        #expect(StopTruth.classify(before: "1", now: "2", evidence: fresh, runStart: start, stillRunning: false) == .finished(version: "2"))
        // Stopped during the download: nothing changed.
        #expect(StopTruth.classify(before: "1", now: "1", evidence: old, runStart: start, stillRunning: false) == .unchanged(version: "1"))
        // S0-c3: brew lists 1, the receipt is gone.
        #expect(StopTruth.classify(before: "1", now: "1", evidence: gone, runStart: start, stillRunning: false)
                == .partlyInstalled(version: "1", receipt: .missing))
        // S0-e window: brew lists 2, no receipt.
        #expect(StopTruth.classify(before: "1", now: "2", evidence: gone, runStart: start, stillRunning: false)
                == .partlyInstalled(version: "2", receipt: .missing))
        // The installer wrote a receipt during the run; brew still lists 1.
        #expect(StopTruth.classify(before: "1", now: "1", evidence: fresh, runStart: start, stillRunning: false)
                == .partlyInstalled(version: "1", receipt: .newer))
        #expect(StopTruth.classify(before: "1", now: "1", evidence: .receipts(["a": .unreadable]), runStart: start, stillRunning: false)
                == .unknown(version: "1"))
        // A receipt written in the step's first second still counts as this run's.
        let sameSecond: ReceiptEvidence = .receipts(["a": .present(installTime: start)])
        #expect(StopTruth.classify(before: "1", now: "1", evidence: sameSecond, runStart: start.addingTimeInterval(0.7), stillRunning: false)
                == .partlyInstalled(version: "1", receipt: .newer))
    }

    @Test func freshInstalls() {
        #expect(StopTruth.classify(before: "", now: "", evidence: .receipts(["a": .absent]), runStart: start, stillRunning: false) == .unchanged(version: ""))
        #expect(StopTruth.classify(before: "", now: "", evidence: .receipts(["a": .present(installTime: during)]), runStart: start, stillRunning: false)
                == .partlyInstalled(version: "", receipt: .newer))
        #expect(StopTruth.classify(before: "", now: "2", evidence: .receipts(["a": .present(installTime: during)]), runStart: start, stillRunning: false)
                == .finished(version: "2"))
    }

    @Test func casksWithoutReceiptIDs() {
        #expect(StopTruth.classify(before: "1", now: "2", evidence: .noIDs, runStart: start, stillRunning: false) == .finished(version: "2"))
        #expect(StopTruth.classify(before: "1", now: "1", evidence: .noIDs, runStart: start, stillRunning: false) == .unknown(version: "1"),
                "the old version may be a half upgrade: never called clean")
        #expect(StopTruth.classify(before: "1", now: "1", evidence: .notStarted, runStart: start, stillRunning: false) == .unchanged(version: "1"))
    }

    /// `pkgutil --pkg-info` on this Mac (macOS 27.2.1), 2026-12-01.
    @Test func pkgutilOutput() {
        let present = """
        package-id: com.apple.pkg.CLTools_SDK_macOS13
        version: 27.2.0.0.1792721143
        volume: /
        location: /
        install-time: 1793500356
        groups: com.apple.FindSystemFiles.pkg-group

        """
        #expect(StopTruth.receipt(exitCode: 0, output: present) == .present(installTime: Date(timeIntervalSince1970: 1_793_500_356)))
        #expect(StopTruth.receipt(exitCode: 1, output: "No receipt for 'com.nonexistent.x' found at '/'.\n") == .absent)
        #expect(StopTruth.receipt(exitCode: 0, output: "package-id: x\n") == .present(installTime: nil))
        #expect(StopTruth.receipt(exitCode: 2, output: "") == .unreadable)
    }

    @Test func readsEachReceiptWithPkgutil() async {
        struct Pkgutil: CommandRunning {
            let calls = SentArgs()
            func run(_ executable: String, _ arguments: [String], environment: [String: String]) async throws -> ProcessResult {
                calls.add([executable] + arguments)
                if arguments.last == "com.s0.c2" {
                    return ProcessResult(exitCode: 0, stdout: Data("package-id: com.s0.c2\ninstall-time: 1790000020\n".utf8), stderr: Data())
                }
                return ProcessResult(exitCode: 1, stdout: Data(), stderr: Data("No receipt for '\(arguments.last ?? "")' found at '/'.\n".utf8))
            }
        }
        let runner = Pkgutil()
        let got = await StopTruth.readReceipts(["com.s0.c2", "com.s0.gone"], runner: runner)
        #expect(got["com.s0.c2"] == .present(installTime: Date(timeIntervalSince1970: 1_790_000_020)))
        #expect(got["com.s0.gone"] == .absent)
        #expect(runner.calls.all.allSatisfy { $0.prefix(2) == ["/usr/sbin/pkgutil", "--pkg-info"] })
    }
}

final class SentArgs: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [[String]] = []
    func add(_ a: [String]) { lock.withLock { list.append(a) } }
    var all: [[String]] { lock.withLock { list } }
}

struct V097InstallerFailedTests {
    /// S0-b, brew 7.0.12: c3's postinstall exited 1.
    static let s0b = """
    ==> Running installer for s0-c3 with `sudo` (which may request your password)...
    Warning: Reverting upgrade for Cask s0-c3
    Error: s0/t/s0-c3: Failure while executing; `/usr/bin/sudo -u root -A -E LOGNAME=admin USER=admin USERNAME=admin -- /usr/sbin/installer -pkg /opt/homebrew/Caskroom/s0-c3/2/c3-2.pkg -target /` exited with 1. Here's the output:
    installer: Package name is c3-2
    installer: Installing at base path /
    installer: The install failed. (The Installer encountered an error that caused the installation to fail. An error occurred while running scripts from the package “c3-2.pkg”.)
    """

    @Test func recognised() {
        let lines = Self.s0b.components(separatedBy: "\n")
        #expect(BrewFailure.classify(lines) == .installerFailed)
        #expect(BrewFailureKind.installerFailed.title == "The macOS installer failed")
        #expect(BrewFailureKind.installerFailed.explanation.contains("may be left partly installed"))
        // Another sudo command failing is not the installer.
        #expect(BrewFailure.classify(["Error: x: Failure while executing; `/usr/bin/sudo -- /usr/sbin/pkgutil --forget x` exited with 1."]) != .installerFailed)
    }
}

/// The watcher itself, with a fake table and no real process.
struct V097WatchSafeStopTests {
    final class Cancels: @unchecked Sendable {
        private let lock = NSLock()
        private var pids: [pid_t] = []
        func add(_ p: pid_t) { lock.withLock { pids.append(p) } }
        var all: [pid_t] { lock.withLock { pids } }
    }

    /// A table whose answer changes on every read: the race between the
    /// snapshot and the decision, made certain.
    final class FlippingTable: ProcessTable, @unchecked Sendable {
        private let lock = NSLock()
        private var reads = 0
        let trees: [[ProcInfo]]
        init(_ trees: [[ProcInfo]]) { self.trees = trees }
        private func current() -> [ProcInfo] { lock.withLock { trees[reads % trees.count] } }
        func info(_ pid: pid_t) -> ProcInfo? { current().first { $0.pid == pid } }
        func children(of pid: pid_t) -> [pid_t] {
            // One read of the whole tree per call from brew's pid.
            if pid == 100 { lock.withLock { reads += 1 } }
            return current().filter { $0.ppid == pid }.map(\.pid)
        }
        func members(ofGroup pgid: pid_t) -> [pid_t] { current().filter { $0.pgid == pgid }.map(\.pid) }
        func group(_ pgid: pid_t) -> GroupLiveness { members(ofGroup: pgid).isEmpty ? .gone : .alive }
    }

    func watch(_ table: ProcessTable, polls: Int, phase: String = "", formulaBuild: Bool = false,
               cancels: Cancels? = nil) -> [(pid: pid_t, sig: Int32)] {
        let sent = SentSignals()
        let state = OSAllocatedUnfairLock(initialState: StreamingProcessRunner.RunState())
        state.withLock {
            $0.pid = 100
            $0.cancelled = true
            $0.phase.feed(phase)
        }
        let context = StopContext(formulaBuild: { formulaBuild })
        let send: @Sendable (pid_t, Int32) -> Void = { sent.add($0, $1) }
        var cancel: (@Sendable (pid_t) -> Bool)?
        if let cancels { cancel = { pid in cancels.add(pid); return true } }
        let settings = StreamingProcessRunner.StopSettings(
            policy: .safePoints, context: context, interruptGrace: 0, killGrace: 0,
            poll: 0.25, softLimit: 600, table: table, send: send, helperPath: v097Helper, cancelPassword: cancel)
        var n = 0
        StreamingProcessRunner.watchSafeStop(100, state: state, settings: settings) { _ in
            n += 1
            if n >= polls { state.withLock { $0.exited = true } }
        }
        return sent.all
    }

    @Test func theAskpassWindowCancelsTheHelperAndSignalsNothing() {
        let cancels = Cancels()
        let sent = watch(FakeProcessTable(v097PasswordTree), polls: 5, cancels: cancels)
        #expect(sent.isEmpty, "no signal to brew, sudo or the helper")
        #expect(cancels.all == [100], "the dialog of brew 100's step was cancelled, once")
    }

    @Test func noCancelWhenTheHelperIsGoneByTheTimeItActs() {
        // The snapshot saw the dialog; the re-read finds the installer instead.
        let cancels = Cancels()
        let sent = watch(FlippingTable([v097PasswordTree, v097InstallerTree]), polls: 6, cancels: cancels)
        #expect(sent.isEmpty)
        #expect(cancels.all.isEmpty)
    }

    @Test func anInstallStepNeverGetsASignalEvenWithARace() {
        // Every tree a stop could see outside the askpass window, flipping
        // between reads, with the phase flipping too: never a signal.
        let trees = [[], v097CurlTree, v097InstallerTree, [fakeProc(110, parent: 100, "/usr/bin/git")], v097CurlTree]
        for phase in ["", "==> Fetching downloads for: x\n", "==> Upgrading x\n"] {
            #expect(watch(FlippingTable(trees), polls: 12, phase: phase).isEmpty, "phase \(phase)")
        }
        // And no cancel without a cancel hook (no dialog to cancel): hold.
        #expect(watch(FakeProcessTable(v097PasswordTree), polls: 3).isEmpty)
    }

    @Test func aBuildRaceDoesNotSignal() {
        // clang in the snapshot, gone at the re-read (brew went on to pour).
        let sent = watch(FlippingTable([v097ClangTree, []]), polls: 1, formulaBuild: true)
        #expect(sent.isEmpty)
        // Still there at the re-read: one SIGINT to brew and to the build's session.
        let sent2 = watch(FakeProcessTable(v097ClangTree), polls: 4, formulaBuild: true)
        #expect(sent2.map(\.sig) == [SIGINT, SIGINT])
        #expect(sent2.map(\.pid) == [-100, -106])
    }
}

// Round 3: check-and-spawn is one step against a cancel; Quit Anyway hands
// brew's output pipe to a reader of its own.
struct V097AtomicSpawnTests {
    final class Box<T>: @unchecked Sendable {
        private let lock = NSLock()
        private var v: T
        init(_ v: T) { self.v = v }
        var value: T {
            get { lock.withLock { v } }
            set { lock.withLock { v = newValue } }
        }
    }

    /// The hook runs after the cancel check, inside the spawn's lock. It
    /// fires a cancel from another thread and holds on: the cancel can only
    /// land after the spawn, and then takes the ordinary (post-spawn) path.
    @Test func aCancelInTheSpawnWindowWaitsForTheSpawnAndHolds() async throws {
        let sent = SentSignals()
        let reports = V097RunnerSafeStopTests.Reports()
        let task = Box<Task<Int32, Error>?>(nil)
        let cancelReturned = Box<Date?>(nil)
        let hookAt = Box<Date?>(nil)
        var runner = StreamingProcessRunner(sendSignal: { sent.add($0, $1) }, pollInterval: 0.05)
        runner.beforeSpawn = {
            hookAt.value = Date()
            DispatchQueue.global().async {
                var n = 0
                while task.value == nil && n < 30_000 { usleep(1000); n += 1 }  // 30 s cap: only a broken test gets there
                task.value?.cancel()
                cancelReturned.value = Date()
            }
            usleep(300_000)
        }
        let sink = TextSink()
        let context = StopContext(policy: .safePoints, report: { reports.add($0) })
        task.value = Task {
            try await StopContext.$current.withValue(context) {
                try await runner.stream("/bin/sh", ["-c", "trap 'exit 130' INT TERM; echo '==> Pouring x'; echo READY; sleep 0.6; exit 0"],
                                        environment: [:]) { sink.add($0) }
            }
        }
        var threw = false
        do { _ = try await task.value!.value } catch ProcessRunnerError.cancelled { threw = true }
        #expect(threw)
        #expect(sink.text.contains("READY"), "the spawn went ahead: the cancel came after the check")
        let hook = try #require(hookAt.value), cancelled = try #require(cancelReturned.value)
        #expect(cancelled.timeIntervalSince(hook) >= 0.25, "the cancel waited for the spawn (one lock)")
        #expect(sent.all.isEmpty, "post-spawn path: an install step holds, no signal")
        #expect(reports.all.contains { if case .brewProcess = $0 { return true }; return false })
        // The first look may come before brew's output: a hold either way.
        #expect(reports.all.contains { if case .holding = $0 { return true }; return false })
        #expect(reports.all.last == .ended(exitCode: 0, signalled: false))
    }

    @Test func quitAnywayHandsThePipeToItsOwnReader() async throws {
        let sink = TextSink()
        let runner = StreamingProcessRunner()
        // 0.9.8: the shell waits for a go file instead of a fixed 0.8 s, so
        // a slow runner can't let it end before the handoff (release run
        // 46869562956 found the brew gone: handed was []). 20 s cap.
        let go = FileManager.default.temporaryDirectory.appendingPathComponent("v097-handoff-go-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: go) }
        let script = "echo PID $$; i=0; while [ ! -e '\(go)' ] && [ $i -lt 400 ]; do sleep 0.05; i=$((i+1)); done; echo LATE"
        let task = Task { try await runner.stream("/bin/sh", ["-c", script], environment: [:]) { sink.add($0) } }
        let deadline = ContinuousClock.now + .seconds(30)
        while !sink.text.contains("\n"), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        let pid = pid_t(sink.text.split(separator: "\n").first?.dropFirst(4) ?? "") ?? 0
        let handed = StreamingProcessRunner.detachForQuit(pids: [pid])
        #expect(handed.map(\.brew) == [pid])
        let reader = try #require(handed.first?.reader)
        let info = try #require(SystemProcessTable().info(reader))
        #expect(info.name == "cat")
        #expect(info.pgid == reader, "its own session: Tankard's exit doesn't touch it")
        #expect(StreamingProcessRunner.detachForQuit(pids: [pid + 100_000]).isEmpty, "only the brew asked for")
        // Round 4: handOff says true only for a reader that runs.
        #expect(!StreamingProcessRunner.handOff(pid: pid + 100_000, log: nil), "no such brew: no handoff, so no quit")
        FileManager.default.createFile(atPath: go, contents: nil)
        _ = try await task.value
        // EOF once brew is done: the reader ends by itself.
        let end = ContinuousClock.now + .seconds(30)
        var gone = false
        while ContinuousClock.now < end {
            var st: Int32 = 0
            if waitpid(reader, &st, WNOHANG) == reader { gone = true; break }
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(gone)
    }
}
