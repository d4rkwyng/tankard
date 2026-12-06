@testable import AskpassSupport
import Foundation
import os
import Testing
@testable import TankardCore
@testable import TankardAppModel

// 0.9.7 gate fixes (scratch tankard-097-gate.md):
// F1: the launch gate's lsof sweep froze the window (one lsof per lock
// file, on the main actor, twice per look). S3/B5: Stop Now cancels our
// password dialog also after brew started a package, through the helper's
// one decision. History: a group (or step) brew ran to its end isn't
// "stopped". Minor: the hold timer, group Stop wording, two text nits.

// MARK: F1: the launch gate

@MainActor
struct V097GateLaunchProbeTests {
    /// A Homebrew prefix with `n` lock files.
    func prefix(locks n: Int) throws -> String {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("v097-locks-\(UUID().uuidString)").path
        let dir = root + "/var/homebrew/locks"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        for i in 0..<n { FileManager.default.createFile(atPath: dir + "/f\(i).formula.lock", contents: nil) }
        return root
    }

    final class Runs: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [(String, [String])] = []
        private var main: [Bool] = []
        let answer: String
        init(answer: String) { self.answer = answer }
        func run(_ e: String, _ a: [String]) -> String? {
            lock.withLock {
                list.append((e, a))
                main.append(pthread_main_np() != 0)
            }
            return answer
        }
        var calls: [(String, [String])] { lock.withLock { list } }
        var onMain: [Bool] { lock.withLock { main } }
    }

    @Test func oneLsofCoversEveryLockFile() throws {
        let root = try prefix(locks: 100)
        defer { try? FileManager.default.removeItem(atPath: root) }
        let free = Runs(answer: "")
        let t0 = ContinuousClock.now
        #expect(!LockHolders.anyHeld(prefix: root) { free.run($0, $1) })
        #expect(ContinuousClock.now - t0 < .milliseconds(300), "one poll over 100 lock files")
        #expect(free.calls.count == 1, "one process spawn per poll, not one per lock file")
        let (exe, args) = try #require(free.calls.first)
        #expect(exe == "/usr/sbin/lsof")
        #expect(Array(args.prefix(2)) == ["-t", "--"])
        #expect(Set(args.dropFirst(2)).count == 100, "every lock file in that one call")
        #expect(args.dropFirst(2).allSatisfy { $0.hasPrefix(root + "/var/homebrew/locks/") })
        // A holder's pid in lsof's answer: held.
        let held = Runs(answer: "4242\n")
        #expect(LockHolders.anyHeld(prefix: root) { held.run($0, $1) })
        #expect(held.calls.count == 1)
        // lsof can't run: not held (as before).
        #expect(!LockHolders.anyHeld(prefix: root) { _, _ in nil })
    }

    @Test func noLockFilesNoLsof() throws {
        let root = try prefix(locks: 0)
        defer { try? FileManager.default.removeItem(atPath: root) }
        let runs = Runs(answer: "4242\n")
        #expect(!LockHolders.anyHeld(prefix: root) { runs.run($0, $1) })
        #expect(runs.calls.isEmpty)
        #expect(!LockHolders.anyHeld(prefix: root + "/missing") { runs.run($0, $1) })
        #expect(runs.calls.isEmpty)
    }

    @Test func theProbeRunsOffTheMainThreadOneSpawnPerPoll() async throws {
        let root = try prefix(locks: 100)
        defer { try? FileManager.default.removeItem(atPath: root) }
        let runs = Runs(answer: "")
        let client = makeClient(FakeInfoRunner(log: CallLog(), info: demoIntelInfo()))
        let processLooks = OSAllocatedUnfairLock(initialState: [Bool]())
        let probe = HomebrewBusyProbe(heldBrew: nil, table: SystemProcessTable(), client: client,
                                      processesBusy: { _ in processLooks.withLock { $0.append(pthread_main_np() != 0) }; return false },
                                      lockHeld: { _ in LockHolders.anyHeld(prefix: root) { runs.run($0, $1) } })
        // The poll's own time, measured where it runs (off the main
        // thread). The await around it also waits for the main actor to
        // take the answer back, which under the full suite's parallel
        // @MainActor tests says nothing about the poll.
        let took = OSAllocatedUnfairLock(initialState: [Duration]())
        let timed = HomebrewBusyProbe(heldBrew: nil, table: SystemProcessTable(), client: client,
                                      processesBusy: probe.processesBusy,
                                      lockHeld: { c in
                                          let t0 = ContinuousClock.now
                                          defer { took.withLock { $0.append(ContinuousClock.now - t0) } }
                                          return probe.lockHeld?(c) ?? false
                                      })
        for poll in 1...3 {
            #expect(await timed.check() == false)
            #expect(runs.calls.count == poll, "one lsof per poll")
        }
        for (i, d) in took.withLock({ $0 }).enumerated() {
            #expect(d < .milliseconds(300), "poll \(i + 1) with 100 lock files took \(d)")
        }
        #expect(took.withLock { $0.count } == 3)
        #expect(runs.onMain == [false, false, false], "lsof never on the main thread")
        #expect(processLooks.withLock { $0 } == [false, false, false], "nor the process scan")
    }

    @Test func aBrewRunningSkipsTheLsof() async throws {
        let runs = Runs(answer: "")
        let client = makeClient(FakeInfoRunner(log: CallLog(), info: demoIntelInfo()))
        let probe = HomebrewBusyProbe(heldBrew: nil, table: SystemProcessTable(), client: client,
                                      processesBusy: { _ in true },
                                      lockHeld: { _ in LockHolders.anyHeld(prefix: "/nonexistent") { runs.run($0, $1) } })
        #expect(await probe.check())
        #expect(runs.calls.isEmpty, "the cheap process scan answered first")
    }

    /// The gate's look blocks (as a slow lsof would). The main actor must
    /// keep running meanwhile: the test itself (main actor) sees the look
    /// still blocked. Before the fix the look ran on the main actor, so the
    /// test could only run again after it had returned.
    @Test func theLaunchGateNeverBlocksTheMainActor() async throws {
        let entered = OSAllocatedUnfairLock(initialState: false)
        let released = OSAllocatedUnfairLock(initialState: false)
        let onMain = OSAllocatedUnfairLock(initialState: [Bool]())
        let busy = OSAllocatedUnfairLock(initialState: true)
        let gate = DispatchSemaphore(value: 0)
        var deps = Demo.dependencies(.intelbrew, pace: 0)
        deps.streamRunner = FakeStreamRunner(log: CallLog()) { _, _ in 0 }
        deps.processTable = ToggleTable()
        deps.lastSessionPoll = .milliseconds(20)
        deps.homebrewBusy = { _ in
            onMain.withLock { $0.append(pthread_main_np() != 0) }
            if !entered.withLock({ e in defer { e = true }; return e }) {
                // Long enough that only gate.signal() releases it: with 5 s, a CI
                // runner that starved the main actor past 5 s released the look
                // on its own and failed the check below (#45, run 46787842545).
                _ = gate.wait(timeout: .now() + 120)
                released.withLock { $0 = true }
            }
            return busy.withLock { $0 }
        }
        deps.brewLockHeld = { _ in
            onMain.withLock { $0.append(pthread_main_np() != 0) }
            return false
        }
        let store = AppStore(deps: deps, settings: testSettings())
        let task = Task { await store.start() }
        // 60 s, not 4: a starved CI runner took over 4 s just to reach the
        // look (#48 push run 46873528703). The check that matters is the next
        // one, and the look stays blocked until gate.signal() (120 s cap).
        #expect(await waitUntil(timeout: .seconds(60)) { entered.withLock { $0 } })
        #expect(!released.withLock { $0 }, "the main actor ran while the look was still blocked")
        gate.signal()
        #expect(await waitUntil { store.lastSessionInstall == .running([]) })
        busy.withLock { $0 = false }
        await task.value
        let looks = onMain.withLock { $0 }
        #expect(looks.count >= 3, "polled, then the lock files looked at once no brew runs")
        #expect(looks.allSatisfy { !$0 }, "no look on the main thread")
        #expect(store.refreshesCompleted >= 1)
    }
}

