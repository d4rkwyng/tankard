@testable import AskpassSupport
import Foundation
import os
import Testing
@testable import TankardCore
@testable import TankardAppModel

// 0.9.7 re-gate (scratch tankard-097-regate.md): H1, a single cask's
// Stop-cancel read "failed (exit 1)" in History (and on 26 "The macOS
// installer failed"); H2, a Stop-cancel was sometimes reported as the
// user's cancel (rows failed, a Terminal command). Both: brew ended before
// the runner saw the helper's stopNow mark. The outcome now comes from the
// stop FIRST. Each case runs both orderings:
//   .seen:   the runner saw the mark (`.interrupted(.passwordDialog)`);
//   .missed: brew ended first, so only the mark's own reason (stopNow,
//            recorded at brew's exit under the since-count rule) tells.
// N1: "Continue Without It" keeps the password group.

enum MarkOrder: CaseIterable, Sendable { case seen, missed }

/// The askpass focus of a run whose dialog Stop Now closed: a cancel
/// recorded since the step started, with reason stopNow.
func stopNowFocus() -> AskpassFocus {
    V097PasswordGroupTests.risingFocus(reason: .stopNow)
}

@MainActor
struct V097StopLabelSessionTests {
    nonisolated static let refusedA = """
    Error: homebrew/cask/a: Failure while executing; `/usr/bin/sudo -u root -A -E -- /usr/bin/xargs -0 -- /bin/rm --` exited with 1. Here's the output:
    sudo: no password was provided
    sudo: a password is required

    """

