import Foundation
import Testing
@testable import TankardCore
@testable import TankardAppModel

/// 0.9.12 (fix/0912-self-last-paths): 0.9.11 ran Tankard's own cask last
/// (`AdminPassword.runOrder`, applied in `startSession`). An audit of every
/// path into a session found no path where the tankard cask runs before
/// another cask of the same session with sudo still to ask for. These tests
/// lock that, path by path (they pass on main): the menu-bar Upgrade All, the
/// context menu's multi-select, a password group, the group's one-by-one
/// fallback (queued after Tankard's step, so the hold applies), and a
/// second request while a run is going (refused; a session's steps are fixed
/// when it starts).
@MainActor
struct V0912SelfLastPathsTests {
    let base = V0911SelfUpgradeLastTests()
    let v097 = V097PasswordGroupTests()

    nonisolated static func isTankardArgs(_ args: [String]) -> Bool { args.contains { $0.hasSuffix("/tankard") || $0 == "tankard" } }

    // MARK: menu bar and context menu

    /// The menu-bar panel's Upgrade All goes through requestUpgrade and the
    /// same plan, then startSession.
    @Test func menuBarUpgradeAllRunsTankardLast() async throws {
        let store = try await base.store()
        #expect(store.upgradable.first?.name == "tankard")
        await store.requestUpgradeFromMenuBar(nil, windowInFront: false)
        let plan = try #require(store.upgradePlan)
        #expect(plan.rows.map(\.package.name).suffix(2) == ["google-chrome", "tankard"])
        await store.confirmUpgradePlan()
        let s = try #require(store.upgrade)
        #expect(base.runOrder(s).suffix(2) == ["google-chrome", "tankard"])
        await #expect(waitUntil { s.isFinished })
    }

    /// The main list's right-click on a multi-selection: the row ids go
    /// through upgradeTargets, then requestUpgrade (ContextMenus.installed).
    @Test func contextMenuMultiSelectRunsTankardLast() async throws {
        let store = try await base.store()
        let chrome = try #require(store.packages.first { $0.name == "google-chrome" })
        let formula = try #require(store.upgradable.first { $0.kind == .formula })
        let tk = try #require(store.packages.first { AdminPassword.isSelfCask($0) })
        let targets = store.upgradeTargets([tk.id, chrome.id, formula.id])
        #expect(targets.count == 3)
        await store.requestUpgrade(targets)
        await store.confirmUpgradePlan()
        let s = try #require(store.upgrade)
        #expect(base.runOrder(s).last == "tankard")
        #expect(Set(base.runOrder(s)) == ["tankard", "google-chrome", formula.name])
        await #expect(waitUntil { s.isFinished })
    }

    // MARK: the password group

