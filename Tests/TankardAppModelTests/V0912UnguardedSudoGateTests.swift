import AskpassSupport
import Foundation
import os
import Testing
@testable import TankardCore
@testable import TankardAppModel

/// 0.9.12 (g44 #1, structural gate): the queue refuses a command that would
/// ask for the password through Tankard's own dialog (a cask change whose
/// environment carries Tankard's SUDO_ASKPASS) when no precondition came with
/// it: every such step must get its last look at brew.env first. The refusal
/// is visible to tests (the hook); without a hook a debug build asserts.
struct V0912UnguardedSudoGateTests {
    static let own = "/Applications/Tankard.app/Contents/Helpers/TankardPassword.app/Contents/MacOS/tankard-askpass"

    final class Seen: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [QueuedCommand] = []
        func add(_ c: QueuedCommand) { lock.withLock { list.append(c) } }
        var all: [QueuedCommand] { lock.withLock { list } }
    }

    /// A queue whose violations are recorded (not asserted), and its runner's calls.
    func queue(own: String? = Self.own) -> (CommandQueue, CallLog, Seen) {
        let calls = CallLog()
        let q = CommandQueue(runner: FakeStreamRunner(log: calls) { _, _ in 0 }, ownAskpass: own)
        let seen = Seen()
        q.unguardedSudoHook.withLock { $0 = { seen.add($0) } }
        return (q, calls, seen)
    }

    func command(_ args: [String], _ env: [String: String]) -> QueuedCommand {
        QueuedCommand(executable: "/x/brew", arguments: args, environment: env, display: "brew " + args.joined(separator: " "))
    }

    static let cask = ["upgrade", "--cask", "homebrew/cask/zoom"]

    /// Runs `c` through the queue; the refusal message, or nil when it ran.
    func run(_ q: CommandQueue, _ c: QueuedCommand, precondition: CommandQueue.Precondition? = nil) async -> String? {
        await withCheckedContinuation { (cont: CheckedContinuation<String?, Never>) in
            q.enqueue(c, precondition: precondition) { event in
                switch event {
                case .finished: cont.resume(returning: nil)
                case .failed(let m): cont.resume(returning: m)
                case .cancelled, .skipped: cont.resume(returning: "not run")
                default: break
                }
            }
        }
    }

    @Test func anAskpassCommandWithoutAPreconditionIsRefused() async {
        // Tankard's helper by its path, and by the dialog's context variable.
        let byPath = command(Self.cask, [Askpass.askpassKey: Self.own])
        let byContext = command(Self.cask, Askpass.environment(helper: "/elsewhere/tankard-askpass", context: "brew upgrade --cask zoom"))
        for (c, own) in [(byPath, Self.own as String?), (byContext, nil)] {
            let (q, calls, seen) = queue(own: own)
            let refusal = await run(q, c)
            #expect(refusal == CommandQueue.unguardedSudoMessage, "refused")
            #expect(calls.calls.isEmpty, "no process launched")
            #expect(seen.all == [c], "the violation is visible")
        }
    }

    @Test func theSameCommandWithAPreconditionRuns() async {
        let (q, calls, seen) = queue()
        let c = command(Self.cask, Askpass.environment(helper: Self.own, context: "brew upgrade --cask zoom"))
        #expect(await run(q, c, precondition: { nil }) == nil)
        #expect(calls.calls == [Self.cask])
        #expect(seen.all.isEmpty)
    }

    /// AutoUpdate's shape: a cask upgrade told not to run sudo, no helper.
    @Test func anUnattendedCaskUpgradeWithoutAPreconditionRuns() async {
        let (q, calls, seen) = queue()
        let c = command(Self.cask, AdminPassword.unattendedEnvironment.merging(["HOMEBREW_NO_AUTO_UPDATE": "1"]) { $1 })
        #expect(await run(q, c) == nil)
        #expect(calls.calls == [Self.cask])
        #expect(seen.all.isEmpty)
    }

    @Test func aCommandThatCantRunSudoNeedsNoPrecondition() async {
        let (q, calls, seen) = queue()
        // Even with the helper set: fetch and update never run sudo.
        let env = [Askpass.askpassKey: Self.own]
        #expect(await run(q, command(["fetch", "--cask", "homebrew/cask/zoom"], env)) == nil)
        #expect(await run(q, command(["update"], [:])) == nil)
        #expect(await run(q, command(["upgrade", "--formula", "xz"], env)) == nil)
        #expect(calls.calls.count == 3)
        #expect(seen.all.isEmpty)
    }
}