    @Test(arguments: MarkOrder.allCases)
    func aGroupStoppedAtTheDialogIsStoppedInBothOrders(_ order: MarkOrder) async {
        let calls = V097PasswordGroupTests.Calls()
        let s = V097PasswordGroupTests().session(calls: calls, focus: order == .missed ? stopNowFocus() : nil, brew: { args, out in
            guard args.count > 3 else { return 0 }
            StopContext.current?.report(.spawned(pid: 4242, start: nil))
            out(Data("==> Upgrading a\n==> Uninstalling packages with `sudo` (which may request your password)...\n".utf8))
            while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(10)) }
            if order == .seen { StopContext.current?.report(.interrupted(.passwordDialog)) }
            out(Data((Self.refusedA + """
            ==> Upgrading b
            Error: homebrew/cask/b: Failure while executing; `/usr/bin/sudo -u root -A -E -- /usr/sbin/pkgutil --forget com.b` exited with 1. Here's the output:
            sudo: a password is required

            """).utf8))
            StopContext.current?.report(.ended(exitCode: 1, signalled: false))
            throw ProcessRunnerError.cancelled
        }, found: { _ in ["cask:a": "1", "cask:b": "1", "cask:c": "1"] })
        #expect(await waitUntil { s.items[1].state == .running })
        s.stopNow()
        #expect(await waitUntil { s.isFinished })
        #expect(s.items.dropFirst().allSatisfy { $0.state == .cancelled }, "\(order): stopped, never failed")
        #expect(s.sudoCommand == nil, "\(order): no Terminal command")
        #expect(s.sudoOutcome == nil)
        #expect(s.title == "Upgrade stopped")
        #expect(!s.log.lines.contains("tankard: The password dialog was cancelled; sudo didn't run."), "not the user's cancel")
        #expect(s.log.lines.contains { $0.contains("Tankard cancelled the password dialog") })
        let g = s.group?.id
        #expect(g.map { s.stoppedAtPasswordDialog.contains($0) } == true, "History: the group's entry is stopped")
        #expect(s.groupHistoryMembers?.1.map(\.outcome) == [.cancelled, .cancelled, .notStarted])
        #expect(calls.brews.count == 2, "nothing run again one by one")
    }

    /// The gap case: Stop held during a long member; brew went on, a member
    /// upgraded, one failed on its own, and the last one's dialog was
    /// closed by the stop.
    @Test(arguments: MarkOrder.allCases)
    func theGapCaseLabelsTheClosedDialogStopped(_ order: MarkOrder) async {
        let calls = V097PasswordGroupTests.Calls()
        let s = V097PasswordGroupTests().session(calls: calls, focus: order == .missed ? stopNowFocus() : nil, brew: { args, out in
            guard args.count > 3 else { return 0 }
            StopContext.current?.report(.spawned(pid: 4242, start: nil))
            out(Data("==> Upgrading a\n".utf8))
            while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(10)) }
            StopContext.current?.report(.holding(.rootWorker))
            out(Data("""
            🍺  a was successfully upgraded!
            ==> Upgrading b
            Error: homebrew/cask/b: Failure while executing; `/usr/bin/sudo -u root -A -E -- /usr/sbin/installer -pkg /x/b-2.pkg -target /` exited with 1. Here's the output:
            installer: The install failed.
            ==> Upgrading c
            Error: homebrew/cask/c: Failure while executing; `/usr/bin/sudo -u root -A -E -- /usr/sbin/pkgutil --forget com.c` exited with 1. Here's the output:
            sudo: no password was provided
            sudo: a password is required

            """.utf8))
            if order == .seen { StopContext.current?.report(.interrupted(.passwordDialog)) }
            StopContext.current?.report(.ended(exitCode: 1, signalled: false))
            throw ProcessRunnerError.cancelled
        }, found: { _ in ["cask:a": "2", "cask:b": "1", "cask:c": "1"] })
        #expect(await waitUntil { s.items[1].state == .running })
        s.stopNow()
        #expect(await waitUntil { s.isFinished })
        #expect(s.items[1].state == .done, "a upgraded")
        #expect(s.items[2].state == .failed(1), "b's installer failed on its own")
        #expect(s.items[3].state == .cancelled, "\(order): c's dialog was closed by the stop: stopped")
        #expect(s.sudoCommand == nil, "\(order): no Terminal command")
        #expect(s.groupHistoryMembers?.1.map(\.outcome) == [.succeeded, .failed, .cancelled])
        #expect(s.group.map { s.stoppedAtPasswordDialog.contains($0.id) } == true)
    }

    /// Without the stopNow reason (a plain user Cancel), the group still
    /// fails as before: the reason, not the stop alone, decides.
    @Test func aUsersCancelDuringAStopIsStillTheUsersCancel() async {
        let calls = V097PasswordGroupTests.Calls()
        let s = V097PasswordGroupTests().session(calls: calls, focus: V097PasswordGroupTests.risingFocus(reason: nil), brew: { args, out in
            guard args.count > 3 else { return 0 }
            StopContext.current?.report(.spawned(pid: 4242, start: nil))
            out(Data("==> Upgrading a\n".utf8))
            while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(10)) }
            out(Data(Self.refusedA.utf8))
            StopContext.current?.report(.ended(exitCode: 1, signalled: false))
            throw ProcessRunnerError.cancelled
        }, found: { _ in ["cask:a": "1", "cask:b": "1", "cask:c": "1"] })
        #expect(await waitUntil { s.items[1].state == .running })
        s.stopNow()
        #expect(await waitUntil { s.isFinished })
        #expect(s.stoppedAtPasswordDialog.isEmpty)
    }
}

// MARK: History, through the store (single cask)

