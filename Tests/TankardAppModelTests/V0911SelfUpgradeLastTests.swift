import AskpassSupport
import Foundation
import Testing
import TankardCore
@testable import TankardAppModel

/// 0.9.11 (owner, 2026-12-05): Upgrade All upgraded the tankard cask, then
/// tailscale-app's sudo was refused by the password helper (the running
/// Tankard no longer matched its replaced bundle: errSecCSStaticCodeChanged)
/// and the sheet said the dialog "was cancelled". Tankard's own cask now
/// runs last in every batch, a refusal is never reported as a cancel, and a
/// password step after Tankard was replaced on disk is held with a relaunch.
@MainActor
struct V0911SelfUpgradeLastTests {
    func cask(_ name: String, password: Bool = false, dependsOn: [String] = []) -> Package {
        var p = pkg(name, kind: .cask, apps: [], quit: [])
        p.installsPkg = password
        p.caskDependencies = dependsOn
        return p
    }

    func tankard(password: Bool = false) -> Package {
        var p = AppStore.demoTankardCask(bundlePath: "/Applications/Tankard.app", version: "0.9.9")
        p.currentVersion = "0.9.10"
        p.upgradeAvailable = true
        p.status = .cask
        p.installsPkg = password
        return p
    }

    // MARK: the order (pure)

    @Test func tankardRunsLastEvenWhenItWouldSortFirst() {
        // Alphabetically before every other cask, first in the list, and
        // ahead of the password casks that passwordStepsLast moves to the end.
        let list = [tankard(), pkg("a-formula"), cask("tailscale-app", password: true), cask("zoom"), cask("word", password: true)]
        #expect(AdminPassword.runOrder(list).map(\.name) == ["a-formula", "zoom", "tailscale-app", "word", "tankard"])
        // The owner's batch: 1 bottle + casks, tailscale-app the one with sudo.
        let owner = [pkg("xz"), cask("iterm2"), cask("tailscale-app", password: true), tankard(), cask("visual-studio-code")]
        #expect(AdminPassword.runOrder(owner).last?.name == "tankard")
        #expect(AdminPassword.runOrder(owner).map(\.name) == ["xz", "iterm2", "visual-studio-code", "tailscale-app", "tankard"])
        // Even if the tankard cask itself needed the password (it doesn't
        // today), it stays after the other password casks.
        let both = [tankard(password: true), cask("tailscale-app", password: true)]
        #expect(AdminPassword.runOrder(both).map(\.name) == ["tailscale-app", "tankard"])
        // A tankard cask from another tap counts too (the token is the rule).
        var other = tankard()
        other.tap = "someone/tap"
        other.fullName = "someone/tap/tankard"
        #expect(AdminPassword.runOrder([other, cask("b")]).map(\.name) == ["b", "tankard"])
        // A formula named tankard is not Tankard.app.
        #expect(AdminPassword.runOrder([pkg("tankard"), cask("b")]).map(\.name) == ["tankard", "b"])
    }

    @Test func withoutTankardTheOrderIsPasswordStepsLast() {
        let list = [pkg("a"), cask("word", password: true), cask("chrome"), cask("plugin", dependsOn: ["word"])]
        #expect(AdminPassword.runOrder(list) == AdminPassword.passwordStepsLast(list))
        #expect(AdminPassword.runOrder([]).isEmpty)
    }

    @Test func thePasswordGroupNeverHoldsTankard() {
        let ordered = AdminPassword.runOrder([tankard(password: true), cask("a", password: true), cask("b", password: true)])
        #expect(AdminPassword.passwordGroup(ordered).map(\.name) == ["a", "b"])
        #expect(AdminPassword.passwordGroup([tankard(password: true), cask("a", password: true)]).isEmpty)
    }

    // MARK: the order (store: Upgrade All, multi-select, Retry Failed)

