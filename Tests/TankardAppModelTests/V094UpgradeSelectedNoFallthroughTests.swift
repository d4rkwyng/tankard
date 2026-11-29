import Foundation
import Testing
import TankardCore
@testable import TankardAppModel

// 0.9.4 (QA hold, R2): "Upgrade N Selected" must never become an
// unconfirmed Upgrade All. The status bar's click acts on the button the
// bar showed (`upgradeBarButton`, read when the bar renders): a selected
// scope upgrades only the rows it named that are still upgradable, and
// nothing when none is left; it never widens the set. A refresh, an
// Auto-update or a scan landing between the render and the click is
// simulated by pinning rows (pinned rows are not upgrade targets).
// "Upgrade" with no upgradable row selected still means Upgrade All.

private let packageRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

@MainActor
struct V094UpgradeSelectedNoFallthroughTests {
    /// The Intelbrew demo, recording every queued brew command.
    func store() async throws -> (AppStore, EnvLog) {
        var deps = Demo.dependencies(.intelbrew, pace: 0)
        let envs = EnvLog()
        deps.streamRunner = RecordingRunner(inner: deps.streamRunner, log: envs)
        let s = AppStore(deps: deps, settings: testSettings())
        await s.start()
        #expect(s.upgradable.count >= 4, "the demo needs several upgrades")
        return (s, envs)
    }

    func cmdClick(_ s: AppStore, _ ps: [Package]) {
        var ids: Set<Package.ID> = []
        for p in ps {
            ids.insert(p.id)
            s.selectRows(ids)
        }
    }

    /// brew's list changing under the bar: `ps` pinned (or unpinned).
    func setPinned(_ s: AppStore, _ ps: [Package], _ pinned: Bool) throws {
        for p in ps {
            let i = try #require(s.report?.packages.firstIndex { $0.id == p.id })
            s.report?.packages[i].pinned = pinned
        }
    }

    /// What the click queued: the plan's rows, or the run's packages.
    func queued(_ s: AppStore) -> Set<Package.ID>? {
        (s.upgradePlan.map { $0.rows.map(\.package.id) } ?? s.upgrade?.packages.map(\.id)).map(Set.init)
    }

    /// Nothing started and nothing asked: no plan, no sheet, no run, and
    /// the runner was never called.
    func expectNothingStarted(_ s: AppStore, _ envs: EnvLog) async {
        for _ in 0..<20 { await Task.yield() }
        #expect(s.upgradePlan == nil)
        #expect(!s.showUpgradeSheet)
        #expect(s.upgrade == nil)
        #expect(!s.isUpgrading)
        #expect(envs.calls.isEmpty)
    }

    // MARK: the status bar

    @Test func upgradeTwoSelectedThatStopBeingUpgradableStartsNothing() async throws {
        let (s, envs) = try await store()
        let ups = Array(s.upgradable.prefix(2))
        cmdClick(s, ups)
        // The bar renders.
        let shown = s.upgradeBarButton
        #expect(shown.scope == .selected)
        #expect(shown.title == "Upgrade 2 Selected")
        // A refresh lands before the click: neither row is a target now.
        try setPinned(s, ups, true)
        #expect(s.selectedUpgradeTargets.isEmpty)
        #expect(s.upgradable.count >= 2, "an Upgrade All would have something to run")
        // The click.
        s.upgradeFromBar()
        await expectNothingStarted(s, envs)
    }

    /// The harm QA saw: when nothing left needs the plan (no compile, no
    /// password, no open app), an Upgrade All would start at once, with no
    /// confirmation.
    @Test func upgradeSelectedNeverStartsAnUnconfirmedUpgradeAll() async throws {
        let (s, envs) = try await store()
        let quiet = s.upgradable.filter {
            var plan = UpgradePlan(packages: [$0], classifier: s.deps.classifier)
            plan.runningApps = s.runningCaskApps([$0])
            return !plan.needsConfirmation
        }
        #expect(quiet.count >= 3, "the demo needs upgrades that start without a plan")
        // Only quiet upgrades are left, so Upgrade All needs no plan.
        try setPinned(s, s.upgradable.filter { p in !quiet.contains { $0.id == p.id } }, true)
        let ups = Array(quiet.prefix(2))
        cmdClick(s, ups)
        #expect(s.upgradeBarButton.title == "Upgrade 2 Selected")
        try setPinned(s, ups, true)
        #expect(!s.upgradable.isEmpty, "an Upgrade All would have something to run")
        s.upgradeFromBar()
        await expectNothingStarted(s, envs)
    }

    @Test func upgradeOneSelectedThatStopsBeingUpgradableStartsNothing() async throws {
        let (s, envs) = try await store()
        let up = try #require(s.upgradable.first)
        cmdClick(s, [up])
        #expect(s.upgradeBarButton.title == "Upgrade 1 Selected")
        try setPinned(s, [up], true)
        #expect(s.selectedUpgradeTargets.isEmpty)
        s.upgradeFromBar()
        await expectNothingStarted(s, envs)
    }

