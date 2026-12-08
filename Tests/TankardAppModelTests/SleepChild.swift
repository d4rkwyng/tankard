@testable import AskpassSupport
import Foundation

/// A throwaway brew stand-in for tests of the askpass ticket and Stop Now
/// state. `AskpassTicket` keeps its Stop Now requests in one process-wide set
/// keyed by pid and start time, and every ticket cleanup forgets its own
/// entry. A test that used `getpid()` therefore shared its ticket with every
/// other such test running in parallel, and one's cleanup erased another's
/// request. A child of its own gives each test a ticket nobody else holds.
final class SleepChild: @unchecked Sendable {
    struct NoStart: Error {}

    let process = Process()
    let pid: Int32
    let start: AskpassTicket.ProcessStart
    var ticket: AskpassTicket.Ticket { .init(pid: pid, start: start) }

    init() throws {
        process.executableURL = URL(fileURLWithPath: "/bin/sleep")
        process.arguments = ["60"]
        try process.run()
        pid = process.processIdentifier
        guard let s = AskpassTicket.processStart(pid) else {
            process.terminate()
            process.waitUntilExit()
            throw NoStart()
        }
        start = s
    }

    /// Ends the child and reaps it (Process.terminate, then wait).
    func end() {
        if process.isRunning { process.terminate() }
        process.waitUntilExit()
    }

    /// Runs `body` with a fresh child, and always ends it.
    static func with<R>(_ body: (SleepChild) throws -> R) throws -> R {
        let c = try SleepChild()
        defer { c.end() }
        return try body(c)
    }
}
