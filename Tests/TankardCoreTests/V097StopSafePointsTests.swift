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

struct V097StopDecisionTests {
    @Test func aRootInstallerAlwaysHolds() {
        #expect(StopSafety.decide(tree: v097InstallerTree, phase: .idle, downloadSeen: false) == .hold(.rootWorker))
        // Even with a download seen and curl running: the installer wins.
        #expect(StopSafety.decide(tree: v097InstallerTree + v097CurlTree, phase: .fetching, downloadSeen: true) == .hold(.rootWorker))
        #expect(StopSafety.rootWorkers(v097InstallerTree).map(\.pid) == [103, 104])
    }

    @Test func thePasswordDialogIsASafePoint() {
        #expect(StopSafety.decide(tree: v097PasswordTree, phase: .idle, downloadSeen: false) == .interrupt(.passwordDialog))
        #expect(StopSafety.decide(tree: v097PasswordTree, phase: .fetching, downloadSeen: false) == .interrupt(.passwordDialog))
        #expect(StopSafety.passwordHelper(v097PasswordTree)?.pid == 102)
    }

    @Test func sudoAloneIsNotTheDialogAndNotAWorker() {
        let sudoOnly = [fakeProc(101, parent: 100, uid: 0, "/usr/bin/sudo")]
        #expect(StopSafety.rootWorkers(sudoOnly).isEmpty)
        #expect(StopSafety.decide(tree: sudoOnly, phase: .idle, downloadSeen: false) == .hold(.unknownPhase))
    }

    @Test func aDownloadIsASafePointUntilBrewStartsAPackage() {
        #expect(StopSafety.decide(tree: v097CurlTree, phase: .fetching, downloadSeen: false) == .interrupt(.download))
        #expect(StopSafety.decide(tree: [], phase: .fetching, downloadSeen: true) == .interrupt(.download))
        // Offline, stuck at "Downloading bottle manifests" (stdout, not seen
        // yet): curl retrying is enough.
        #expect(StopSafety.decide(tree: v097CurlTree, phase: .idle, downloadSeen: false) == .interrupt(.download))
        #expect(StopSafety.decide(tree: v097CurlTree, phase: .installing, downloadSeen: true) == .hold(.installing))
    }