    @Test func upgradeSelectedWithSomeStillUpgradableQueuesOnlyThose() async throws {
        let (s, _) = try await store()
        let ups = Array(s.upgradable.prefix(3))
        cmdClick(s, ups)
        #expect(s.upgradeBarButton.title == "Upgrade 3 Selected")
        try setPinned(s, [ups[0]], true)
        s.upgradeFromBar()
        #expect(queued(s) == Set([ups[1].id, ups[2].id]))
    }

    @Test func upgradeSelectedNeverWidensToARowThatBecameUpgradable() async throws {
        let (s, _) = try await store()
        let ups = Array(s.upgradable.prefix(2))
        // One selected row is pinned (not a target) when the bar renders.
        try setPinned(s, [ups[1]], true)
        cmdClick(s, ups)
        #expect(s.upgradeBarButton.title == "Upgrade 1 Selected")
        // It is unpinned before the click: the click still upgrades one.
        try setPinned(s, [ups[1]], false)
        #expect(s.selectedUpgradeTargets.count == 2)
        s.upgradeFromBar()
        #expect(queued(s) == Set([ups[0].id]))
    }

    // MARK: Homebrew ▸ Upgrade (⌘U) and the context menu

    /// ⌘U acts on the targets its title named when the menu rendered,
    /// not on the selection re-read at the click.
    @Test func theUpgradeMenuCommandUpgradesTheTargetsItsTitleNamed() throws {
        let src = try String(contentsOf: packageRoot.appendingPathComponent("Sources/TankardApp/TankardApp.swift"), encoding: .utf8)
        let title = "Button(UpgradeMenu.selectedTitle(store.selectedUpgradeTargets))"
        let begin = try #require(src.range(of: title))
        let end = try #require(src.range(of: ".keyboardShortcut(\"u\", modifiers: .command)", range: begin.upperBound..<src.endIndex))
        let action = src[begin.upperBound..<end.lowerBound]
        #expect(!action.contains("store.selectedUpgradeTargets"), "the click must not re-read the selection")
        #expect(action.contains("store.requestUpgrade(shown)"))
        #expect(!action.contains("requestUpgrade()"))
        #expect(!action.contains("requestUpgrade(nil)"))
        let before = src[src.startIndex..<begin.lowerBound]
        #expect(before.hasSuffix("let shown = store.selectedUpgradeTargets\n        "))
    }

    /// What ⌘U and the context menu run with the targets they showed: only
    /// those still upgradable, nothing when none is left.
    @Test func shownTargetsThatStopBeingUpgradableStartNothing() async throws {
        let (s, envs) = try await store()
        let ups = Array(s.upgradable.prefix(2))
        cmdClick(s, ups)
        let shown = s.selectedUpgradeTargets
        try setPinned(s, ups, true)
        s.requestUpgrade(shown)
        await expectNothingStarted(s, envs)
    }

    @Test func shownTargetsPartlyStillUpgradableQueueOnlyThose() async throws {
        let (s, _) = try await store()
        let ups = Array(s.upgradable.prefix(3))
        try setPinned(s, [ups[2]], true)
        cmdClick(s, ups)
        let shown = s.selectedUpgradeTargets
        #expect(shown.count == 2)
        try setPinned(s, [ups[0]], true)
        try setPinned(s, [ups[2]], false)
        s.requestUpgrade(shown)
        #expect(queued(s) == Set([ups[1].id]))
    }

    // MARK: controls

    @Test func noSelectionStillUpgradesEverything() async throws {
        let (s, _) = try await store()
        #expect(s.upgradeBarButton.scope == .all)
        s.upgradeFromBar()
        #expect(queued(s) == Set(s.upgradable.map(\.id)))
    }

    @Test func aSelectionWithoutUpgradesStillShowsAndRunsUpgradeAll() async throws {
        let (s, _) = try await store()
        let ups = Array(s.upgradable.prefix(2))
        try setPinned(s, [ups[0]], true)
        cmdClick(s, [ups[0]])
        #expect(s.upgradeBarButton.scope == .all)
        #expect(s.upgradeBarButton.title == "Upgrade")
        s.upgradeFromBar()
        #expect(queued(s) == Set(s.upgradable.map(\.id)))
        #expect(queued(s)?.contains(ups[0].id) == false)
    }

    @Test func aValidSelectionStillUpgradesOnlyThose() async throws {
        let (s, _) = try await store()
        let ups = Array(s.upgradable.prefix(2))
        cmdClick(s, ups)
        #expect(s.upgradeBarButton.title == "Upgrade 2 Selected")
        s.upgradeFromBar()
        #expect(queued(s) == Set(ups.map(\.id)))
    }
}