// MARK: S3/B5: Stop Now and the password dialog

// Review (labels): Stop Now requests are kept per process (pid + start), in one
// process-wide set. Each test gets a brew stand-in child of its own (flake
// 2026-12-05: with getpid() the tests, and any other test's ticket cleanup for
// this process, shared one ticket and erased each other's request).
final class V097GateStopRequestTests {
    let child: SleepChild
    init() throws { child = try SleepChild() }
    deinit { child.end() }

    func privateDir() throws -> String {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("v097-tickets-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return dir
    }

    var me: AskpassTicket.Ticket { child.ticket }

    @Test func stopNowIsARequestAndOnlyTheHelpersDecisionMarksTheStep() throws {
        let dir = try privateDir()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        #expect(AskpassTicket.cancelDialog(pid: child.pid, directory: dir))
        #expect(AskpassTicket.stopRequested(me, in: dir))
        #expect(!AskpassTicket.isCancelled(me, in: dir), "a request alone refuses nothing")
        #expect(AskpassTicket.dialogStopOutcome(pid: child.pid, directory: dir) == .pending)
        // The helper's watch: Stop Now is the first decision.
        var d = AskpassDecision()
        let stopFirst = d.decideCancel(.stopNow)
        #expect(stopFirst)
        let okLater = d.decideOK()
        #expect(!okLater, "an OK after it is refused")
        #expect(!d.sendsPassword)
        AskpassTicket.markCancelled(me, in: dir, reason: d.cancelReason)
        #expect(AskpassTicket.isCancelled(me, in: dir))
        #expect(AskpassTicket.cancelReason(me, in: dir) == .stopNow)
        #expect(AskpassTicket.dialogStopOutcome(pid: child.pid, directory: dir) == .cancelled)
    }

    @Test func theUsersOKFirstWithdrawsTheRequestAndMarksNothing() throws {
        let dir = try privateDir()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        var d = AskpassDecision()
        let okFirst = d.decideOK()
        #expect(okFirst)
        #expect(AskpassTicket.requestStop(me, in: dir))
        let stopLater = d.decideCancel(.stopNow)
        #expect(!stopLater, "Stop Now came second: refused")
        #expect(d.sendsPassword)
        // The helper after runModal: OK, so the request goes, and no mark.
        AskpassTicket.withdrawStop(me, in: dir)
        #expect(!AskpassTicket.stopRequested(me, in: dir))
        #expect(!AskpassTicket.isCancelled(me, in: dir), "no later sudo of the step is refused")
        #expect(AskpassTicket.dialogStopOutcome(pid: child.pid, directory: dir) == .pending)
        // The app's side withdraws too (idempotent).
        AskpassTicket.withdrawDialogStop(pid: child.pid, directory: dir)
        #expect(!AskpassTicket.stopRequested(me, in: dir))
    }

    @Test func aLockBeforeStopNowKeepsTheLockReason() throws {
        let dir = try privateDir()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        var d = AskpassDecision()
        let lockFirst = d.decideCancel(.screenLocked)
        #expect(lockFirst)
        #expect(AskpassTicket.requestStop(me, in: dir))
        let stopLater = d.decideCancel(.stopNow)
        #expect(!stopLater, "first decision wins")
        AskpassTicket.markCancelled(me, in: dir, reason: d.cancelReason)
        #expect(AskpassTicket.cancelReason(me, in: dir) == .screenLocked)
    }

    @Test func theRequestGoesWithTheTicketAndIsNotAStray() throws {
        let dir = try privateDir()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let cleanup = try #require(AskpassTicket.issue(pid: child.pid, environment: [Askpass.askpassKey: "/x/tankard-askpass"], directory: dir))
        #expect(AskpassTicket.requestStop(me, in: dir))
        _ = AskpassTicket.readAll(in: dir, deleteStray: true)
        #expect(AskpassTicket.stopRequested(me, in: dir), "a .stoprequest is a known name, not a stray")
        cleanup()
        #expect(!FileManager.default.fileExists(atPath: AskpassTicket.stopRequestPath(me, in: dir)))
        // Not in a folder others can read: refused.
        chmod(dir, 0o755)
        #expect(!AskpassTicket.requestStop(me, in: dir))
    }

    @Test func aStopNowReasonFollowsTheSinceCountRule() {
        let log = AskpassCancelLog()
        let before = log.count
        log.record(reason: .stopNow)
        #expect(log.reason(since: before) == .stopNow)
        #expect(log.reason(since: log.count) == nil, "a later step's start count sees no old reason")
    }
}

@MainActor
struct V097GateStopSessionTests {
    @Test func theConfirmationSaysTheDialogClosesAlsoAfterAPackageStarted() {
        let f = UpgradeSession.stopKind
        #expect(f(.installing, true, false, true) == .cancelPassword)
        #expect(f(.installing, true, true, true) == .cancelPassword, "the dialog first, as the runner decides")
        #expect(f(.installing, false, false, true) == .hold)
        #expect(UpgradeSession.stopNowWarning(name: "s0-c1", kind: .cancelPassword)
                == "Stopping now closes the password dialog, so Homebrew stops s0-c1 with its own rollback, and nothing after it starts. Tankard then checks what is installed.")
    }