    func store(runner: StreamingCommandRunning? = nil, replaced: (@Sendable () -> SelfBundleIdentity.State)? = nil,
               relaunch: (@MainActor @Sendable () -> Bool)? = nil, focus: AskpassFocus? = nil,
               relaunchVerdict: (@Sendable () -> RelaunchTrust.Verdict)? = nil) async throws -> AppStore {
        var deps = Demo.dependencies(.arm64, pace: 0)
        deps.appManagementGate = false
        deps.askpassHelper = AdminPasswordTests.helper
        deps.selfBundleReplaced = replaced
        deps.relaunch = relaunch
        deps.relaunchVerdict = relaunchVerdict
        if let focus { deps.askpassFocus = focus }
        if let runner { deps.streamRunner = runner }
        let settings = testSettings()
        settings.appManagementExplained = true
        InsightSettings(defaults: settings.defaults).includeSelfUpdatingApps = true
        let store = AppStore(deps: deps, settings: settings)
        await store.start()
        try seed(store)
        return store
    }

    /// Tankard's cask first in the list (sorts first, as "tankard" did
    /// ahead of "tailscale-app" once the password casks moved last), and
    /// google-chrome as the cask that needs the password. Again after a
    /// run (a re-read of the demo list drops both).
    func seed(_ store: AppStore) throws {
        var r = try #require(store.report)
        r.packages.removeAll { $0.id == tankard().id }
        r.packages.insert(tankard(), at: 0)
        store.report = r
        store.demoRequirePassword("google-chrome")
    }

    func runOrder(_ s: UpgradeSession) -> [String] { s.items.map(\.package.name) }

    @Test func upgradeAllRunsTankardLast() async throws {
        let store = try await store()
        let all = store.upgradable
        #expect(all.first?.name == "tankard")
        await store.requestUpgrade()
        let plan = try #require(store.upgradePlan)
        // The plan lists the run's order: the password cask, then Tankard.
        #expect(plan.rows.map(\.package.name).suffix(2) == ["google-chrome", "tankard"])
        await store.confirmUpgradePlan()
        let s = try #require(store.upgrade)
        #expect(runOrder(s).suffix(2) == ["google-chrome", "tankard"])
        #expect(Set(s.items.map(\.package.id)) == Set(all.map(\.id)))
        await #expect(waitUntil { s.isFinished })
    }

    @Test func multiSelectRunsTankardLast() async throws {
        let store = try await store()
        let chrome = try #require(store.packages.first { $0.name == "google-chrome" })
        let formula = try #require(store.upgradable.first { $0.kind == .formula })
        await store.requestUpgrade([tankard(), formula, chrome])
        let plan = try #require(store.upgradePlan)
        #expect(plan.rows.map(\.package.name) == [formula.name, "google-chrome", "tankard"])
        await store.confirmUpgradePlan()
        let s = try #require(store.upgrade)
        #expect(runOrder(s) == [formula.name, "google-chrome", "tankard"])
        await #expect(waitUntil { s.isFinished })
    }

    @Test func retryFailedRunsTankardLast() async throws {
        // Every upgrade fails the first time (not a sudo failure).
        let failing = Latch()
        let runner = FakeStreamRunner(log: CallLog()) { args, out in
            guard args.first == "upgrade" else { return 0 }
            if failing.isOpen { return 0 }
            out(Data("Error: Download failed: connection reset\n".utf8))
            return 1
        }
        let store = try await store(runner: runner)
        let chrome = try #require(store.packages.first { $0.name == "google-chrome" })
        let formula = try #require(store.upgradable.first { $0.kind == .formula })
        await store.requestUpgrade([tankard(), chrome, formula])
        await store.confirmUpgradePlan()
        let first = try #require(store.upgrade)
        await #expect(waitUntil { first.isFinished })
        #expect(first.retryableItems.count == 3)
        await #expect(waitUntil { !store.isRefreshing })
        try seed(store)
        failing.release()
        await store.retryInSheet()
        let plan = try #require(store.upgradePlan)
        #expect(plan.rows.map(\.package.name) == [formula.name, "google-chrome", "tankard"])
        await store.confirmUpgradePlan()
        let s = try #require(store.upgrade)
        #expect(s !== first)
        #expect(runOrder(s) == [formula.name, "google-chrome", "tankard"])
        await #expect(waitUntil { s.isFinished })
    }

