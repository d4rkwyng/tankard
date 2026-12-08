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
        return try SleepChild.with { child in
            let ticket = child.ticket
            _ = try #require(T.issue(pid: ticket.pid, environment: [Askpass.askpassKey: "/x/h"], directory: dir))
            return try body(dir, ticket)
        }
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

// L4 (review): a bare cancel mark is recorded with no reason now, not as
// Stop Now. Pin what each consumer sees: a real Stop Now still reads as
// `.stopNow` end to end, an ordinary dialog Cancel as no reason (as in 0.9.7).
struct V098CancelReasonConsumerTests {
    typealias T = AskpassTicket

    func withDir<R>(_ body: (String, T.Ticket) throws -> R) throws -> R {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("tankard-cr-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: base) }
        let dir = base + "/askpass-tickets"
        return try SleepChild.with { child in
            let ticket = child.ticket
            _ = try #require(T.issue(pid: ticket.pid, environment: [Askpass.askpassKey: "/x/h"], directory: dir))
            return try body(dir, ticket)
        }
    }

    /// The helper's own sequence (main.swift watch timer, then its exit): watch, decide, mark.
    func helperEnds(_ t: T.Ticket, in dir: String) -> AskpassTicket.CancelReason? {
        var d = AskpassDecision()
        guard let seen = T.watchedCancel(t, in: dir), d.decideCancel(seen.reason) else { return nil }
        T.markCancelled(t, in: dir, reason: d.cancelReason)
        return d.cancelReason
    }

    @Test func aRealStopNowIsStillRecordedAndReadAsStopNow() throws {
        try withDir { dir, t in
            #expect(T.requestStop(t, in: dir))
            #expect(helperEnds(t, in: dir) == .stopNow)
            #expect(T.isCancelled(t, in: dir))
            #expect(T.cancelReason(t, in: dir) == .stopNow) // what UpgradeSession.stopClosedTheDialog reads
        }
    }

    @Test func anOrdinaryDialogCancelHasNoReasonAsIn097() throws {
        try withDir { dir, t in
            var d = AskpassDecision()
            let decided = d.decideCancel() // the Cancel button, the timeout, parent gone
            #expect(decided)
            T.markCancelled(t, in: dir, reason: d.cancelReason)
            #expect(T.isCancelled(t, in: dir))
            #expect(T.cancelReason(t, in: dir) == nil)
            // And it is never turned into a Stop Now afterwards by the watch.
            #expect(T.watchedCancel(t, in: dir)?.reason == nil)
        }
    }

    @Test func theTicketCleanupCallbackCarriesTheRealReason() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("tankard-cb-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: base) }
        let dir = base + "/askpass-tickets"
        let child = try SleepChild()
        defer { child.end() }
        let me = child.pid
        let t = child.ticket
        final class Box: @unchecked Sendable { var got: [AskpassTicket.CancelReason?] = [] }
        for (stop, expected) in [(true, AskpassTicket.CancelReason.stopNow), (false, nil)] {
            let box = Box()
            let issued = T.issue(pid: me, environment: [Askpass.askpassKey: "/x/h"], directory: dir,
                                 cancelledWithReason: { box.got.append($0) })
            let done = try #require(issued)
            if stop { #expect(T.requestStop(t, in: dir)) }
            _ = helperEnds(t, in: dir) ?? { T.markCancelled(t, in: dir); return nil }()
            done()
            #expect(box.got.count == 1)
            #expect(box.got.first == .some(expected))
        }
    }
}
