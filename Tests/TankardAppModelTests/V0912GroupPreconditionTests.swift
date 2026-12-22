import AskpassSupport
import Foundation
import os
import Testing
@testable import TankardCore
@testable import TankardAppModel

/// 0.9.12 (g44 #1): the password group (one `brew upgrade --cask a b` for
/// the casks that need the password) gets the same last look as a single
/// password step right before it starts: brew.env read again (a foreign
/// SUDO_ASKPASS refuses it) and the hold once Tankard was replaced on disk.
/// The same for its one-by-one fallback steps, and both wait for a held
/// brew lock as single steps do.
@MainActor
struct V0912GroupPreconditionTests {
    nonisolated static let own = "/Applications/Tankard.app/Contents/MacOS/tankard-askpass"
    nonisolated static let helper = "/Users/me/.local/bin/not-tankard-askpass"
    nonisolated static let foreignFiles:[(String, [String: String])] = [("~/.homebrew/brew.env", ["SUDO_ASKPASS": helper])]
    nonisolated static let lockedLine = "Error: A `brew upgrade` process has already locked /usr/local/Cellar/xz.\n"

    let v097 = V097PasswordGroupTests()

    // MARK: the store (real startSession, real brew.env re-read)

    func store(_ box: BrewEnvBox, runner: EnvRecordingRunner,
               replaced: (@Sendable () -> SelfBundleIdentity.State)? = { .same }) async -> AppStore {
        var deps = Demo.dependencies(.arm64, pace: 0)
        deps.appManagementGate = false
        deps.askpassHelper = Self.own
        deps.streamRunner = runner
        deps.brewEnvFiles = { _ in box.files }
        deps.selfBundleReplaced = replaced
        let settings = testSettings()
        settings.appManagementExplained = true
        let store = AppStore(deps: deps, settings: settings)
        await store.start()
        return store
    }

    /// A bottled formula and two casks that need the password (a group).
    func groupRun(_ store: AppStore) async throws -> UpgradeSession {
        let casks = store.packages.filter { $0.kind == .cask && $0.upgradeAvailable && !AdminPassword.isSelfCask($0) }.prefix(2)
        try #require(casks.count == 2)
        for c in casks { store.demoRequirePassword(c.name) }
        let xz = try #require(store.packages.first { $0.kind == .formula && $0.upgradeAvailable && $0.upgradeHasBottle != false })
        let members = try casks.map { c in try #require(store.packages.first { $0.id == c.id }) }
        // As a confirmed plan that named the group starts it (V097StopLabelTests).
        await store.startSession(.upgrade, packages: [xz] + members, fromActivity: true, grantChecked: true, passwordGroup: true)
        let s = try #require(store.upgrade)
        let g = try #require(s.group, "two password casks: one group")
        #expect(g.memberIDs.count == 2)
        #expect(g.command.environment[Askpass.askpassKey] == Self.own, "built with Tankard's dialog")
        return s
    }

    func caskCalls(_ r: EnvRecordingRunner) -> [[String]] {
        r.calls.map(\.args).filter { $0.first == "upgrade" && $0.contains("--cask") }
    }

    /// Fix 1: brew.env gained a foreign helper after the plan, while an
    /// earlier step ran. The group is refused before brew starts.
    @Test func groupRefusedWhenAForeignHelperAppearsBeforeItStarts() async throws {
        let box = BrewEnvBox()
        let hold = Latch()
        let runner = EnvRecordingRunner { args, _ in
            if args.first == "upgrade", args.contains("--formula") { await hold.wait() }
            return 0
        }
        let store = await store(box, runner: runner)
        let s = try await groupRun(store)
        box.files = Self.foreignFiles
        hold.release()
        #expect(await waitUntil { s.isFinished })
        #expect(caskCalls(runner).isEmpty, "no brew for the group or its members")
        let members = s.items.filter { $0.package.kind == .cask }
        #expect(members.count == 2 && members.allSatisfy { $0.state == .failed(-1) })
        if case .foreignHelper = s.sudoOutcome {} else { Issue.record("not a foreign-helper outcome: \(String(describing: s.sudoOutcome))") }
        #expect(s.sudoOutcome?.message == ForeignAskpass(helper: Self.helper, source: "", unstoppable: false).message)
        #expect(s.sudoCommand == s.group?.command.display, "the group's command, for Terminal")
        #expect(s.items.first?.state == .done, "the formula before it ran")
    }

    /// Fix 2: Tankard was replaced on disk after the plan. The group is
    /// held (as a single password step is), its members wait for a relaunch.
    @Test func groupHeldWhenTankardWasReplacedBeforeItStarts() async throws {
        let replaced = Latch()
        let runner = EnvRecordingRunner { args, _ in
            if args.first == "upgrade", args.contains("--formula") { replaced.release() }
            return 0
        }
        let store = await store(BrewEnvBox(), runner: runner, replaced: { replaced.isOpen ? .replaced : .same })
        let s = try await groupRun(store)
        #expect(await waitUntil { s.isFinished })
        #expect(caskCalls(runner).isEmpty, "no brew for the group or its members")
        let members = s.items.filter { $0.package.kind == .cask }
        #expect(members.allSatisfy { $0.state == .failed(-1) })
        #expect(s.sudoOutcome == .tankardReplaced)
        #expect(s.heldForRelaunch)
        #expect(s.waitingForRelaunchPackages.map(\.id) == members.map(\.package.id))
        #expect(s.sudoCommand == s.group?.command.display)
    }

    /// Guard: nothing changed after the plan: the group runs as before,
    /// one brew for both members.
    @Test func groupRunsAsBeforeWhenNothingChanged() async throws {
        let runner = EnvRecordingRunner()
        let store = await store(BrewEnvBox(), runner: runner)
        let s = try await groupRun(store)
        let g = try #require(s.group)
        #expect(await waitUntil { s.isFinished })
        #expect(caskCalls(runner) == [g.command.arguments], "exactly one brew, the group's")
        #expect(s.sudoOutcome == nil)
        #expect(!s.items.contains { $0.state == .failed(-1) })
    }

    // MARK: the session (V097's group of a, b, c after xz)

    final class Order: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [String] = []
        func add(_ s: String) { lock.withLock { list.append(s) } }
        var all: [String] { lock.withLock { list } }
    }

