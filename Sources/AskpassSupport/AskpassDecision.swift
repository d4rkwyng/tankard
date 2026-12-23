/// 0.9.7 (review round 2): how the password dialog ended, decided exactly
/// once. OK, Cancel, the timeout, the parent going away, Stop Now and a
/// screen lock can all arrive close together (a lock observer can fire
/// after OK's `stopModal` and before `runModal` returns); the first
/// decision wins and every later one is refused. The password is sent only
/// when the decision is `.ok`. Not thread-safe by design: main thread only.
public struct AskpassDecision: Equatable, Sendable {
    public enum Outcome: Equatable, Sendable {
        case ok
        case cancelled(AskpassTicket.CancelReason?)
    }

    public private(set) var outcome: Outcome?

    public init() {}

    /// The user pressed OK. false: something else was decided first.
    @discardableResult
    public mutating func decideOK() -> Bool {
        guard outcome == nil else { return false }
        outcome = .ok
        return true
    }

    /// Cancel, timeout, parent gone (reason nil), Stop Now (`.stopNow`,
    /// gate S3/B5) or a lock (`.screenLocked`). true: this call decided, so the caller ends the
    /// modal; false: already decided, so the caller does nothing.
    @discardableResult
    public mutating func decideCancel(_ reason: AskpassTicket.CancelReason? = nil) -> Bool {
        guard outcome == nil else { return false }
        outcome = .cancelled(reason)
        return true
    }

    /// The password goes to stdout iff the decision is `.ok`.
    public var sendsPassword: Bool { outcome == .ok }

    /// The reason to record on the ticket; nil for a plain cancel or no decision.
    public var cancelReason: AskpassTicket.CancelReason? {
        if case .cancelled(let r) = outcome { return r }
        return nil
    }

    /// What the helper leaves on the step's ticket when its dialog is over.
    /// Anything but OK marks the ticket cancelled, with the reason (no dialog
    /// for the step's next sudo). OK withdraws a Stop Now request that lost
    /// and leaves no mark: Tankard's stop holds as usual.
    public func record(on ticket: AskpassTicket.Ticket, in dir: String) {
        if sendsPassword {
            AskpassTicket.withdrawStop(ticket, in: dir)
        } else {
            AskpassTicket.markCancelled(ticket, in: dir, reason: cancelReason)
        }
    }
}
