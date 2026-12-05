@testable import AskpassSupport
import Foundation
import Testing

// Flake 2026-12-05 (V097GateStopRequestTests, dialogStopOutcome == .cancelled):
// Stop Now requests live in one process-wide set keyed by pid + start time, and
// a ticket's cleanup forgets its entry. Two tests holding the SAME ticket (both
// used getpid()) erased each other's request when they ran in parallel. These
// tests force that interleaving. Production gives every brew its own ticket, so
// this is a hazard of sharing a ticket between tests, not of the app.
struct V097SharedTicketTests {
    func privateDir() throws -> String {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("v097-shared-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return dir
    }

    /// The mechanism: one ticket, two holders; the second's cleanup erases the
    /// first's request, so the outcome reads pending although the mark is there.
    /// This is why no two tests may share a ticket (use SleepChild).
    @Test func theSameTicketsCleanupErasesAnotherHoldersStopRequest() throws {
        try SleepChild.with { c in
            let mine = try privateDir()
            let other = try privateDir()
            defer {
                try? FileManager.default.removeItem(atPath: mine)
                try? FileManager.default.removeItem(atPath: other)
            }
            #expect(AskpassTicket.cancelDialog(pid: c.pid, directory: mine))
            let cleanup = try #require(AskpassTicket.issue(pid: c.pid, environment: [Askpass.askpassKey: "/x/h"], directory: other))
            cleanup()
            #expect(AskpassTicket.markCancelled(c.ticket, in: mine, reason: .stopNow))
            #expect(AskpassTicket.isCancelled(c.ticket, in: mine))
            #expect(AskpassTicket.dialogStopOutcome(pid: c.pid, directory: mine) == .pending,
                    "the shared entry is gone: the very interleaving of the flake")
        }
    }

    /// The fix: tests that hold tickets of their own cannot disturb each other.
    @Test func anotherTicketsCleanupLeavesThisStopRequestAlone() throws {
        try SleepChild.with { a in
            try SleepChild.with { b in
                let mine = try privateDir()
                let other = try privateDir()
                defer {
                    try? FileManager.default.removeItem(atPath: mine)
                    try? FileManager.default.removeItem(atPath: other)
                }
                #expect(AskpassTicket.cancelDialog(pid: a.pid, directory: mine))
                let cleanup = try #require(AskpassTicket.issue(pid: b.pid, environment: [Askpass.askpassKey: "/x/h"], directory: other))
                #expect(AskpassTicket.cancelDialog(pid: b.pid, directory: other))
                cleanup()
                AskpassTicket.withdrawDialogStop(pid: b.pid, directory: other)
                #expect(AskpassTicket.markCancelled(a.ticket, in: mine, reason: .stopNow))
                #expect(AskpassTicket.dialogStopOutcome(pid: a.pid, directory: mine) == .cancelled)
                AskpassTicket.withdrawDialogStop(pid: a.pid, directory: mine)
                #expect(AskpassTicket.stopTicket(pid: a.pid, start: a.start) == nil, "this test leaves nothing behind")
            }
        }
    }
}