    // MARK: a refusal is not a cancel

    nonisolated static let refusedLines = [
        "==> Running installer for tailscale-app with `sudo` (which may request your password)...",
        "tankard-askpass: refused: Tankard process is not signed by team V868MD2SHX. Only Tankard's own brew commands can use this dialog.",
        "sudo: no password was provided",
        "sudo: a password is required",
    ]

    /// 0.9.11 (hardening): the refusal comes from the helper's mark; the
    /// same words in brew's output are not trusted (a cask can print them).
    @Test func helperRefusalsAreClassifiedFromTheMarkBeforeCancel() {
        #expect(SudoOutcome.classify(Self.refusedLines, helperRefused: true) == .helperRefused)
        #expect(SudoOutcome.classify(Self.refusedLines) == .cancelled)
        let replaced = AskpassGate.refusal("Tankard process is not signed by team V868MD2SHX", tankardCodeChanged: true)
        #expect(SudoOutcome.classify(["tankard-askpass: " + replaced, "sudo: no password was provided"]) == .cancelled)
        // A real cancel is still a cancel.
        #expect(SudoOutcome.classify(["sudo: no password was provided", "sudo: a password is required"]) == .cancelled)
        #expect(SudoOutcome.helperRefused.message != SudoOutcome.cancelled.message)
        #expect(SudoOutcome.tankardReplaced.message == AdminPassword.selfReplacedMessage)
        #expect(!SudoOutcome.tankardReplaced.message.lowercased().contains("cancel"))
        #expect(!SudoOutcome.helperRefused.message.lowercased().contains("cancel"))
        #expect(SudoOutcome.tankardReplaced.message(lockCancelled: true) == AdminPassword.selfReplacedMessage)
    }

