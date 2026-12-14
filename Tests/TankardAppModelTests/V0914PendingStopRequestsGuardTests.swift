@testable import AskpassSupport
import Foundation
import Testing

/// Guard: `AskpassTicket.pendingStopRequests` is empty once a step's ticket
/// is cleaned up, after a normal run and after a cancelled one. A leftover
/// Stop Now request could act on the next sudo ticket of a reused pid.
///
/// The set is process-wide and other suites add entries while they run, so
/// "empty" is polled for up to 10 s (every suite removes its own entry). A
/// request that is never forgotten keeps the count above zero and fails.
struct V0914PendingStopRequestsGuardTests {
    private func privateDir() throws -> String {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("v0914-stop-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return dir
    }

    private func settlesToZero() async -> Bool {
        for _ in 0..<100 {
            if AskpassTicket.pendingStopRequests == 0 { return true }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return AskpassTicket.pendingStopRequests == 0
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
        // The user's OK won: the app withdraws, then the step's cleanup runs.
        AskpassTicket.withdrawDialogStop(pid: child.pid, start: child.start, directory: dir)
        cleanup()
        let empty = await settlesToZero()
        #expect(empty, "pendingStopRequests = \(AskpassTicket.pendingStopRequests) after a completed run")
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
        cleanup()
        let empty = await settlesToZero()
        #expect(empty, "pendingStopRequests = \(AskpassTicket.pendingStopRequests) after a cancelled run")
    }
}
