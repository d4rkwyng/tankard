import AskpassSupport
import Foundation
import os
import Testing
@testable import TankardCore
@testable import TankardAppModel

/// 0.9.12 (lock-wait precondition): a step that finds brew's lock held waits
/// for it and runs brew again. Its precondition (brew.env read again, the
/// hold once Tankard was replaced on disk, a restore's keg check) is checked
/// again right before that retry, not only before the first start: what
/// changed during the wait refuses the retry as it would have refused the
/// first start (`.failed` with the same message), and brew is not started
/// again.
@MainActor
struct V0912LockWaitPreconditionTests {
    nonisolated static let own = "/Applications/Tankard.app/Contents/MacOS/tankard-askpass"
    nonisolated static let helper = "/Users/me/.local/bin/not-tankard-askpass"
    nonisolated static let foreignFiles: [(String, [String: String])] = [("~/.homebrew/brew.env", ["SUDO_ASKPASS": helper])]

    nonisolated static func lockedLine(_ path: String) -> String {
        "Error: A `brew upgrade` process has already locked \(path).\n"
    }

    /// A lock wait whose first look finds the lock held (and runs `during`,
    /// what happens while the step waits); every later look finds it free.
    nonisolated static func wait(during: @escaping @Sendable () -> Void = {}) -> BrewLockWait {
        let looks = OSAllocatedUnfairLock(initialState: 0)
        return BrewLockWait(interval: .milliseconds(10), limit: .seconds(60), maxAttempts: 5, holders: { _ in
            let n = looks.withLock { $0 += 1; return $0 }
            guard n == 1 else { return [] }
            during()
            return ["4242 brew"]
        })
    }

    func store(_ box: BrewEnvBox, runner: EnvRecordingRunner, lockWait: BrewLockWait,
               replaced: (@Sendable () -> SelfBundleIdentity.State)? = { .same }) async -> AppStore {
        var deps = Demo.dependencies(.arm64, pace: 0)
        deps.appManagementGate = false
        deps.askpassHelper = Self.own
        deps.streamRunner = runner
        deps.brewEnvFiles = { _ in box.files }
        deps.selfBundleReplaced = replaced
        deps.lockWait = lockWait
        let settings = testSettings()
        settings.appManagementExplained = true
        let store = AppStore(deps: deps, settings: settings)
        await store.start()
        return store
    }

    func caskCalls(_ r: EnvRecordingRunner) -> [[String]] {
        r.calls.map(\.args).filter { $0.first == "upgrade" && $0.contains("--cask") }
    }

    /// One password cask on its own (google-chrome, its pkg needs sudo).
    func upgradeChrome(_ store: AppStore) async throws -> UpgradeSession {
        store.demoRequirePassword("google-chrome")
        let chrome = try #require(store.packages.first { $0.name == "google-chrome" })
        await store.startUpgrade([chrome])
        if store.upgradePlan != nil { await store.confirmUpgradePlan() }
        return try #require(store.upgrade)
    }

    /// brew's cask upgrade: the first run fails on brew's lock (after brew
    /// was spawned, as the live runner reports it), every later run succeeds.
    nonisolated static func lockedOnce(_ path: String) -> @Sendable ([String], @escaping @Sendable (Data) -> Void) async -> Int32 {
        let runs = OSAllocatedUnfairLock(initialState: 0)
        return { args, out in
            guard args.first == "upgrade", args.contains("--cask") else { return 0 }
            StopContext.current?.report(.spawned(pid: 4242, start: nil))
            if runs.withLock({ $0 += 1; return $0 }) == 1 {
                out(Data(lockedLine(path).utf8))
                return 1
            }
            return 0
        }
    }

    // MARK: FIX