    /// The gate's decision is unchanged; only the refusal's words differ.
    @Test func theGateStillRefusesAReplacedTankard() {
        let helper = "/Applications/Tankard.app/Contents/Helpers/TankardPassword.app/Contents/MacOS/tankard-askpass"
        let tankardPath = "/Applications/Tankard.app/Contents/MacOS/Tankard"
        // The running Tankard's signature didn't check out: no Team ID.
        let d = AskpassGate.decide(parentPath: AskpassGate.sudoPath, ancestorPaths: ["/opt/homebrew/bin/brew", tankardPath],
                                   helperPath: helper, helperTeam: "V868MD2SHX", tankardTeam: nil, ticketMatched: true)
        guard case .deny(let why) = d else { Issue.record("allowed a Tankard whose signature failed"); return }
        #expect(why == "Tankard process is not signed by team V868MD2SHX")
        let replaced = AskpassGate.refusal(why, tankardCodeChanged: true)
        #expect(replaced.hasPrefix("refused: ") && replaced.contains(AskpassGate.replacedMarker))
        #expect(AskpassGate.refusal(why, tankardCodeChanged: false)
                == "refused: Tankard process is not signed by team V868MD2SHX. Only Tankard's own brew commands can use this dialog.")
        // Another reason never borrows the "replaced" words.
        let other = AskpassGate.refusal("parent is not /usr/bin/sudo (/bin/sh)", tankardCodeChanged: true)
        #expect(!other.contains(AskpassGate.replacedMarker))
        #expect(AskpassGate.isCodeChanged(-67034) && AskpassGate.isCodeChanged(-67049))
        #expect(!AskpassGate.isCodeChanged(0) && !AskpassGate.isCodeChanged(-67062) && !AskpassGate.isCodeChanged(-67065))
    }

    /// The password dialog's marks as the ticket's closure records them
    /// when brew exits (AskpassTicket.issue): a test's own log.
    nonisolated static func focus(_ log: AskpassCancelLog) -> AskpassFocus {
        AskpassFocus(find: { nil }, yield: { _ in }, cancelCount: { log.count }, cancelReason: { log.reason(since: $0) })
    }

    enum Mark: Sendable { case none, cancel, refused }

    /// One upgrade step of `pick` whose brew prints `lines`, exits `code`,
    /// and leaves `mark` behind (recorded as its brew exits).
    func runStep(_ lines: [String], code: Int32 = 1, mark: Mark, replaced: (@Sendable () -> SelfBundleIdentity.State)? = { .same },
                 pick: (AppStore) -> Package?) async throws -> (AppStore, UpgradeSession) {
        let log = AskpassCancelLog()
        let runner = FakeStreamRunner(log: CallLog()) { args, out in
            guard args.first == "upgrade" else { return 0 }
            out(Data((lines.joined(separator: "\n") + "\n").utf8))
            switch mark {
            case .none: break
            case .cancel: log.record()
            case .refused: log.record(reason: .helperRefused)
            }
            return code
        }
        let store = try await store(runner: runner, replaced: replaced, focus: Self.focus(log))
        let picked = pick(store)
        let p = try #require(picked)
        await store.startSession(.upgrade, packages: [p])
        let s = try #require(store.upgrade)
        await #expect(waitUntil { s.isFinished })
        return (store, s)
    }

    func chrome(_ store: AppStore) -> Package? { store.packages.first { $0.name == "google-chrome" } }

    @Test func theOwnersSheetNoLongerSaysCancelled() async throws {
        let (_, session) = try await runStep(Self.refusedLines, mark: .refused, pick: chrome)
        #expect(session.sudoOutcome == .helperRefused)
        #expect(!session.passwordCancelledOnly)
        #expect(session.title != "Upgrade cancelled")
    }

    // MARK: held after Tankard was replaced on disk

    @Test func aPasswordStepAfterTheBundleWasReplacedIsHeldWithRelaunch() async throws {
        let replaced = Latch()
        let calls = CallLog()
        let relaunches = CallLog()
        let runner = FakeStreamRunner(log: calls) { _, _ in 0 }
        let store = try await store(runner: runner, replaced: { replaced.isOpen ? .replaced : .same },
                                    relaunch: { relaunches.add(["relaunch"]); return true })
        let chrome = try #require(store.packages.first { $0.name == "google-chrome" })
        let formula = try #require(store.upgradable.first { $0.kind == .formula })
        // Replaced on disk before the run (brew in Terminal upgraded it).
        replaced.release()
        await store.startSession(.upgrade, packages: [chrome, formula])
        let s = try #require(store.upgrade)
        await #expect(waitUntil { s.isFinished })
        let chromeItem = try #require(s.items.first { $0.package.name == "google-chrome" })
        #expect(chromeItem.state == .failed(-1))
        #expect(s.items.first { $0.package.name == formula.name }?.state == .done)
        // brew never ran for it: held, not attempted.
        #expect(!calls.calls.contains { $0.first == "upgrade" && $0.contains { $0.hasSuffix("google-chrome") } })
        #expect(s.heldForRelaunch && s.sudoOutcome == .tankardReplaced)
        #expect(s.sudoCommand == chromeItem.command.display)
        #expect(!s.passwordCancelledOnly)
        // The finished sheet offers Relaunch Tankard.
        #expect(store.selfReplaced && store.offerRelaunch)
        store.relaunchAfterSelfUpgrade()
        #expect(relaunches.calls.count == 1)
    }

    @Test func notReplacedRunsThePasswordStep() async throws {
        let calls = CallLog()
        let store = try await store(runner: FakeStreamRunner(log: calls) { _, _ in 0 }, replaced: { .same })
        let chrome = try #require(store.packages.first { $0.name == "google-chrome" })
        await store.startSession(.upgrade, packages: [chrome])
        let s = try #require(store.upgrade)
        await #expect(waitUntil { s.isFinished })
        #expect(s.items.first?.state == .done && !s.heldForRelaunch && s.sudoOutcome == nil)
        #expect(!store.selfReplaced)
    }

    /// 0.9.12: a cask step that isn't known to need the password is held too
    /// once Tankard was replaced (its uninstall may run an unannounced sudo,
    /// and a refusal after brew moved the old app aside leaves it
    /// half-removed): it doesn't run, the sheet says Tankard was replaced.
    @Test func aRefusalAfterReplacementSaysReplaced() async throws {
        let (store, s) = try await runStep(Self.refusedLines, mark: .refused, replaced: { .replaced }) { store in
            store.packages.first { $0.kind == .cask && $0.upgradeAvailable && !AdminPassword.required($0) && $0.name != "tankard" }
        }
        #expect(s.sudoOutcome == .tankardReplaced && s.heldForRelaunch)
        #expect(s.waitingForRelaunchPackages.map(\.id) == s.items.map(\.package.id))
        #expect(store.selfReplaced && store.offerRelaunch)
    }

    /// The owner's run with the fix: Tankard last, so the sudo cask runs
    /// while the disk still matches, and Relaunch is offered at the end.
    @Test func theOwnersBatchAsksBeforeTankardReplacesItself() async throws {
        let replaced = Latch()
        let order = CallLog()
        let runner = FakeStreamRunner(log: CallLog()) { args, _ in
            guard args.first == "upgrade" else { return 0 }
            order.add(args)
            // brew moves the new Tankard.app in as the tankard cask finishes.
            if args.contains(where: { $0.hasSuffix("/tankard") }) { replaced.release() }
            return 0
        }
        let store = try await store(runner: runner, replaced: { replaced.isOpen ? .replaced : .same })
        await store.requestUpgrade()
        await store.confirmUpgradePlan()
        let s = try #require(store.upgrade)
        await #expect(waitUntil { s.isFinished })
        #expect(s.items.allSatisfy { $0.state == .done })
        #expect(!s.heldForRelaunch && s.sudoOutcome == nil)
        #expect(order.calls.last?.contains { $0.hasSuffix("/tankard") } == true)
        #expect(order.calls.dropLast().allSatisfy { !$0.contains { $0.hasSuffix("/tankard") } })
        #expect(store.selfReplaced && store.offerRelaunch)
    }

    // MARK: SelfBundleIdentity

    @Test func bundleIdentityNoticesAReplacedBundle() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("selfid-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        func make(_ url: URL, version: String) throws {
            let macos = url.appendingPathComponent("Contents/MacOS")
            try FileManager.default.createDirectory(at: macos, withIntermediateDirectories: true)
            try Data("exe".utf8).write(to: macos.appendingPathComponent("Tankard"))
            let plist: [String: Any] = ["CFBundleExecutable": "Tankard", "CFBundleVersion": version, "CFBundleShortVersionString": version]
            try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
                .write(to: url.appendingPathComponent("Contents/Info.plist"))
        }
        let app = root.appendingPathComponent("Tankard.app")
        try make(app, version: "0.9.9")
        let launch = try #require(SelfBundleIdentity.read(bundleURL: app, executableName: "Tankard"))
        #expect(SelfBundleIdentity.state(launch: launch, now: SelfBundleIdentity.read(bundleURL: app, executableName: "Tankard")) == .same)
        // brew's upgrade: the old bundle copied aside and removed, the new one moved in.
        // 0.9.11 (hardening): gone is no evidence of a replacement: unreadable.
        try FileManager.default.removeItem(at: app)
        #expect(SelfBundleIdentity.state(launch: launch, now: SelfBundleIdentity.read(bundleURL: app, executableName: "Tankard")) == .unreadable)
        let staged = root.appendingPathComponent("staged.app")
        try make(staged, version: "0.9.9") // same version: still a new file
        try FileManager.default.moveItem(at: staged, to: app)
        #expect(SelfBundleIdentity.state(launch: launch, now: SelfBundleIdentity.read(bundleURL: app, executableName: "Tankard")) == .replaced)
        // A version change alone counts too.
        var bumped = launch
        bumped.bundleVersion = "0.9.10"
        #expect(SelfBundleIdentity.state(launch: launch, now: bumped) == .replaced)
        // Outside an .app bundle: no check.
        #expect(SelfBundleIdentity.liveCheck(bundle: Bundle(for: BundleToken.self)) == nil)
    }
}

private final class BundleToken {}
