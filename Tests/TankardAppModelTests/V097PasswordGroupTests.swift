import AskpassSupport
import Foundation
import os
import Testing
@testable import TankardCore
@testable import TankardAppModel

// 0.9.7 (option A): one `brew upgrade --cask a b c` for the casks that need
// the administrator password: one dialog. Outcomes come from reading the
// installed versions again, Stop Now lets a started group finish, `sudo -k`
// runs after it, and members that can't be told run again one by one.
@MainActor
struct V097PasswordGroupTests {
    func cask(_ name: String, pkg: Bool = true) -> Package {
        var p = Package.command(name)
        p.id = "cask:\(name)"
        p.kind = .cask
        p.tap = "homebrew/cask"
        p.installedVersion = "1"
        p.installedVersions = ["1"]
        p.currentVersion = "2"
        p.upgradeAvailable = true
        p.installsPkg = pkg
        return p
    }

    func formula(_ name: String) -> Package {
        var p = Package.command(name)
        p.id = "formula:\(name)"
        p.installedVersion = "1.0"
        p.currentVersion = "1.1"
        p.upgradeAvailable = true
        return p
    }

    // MARK: grouping and the plan text

    @Test func theGroupIsEveryPasswordCaskInRunOrder() {
        let a = cask("a"), b = cask("b"), plain = cask("plain", pkg: false), xz = formula("xz")
        #expect(AdminPassword.passwordGroup([xz, a, plain, b]).map(\.name) == ["a", "b"])
        #expect(AdminPassword.passwordGroup([xz, a, plain]).isEmpty, "one alone is a plain step")
        var hidden = cask("hiddenbar", pkg: false)
        hidden.sudoUninstall = true
        #expect(AdminPassword.passwordGroup([a, hidden]).map(\.name) == ["a", "hiddenbar"])
        #expect(AdminPassword.groupArguments([a, b]) == ["upgrade", "--cask", a.qualifiedName, b.qualifiedName])
    }

    @Test func theConfirmationNamesEveryCaskAndSaysItCantBeStoppedPartway() {
        let text = AdminPassword.groupNote(["windows-app", "hiddenbar", "zoom"])
        #expect(text.contains("windows-app, hiddenbar, zoom"))
        #expect(text.contains("Once started, this group can't be stopped partway"))
        #expect(text == "One password dialog for these apps, after the other upgrades: windows-app, hiddenbar, zoom. Once started, this group can't be stopped partway: Stop Now lets it finish, and Tankard then checks each app.")
    }

    @Test func theSettingIsOnByDefaultAndPersists() {
        let s = testSettings()
        let insights = InsightSettings(defaults: s.defaults)
        #expect(insights.askPasswordOnce)
        insights.askPasswordOnce = false
        #expect(!InsightSettings(defaults: s.defaults).askPasswordOnce)
    }