@MainActor
struct V097StopLabelHistoryTests {
    func store(_ order: MarkOrder) -> AppStore {
        let log = CallLog()
        let client = makeClient(FakeInfoRunner(log: log, info: demoIntelInfo()))
        let runner = FakeStreamRunner(log: log) { args, out in
            guard args.first == "upgrade" else { return 0 }
            StopContext.current?.report(.spawned(pid: 4242, start: nil))
            out(Data("==> Upgrading xz\n".utf8))
            while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(10)) }
            if order == .seen { StopContext.current?.report(.interrupted(.passwordDialog)) }
            // brew's error for the refused sudo names the installer (26's s0-p3).
            out(Data("""
            Error: xz: Failure while executing; `/usr/bin/sudo -u root -A -E -- /usr/sbin/installer -pkg /x/xz.pkg -target /` exited with 1. Here's the output:
            sudo: no password was provided
            sudo: a password is required

            """.utf8))
            StopContext.current?.report(.ended(exitCode: 1, signalled: false))
            throw ProcessRunnerError.cancelled
        }
        var deps = AppStore.Dependencies(makeClient: { client }, streamRunner: runner, cache: nil, logURL: nil)
        if order == .missed { deps.askpassFocus = stopNowFocus() }
        return AppStore(deps: deps)
    }

    @Test(arguments: MarkOrder.allCases)
    func aSingleCaskStoppedAtTheDialogIsStoppedInHistory(_ order: MarkOrder) async throws {
        let store = store(order)
        await store.start()
        let xz = try #require(store.packages.first { $0.name == "xz" })
        await store.startUpgrade([xz])
        let s = try #require(store.upgrade)
        #expect(await waitUntil { s.current != nil })
        s.stopNow()
        #expect(await waitUntil { s.isFinished })
        #expect(s.items.last?.state == .cancelled)
        #expect(s.sudoCommand == nil, "no Terminal command")
        let id = try #require(s.items.last?.id)
        #expect(s.stoppedAtPasswordDialog.contains(id), "\(order)")
        #expect(await waitUntil { store.history.entries.contains { $0.id == id && $0.outcome == .cancelled } },
                "\(order): History says stopped")
        let e = try #require(store.history.entries.first { $0.id == id })
        #expect(e.resultText == "stopped")
        #expect(e.failure == nil, "never 'The macOS installer failed'")
        #expect(!e.isFailure && !e.canRetry)
        #expect(e.outputTail.isEmpty)
    }

    @Test func markStoppedOverridesTheExitAndKeepsMembers() {
        let log = HistoryLog(url: nil)
        var e = HistoryEntry(startedAt: Date(), duration: 3, command: "brew upgrade --cask a b", arguments: ["upgrade", "--cask", "a", "b"],
                             outcome: .failed, exitCode: 1, failure: BrewFailureKind.installerFailed.rawValue, outputTail: ["x"])
        e.members = [.init(name: "a", outcome: .cancelled)]
        #expect(!log.markStopped(e.id), "no entry yet: kept pending")
        log.record(e)
        #expect(log.markStopped(e.id))
        let m = log.entries[0]
        #expect(m.outcome == .cancelled && m.exitCode == nil && m.failure == nil && m.outputTail.isEmpty)
        #expect(m.members == e.members)
        #expect(m.resultText == "stopped")
    }
}

// MARK: the request's ticket outlives brew's process