    /// A confirmed plan with two password casks and Tankard: the group is
    /// one brew, Tankard's own step comes after it, and brew sees nothing
    /// of Tankard before.
    @Test func passwordGroupRunsBeforeTankard() async throws {
        let replaced = Latch()
        let runner = EnvRecordingRunner { args, _ in
            if args.first == "upgrade", Self.isTankardArgs(args) { replaced.release() }
            return 0
        }
        let store = try await base.store(runner: runner, replaced: { replaced.isOpen ? .replaced : .same })
        let casks = store.packages.filter { $0.kind == .cask && $0.upgradeAvailable && !AdminPassword.isSelfCask($0) }.prefix(2)
        try #require(casks.count == 2)
        for c in casks { store.demoRequirePassword(c.name) }
        let members = try casks.map { c in try #require(store.packages.first { $0.id == c.id }) }
        let tk = try #require(store.packages.first { AdminPassword.isSelfCask($0) })
        await store.startSession(.upgrade, packages: [tk] + members, fromActivity: true, grantChecked: true, passwordGroup: true)
        let s = try #require(store.upgrade)
        let g = try #require(s.group, "two password casks: one group")
        #expect(g.memberIDs.count == 2)
        #expect(base.runOrder(s).last == "tankard")
        #expect(!g.memberIDs.contains(try #require(s.items.first { $0.package.name == "tankard" }).id))
        await #expect(waitUntil { s.isFinished })
        let upgrades = runner.calls.map(\.args).filter { $0.first == "upgrade" }
        #expect(upgrades.count == 2, "the group's brew, then Tankard's")
        #expect(upgrades.first == g.command.arguments)
        #expect(upgrades.last.map(Self.isTankardArgs) == true)
        #expect(s.items.allSatisfy { $0.state == .done })
        #expect(!s.heldForRelaunch && s.sudoOutcome == nil)
    }

    /// The group couldn't be read afterwards (0.9.7) and falls back to one
    /// step per member. Those are enqueued behind Tankard's own step, so
    /// they run after Tankard replaced itself: each is held at its start
    /// (the 0.9.11 hold), brew
    /// never runs for it, and the sheet offers the relaunch.
    @Test func groupFallbackAfterTankardIsHeldNotRun() async throws {
        let replaced = Latch()
        let calls = V097PasswordGroupTests.Calls()
        let own = V0912GroupPreconditionTests.own
        var deps = Demo.dependencies(.arm64, pace: 0)
        deps.askpassHelper = own
        deps.selfBundleReplaced = { replaced.isOpen ? .replaced : .same }
        let store = AppStore(deps: deps, settings: testSettings())
        let client = try store.resolvedClient()
        let group = [v097.cask("a"), v097.cask("b"), v097.cask("c")]
        var tk = v097.cask("tankard", pkg: false)
        tk.tap = "d4rkwyng/tap"
        tk.fullName = "d4rkwyng/tap/tankard"
        // The order startSession gives (runOrder): Tankard after the group.
        let ordered = AdminPassword.runOrder([tk, v097.formula("xz")] + group)
        #expect(ordered.map(\.name) == ["xz", "a", "b", "c", "tankard"])
        let runner = FakeStreamRunner(log: CallLog()) { args, out in
            calls.add(args)
            if args == ["upgrade", "--cask", "a", "b", "c"] { out(Data(V0912GroupPreconditionTests.ambiguous.utf8)); return 1 }
            if args.contains(where: { $0.hasSuffix("tankard") }) { replaced.release() }
            return 0
        }
        let plan = PasswordGroupPlan(packageIDs: Set(group.map(\.id)),
                                     command: QueuedCommand(executable: "/x/brew", arguments: AdminPassword.groupArguments(group),
                                                            environment: [:], display: "brew upgrade --cask a b c"))
        let s = UpgradeSession(packages: ordered, intelbrewMode: false, action: .upgrade, queue: CommandQueue(runner: runner),
                               makeCommand: { p in QueuedCommand(executable: "/x/brew", arguments: BrewCommands.arguments(.upgrade, for: p),
                                                                 environment: [:], display: "brew upgrade \(p.name)") },
                               logURL: nil,
                               precondition: store.foreignAskpassPrecondition(client, action: .upgrade, foreignAtStart: nil),
                               upgradeCheck: { _ in nil },
                               passwordGroup: plan, sudoReset: { calls.reset(); return true }, onFinish: { _ in })
        s.selfReplacedCheck = deps.selfBundleReplaced
        #expect(await waitUntil { s.isFinished })
        #expect(s.group?.fallback.count == 3, "fell back")
        let brews = calls.brews
        #expect(brews.count == 3, "xz, the group, Tankard: no member ran on its own after Tankard")
        #expect(brews.last.map(Self.isTankardArgs) == true)
        #expect(!brews.contains { $0.count == 3 && $0[1] == "--cask" && ["a", "b", "c"].contains($0[2]) })
        #expect(s.items.filter { group.map(\.id).contains($0.package.id) }.allSatisfy { $0.state == .failed(-1) })
        #expect(s.sudoOutcome == .tankardReplaced && s.heldForRelaunch)
        #expect(s.waitingForRelaunchPackages.map(\.name) == ["a", "b", "c"])
    }

    // MARK: a request while a run is going

    /// A session's steps are fixed when it starts: nothing can be added to
    /// a running one, and a new request is refused while it runs (and, once
    /// Tankard replaced itself, until relaunch). So no cask can be queued
    /// behind Tankard's own step.
    @Test func noRequestAddsStepsBehindARunningTankardStep() async throws {
        let replaced = Latch()
        let hold = Latch()
        let runner = EnvRecordingRunner { args, _ in
            if args.first == "upgrade", Self.isTankardArgs(args) {
                await hold.wait()
                replaced.release()
            }
            return 0
        }
        let store = try await base.store(runner: runner, replaced: { replaced.isOpen ? .replaced : .same })
        let chrome = try #require(store.packages.first { $0.name == "google-chrome" })
        let tk = try #require(store.packages.first { AdminPassword.isSelfCask($0) })
        await store.startSession(.upgrade, packages: [tk, chrome], fromActivity: true)
        let s = try #require(store.upgrade)
        #expect(await waitUntil { runner.calls.contains { Self.isTankardArgs($0.args) } }, "Tankard's step is running")
        let names = base.runOrder(s)
        // Enqueued mid-run: every entry is refused; same session, same steps.
        await store.startSession(.upgrade, packages: [chrome], fromActivity: true)
        await store.requestUpgrade([chrome])
        await store.requestUpgradeFromMenuBar(nil, windowInFront: false)
        #expect(store.upgrade === s)
        #expect(base.runOrder(s) == names)
        hold.release()
        #expect(await waitUntil { s.isFinished })
        #expect(store.selfReplaced)
        // After Tankard replaced itself: refused until relaunch.
        await store.startSession(.upgrade, packages: [chrome], fromActivity: true)
        await store.requestUpgrade([chrome])
        #expect(store.upgrade === s)
        // Split out of #expect: CI's compiler can't type-check the chained closure in time.
        let argLists: [[String]] = runner.calls.map(\.args)
        let upgradeRuns: Int = argLists.filter { (args: [String]) -> Bool in args.first == "upgrade" }.count
        #expect(upgradeRuns == 2, "only the first run's two steps ever ran")
    }
}