    @Test func theStoreBuildsOneCommandOnlyWhenItMay() async throws {
        var deps = Demo.dependencies(.intelbrew, pace: 0)
        deps.askpassHelper = "/Applications/Tankard.app/Contents/Helpers/x/tankard-askpass"
        let store = AppStore(deps: deps, settings: testSettings())
        let a = cask("a"), b = cask("b")
        let plan = try #require(store.passwordGroupPlan(.upgrade, [formula("xz"), a, b], env: ["HOME": "/h"], brew: "/x/brew", foreign: nil))
        #expect(plan.packageIDs == [a.id, b.id])
        #expect(plan.command.arguments == ["upgrade", "--cask", a.qualifiedName, b.qualifiedName])
        #expect(plan.command.display == "brew upgrade --cask \(a.qualifiedName) \(b.qualifiedName)")
        #expect(plan.command.environment["SUDO_ASKPASS"] == deps.askpassHelper)
        #expect(store.passwordGroupPlan(.upgrade, [a], env: [:], brew: "/x/brew", foreign: nil) == nil)
        #expect(store.passwordGroupPlan(.install, [a, b], env: [:], brew: "/x/brew", foreign: nil) == nil)
        #expect(store.passwordGroupPlan(.upgrade, [a, b], env: [:], brew: "/x/brew",
                                        foreign: ForeignAskpass(helper: "/x", source: "brew.env", unstoppable: false)) == nil)
        store.insights.settings.askPasswordOnce = false
        #expect(store.passwordGroupPlan(.upgrade, [a, b], env: [:], brew: "/x/brew", foreign: nil) == nil, "the toggle off: per cask")
        var noHelper = Demo.dependencies(.intelbrew, pace: 0)
        noHelper.askpassHelper = nil
        #expect(AppStore(deps: noHelper, settings: testSettings()).passwordGroupPlan(.upgrade, [a, b], env: [:], brew: "/x/brew", foreign: nil) == nil)
    }

    /// `sudo -k`, never -K, with no askpass and nothing inherited.
    @Test func sudoResetIsDashLowerK() async {
        struct Sudo: CommandRunning {
            let calls = Calls()
            func run(_ executable: String, _ arguments: [String], environment: [String: String]) async throws -> ProcessResult {
                calls.add([executable] + arguments + environment.keys.sorted())
                return ProcessResult(exitCode: 0, stdout: Data(), stderr: Data())
            }
        }
        let sudo = Sudo()
        #expect(await SudoReset.run(runner: sudo))
        #expect(sudo.calls.all == [["/usr/bin/sudo", "-k"]], "no -K, no SUDO_ASKPASS, empty environment")
    }

    // MARK: the session

    final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [[String]] = []
        private var resets = 0
        func add(_ a: [String]) { lock.withLock { list.append(a) } }
        var all: [[String]] { lock.withLock { list } }
        func reset() { lock.withLock { resets += 1; list.append(["sudo", "-k"]) } }
        var resetCount: Int { lock.withLock { resets } }
        private var readCount = 0
        func read() { lock.withLock { readCount += 1 } }
        var reads: Int { lock.withLock { readCount } }
        /// The brew commands only (without the sudo -k marks).
        var brews: [[String]] { all.filter { $0 != ["sudo", "-k"] } }
    }

    /// a, b, c in one group after a formula step.
    func session(group: Bool = true, calls: Calls, focus: AskpassFocus? = nil,
                 brew: @escaping @Sendable ([String], @escaping @Sendable (Data) -> Void) async throws -> Int32,
                 found: @escaping @Sendable ([Package]) async -> [String: InstalledNow]?) -> UpgradeSession {
        let pkgs = [formula("xz"), cask("a"), cask("b"), cask("c")]
        let runner = FakeStreamRunner(log: CallLog()) { args, out in
            calls.add(args)
            return try await brew(args, out)
        }
        let reads = calls
        let groupPlan = PasswordGroupPlan(packageIDs: ["cask:a", "cask:b", "cask:c"],
                                          command: QueuedCommand(executable: "/x/brew", arguments: AdminPassword.groupArguments(Array(pkgs.dropFirst())),
                                                                 environment: [:], display: "brew upgrade --cask a b c"))
        let reset: @Sendable () async -> Bool = { calls.reset(); return true }
        return UpgradeSession(packages: pkgs, intelbrewMode: false, action: .upgrade, queue: CommandQueue(runner: runner),
                              makeCommand: { p in QueuedCommand(executable: "/x/brew", arguments: BrewCommands.arguments(.upgrade, for: p),
                                                                environment: [:], display: "brew upgrade \(p.name)") },
                              logURL: nil, upgradeCheck: { packages in reads.read(); return await found(packages) },
                              passwordGroup: group ? groupPlan : nil,
                              sudoReset: group ? reset : nil, passwordFocus: focus, onFinish: { _ in })
    }

    nonisolated static let groupArgs = ["upgrade", "--cask", "a", "b", "c"]

    /// S0-b's shape: b's installer fails, brew goes on with c, exits 1.
    nonisolated static let s0bOutput = """
    ==> Upgrading a
      1 -> 2
    ==> Running installer for a with `sudo` (which may request your password)...
    🍺  a was successfully upgraded!
    ==> Upgrading b
      1 -> 2
    ==> Running installer for b with `sudo` (which may request your password)...
    Error: homebrew/cask/b: Failure while executing; `/usr/bin/sudo -u root -A -E LOGNAME=admin USER=admin USERNAME=admin -- /usr/sbin/installer -pkg /opt/homebrew/Caskroom/b/2/b-2.pkg -target /` exited with 1. Here's the output:
    installer: The install failed.
    ==> Upgrading c
      1 -> 2
    🍺  c was successfully upgraded!

    """

    @Test func oneJobForTheGroupAndTheReadDecidesEachMember() async {
        let calls = Calls()
        let s = session(calls: calls, brew: { args, out in
            if args.count > 3 { out(Data(Self.s0bOutput.utf8)); return 1 }
            return 0
        }, found: { _ in ["cask:a": "2", "cask:b": "1", "cask:c": "2"] })
        #expect(await waitUntil { s.isFinished })
        #expect(calls.all == [["upgrade", "--formula", "xz"], Self.groupArgs, ["sudo", "-k"]], "one brew for a, b and c, then sudo -k")
        #expect(s.items.map(\.state) == [.done, .done, .failed(1), .done])
        #expect(s.failureKindByItem[s.items[2].id] == .installerFailed, "the reason from b's own Error line")
        #expect(s.statusLine == "3 upgraded, 1 failed")
        #expect(calls.resetCount == 1, "sudo -k once, after the group")
        #expect(s.log.lines.contains("tankard: sudo -k: the password's sudo access ended with the group."))
    }

    @Test func attributionNeverHangsOnOutputOrder() {
        // stderr's Error line before stdout's markers (block-buffered stdout).
        let reordered = ["Error: homebrew/cask/b: Failure while executing; `/usr/bin/sudo …/usr/sbin/installer -pkg b.pkg` exited with 1.",
                         "==> Upgrading a", "==> Upgrading b", "==> Upgrading c"]
        let b = cask("b"), a = cask("a")
        #expect(UpgradeSession.errorLines(reordered, naming: b).count == 1)
        #expect(UpgradeSession.errorLines(reordered, naming: a).isEmpty)
        #expect(UpgradeSession.groupMarker("==> Upgrading 3 outdated packages:") == nil)
        #expect(UpgradeSession.groupMarker("==> Upgrading a") == "a")
        #expect(UpgradeSession.advanced(a, ["cask:a": "2"]) == true)
        #expect(UpgradeSession.advanced(a, ["cask:a": "1"]) == false)
        #expect(UpgradeSession.advanced(a, nil) == nil)
    }

    @Test func groupMarkerKeepsATokenThatStartsWithADigit() {
        // A cask token may start with a digit ("1password"). The plan lines
        // have more than one word, so they stay unmarked.
        #expect(UpgradeSession.groupMarker("==> Upgrading 1password") == "1password")
        #expect(UpgradeSession.groupMarker("==> Upgrading 3 outdated packages:") == nil)
        #expect(UpgradeSession.groupMarker("==> Upgrading 1 outdated package:") == nil)
        #expect(UpgradeSession.groupMarker("==> Upgrading a") == "a")
    }

    @Test func stopNowMidGroupLetsTheGroupFinish() async {
        let calls = Calls()
        let gate = Latch()
        let s = session(calls: calls, brew: { args, out in
            guard args.count > 3 else { return 0 }
            StopContext.current?.report(.spawned(pid: 4242, start: nil))
            out(Data("==> Upgrading a\n".utf8))
            while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(10)) }
            // The runner holds: no safe point once the password is given.
            StopContext.current?.report(.holding(.rootWorker))
            await gate.wait()
            out(Data("==> Upgrading b\n==> Upgrading c\n".utf8))
            StopContext.current?.report(.ended(exitCode: 0, signalled: false))
            throw ProcessRunnerError.cancelled
        }, found: { _ in ["cask:a": "2", "cask:b": "2", "cask:c": "2"] })
        #expect(await waitUntil { s.items[1].state == .running })
        s.stopNow()
        #expect(await waitUntil { s.finishingBeforeStop })
        #expect(s.statusLine == "Finishing a before stopping…")
        gate.release()
        #expect(await waitUntil { s.isFinished })
        #expect(s.items.dropFirst().allSatisfy { $0.state == .done }, "every member ran to its end, read as upgraded")
        #expect(calls.brews.filter { $0.count > 3 }.count == 1, "not run again")
        #expect(calls.resetCount == 1)
    }

    @Test func aCancelledPasswordFailsTheGroupWithoutAFallback() async {
        let calls = Calls()
        let s = session(calls: calls, brew: { args, out in
            guard args.count > 3 else { return 0 }
            out(Data("==> Upgrading a\nsudo: no password was provided\nsudo: a password is required\n".utf8))
            return 1
        }, found: { _ in ["cask:a": "1", "cask:b": "1", "cask:c": "1"] })
        #expect(await waitUntil { s.isFinished })
        #expect(s.items.dropFirst().allSatisfy { $0.state == .failed(1) })
        #expect(s.sudoOutcome == .cancelled)
        #expect(s.sudoCommand == "brew upgrade --cask a b c")
        #expect(calls.brews.count == 2, "a Cancel isn't asked again one by one")
        #expect(calls.resetCount == 1)
    }

    /// A focus whose cancel count rises on every read (a cancel was recorded
    /// during the group) and whose reason is `reason`.
    nonisolated static func risingFocus(reason: AskpassTicket.CancelReason?) -> AskpassFocus {
        let n = OSAllocatedUnfairLock(initialState: 0)
        return AskpassFocus(find: { nil }, yield: { _ in }, cancelCount: { n.withLock { $0 += 1; return $0 } },
                            cancelReason: { _ in reason })
    }

    @Test func aGroupCancelledByAScreenLockShowsTheLockMessageAndAPlainCancelDoesNot() async {
        for lock in [true, false] {
            let calls = Calls()
            let s = session(calls: calls, focus: Self.risingFocus(reason: lock ? .screenLocked : nil), brew: { args, out in
                guard args.count > 3 else { return 0 }
                out(Data("==> Upgrading a\nsudo: no password was provided\nsudo: a password is required\n".utf8))
                return 1
            }, found: { _ in ["cask:a": "1", "cask:b": "1", "cask:c": "1"] })
            #expect(await waitUntil { s.isFinished })
            #expect(s.items.dropFirst().allSatisfy { $0.state == .failed(1) }, "every member fails cleanly")
            #expect(s.sudoOutcome == .cancelled)
            #expect(s.cancelledByScreenLock == lock)
            let shown = (s.sudoOutcome ?? .noPrompt).message(lockCancelled: s.cancelledByScreenLock)
            #expect(shown == (lock ? SudoOutcome.screenLockedMessage : SudoOutcome.cancelled.message))
            #expect(s.log.lines.contains { $0.contains("cancelled because the screen locked") } == lock)
            #expect(calls.brews.count == 2, "no fallback reruns")
            #expect(calls.all.last == ["sudo", "-k"], "sudo -k last")
            #expect(calls.resetCount == 1)
        }
    }

    @Test func anAmbiguousGroupFallsBackToOneByOne() async {
        let calls = Calls()
        let s = session(calls: calls, brew: { args, out in
            if args.count > 3 {
                out(Data("Error: Cask 'c' is not installed.\n".utf8))
                return 1
            }
            return 0
        }, found: { _ in nil })
        // Five commands one after another: a busy CI Mac needed over 30 s.
        #expect(await waitUntil(timeout: .seconds(120)) { s.isFinished })
        #expect(calls.brews.count == 5, "xz, the group, then a, b and c on their own")
        // Review round 2: sudo -k comes after the fallback steps, last.
        #expect(calls.all.suffix(4) == [["upgrade", "--cask", "a"], ["upgrade", "--cask", "b"], ["upgrade", "--cask", "c"], ["sudo", "-k"]])
        #expect(calls.resetCount == 1)
        #expect(s.items.allSatisfy { $0.state == .done })
        #expect(s.log.lines.contains { $0.contains("Couldn't tell what happened to a, b, c; running them one at a time.") })
        #expect(s.group?.fallback.count == 3)
    }

    @Test func withoutAGroupEachCaskIsItsOwnStepAndNoSudoReset() async {
        let calls = Calls()
        let s = session(group: false, calls: calls, brew: { _, _ in 0 }, found: { _ in nil })
        #expect(await waitUntil { s.isFinished })
        #expect(calls.all.count == 4)
        #expect(calls.resetCount == 0, "per-cask runs: unchanged, no sudo -k")
        #expect(s.group == nil)
    }

    /// Review round 2: a group that never ran isn't read, even when the
    /// read WOULD say its casks changed (an app's own updater, Terminal).
    @Test func aGroupNotStartedIsCancelledWholeByStopAfterCurrent() async {
        let calls = Calls()
        let gate = Latch()
        let s = session(calls: calls, brew: { args, _ in
            if args.count <= 3 { await gate.wait() }
            return 0
        }, found: { _ in ["formula:xz": "1.1", "cask:a": "2", "cask:b": "2", "cask:c": "2"] })
        #expect(await waitUntil { s.items[0].state == .running })
        s.stopAfterCurrent()
        gate.release()
        #expect(await waitUntil { s.isFinished })
        #expect(calls.brews.count == 1, "the group never started")
        #expect(s.items.dropFirst().allSatisfy { $0.state == .cancelled }, "not run: never done")
        #expect(calls.reads == 0, "no read for a brew that never ran")
        #expect(s.succeededCount == 1 && s.failedItems.isEmpty, "xz only")
        #expect(s.stopOutcomeLines.isEmpty)
        #expect(calls.resetCount == 0, "nothing ran, so nothing to reset")
    }

    /// Review round 2: Stop Now lands before the group's brew is spawned
    /// (the runner doesn't spawn): no read, no done, no sudo -k.
    @Test func aGroupCancelledBeforeItsBrewSpawnedIsNotRun() async {
        let calls = Calls()
        let gate = Latch()
        let s = session(calls: calls, brew: { args, _ in
            if args.count > 3 {
                // The runner's no-spawn path: cancelled, nothing printed.
                await gate.wait()
                throw ProcessRunnerError.cancelled
            }
            return 0
        }, found: { _ in ["cask:a": "2", "cask:b": "2", "cask:c": "2"] })
        #expect(await waitUntil { s.group?.state == .running })
        s.stopNow()
        gate.release()
        #expect(await waitUntil { s.isFinished })
        #expect(s.items.dropFirst().allSatisfy { $0.state == .cancelled })
        #expect(calls.reads == 0)
        #expect(calls.resetCount == 0)
        #expect(s.group?.brewRan == false)
    }
}
