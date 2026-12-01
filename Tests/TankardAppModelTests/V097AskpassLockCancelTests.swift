@testable import AskpassSupport
import Foundation
import Testing
import TankardCore
@testable import TankardAppModel

// 0.9.7: the password helper cancels itself when the screen locks, and says
// why. The AppKit side (notifications, abortModal, the panel going away) is
// only verifiable in a VM; this covers the ticket's reason and the app's
// wording.

struct V097AskpassLockCancelTests {
    typealias T = AskpassTicket

    func withDir<R>(_ body: (String, T.Ticket) throws -> R) throws -> R {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("tankard-lc-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: base) }
        let dir = base + "/askpass-tickets"
        let me = getpid()
        let ticket = T.Ticket(pid: me, start: try #require(T.processStart(me)))
        return try body(dir, ticket)
    }

    @Test func reasonRoundTripsAndTheMarkIsStillTheOldMark() throws {
        try withDir { dir, ticket in
            let revoke_ = T.issue(pid: ticket.pid, environment: [Askpass.askpassKey: "/x/tankard-askpass"], directory: dir)
            let revoke = try #require(revoke_)
            #expect(T.cancelReason(ticket, in: dir) == nil)
            #expect(T.markCancelled(ticket, in: dir, reason: .screenLocked))
            #expect(T.isCancelled(ticket, in: dir))
            #expect(T.cancelReason(ticket, in: dir) == .screenLocked)
            // An older reader checks only the mark's exact bytes: unchanged.
            let text = try String(contentsOfFile: T.cancelPath(ticket, in: dir), encoding: .utf8)
            #expect(text == "tankard-askpass-cancelled 1 \(ticket.pid) \(ticket.start.sec) \(ticket.start.usec)\n")
            let mode = try FileManager.default.attributesOfItem(atPath: T.reasonPath(ticket, in: dir))[.posixPermissions] as? Int
            #expect(mode == 0o600)
            // The sidecar is no ticket and survives the next ticket write's stray sweep.
            #expect(T.read(in: dir) == [ticket])
            revoke()
            #expect(!FileManager.default.fileExists(atPath: T.reasonPath(ticket, in: dir)))
            #expect(!FileManager.default.fileExists(atPath: T.cancelPath(ticket, in: dir)))
        }
    }

    @Test func aPlainCancelHasNoReasonAndForgedOrStaleReasonsAreIgnored() throws {
        try withDir { dir, ticket in
            _ = try #require(T.issue(pid: ticket.pid, environment: [Askpass.askpassKey: "/x/h"], directory: dir))
            // A reason without a mark never counts.
            T.writeReason(.screenLocked, for: ticket, in: dir)
            #expect(T.cancelReason(ticket, in: dir) == nil)
            #expect(T.markCancelled(ticket, in: dir))
            #expect(T.cancelReason(ticket, in: dir) == .screenLocked) // mark + matching reason
            // Another process's ticket doesn't pick it up.
            #expect(T.cancelReason(T.Ticket(pid: ticket.pid, start: T.ProcessStart(sec: 1, usec: 2)), in: dir) == nil)
            // Garbage in the sidecar: a plain cancel.
            try Data("tankard-askpass-cancel-reason 1 \(ticket.pid) \(ticket.start.sec) \(ticket.start.usec) bogus\n".utf8)
                .write(to: URL(fileURLWithPath: T.reasonPath(ticket, in: dir)))
            chmod(T.reasonPath(ticket, in: dir), 0o600)
            #expect(T.cancelReason(ticket, in: dir) == nil)
            #expect(T.isCancelled(ticket, in: dir))
        }
    }

    @Test func issueReportsTheReasonAndAPlainCancelReportsNone() throws {
        try withDir { dir, ticket in
            let got = OSAllocatedUnfairLockBox()
            let revoke_ = T.issue(pid: ticket.pid, environment: [Askpass.askpassKey: "/x/h"], directory: dir,
                                              cancelledWithReason: { got.set($0, calls: 1) })
            let revoke = try #require(revoke_)
            #expect(T.markCancelled(ticket, in: dir, reason: .screenLocked))
            revoke()
            #expect(got.value == .screenLocked && got.calls == 1)
            let revoke2_ = T.issue(pid: ticket.pid, environment: [Askpass.askpassKey: "/x/h"], directory: dir,
                                               cancelledWithReason: { got.set($0, calls: 1) })
            let revoke2 = try #require(revoke2_)
            #expect(T.markCancelled(ticket, in: dir))
            revoke2()
            #expect(got.value == nil && got.calls == 2)
        }
    }

    @Test func retryAfterALockCancelStartsClean() throws {
        try withDir { dir, ticket in
            _ = try #require(T.issue(pid: ticket.pid, environment: [Askpass.askpassKey: "/x/h"], directory: dir))
            #expect(T.markCancelled(ticket, in: dir, reason: .screenLocked))
            // The next step of the same brew pid (a Retry reusing the pid after
            // a crash, or the app re-issuing): the old mark and reason are gone.
            _ = try #require(T.issue(pid: ticket.pid, environment: [Askpass.askpassKey: "/x/h"], directory: dir))
            #expect(!T.isCancelled(ticket, in: dir))
            #expect(T.cancelReason(ticket, in: dir) == nil)
            #expect(!FileManager.default.fileExists(atPath: T.reasonPath(ticket, in: dir)))
        }
    }

    @Test func theMessageMapsOnlyForACancelledDialog() {
        let lock = "The password request was cancelled because the screen locked. Nothing was changed; use Retry."
        #expect(SudoOutcome.cancelled.message(lockCancelled: true) == lock)
        #expect(SudoOutcome.cancelled.message(lockCancelled: false) == SudoOutcome.cancelled.message)
        #expect(SudoOutcome.wrongPassword.message(lockCancelled: true) == SudoOutcome.wrongPassword.message)
        #expect(SudoOutcome.screenLockedMessage == lock)
    }
}

final class OSAllocatedUnfairLockBox: @unchecked Sendable {
    private let lock = NSLock()
    private var v: AskpassTicket.CancelReason?
    private var n = 0
    func set(_ r: AskpassTicket.CancelReason?, calls: Int) { lock.lock(); v = r; n += calls; lock.unlock() }
    var value: AskpassTicket.CancelReason? { lock.lock(); defer { lock.unlock() }; return v }
    var calls: Int { lock.lock(); defer { lock.unlock() }; return n }
}

extension AdminPasswordTests {
    /// The first run's brew sees the dialog cancelled by a screen lock; the
    /// second (Retry: the same upgrade started again) runs clean.
    @Test func aLockCancelShowsTheLockMessageAndRetryIsAnOrdinaryRun() async throws {
        let runs = OSAllocatedUnfairLockBox()
        let runner = FakeStreamRunner(log: CallLog()) { args, out in
            guard args.first == "upgrade" else { return 0 }
            runs.set(nil, calls: 1)
            if runs.calls > 1 { return 0 }
            let all = ["==> Running installer for google-chrome with `sudo` (which may request your password)...",
                       "sudo: no password was provided", "sudo: a password is required",
                       "Error: Failure while executing; `/usr/bin/sudo -u root -A -E -- /usr/sbin/installer` exited with 1."]
            out(Data((all.joined(separator: "\n") + "\n").utf8))
            return 1
        }
        var deps = Demo.dependencies(.arm64, pace: 0)
        deps.appManagementGate = false
        deps.askpassHelper = AdminPasswordTests.helper
        deps.streamRunner = runner
        deps.askpassFocus = AskpassFocus(find: { nil }, yield: { _ in }, cancelReason: { .screenLocked })
        let store = AppStore(deps: deps, settings: testSettings())
        await store.start()
        let chrome = try #require(store.packages.first { $0.name == "google-chrome" })
        store.startUpgrade([chrome])
        await #expect(waitUntil { store.upgrade?.isFinished == true })
        let first = try #require(store.upgrade)
        #expect(first.sudoOutcome == .cancelled)
        #expect(first.cancelledByScreenLock)
        #expect(first.passwordCancelledOnly)
        #expect(first.title == "Upgrade cancelled")
        #expect(first.subtitle == SudoOutcome.screenLockedMessage)
        #expect(first.log.lines.contains { $0.contains("cancelled because the screen locked") })
        // Retry.
        store.closeUpgrade()
        store.startUpgrade([chrome])
        await #expect(waitUntil { store.upgrade?.isFinished == true && store.upgrade !== first })
        let second = try #require(store.upgrade)
        #expect(second !== first)
        #expect(!second.cancelledByScreenLock)
        #expect(second.sudoOutcome == nil)
        #expect(second.failedItems.isEmpty)
    }
}
