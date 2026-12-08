import Foundation
import Testing
@testable import TankardCore
@testable import TankardAppModel

/// 0.9.12: once Tankard replaced itself on disk during a run, every cask step
/// still queued is held (outcome tankardReplaced, relaunch offered), not only
/// the ones known to need the password. A cask's uninstall can run a sudo
/// brew doesn't announce; refused after brew moved the old app aside, the app
/// is left half-removed (Docker Desktop, 2026-12-08). Formulae continue.
@MainActor
struct V0912HoldCasksTests {
    let v097 = V097PasswordGroupTests()
    nonisolated static let own = V0912GroupPreconditionTests.own

    nonisolated static func isTankard(_ args: [String]) -> Bool { args.contains { $0.hasSuffix("tankard") } }

    func tankard() -> Package {
        var p = v097.cask("tankard", pkg: false)
        p.tap = "d4rkwyng/tap"
        p.fullName = "d4rkwyng/tap/tankard"
        return p
    }

    /// `ordered` runs in this order (Tankard's step releases `replaced`, as
    /// brew moving the new bundle in does). `helper`: Tankard's own password
    /// helper present or not. `group`: the members run as one password group.
    func run(_ ordered: [Package], helper: String? = own, group: [Package] = [], releaseOnTankard: Bool = true,
             state: @escaping @Sendable (Latch) -> SelfBundleIdentity.State = { $0.isOpen ? .replaced : .same },
             calls: V097PasswordGroupTests.Calls) async throws -> UpgradeSession {
        let replaced = Latch()
        var deps = Demo.dependencies(.arm64, pace: 0)
        deps.askpassHelper = helper
        deps.selfBundleReplaced = { state(replaced) }
        let store = AppStore(deps: deps, settings: testSettings())
        let client = try store.resolvedClient()
        let runner = FakeStreamRunner(log: CallLog()) { args, out in
            calls.add(args)
            if group.count >= 2, args == AdminPassword.groupArguments(group) {
                out(Data(V0912GroupPreconditionTests.ambiguous.utf8)); return 1
            }
            if releaseOnTankard, Self.isTankard(args) { replaced.release() }
            return 0
        }
        let plan = group.count >= 2
            ? PasswordGroupPlan(packageIDs: Set(group.map(\.id)),
                                command: QueuedCommand(executable: "/x/brew", arguments: AdminPassword.groupArguments(group),
                                                       environment: [:], display: "brew upgrade --cask " + group.map(\.name).joined(separator: " ")))
            : nil
        let s = UpgradeSession(packages: ordered, intelbrewMode: false, action: .upgrade, queue: CommandQueue(runner: runner),
                               makeCommand: { p in QueuedCommand(executable: "/x/brew", arguments: BrewCommands.arguments(.upgrade, for: p),
                                                                 environment: [:], display: "brew upgrade \(p.name)") },
                               logURL: nil,
                               precondition: store.foreignAskpassPrecondition(client, action: .upgrade, foreignAtStart: nil),
                               upgradeCheck: { _ in nil },
                               passwordGroup: plan, sudoReset: { calls.reset(); return true }, onFinish: { _ in })
        s.selfReplacedCheck = deps.selfBundleReplaced
        #expect(await waitUntil { s.isFinished })
        return s
    }

    /// An unflagged cask (nothing says it needs the password) queued after
    /// Tankard: held, brew never invoked for it.
    @Test func anUnflaggedCaskAfterTheSelfReplaceIsHeld() async throws {
        let calls = V097PasswordGroupTests.Calls()
        let plain = v097.cask("zz-plain", pkg: false)
        #expect(!AdminPassword.required(plain))
        let s = try await run([v097.formula("xz"), tankard(), plain], calls: calls)
        let brews = calls.brews
        let ranPlain = brews.contains { $0.contains("zz-plain") }
        #expect(!ranPlain, "brew never ran for it")
        #expect(brews.count == 2 && Self.isTankard(brews[1]))
        let item = try #require(s.items.first { $0.package.name == "zz-plain" })
        #expect(item.state == .failed(-1))
        #expect(s.sudoOutcome == .tankardReplaced && s.heldForRelaunch)
        #expect(s.waitingForRelaunchPackages.map(\.name) == ["zz-plain"])
    }

    /// The group's fallback is queued behind Tankard's step; with no helper
    /// of Tankard's own (nothing was asked through it) it is held as well.
    @Test func groupFallbackAfterTankardIsHeldWithoutOwnHelper() async throws {
        let calls = V097PasswordGroupTests.Calls()
        let group = [v097.cask("a"), v097.cask("b"), v097.cask("c")]
        let ordered = AdminPassword.runOrder([tankard(), v097.formula("xz")] + group)
        let s = try await run(ordered, helper: nil, group: group, calls: calls)
        #expect(s.group?.fallback.count == 3, "fell back")
        let memberIDs = group.map(\.id)
        let singles = ["a", "b", "c"]
        let ranMember = calls.brews.contains { (b: [String]) -> Bool in b.count == 3 && b[1] == "--cask" && singles.contains(b[2]) }
        #expect(!ranMember, "no member's brew ran after Tankard")
        let members = s.items.filter { memberIDs.contains($0.package.id) }
        #expect(members.allSatisfy { $0.state == .failed(-1) })
        #expect(s.sudoOutcome == .tankardReplaced && s.heldForRelaunch)
        #expect(s.waitingForRelaunchPackages.map(\.name) == ["a", "b", "c"])
    }

    /// Control: a formula after the self-replace runs.
    @Test func aFormulaAfterTheSelfReplaceStillRuns() async throws {
        let calls = V097PasswordGroupTests.Calls()
        let s = try await run([tankard(), v097.formula("xz")], calls: calls)
        #expect(calls.brews.contains { $0.contains("xz") })
        #expect(s.items.allSatisfy { $0.state == .done })
        #expect(!s.heldForRelaunch)
    }

    /// Control: no self-replace, the unflagged cask runs normally.
    @Test func withoutASelfReplaceAnUnflaggedCaskRuns() async throws {
        let calls = V097PasswordGroupTests.Calls()
        let s = try await run([v097.formula("xz"), v097.cask("zz-plain", pkg: false)], state: { _ in .same }, calls: calls)
        #expect(calls.brews.contains { $0.contains("zz-plain") })
        #expect(s.items.allSatisfy { $0.state == .done })
        #expect(s.sudoOutcome == nil && !s.heldForRelaunch)
    }

    /// Control: one unreadable look at Tankard's own bundle holds only steps
    /// known to need the password (0.9.11), not every cask: nothing shows it
    /// was replaced.
    @Test func anUnreadableBundleDoesNotHoldAnUnflaggedCask() async throws {
        let calls = V097PasswordGroupTests.Calls()
        let s = try await run([v097.cask("zz-plain", pkg: false)], state: { _ in .unreadable }, calls: calls)
        #expect(calls.brews.contains { $0.contains("zz-plain") })
        #expect(s.items.allSatisfy { $0.state == .done })
    }
}
