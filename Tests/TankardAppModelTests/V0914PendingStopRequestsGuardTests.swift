@testable import AskpassSupport
import Foundation
import Testing

/// Guard: once a step's ticket is cleaned up, the Stop Now request this run
/// made is gone from `AskpassTicket`'s pending set, after a normal run and
/// after a cancelled one. A leftover request could act on the next sudo
/// ticket of a reused pid.
///
/// The set is process-wide and other suites add entries while they run (and
/// some leave theirs behind), so the guard checks THIS run's own ticket
/// (pid and start time of its SleepChild) is absent, polled for up to 10 s,
/// never the set's total. `pendingStopRequests` is only read to show the
/// request was known while the step ran.
struct V0914PendingStopRequestsGuardTests {
    private func privateDir() throws -> String {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("v0914-stop-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return dir
    }

    private func ownRequestGone(_ c: SleepChild) async -> Bool {
        for _ in 0..<100 {
            if AskpassTicket.stopTicket(pid: c.pid, start: c.start) == nil { return true }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return AskpassTicket.stopTicket(pid: c.pid, start: c.start) == nil
    }

    private static let env = [Askpass.askpassKey: "/x/tankard-askpass"]

    @Test func noStopRequestsRemainAfterANormalCompletedRun() async throws {
        let dir = try privateDir()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let child = try SleepChild()
        defer { child.end() }
        let cleanup = try #require(AskpassTicket.issue(pid: child.pid, environment: Self.env, directory: dir))
        #expect(AskpassTicket.cancelDialog(pid: child.pid, directory: dir))
        #expect(AskpassTicket.pendingStopRequests >= 1, "the request is known while the step runs")
        #expect(AskpassTicket.stopTicket(pid: child.pid, start: child.start) != nil)
        // The user's OK won: the app withdraws, then the step's cleanup runs.
        AskpassTicket.withdrawDialogStop(pid: child.pid, start: child.start, directory: dir)
        cleanup()
        let gone = await ownRequestGone(child)
        #expect(gone, "this run's stop request is still pending after a completed run")
    }

    @Test func noStopRequestsRemainAfterACancelledRun() async throws {
        let dir = try privateDir()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let child = try SleepChild()
        defer { child.end() }
        let cleanup = try #require(AskpassTicket.issue(pid: child.pid, environment: Self.env, directory: dir))
        #expect(AskpassTicket.cancelDialog(pid: child.pid, directory: dir))
        // The helper's decision: Stop Now won and marked the step cancelled.
        AskpassTicket.markCancelled(child.ticket, in: dir, reason: .stopNow)
        #expect(AskpassTicket.dialogStopOutcome(pid: child.pid, start: child.start, directory: dir) == .cancelled)
        #expect(AskpassTicket.stopTicket(pid: child.pid, start: child.start) != nil)
        cleanup()
        let gone = await ownRequestGone(child)
        #expect(gone, "this run's stop request is still pending after a cancelled run")
    }
}