struct V097StopLabelTicketTests {
    @Test func theOutcomeIsReadableAfterBrewHasExited() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("v097-labels-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sleep")
        p.arguments = ["0.3"]
        try p.run()
        let pid = p.processIdentifier
        let start = try #require(AskpassTicket.processStart(pid))
        #expect(AskpassTicket.cancelDialog(pid: pid, directory: dir))
        p.waitUntilExit()
        #expect(AskpassTicket.processStart(pid) == nil, "gone: its start can't be read any more")
        // The helper's mark, for that process.
        AskpassTicket.markCancelled(.init(pid: pid, start: start), in: dir, reason: .stopNow)
        // The runner passes the start it read at spawn.
        #expect(AskpassTicket.dialogStopOutcome(pid: pid, start: start, directory: dir) == .cancelled)
        AskpassTicket.withdrawDialogStop(pid: pid, start: start, directory: dir)
        #expect(!AskpassTicket.stopRequested(.init(pid: pid, start: start), in: dir))
        #expect(AskpassTicket.stopTicket(pid: pid, start: start) == nil, "withdrawn: forgotten")
    }

    func privateDir() throws -> String {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("v097-labels-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return dir
    }

    /// A brew stand-in that lives until the test ends it.
    func brew() throws -> (Process, Int32, AskpassTicket.ProcessStart) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sleep")
        p.arguments = ["30"]
        try p.run()
        let pid = p.processIdentifier
        return (p, pid, try #require(AskpassTicket.processStart(pid)))
    }

    /// Review: the entry goes with the ticket's cleanup when the stop won
    /// (the path that used to leave it for the app's lifetime).
    @Test func aStopThatWonIsForgottenAtTheCleanup() throws {
        let dir = try privateDir()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let (p, pid, start) = try brew()
        defer { p.terminate() }
        let cleanup = try #require(AskpassTicket.issue(pid: pid, environment: [Askpass.askpassKey: "/x/tankard-askpass"], directory: dir))
        #expect(AskpassTicket.cancelDialog(pid: pid, directory: dir))
        #expect(AskpassTicket.stopTicket(pid: pid, start: start) != nil)
        // The helper's decision: the stop won.
        AskpassTicket.markCancelled(.init(pid: pid, start: start), in: dir, reason: .stopNow)
        #expect(AskpassTicket.dialogStopOutcome(pid: pid, start: start, directory: dir) == .cancelled)
        cleanup()
        #expect(AskpassTicket.stopTicket(pid: pid, start: start) == nil, "evicted at the cleanup")
        #expect(AskpassTicket.dialogStopOutcome(pid: pid, start: start, directory: dir) == .pending)
        #expect(!FileManager.default.fileExists(atPath: AskpassTicket.stopRequestPath(.init(pid: pid, start: start), in: dir)))
    }

    /// Every other exit (OK won, timeout, gone) goes through the same cleanup.
    @Test func anyExitWithoutAStopForgetsTheRequestToo() throws {
        let dir = try privateDir()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let (p, pid, start) = try brew()
        defer { p.terminate() }
        let cleanup = try #require(AskpassTicket.issue(pid: pid, environment: [Askpass.askpassKey: "/x/tankard-askpass"], directory: dir))
        #expect(AskpassTicket.cancelDialog(pid: pid, directory: dir))
        cleanup()
        #expect(AskpassTicket.stopTicket(pid: pid, start: start) == nil)
    }

    /// Review: a reused pid (same pid, another start time) never reads as
    /// stopped, even with a cancel mark of its own (the user's Cancel).
    @Test func aReusedPidNeverReadsAsStopped() throws {
        let dir = try privateDir()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let (p, pid, start) = try brew()
        defer { p.terminate() }
        #expect(AskpassTicket.cancelDialog(pid: pid, directory: dir))
        let later = AskpassTicket.ProcessStart(sec: start.sec + 60, usec: start.usec)
        AskpassTicket.markCancelled(.init(pid: pid, start: later), in: dir)
        #expect(AskpassTicket.stopTicket(pid: pid, start: later) == nil, "no request for that process")
        #expect(AskpassTicket.dialogStopOutcome(pid: pid, start: later, directory: dir) == .pending, "its real outcome stays its own")
        AskpassTicket.withdrawDialogStop(pid: pid, start: start, directory: dir)
        #expect(AskpassTicket.stopTicket(pid: pid, start: start) == nil, "this test leaves nothing behind")
    }
}

// MARK: N1: Continue Without It keeps the password group

@MainActor
struct V097StopLabelAppManagementTests {
    @Test func continueWithoutItKeepsTheGroup() async throws {
        let log = CallLog()
        let client = makeClient(FakeInfoRunner(log: log, info: demoIntelInfo()))
        let runner = FakeStreamRunner(log: log) { _, _ in 0 }
        var deps = AppStore.Dependencies(makeClient: { client }, streamRunner: runner, cache: nil, logURL: nil)
        deps.appManagementGate = true
        deps.askpassHelper = "/x/tankard-askpass"
        let store = AppStore(deps: deps, settings: testSettings())
        await store.start()
        var casks: [Package] = []
        for n in ["pa", "pb"] {
            var p = Package.command(n)
            p.id = "cask:\(n)"
            p.kind = .cask
            p.tap = "homebrew/cask"
            p.installedVersion = "1"
            p.installedVersions = ["1"]
            p.currentVersion = "2"
            p.upgradeAvailable = true
            p.installsPkg = true
            casks.append(p)
        }
        #expect(casks.allSatisfy { AppManagement.modifiesApps(.upgrade, $0) }, "precondition: the first-use sheet comes")
        // The store lists them (the gate re-checks the run against its list).
        store.report?.packages.append(contentsOf: casks)
        await store.startSession(.upgrade, packages: casks, fromActivity: true, grantChecked: true, passwordGroup: true)
        let prompt = try #require(store.appManagementPrompt)
        #expect(prompt.reason == .firstUse)
        #expect(prompt.passwordGroup, "the prompt remembers the group")
        await store.appManagementNotNow()
        let s = try #require(store.upgrade)
        #expect(s.group != nil, "one brew, one dialog, as the plan page said")
        #expect(Set(s.group?.memberIDs ?? []) == Set(s.items.filter { $0.package.kind == .cask }.map(\.id)))
    }
}