    @Test func groupWordingDoesNotPromiseNothingAfterIt() {
        let hold = UpgradeSession.stopNowWarning(name: "s0-c5", kind: .hold, inGroup: true)
        let cancel = UpgradeSession.stopNowWarning(name: "s0-c1", kind: .cancelPassword, inGroup: true)
        #expect(hold == "s0-c5 is being changed now and can't be interrupted safely. The password group is one Homebrew command, so it may go on to the group's other apps; Tankard closes any password dialog it shows. Tankard then checks each app.")
        #expect(cancel == "Stopping now closes the password dialog, so Homebrew stops s0-c1 with its own rollback, and the group's other apps don't get the password. Tankard then checks each app.")
        for t in [hold, cancel] {
            #expect(!t.contains("nothing after it starts"))
            #expect(!t.contains("undoes"))
        }
    }

    /// B5: Stop Now while the group's dialog is up (the runner cancels it:
    /// `.interrupted(.passwordDialog)`, no signal). brew goes on, but the
    /// helper's mark refuses every later sudo: a, whose dialog it was, and
    /// b, which brew reached, are stopped and read again; c, which brew
    /// never reached, is not run. Nobody runs one by one afterwards.
    @Test func stopWithTheGroupsDialogUpStopsTheRestWithTrueOutcomes() async {
        let calls = V097PasswordGroupTests.Calls()
        let s = V097PasswordGroupTests().session(calls: calls, brew: { args, out in
            guard args.count > 3 else { return 0 }
            StopContext.current?.report(.spawned(pid: 4242, start: nil))
            out(Data("==> Upgrading a\n  1 -> 2\n==> Uninstalling packages with `sudo` (which may request your password)...\n".utf8))
            while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(10)) }
            StopContext.current?.report(.interrupted(.passwordDialog))
            out(Data("""
            Error: homebrew/cask/a: Failure while executing; `/usr/bin/sudo -u root -A -E -- /usr/bin/xargs -0 -- /bin/rm --` exited with 1. Here's the output:
            sudo: no password was provided
            sudo: a password is required
            ==> Upgrading b
              1 -> 2
            ==> Uninstalling packages with `sudo` (which may request your password)...
            Error: homebrew/cask/b: Failure while executing; `/usr/bin/sudo -u root -A -E -- /usr/sbin/pkgutil --forget com.b` exited with 1. Here's the output:
            sudo: a password is required

            """.utf8))
            StopContext.current?.report(.ended(exitCode: 1, signalled: false))
            throw ProcessRunnerError.cancelled
        }, found: { _ in ["cask:a": "1", "cask:b": "1", "cask:c": "1"] })
        #expect(await waitUntil { s.items[1].state == .running })
        #expect(s.stopKind == .hold, "no dialog seen by the sheet yet: the hold text")
        #expect(s.stoppingAGroup)
        s.stopNow()
        #expect(await waitUntil { s.isFinished })
        let (a, b, c) = (s.items[1], s.items[2], s.items[3])
        #expect(s.items[0].state == .done, "the formula step before the group")
        #expect([a, b, c].allSatisfy { $0.state == .cancelled }, "stopped, not failed")
        #expect(s.stoppedWhileRunning == [a.id, b.id], "read again: brew reached them")
        #expect(!s.stoppedWhileRunning.contains(c.id), "brew never got to c")
        #expect(s.sudoCommand == nil, "no 'run it in Terminal': the user stopped it")
        #expect(calls.brews.count == 2, "no member run again one by one")
        #expect(calls.resetCount == 1, "sudo -k after the group, as always")
        #expect(s.log.lines.contains { $0.contains("the group's other apps get no password") })
        let members = s.groupHistoryMembers?.1
        #expect(members == [.init(name: "a", outcome: .cancelled), .init(name: "b", outcome: .cancelled),
                            .init(name: "c", outcome: .notStarted)])
        #expect(s.title == "Upgrade stopped")
    }

    /// A member with an error of its own (its installer failed before the
    /// stop) stays failed; the stopped ones are stopped.
    @Test func aRealFailureInAStoppedGroupStaysAFailure() async {
        let calls = V097PasswordGroupTests.Calls()
        let s = V097PasswordGroupTests().session(calls: calls, brew: { args, out in
            guard args.count > 3 else { return 0 }
            StopContext.current?.report(.spawned(pid: 4242, start: nil))
            out(Data("""
            ==> Upgrading a
            Error: homebrew/cask/a: Failure while executing; `/usr/bin/sudo -u root -A -E -- /usr/sbin/installer -pkg a.pkg -target /` exited with 1. Here's the output:
            installer: The install failed.
            ==> Upgrading b

            """.utf8))
            while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(10)) }
            StopContext.current?.report(.interrupted(.passwordDialog))
            StopContext.current?.report(.ended(exitCode: 1, signalled: false))
            throw ProcessRunnerError.cancelled
        }, found: { _ in ["cask:a": "1", "cask:b": "1", "cask:c": "1"] })
        #expect(await waitUntil { s.items[2].state == .running })
        s.stopNow()
        #expect(await waitUntil { s.isFinished })
        #expect(s.items[1].state == .failed(1), "a's installer failed on its own")
        #expect(s.items[2].state == .cancelled)
        #expect(s.items[3].state == .cancelled)
        #expect(s.groupHistoryMembers?.1.map(\.outcome) == [.failed, .cancelled, .notStarted])
    }

    @Test func theHoldTimerRedrawsAndShowsTheElapsedTime() async {
        let release = Latch()
        defer { release.release() }
        let t = V097StopNowSessionTests()
        let p = t.cask("s0-c2", receipts: ["com.s0.c2"])
        let s = t.session([p], onStop: .holdUntil(release), check: { _ in ["cask:s0-c2": "2"] },
                          receipts: { _ in ["com.s0.c2": .present(installTime: Date())] })
        #expect(await waitUntil { s.current != nil })
        #expect(!s.statusTicks, "nothing changes with the clock alone yet")
        s.stopNow()
        #expect(await waitUntil { s.finishingBeforeStop })
        #expect(s.statusTicks, "the sheet redraws the status line every second while it holds")
        #expect(s.finishingSince != nil)
        if let since = s.finishingSince {
            #expect(s.statusLine(behindBrewUpdate: false, at: since.addingTimeInterval(35)) == "Finishing s0-c2 before stopping (0:35)")
        }
    }
}