    /// FIX single: a password step's first start finds brew's lock held; a
    /// foreign helper appears in brew.env during the wait. The retry is
    /// refused with the foreign-helper message; brew is not started again.
    @Test func singleRetryRefusedWhenAForeignHelperAppearsDuringTheWait() async throws {
        let box = BrewEnvBox()
        let runner = EnvRecordingRunner(Self.lockedOnce("/opt/homebrew/Caskroom/google-chrome"))
        let store = await store(box, runner: runner, lockWait: Self.wait { box.files = Self.foreignFiles })
        let s = try await upgradeChrome(store)
        #expect(await waitUntil { s.isFinished })
        #expect(caskCalls(runner).count == 1, "brew not started again: \(caskCalls(runner))")
        #expect(s.items.first?.state == .failed(-1))
        if case .foreignHelper = s.sudoOutcome {} else { Issue.record("not a foreign-helper outcome: \(String(describing: s.sudoOutcome))") }
        #expect(s.sudoOutcome?.message == ForeignAskpass(helper: Self.helper, source: "", unstoppable: false).message)
        #expect(s.sudoCommand == s.items.first?.command.display)
    }

    /// FIX group: the same for the password group's one brew.
    @Test func groupRetryRefusedWhenAForeignHelperAppearsDuringTheWait() async throws {
        let box = BrewEnvBox()
        let runner = EnvRecordingRunner(Self.lockedOnce("/opt/homebrew/Caskroom/whatever"))
        let store = await store(box, runner: runner, lockWait: Self.wait { box.files = Self.foreignFiles })
        let s = try await V0912GroupPreconditionTests().groupRun(store)
        let g = try #require(s.group)
        #expect(await waitUntil { s.isFinished })
        #expect(caskCalls(runner) == [g.command.arguments], "the group's brew once, no retry, no member alone: \(caskCalls(runner))")
        let members = s.items.filter { $0.package.kind == .cask }
        #expect(members.count == 2 && members.allSatisfy { $0.state == .failed(-1) })
        if case .foreignHelper = s.sudoOutcome {} else { Issue.record("not a foreign-helper outcome: \(String(describing: s.sudoOutcome))") }
        #expect(s.sudoOutcome?.message == ForeignAskpass(helper: Self.helper, source: "", unstoppable: false).message)
        #expect(s.sudoCommand == g.command.display, "the group's command, for Terminal")
    }

    /// FIX restore: the same for a restore step that may run sudo (its
    /// precondition from the restore sheet's own factory).
    @Test func restoreRetryRefusedWhenAForeignHelperAppearsDuringTheWait() async throws {
        let box = BrewEnvBox()
        let args = ["reinstall", "--cask", "homebrew/cask/google-chrome"]
        let runs = OSAllocatedUnfairLock(initialState: 0)
        let runner = EnvRecordingRunner { a, out in
            guard a == args else { return 0 }
            if runs.withLock({ $0 += 1; return $0 }) == 1 {
                out(Data(Self.lockedLine("/opt/homebrew/Caskroom/google-chrome").utf8))
                return 1
            }
            return 0
        }
        let store = await store(box, runner: runner, lockWait: Self.wait { box.files = Self.foreignFiles })
        let client = try store.resolvedClient()
        let files = store.deps.brewEnvFiles
        let display = BrewCommands.display(args)
        let step = RestoreStep(kind: .reinstall, package: "google-chrome", arguments: args, environment: [:])
        store.startCustomSession(.restore, packages: [Package.command(display)], intelbrewMode: false,
                                 makeCommand: { _ in
                                     QueuedCommand(executable: "/opt/homebrew/bin/brew", arguments: args,
                                                   environment: AdminPassword.environment(helper: Self.own, arguments: args, display: display),
                                                   display: display)
                                 },
                                 chainKey: nil,
                                 precondition: { _ in
                                     AppStore.restorePrecondition(step, client: client, brew: "/opt/homebrew/bin/brew",
                                                                  askpass: Self.own, foreign: nil, files: files)
                                 })
        let s = try #require(store.upgrade)
        #expect(await waitUntil { s.isFinished })
        #expect(runner.calls.filter { $0.args == args }.count == 1, "brew not started again")
        #expect(s.items.first?.state == .failed(-1))
        if case .foreignHelper = s.sudoOutcome {} else { Issue.record("not a foreign-helper outcome: \(String(describing: s.sudoOutcome))") }
        #expect(s.sudoCommand == display)
    }

