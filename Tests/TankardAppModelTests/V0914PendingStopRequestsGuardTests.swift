@testable import AskpassSupport
import Foundation
import Testing

/// Guard: `AskpassTicket.pendingStopRequests` is empty once a step's ticket
/// is cleaned up, after a normal run and after a cancelled one. A leftover
/// Stop Now request could act on the next sudo ticket of a reused pid.
///
/// The set is process-wide and other suites add entries while they run (and
/// some leave theirs behind: the first version of this guard asserted an
/// absolute 0 and failed in the full suite), so "empty" means back to the
/// count taken before this run's request, polled for up to 10 s to let
/// concurrent suites' transient entries go. A request this run leaves behind
/// keeps the count one above that baseline and fails.
struct V0914PendingStopRequestsGuardTests {
    private func privateDir() throws -> String {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("v0914-stop-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return dir
    }

    private func settles(to baseline: Int) async -> Bool {
        for _ in 0..<100 {
            if AskpassTicket.pendingStopRequests <= baseline { return true }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return AskpassTicket.pendingStopRequests <= baseline
    }

    private static let env = [Askpass.askpassKey: "/x/tankard-askpass"]

    @Test func noStopRequestsRemainAfterANormalCompletedRun() async throws {
        let dir = try privateDir()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let child = try SleepChild()
        defer { child.end() }
        let baseline = AskpassTicket.pendingStopRequests
        let cleanup = try #require(AskpassTicket.issue(pid: child.pid, environment: Self.env, directory: dir))
        #expect(AskpassTicket.cancelDialog(pid: child.pid, directory: dir))
        #expect(AskpassTicket.pendingStopRequests >= 1, "the request is known while the step runs")
        // The user's OK won: the app withdraws, then the step's cleanup runs.
        AskpassTicket.withdrawDialogStop(pid: child.pid, start: child.start, directory: dir)
        cleanup()
        let empty = await settles(to: baseline)
        #expect(empty, "pendingStopRequests = \(AskpassTicket.pendingStopRequests), baseline \(baseline), after a completed run")
    }

    @Test func noStopRequestsRemainAfterACancelledRun() async throws {
        let dir = try privateDir()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let child = try SleepChild()
        defer { child.end() }
        let baseline = AskpassTicket.pendingStopRequests
        let cleanup = try #require(AskpassTicket.issue(pid: child.pid, environment: Self.env, directory: dir))
        #expect(AskpassTicket.cancelDialog(pid: child.pid, directory: dir))
        // The helper's decision: Stop Now won and marked the step cancelled.
        AskpassTicket.markCancelled(child.ticket, in: dir, reason: .stopNow)
        #expect(AskpassTicket.dialogStopOutcome(pid: child.pid, start: child.start, directory: dir) == .cancelled)
        cleanup()
        let empty = await settles(to: baseline)
        #expect(empty, "pendingStopRequests = \(AskpassTicket.pendingStopRequests), baseline \(baseline), after a cancelled run")
    }
}