// MARK: History: the label from the real outcome

@MainActor
struct V097GateHistoryTests {
    let command = QueuedCommand(executable: "/x/brew", arguments: ["upgrade", "--cask", "a", "b", "c"], environment: [:],
                                display: "brew upgrade --cask a b c")

    func entry(after progress: [StopProgress]) async throws -> HistoryEntry {
        let got = Box<HistoryEntry?>(nil)
        let rec = HistoryRecorder()
        rec.setSink { e in got.value = e }
        let id = UUID()
        rec.observe(id, command, .started)
        rec.observe(id, command, .output(Data("==> Upgrading a\n".utf8)))
        for p in progress { rec.observe(id, command, .stopProgress(p)) }
        rec.observe(id, command, .cancelled)
        #expect(await waitUntil { got.value != nil })
        return try #require(got.value)
    }

    @Test func aGroupThatRanToItsEndIsNotStopped() async throws {
        let ok = try await entry(after: [.holding(.rootWorker), .ended(exitCode: 0, signalled: false)])
        #expect(ok.outcome == .succeeded)
        #expect(ok.resultText == "succeeded")
        // GAP: brew went on to its end with a member failed: a failure, in the Failed filter.
        let failed = try await entry(after: [.holding(.rootWorker), .ended(exitCode: 1, signalled: false)])
        #expect(failed.outcome == .failed)
        #expect(failed.exitCode == 1)
        #expect(failed.resultText == "failed (exit 1)")
        #expect(failed.isFailure)
    }