    func session(extra: [Package] = [], calls: V097PasswordGroupTests.Calls,
                 precondition: ((Package) -> CommandQueue.Precondition?)? = nil, lockWait: BrewLockWait? = nil,
                 brew: @escaping @Sendable ([String], @escaping @Sendable (Data) -> Void) async throws -> Int32,
                 found: @escaping @Sendable ([Package]) async -> [String: InstalledNow]?) -> UpgradeSession {
        let group = [v097.cask("a"), v097.cask("b"), v097.cask("c")]
        let pkgs = [v097.formula("xz")] + group + extra
        let runner = FakeStreamRunner(log: CallLog()) { args, out in
            calls.add(args)
            return try await brew(args, out)
        }
        let plan = PasswordGroupPlan(packageIDs: Set(group.map(\.id)),
                                     command: QueuedCommand(executable: "/x/brew", arguments: AdminPassword.groupArguments(group),
                                                            environment: [:], display: "brew upgrade --cask a b c"))
        return UpgradeSession(packages: pkgs, intelbrewMode: false, action: .upgrade, queue: CommandQueue(runner: runner),
                              makeCommand: { p in QueuedCommand(executable: "/x/brew", arguments: BrewCommands.arguments(.upgrade, for: p),
                                                                environment: [:], display: "brew upgrade \(p.name)") },
                              logURL: nil, precondition: precondition, lockWait: lockWait,
                              upgradeCheck: { packages in await found(packages) },
                              passwordGroup: plan, sudoReset: { calls.reset(); return true }, onFinish: { _ in })
    }

    nonisolated static let ambiguous = "Error: Cask 'c' is not installed.\n"
    nonisolated static let groupArgs = ["upgrade", "--cask", "a", "b", "c"]

    func fakeWait() -> BrewLockWait {
        BrewLockWait(interval: .milliseconds(10), limit: .seconds(60), maxAttempts: 5, holders: { _ in [] })
    }

    /// Fix 3: the group couldn't be read and falls back to one step per
    /// member; a foreign helper appeared meanwhile. Each fallback step is
    /// refused before brew starts, with the store's own precondition.
    @Test func fallbackStepsGetThePrecondition() async throws {
        let box = BrewEnvBox()
        let st = await store(box, runner: EnvRecordingRunner())
        let client = try st.resolvedClient()
        let calls = V097PasswordGroupTests.Calls()
        let s = session(calls: calls, precondition: st.foreignAskpassPrecondition(client, action: .upgrade, foreignAtStart: nil),
                        brew: { args, out in
                            guard args.count > 3 else { return 0 }
                            box.files = Self.foreignFiles
                            out(Data(Self.ambiguous.utf8))
                            return 1
                        }, found: { _ in nil })
        #expect(await waitUntil { s.isFinished })
        #expect(s.group?.fallback.count == 3, "fell back")
        #expect(calls.brews == [["upgrade", "--formula", "xz"], Self.groupArgs], "no member ran on its own")
        #expect(s.items.dropFirst().allSatisfy { $0.state == .failed(-1) })
        if case .foreignHelper = s.sudoOutcome {} else { Issue.record("not a foreign-helper outcome: \(String(describing: s.sudoOutcome))") }
    }