    @Test func nothingToGoOnHolds() {
        #expect(StopSafety.decide(tree: [], phase: .idle, downloadSeen: false) == .hold(.unknownPhase))
        // A fetch heading seen, the downloads over, brew's "==> Upgrading"
        // still in its stdout buffer: ambiguous, so it waits.
        #expect(StopSafety.decide(tree: [], phase: .fetching, downloadSeen: false) == .hold(.unknownPhase))
        #expect(StopSafety.decide(tree: v097PasswordTree, phase: .installing, downloadSeen: false) == .hold(.installing))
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
        // brew has long started s0-c1, but its stdout block hasn't come.
        // With the downloads over, the rule holds (ambiguous = unsafe).
        #expect(StopSafety.decide(tree: [], phase: p.phase, downloadSeen: false) == .hold(.unknownPhase))
        // Its password dialog is a safe point by HK-47's rule (a).
        #expect(StopSafety.decide(tree: v097PasswordTree, phase: p.phase, downloadSeen: false) == .interrupt(.passwordDialog))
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
        let table = SystemProcessTable()
        let sink = TextSink()
        let runner = StreamingProcessRunner()
        let task = Task { try await runner.stream("/bin/sh", ["-c", "sleep 0.4 & echo PG $$; wait"], environment: [:]) { sink.add($0) } }
        let deadline = ContinuousClock.now + .seconds(10)
        while !sink.text.contains("\n"), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        let pgid = pid_t(sink.text.split(separator: "\n").first?.dropFirst(3) ?? "") ?? 0
        #expect(pgid > 1)
        #expect(table.group(pgid) == .alive)
        #expect(table.members(ofGroup: pgid).count == 2, "sh and its sleep")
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

    /// brew (100) exited; its installer (root, still in group 100) runs on.
    @Test func waitsForARootOnlyGroup() {
        let table = FakeProcessTable([fakeProc(103, parent: 1, uid: 0, "/usr/sbin/installer")])
        let wait = GroupWait(pgid: 100, snapshot: [], table: table, poll: 0.25, softLimit: 600)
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
        let table = FakeProcessTable([fakeProc(103, parent: 1, uid: 0, "/usr/sbin/installer")])
        let wait = GroupWait(pgid: 100, snapshot: [], table: table, poll: 1, softLimit: 5)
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
}

/// The runner with real processes. "Root" is simulated: a table that wraps
/// the real one reports `sleep` as uid 0 (and, for its group, EPERM).
struct V097RunnerSafeStopTests {
    struct RootSleepTable: ProcessTable {
        let real = SystemProcessTable()
        /// Processes with this name count as root (nil: none).
        var rootName: String?
        func info(_ pid: pid_t) -> ProcInfo? {
            guard var p = real.info(pid) else { return nil }
            if let rootName, p.name == rootName { p.uid = 0 }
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
        var reports: [StopProgress]
        var elapsed: Duration
        var threw: Bool
    }

    /// Runs `script` under the safe-point policy, cancels at its READY line.
    func run(_ script: String, rootName: String? = nil, downloadSeen: @escaping @Sendable () -> Bool = { false },
             softLimit: Double = 600, grace: Double = 0.2, afterCancel: (@Sendable () -> Void)? = nil) async throws -> Run {
        let sent = SentSignals()
        let runner = StreamingProcessRunner(killGrace: grace, interruptGrace: grace, sendSignal: { pid, sig in
            sent.add(pid, sig)
            _ = kill(pid, sig)
        }, processTable: RootSleepTable(rootName: rootName), pollInterval: 0.05, softLimit: softLimit)
        let reports = Reports()
        let context = StopContext(policy: .safePoints, downloadSeen: downloadSeen, report: { reports.add($0) })
        let sink = TextSink()
        let task = Task {
            try await StopContext.$current.withValue(context) {
                try await runner.stream("/bin/sh", ["-c", script], environment: [:]) { sink.add($0) }
            }
        }
        let deadline = ContinuousClock.now + .seconds(20)
        while !sink.text.contains("READY"), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        try await Task.sleep(for: .milliseconds(100))
        let start = ContinuousClock.now
        task.cancel()
        afterCancel?()
        var threw = false
        do { _ = try await task.value } catch ProcessRunnerError.cancelled { threw = true }
        return Run(sent: sent.all, reports: reports.all, elapsed: ContinuousClock.now - start, threw: threw)
    }

    @Test func aRootInstallerIsNeverSignalled() async throws {
        // brew's stand-in prints a package line and waits for its "root"
        // installer (sleep); INT and TERM would end it at once.
        let r = try await run("trap 'exit 130' INT TERM; echo '==> Running installer for x with `sudo`'; sleep 1.2 & echo READY; wait $!; exit 0", rootName: "sleep")
        #expect(r.sent.isEmpty, "no SIGINT, and no SIGTERM/SIGKILL after the graces (0.2 s each)")
        #expect(r.reports.first == .holding(.rootWorker))
        #expect(r.reports.last == .ended(exitCode: 0, signalled: false))
        #expect(r.elapsed >= .milliseconds(900), "the stream waited for brew to finish")
        #expect(r.threw, "still a cancel for the queue (the session reads the truth)")
    }

    @Test func aPackageLineAloneHoldsWithoutEscalation() async throws {
        let r = try await run("trap 'exit 130' INT TERM; echo '==> Pouring xz--5.8.3.bottle.tar.gz'; echo READY; i=0; while [ $i -lt 12 ]; do sleep 0.1; i=$((i+1)); done; exit 0")
        #expect(r.sent.isEmpty)
        #expect(r.reports.first == .holding(.installing))
        #expect(r.reports.last == .ended(exitCode: 0, signalled: false))
    }

    @Test func theGroupIsWaitedForAfterBrewExits() async throws {
        // brew exits 0.3 s after the stop; its "root" sleep runs 1.5 s more
        // in brew's group (S0-e: sudo + installer outlived brew).
        // The sleep doesn't hold brew's output pipe (a pipe kept open makes
        // the read itself wait), so only the group wait can hold the stream.
        let r = try await run("trap '' INT; sleep 1.8 >/dev/null 2>&1 & echo READY; sleep 0.3; exit 0", rootName: "sleep")
        #expect(r.sent.isEmpty)
        #expect(r.reports.contains(.waitingForGroup(["sleep"])))
        #expect(r.reports.last == .ended(exitCode: 0, signalled: false))
        #expect(r.elapsed >= .milliseconds(1200), "returned only once the group was gone")
    }

    @Test func aDownloadIsInterrupted() async throws {
        let r = try await run("trap 'exit 130' INT; echo '==> Fetching downloads for: xz'; echo READY; while :; do sleep 0.05; done",
                              downloadSeen: { true })
        #expect(r.sent.map(\.sig) == [SIGINT])
        #expect(r.reports.first == .interrupted(.download))
        #expect(r.reports.last == .ended(exitCode: 130, signalled: true))
    }

    @Test func aHoldWithNoEvidenceInterruptsOnceADownloadShows() async throws {
        let seen = OSAllocatedUnfairLock(initialState: false)
        let r = try await run("trap 'exit 130' INT; echo READY; while :; do sleep 0.05; done",
                              downloadSeen: { seen.withLock { $0 } }, afterCancel: {
                                  usleep(300_000)
                                  seen.withLock { $0 = true }
                              })
        #expect(r.reports.first == .holding(.unknownPhase))
        #expect(r.reports.contains(.interrupted(.download)))
        #expect(r.sent.map(\.sig) == [SIGINT])
    }

    @Test func aHoldForAPackageStaysAHold() async throws {
        let seen = OSAllocatedUnfairLock(initialState: false)
        let r = try await run("trap 'exit 130' INT TERM; echo '==> Upgrading xz'; echo READY; i=0; while [ $i -lt 10 ]; do sleep 0.1; i=$((i+1)); done; exit 0",
                              downloadSeen: { seen.withLock { $0 } }, afterCancel: { seen.withLock { $0 = true } })
        #expect(r.sent.isEmpty, "a later download hint doesn't make an install interruptible")
        #expect(r.reports.last == .ended(exitCode: 0, signalled: false))
    }

    @Test func pastTheSoftLimitItSaysSoAndStillKillsNothing() async throws {
        let r = try await run("trap 'exit 130' INT TERM; echo '==> Running installer for x'; sleep 1.0 & echo READY; wait $!; exit 0",
                              rootName: "sleep", softLimit: 0.3)
        #expect(r.sent.isEmpty)
        #expect(r.reports.filter { $0 == .stillRunning }.count == 1)
        #expect(r.reports.last == .ended(exitCode: 0, signalled: false))
    }

    @Test func escalationOnlyWhileStillSafe() async throws {
        // A download that ignores SIGINT: SIGTERM follows after the grace.
        let r = try await run("trap '' INT; trap 'exit 143' TERM; echo READY; while :; do sleep 0.05; done",
                              downloadSeen: { true }, grace: 0.3)
        #expect(r.sent.map(\.sig) == [SIGINT, SIGTERM])
        #expect(r.reports.last == .ended(exitCode: 143, signalled: true))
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
    func watch(beforeStart: Bool, trees: [[ProcInfo]], phase: String = "") -> [(pid: pid_t, sig: Int32)] {
        let sent = SentSignals()
        let table = FakeProcessTable()
        let state = OSAllocatedUnfairLock(initialState: StreamingProcessRunner.RunState())
        state.withLock {
            $0.pid = 100
            $0.cancelled = true
            $0.phase.feed(phase)
        }
        let settings = StreamingProcessRunner.StopSettings(policy: .safePoints, context: nil, interruptGrace: 1000, killGrace: 1000,
                                                           poll: 0.25, softLimit: 600, table: table, send: { sent.add($0, $1) })
        var polls = 0
        func show(_ i: Int) {
            for p in table.tree(below: 100) { table.remove(p.pid) }
            if i < trees.count { for p in trees[i] { table.set(p) } }
        }
        show(0)
        StreamingProcessRunner.watchSafeStop(100, state: state, settings: settings, beforeStart: beforeStart) { _ in
            polls += 1
            if polls >= trees.count { state.withLock { $0.exited = true } } else { show(polls) }
        }
        return sent.all
    }

    @Test func cancelledBeforeSpawnInterruptsAtTheFirstLook() {
        #expect(watch(beforeStart: true, trees: [[]]).map(\.sig) == [SIGINT])
    }

    @Test func onlyTheFirstLook() {
        // A child at the first look (not a safe one), then none: brew pours
        // in its own process, so an empty tree later proves nothing.
        let git = [fakeProc(110, parent: 100, "/usr/bin/git")]
        #expect(watch(beforeStart: true, trees: [git, [], []]).isEmpty)
        // Output already says a package started: no shortcut either.
        #expect(watch(beforeStart: true, trees: [[], []], phase: "==> Pouring x\n").isEmpty)
    }

    @Test func aCancelAfterSpawnNeverTakesTheShortcut() {
        #expect(watch(beforeStart: false, trees: [[], [], []]).isEmpty)
    }
}