    @Test func aStopThatActedIsStopped() async throws {
        for p: [StopProgress] in [[.interrupted(.passwordDialog), .ended(exitCode: 1, signalled: false)],
                                  [.interrupted(.sourceBuild), .ended(exitCode: 130, signalled: true)],
                                  [.ended(exitCode: 130, signalled: true)],
                                  []] {
            let e = try await entry(after: p)
            #expect(e.outcome == .cancelled, "\(p)")
            #expect(e.resultText == "stopped")
        }
    }

    @Test func membersAreKeptAndShown() throws {
        var e = HistoryEntry(startedAt: Date(timeIntervalSince1970: 1_800_000_000), duration: 611, command: "brew upgrade --cask a b c",
                             arguments: ["upgrade", "--cask", "a", "b", "c"], outcome: .failed, exitCode: 1)
        #expect(e.membersText == nil)
        e.members = [.init(name: "a", outcome: .succeeded), .init(name: "b", outcome: .failed), .init(name: "c", outcome: .notStarted)]
        #expect(e.membersText == "a: upgraded, b: failed, c: not run")
        let round = try JSONDecoder().decode(HistoryEntry.self, from: JSONEncoder().encode(e))
        #expect(round.members == e.members)
        // An older entry without the field still loads.
        var old = try JSONSerialization.jsonObject(with: JSONEncoder().encode(e)) as! [String: Any]
        old["members"] = nil
        let older = try JSONDecoder().decode(HistoryEntry.self, from: JSONSerialization.data(withJSONObject: old))
        #expect(older.members == nil)
        let log = HistoryLog(url: nil)
        #expect(!log.markMembers(e.id, e.members ?? []), "no such entry yet")
        e.members = nil
        log.record(e)
        #expect(log.markMembers(e.id, [.init(name: "a", outcome: .succeeded)]))
        #expect(log.entries.first?.membersText == "a: upgraded")
    }
}