    /// Fix 4a: brew's lock is held when the group starts: it waits and
    /// runs again, as a single step does, rather than failing at once.
    @Test func groupWaitsForTheLock() async throws {
        let calls = V097PasswordGroupTests.Calls()
        let runs = OSAllocatedUnfairLock(initialState: 0)
        let s = session(calls: calls, lockWait: fakeWait(), brew: { args, out in
            guard args.count > 3 else { return 0 }
            let n = runs.withLock { $0 += 1; return $0 }
            if n == 1 { out(Data(Self.lockedLine.utf8)); return 1 }
            return 0
        }, found: { _ in
            let ran = runs.withLock { $0 } >= 2
            return ["cask:a": ran ? "2" : "1", "cask:b": ran ? "2" : "1", "cask:c": ran ? "2" : "1"]
        })
        #expect(await waitUntil { s.isFinished })
        #expect(calls.brews.filter { $0 == Self.groupArgs }.count == 2, "the group ran again once the lock was free")
        #expect(calls.brews.filter { $0.count == 3 && $0[1] == "--cask" }.isEmpty, "no one-by-one fallback")
        #expect(s.items.allSatisfy { $0.state == .done })
    }

    /// Fix 4b: a fallback step finds brew's lock held: it waits too.
    @Test func fallbackStepsWaitForTheLock() async throws {
        let calls = V097PasswordGroupTests.Calls()
        let aRuns = OSAllocatedUnfairLock(initialState: 0)
        let s = session(calls: calls, lockWait: fakeWait(), brew: { args, out in
            if args == Self.groupArgs { out(Data(Self.ambiguous.utf8)); return 1 }
            if args == ["upgrade", "--cask", "a"], aRuns.withLock({ $0 += 1; return $0 }) == 1 {
                out(Data(Self.lockedLine.utf8))
                return 1
            }
            return 0
        }, found: { _ in nil })
        #expect(await waitUntil { s.isFinished })
        #expect(s.group?.fallback.count == 3, "fell back")
        #expect(calls.brews.filter { $0 == ["upgrade", "--cask", "a"] }.count == 2, "a waited for the lock and ran again")
        #expect(s.items.allSatisfy { $0.state == .done })
    }

    /// Fix 5: a group refused before brew ran (brewRan false) reports it as
    /// a single step does: the outcome, the Terminal command, the relaunch
    /// list. The refusal arrives as `.failed` before any process started.
    @Test func groupRefusedBeforeBrewRanReportsLikeASingleStep() async throws {
        let foreign = ForeignAskpass(helper: "", source: "", unstoppable: false).message
        for message in [foreign, AdminPassword.selfReplacedMessage, AdminPassword.selfCheckUnreadableMessage] {
            let calls = V097PasswordGroupTests.Calls()
            let s = session(calls: calls, brew: { args, _ in
                if args == Self.groupArgs { throw CommandQueueError.failed(message) }
                return 0
            }, found: { _ in nil })
            #expect(await waitUntil { s.isFinished })
            #expect(s.items.dropFirst().allSatisfy { $0.state == .failed(-1) })
            #expect(s.sudoCommand == "brew upgrade --cask a b c")
            switch message {
            case foreign:
                if case .foreignHelper = s.sudoOutcome {} else { Issue.record("foreign: \(String(describing: s.sudoOutcome))") }
                #expect(s.waitingForRelaunch.isEmpty)
            case AdminPassword.selfReplacedMessage:
                #expect(s.sudoOutcome == .tankardReplaced)
                #expect(s.heldForRelaunch)
                #expect(s.waitingForRelaunchPackages.map(\.name) == ["a", "b", "c"])
            default:
                #expect(s.sudoOutcome == .selfCheckUnreadable)
                #expect(!s.heldForRelaunch && s.waitingForRelaunch.isEmpty)
            }
        }
    }

    /// Enumeration: in a password run with a group, a single password step
    /// and the group's fallback, every brew whose arguments may need sudo
    /// had a precondition checked right before it started.
    @Test func everySudoCapableCommandHasAPrecondition() async throws {
        let order = Order()
        let calls = V097PasswordGroupTests.Calls()
        let s = session(extra: [v097.cask("d")], calls: calls,
                        precondition: { p in { order.add("check \(p.name)"); return nil } },
                        brew: { args, out in
                            order.add("brew " + args.joined(separator: " "))
                            if args == Self.groupArgs { out(Data(Self.ambiguous.utf8)); return 1 }
                            return 0
                        }, found: { _ in nil })
        #expect(await waitUntil { s.isFinished })
        let log = order.all
        var sudoRuns = 0
        for (i, entry) in log.enumerated() where entry.hasPrefix("brew ") {
            let args = entry.dropFirst(5).split(separator: " ").map(String.init)
            guard AdminPassword.mayNeedSudo(args) else { continue }
            sudoRuns += 1
            #expect(i > 0 && log[i - 1].hasPrefix("check "), "no precondition before \(entry)")
        }
        // The group, d, then a, b and c on their own: every kind was enqueued.
        #expect(sudoRuns == 5, "\(log)")
    }
}