    /// FIX replaced: Tankard is replaced on disk during the wait. The retry
    /// is held (tankardReplaced), not started.
    @Test func singleRetryHeldWhenTankardIsReplacedDuringTheWait() async throws {
        let replaced = Latch()
        let runner = EnvRecordingRunner(Self.lockedOnce("/opt/homebrew/Caskroom/google-chrome"))
        let store = await store(BrewEnvBox(), runner: runner, lockWait: Self.wait { replaced.release() },
                                replaced: { replaced.isOpen ? .replaced : .same })
        let s = try await upgradeChrome(store)
        #expect(await waitUntil { s.isFinished })
        #expect(caskCalls(runner).count == 1, "brew not started again: \(caskCalls(runner))")
        #expect(s.items.first?.state == .failed(-1))
        #expect(s.sudoOutcome == .tankardReplaced)
        #expect(s.heldForRelaunch)
        #expect(s.waitingForRelaunchPackages.map(\.name) == ["google-chrome"])
    }

    /// FIX queue: a job's precondition is checked before its first start
    /// and again before every lock retry; a refusal at the retry ends it
    /// `.failed` with exactly that message, with no second run.
    @Test func queueChecksThePreconditionBeforeEveryLockRetry() async throws {
        let log = CallLog()
        let runner = FakeStreamRunner(log: log) { _, out in
            out(Data(Self.lockedLine("/opt/homebrew/Cellar/xz").utf8))
            return 1
        }
        let queue = CommandQueue(runner: runner)
        let checks = OSAllocatedUnfairLock(initialState: 0)
        let events = OSAllocatedUnfairLock<[CommandEvent]>(initialState: [])
        let done = Latch()
        queue.enqueue(QueuedCommand(executable: "/opt/homebrew/bin/brew", arguments: ["upgrade", "--formula", "xz"],
                                    environment: [:], display: "brew upgrade xz"),
                      precondition: { checks.withLock { $0 += 1; return $0 } >= 2 ? "refused at the retry" : nil },
                      lockWait: Self.wait()) { event in
            events.withLock { $0.append(event) }
            switch event {
            case .finished, .failed, .cancelled, .skipped: done.release()
            default: break
            }
        }
        #expect(await waitUntil { done.isOpen })
        #expect(log.calls.count == 1, "no second run")
        #expect(checks.withLock { $0 } == 2, "before the start and before the retry")
        #expect(events.withLock { $0 }.last == .failed("refused at the retry"))
    }

    // MARK: GUARD

    /// GUARD: nothing changed during the wait: the retry runs as before and
    /// the step succeeds.
    @Test func singleRetryRunsWhenNothingChangedDuringTheWait() async throws {
        let runner = EnvRecordingRunner(Self.lockedOnce("/opt/homebrew/Caskroom/google-chrome"))
        let store = await store(BrewEnvBox(), runner: runner, lockWait: Self.wait())
        let s = try await upgradeChrome(store)
        #expect(await waitUntil { s.isFinished })
        #expect(caskCalls(runner).count == 2, "ran again once the lock was free")
        #expect(s.items.first?.state == .done)
        #expect(s.sudoOutcome == nil)
    }

    /// GUARD: a job with no precondition (no sudo) still waits for the lock
    /// and runs again as before.
    @Test func jobWithoutAPreconditionStillRetriesAfterTheLock() async throws {
        let log = CallLog()
        let runs = OSAllocatedUnfairLock(initialState: 0)
        let runner = FakeStreamRunner(log: log) { _, out in
            if runs.withLock({ $0 += 1; return $0 }) == 1 {
                out(Data(Self.lockedLine("/opt/homebrew/Cellar/xz").utf8))
                return 1
            }
            return 0
        }
        let queue = CommandQueue(runner: runner)
        let code = try await withThrowingTaskGroup(of: Int32.self) { group in
            group.addTask {
                try await withCheckedThrowingContinuation { (c: CheckedContinuation<Int32, Error>) in
                    queue.enqueue(QueuedCommand(executable: "/opt/homebrew/bin/brew", arguments: ["upgrade", "--formula", "xz"],
                                                environment: [:], display: "brew upgrade xz"),
                                  lockWait: Self.wait()) { event in
                        switch event {
                        case .finished(let code): c.resume(returning: code)
                        case .failed(let m): c.resume(throwing: CommandQueueError.failed(m))
                        case .cancelled, .skipped: c.resume(throwing: CancellationError())
                        default: break
                        }
                    }
                }
            }
            return try await group.next() ?? -1
        }
        #expect(code == 0)
        #expect(log.calls.count == 2, "ran again once the lock was free")
    }
}