// MARK: minor text items

@MainActor
struct V097GateTextTests {
    @Test func noUseRetryWhereThereIsNoRetry() {
        #expect(SudoOutcome.cancelled.message(lockCancelled: true)
                == "The password request was cancelled because the screen locked. Nothing was changed; use Retry.")
        #expect(SudoOutcome.cancelled.message(lockCancelled: true, retry: false)
                == "The password request was cancelled because the screen locked. Nothing was changed; run it again when you're ready.")
        #expect(UpgradeSession.retriesInSheet(.upgrade))
        #expect(!UpgradeSession.retriesInSheet(.uninstall))
    }

    func caskUninstall(output: String, code: Int32, focus: AskpassFocus?) -> UpgradeSession {
        var p = Package.command("s0-net")
        p.id = "cask:s0-net"
        p.kind = .cask
        p.installedVersion = "2"
        p.installedVersions = ["2"]
        let runner = FakeStreamRunner(log: CallLog()) { _, out in
            out(Data(output.utf8))
            return code
        }
        return UpgradeSession(packages: [p], intelbrewMode: false, action: .uninstall, queue: CommandQueue(runner: runner),
                              makeCommand: { p in QueuedCommand(executable: "/x/brew", arguments: ["uninstall", "--cask", p.name],
                                                                environment: [Askpass.askpassKey: "/x/tankard-askpass"],
                                                                display: "brew uninstall --cask \(p.name)") },
                              logURL: nil, upgradeCheck: nil, passwordFocus: focus, onFinish: { _ in })
    }

    @Test func aCaskUninstallTalksNeitherOfDependenciesNorOfRetry() async {
        let plain = caskUninstall(output: "", code: 0, focus: nil)
        #expect(plain.subtitle == "brew uninstall --cask removes what this cask installed")
        let s = caskUninstall(output: "==> Uninstalling Cask s0-net\nsudo: no password was provided\nsudo: a password is required\nError: Failure while executing; `/usr/bin/sudo -u root -E -- /bin/launchctl list com.s0.nethelper` exited with 1.\n",
                              code: 1, focus: V097PasswordGroupTests.risingFocus(reason: .screenLocked))
        #expect(await waitUntil { s.isFinished })
        #expect(s.cancelledByScreenLock)
        #expect(s.subtitle == "The password request was cancelled because the screen locked. Nothing was changed; run it again when you're ready.")
        #expect(!s.subtitle.contains("dependencies"))
        #expect(s.retryableItems.isEmpty, "no Retry button, so no 'use Retry'")
    }

    @Test func newStringsAreInEveryLanguage() throws {
        let keys = [
            "Stopping now closes the password dialog, so Homebrew stops %@ with its own rollback, and nothing after it starts. Tankard then checks what is installed.",
            "Stopping now closes the password dialog, so Homebrew stops %@ with its own rollback, and the group's other apps don't get the password. Tankard then checks each app.",
            "%@ is being changed now and can't be interrupted safely. The password group is one Homebrew command, so it may go on to the group's other apps; Tankard closes any password dialog it shows. Tankard then checks each app.",
            "The password request was cancelled because the screen locked. Nothing was changed; run it again when you're ready.",
            "brew uninstall --cask removes what this cask installed",
            "The apps in the password group run as one brew upgrade; the rest run one at a time.",
            "Stop at the next safe point: a download stops at once, an open password dialog closes, and a package being installed finishes first",
            "not run",
            "upgraded",
        ]
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/Localizable.xcstrings")
        let catalog = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        let strings = catalog["strings"] as! [String: Any]
        for key in keys {
            let entry = try #require(strings[key] as? [String: Any], "\(key)")
            let locs = try #require(entry["localizations"] as? [String: Any], "\(key)")
            for lang in ["de", "fr", "es", "ja", "zh-Hans", "pt-BR", "it", "ko"] {
                #expect(locs[lang] != nil, "\(lang): \(key)")
            }
        }
        // The old cancelPassword text ("Nothing has been changed … yet") is gone.
        #expect(strings["Nothing has been changed for %@ yet. Stopping now cancels the password request, and nothing after it starts."] == nil)
    }
}
