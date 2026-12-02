@testable import AskpassSupport
import Foundation
import Testing

// 0.9.8: the helper's watch timer logs the real source of a cancel, not
// "Stop Now" for every mark.
struct V098WatchSourceTests {
    typealias T = AskpassTicket

    func withDir<R>(_ body: (String, T.Ticket) throws -> R) throws -> R {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("tankard-ws-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: base) }
        let dir = base + "/askpass-tickets"
        let me = getpid()
        let ticket = T.Ticket(pid: me, start: try #require(T.processStart(me)))
        _ = try #require(T.issue(pid: ticket.pid, environment: [Askpass.askpassKey: "/x/h"], directory: dir))
        return try body(dir, ticket)
    }

    @Test func nothingThereIsNil() throws {
        try withDir { dir, t in #expect(T.watchedCancel(t, in: dir) == nil) }
    }

    @Test func aStopRequestIsStopNow() throws {
        try withDir { dir, t in
            #expect(T.requestStop(t, in: dir))
            let seen = T.watchedCancel(t, in: dir)
            #expect(seen?.reason == .stopNow)
            #expect(seen?.source == "Stop Now")
        }
    }

    @Test func aMarkFromAnotherPathIsNotStopNow() throws {
        try withDir { dir, t in
            #expect(T.markCancelled(t, in: dir))
            let seen = T.watchedCancel(t, in: dir)
            #expect(seen?.reason == nil)
            #expect(seen?.source == "cancel mark set by another path")
        }
    }

    @Test func aLockMarkKeepsItsOwnReason() throws {
        try withDir { dir, t in
            #expect(T.markCancelled(t, in: dir, reason: .screenLocked))
            let seen = T.watchedCancel(t, in: dir)
            #expect(seen?.reason == .screenLocked)
            #expect(seen?.source == "cancel mark, reason screenLocked")
        }
    }

    @Test func aStopRequestWinsOverAnEarlierMark() throws {
        try withDir { dir, t in
            #expect(T.markCancelled(t, in: dir))
            #expect(T.requestStop(t, in: dir))
            #expect(T.watchedCancel(t, in: dir)?.reason == .stopNow)
        }
    }
}
