import Foundation
import Testing
import TankardCore
@testable import TankardAppModel

// 0.9.4 (QA hold, R2): "Upgrade N Selected" must never become an
// unconfirmed Upgrade All. The status bar hands its click the button it
// rendered (`await store.upgradeFromBar(button)`, the value its label, help and
// VoiceOver name came from): a selected scope upgrades only the rows it
// named that are still upgradable, and nothing when none is left; it
// never widens the set, whatever the bar or the selection became since.
// A refresh, an Auto-update or a scan landing between the render and the
// click is simulated by pinning rows (pinned rows are not upgrade
// targets). "Upgrade" with no upgradable row selected means Upgrade All.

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

    /// The upgrades that start without a plan (no compile, no password,
    /// no open app).
    func quietUpgrades(_ s: AppStore) -> [Package] {
        s.upgradable.filter {
            var plan = UpgradePlan(packages: [$0], classifier: s.deps.classifier)
            plan.runningApps = s.runningCaskApps([$0])
            return !plan.needsConfirmation
        }
    }

    // MARK: the status bar (the click gets the button the bar rendered)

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
        await s.upgradeFromBar(shown)
        await expectNothingStarted(s, envs)
    }

    /// The harm QA saw: when nothing left needs the plan (no compile, no
    /// password, no open app), an Upgrade All would start at once, with no
    /// confirmation.
    @Test func upgradeSelectedNeverStartsAnUnconfirmedUpgradeAll() async throws {
        let (s, envs) = try await store()
        let quiet = quietUpgrades(s)
        #expect(quiet.count >= 3, "the demo needs upgrades that start without a plan")
        // Only quiet upgrades are left, so Upgrade All needs no plan.
        try setPinned(s, s.upgradable.filter { p in !quiet.contains { $0.id == p.id } }, true)
        let ups = Array(quiet.prefix(2))
        cmdClick(s, ups)
        let shown = s.upgradeBarButton
        #expect(shown.title == "Upgrade 2 Selected")
        try setPinned(s, ups, true)
        #expect(!s.upgradable.isEmpty, "an Upgrade All would have something to run")
        await s.upgradeFromBar(shown)
        await expectNothingStarted(s, envs)
    }

    @Test func upgradeOneSelectedThatStopsBeingUpgradableStartsNothing() async throws {
        let (s, envs) = try await store()
        let up = try #require(s.upgradable.first)
        cmdClick(s, [up])
        let shown = s.upgradeBarButton
        #expect(shown.title == "Upgrade 1 Selected")
        try setPinned(s, [up], true)
        #expect(s.selectedUpgradeTargets.isEmpty)
        await s.upgradeFromBar(shown)
        await expectNothingStarted(s, envs)
    }

    @Test func upgradeSelectedWithSomeStillUpgradableQueuesOnlyThose() async throws {
        let (s, _) = try await store()
        let ups = Array(s.upgradable.prefix(3))
        cmdClick(s, ups)
        let shown = s.upgradeBarButton
        #expect(shown.title == "Upgrade 3 Selected")
        try setPinned(s, [ups[0]], true)
        await s.upgradeFromBar(shown)
        #expect(queued(s) == Set([ups[1].id, ups[2].id]))
    }

    @Test func upgradeSelectedNeverWidensToARowThatBecameUpgradable() async throws {
        let (s, _) = try await store()
        let ups = Array(s.upgradable.prefix(2))
        // One selected row is pinned (not a target) when the bar renders.
        try setPinned(s, [ups[1]], true)
        cmdClick(s, ups)
        let shown = s.upgradeBarButton
        #expect(shown.title == "Upgrade 1 Selected")
        // It is unpinned before the click: the click still upgrades one.
        try setPinned(s, [ups[1]], false)
        #expect(s.selectedUpgradeTargets.count == 2)
        await s.upgradeFromBar(shown)
        #expect(queued(s) == Set([ups[0].id]))
    }

    // MARK: a stale button (review round 1: the click is the rendered
    // button's, not the store's memory of some later or earlier render)

    /// The bar rendered "Upgrade 2 Selected"; its rows stop being
    /// upgradable and the selection is cleared; the bar's body is
    /// evaluated again ("Upgrade"), but the click that arrives is the old
    /// button's. Nothing starts and no plan opens, even though only
    /// upgrades that need no plan are left (an Upgrade All would start
    /// at once).
    @Test func aStaleSelectedButtonWhoseRowsAreGoneStartsNothing() async throws {
        let (s, envs) = try await store()
        let quiet = quietUpgrades(s)
        #expect(quiet.count >= 3, "the demo needs upgrades that start without a plan")
        try setPinned(s, s.upgradable.filter { p in !quiet.contains { $0.id == p.id } }, true)
        let ups = Array(quiet.prefix(2))
        cmdClick(s, ups)
        let stale = s.upgradeBarButton
        #expect(stale.title == "Upgrade 2 Selected")
        // The refresh lands, the selection goes, the bar renders again.
        try setPinned(s, ups, true)
        s.selectRows([])
        let later = s.upgradeBarButton
        #expect(later.scope == .all)
        #expect(!later.isUpToDate, "an Upgrade All would have something to run")
        // The old button's click.
        await s.upgradeFromBar(stale)
        await expectNothingStarted(s, envs)
    }

    /// The same stale "Upgrade 2 Selected" click when its rows are still
    /// upgradable (only the selection changed): exactly those rows, through
    /// the plan when one of them needs it. Never everything.
    @Test func aStaleSelectedButtonUpgradesExactlyItsRowsThroughThePlan() async throws {
        let (s, envs) = try await store()
        let quiet = quietUpgrades(s)
        let loud = try #require(s.upgradable.first { p in !quiet.contains { $0.id == p.id } },
                                "the demo needs an upgrade that asks first")
        let ups = [loud, try #require(quiet.first)]
        #expect(s.upgradable.count > ups.count)
        cmdClick(s, ups)
        let stale = s.upgradeBarButton
        #expect(stale.title == "Upgrade 2 Selected")
        s.selectRows([])
        #expect(s.upgradeBarButton.scope == .all)
        await s.upgradeFromBar(stale)
        let plan = try #require(s.upgradePlan)
        #expect(Set(plan.rows.map(\.package.id)) == Set(ups.map(\.id)))
        #expect(s.showUpgradeSheet)
        #expect(s.upgrade == nil)
        #expect(envs.calls.isEmpty)
    }

    /// A lone stale "Upgrade 1 Selected" whose row is still upgradable
    /// upgrades that row and no other.
    @Test func aLoneStaleSelectedButtonUpgradesOnlyItsRow() async throws {
        let (s, _) = try await store()
        let ups = Array(s.upgradable.prefix(2))
        cmdClick(s, [ups[0]])
        let stale = s.upgradeBarButton
        #expect(stale.title == "Upgrade 1 Selected")
        // Another row is selected instead, and the bar renders for it.
        s.selectRows([ups[1].id])
        #expect(s.upgradeBarButton.title == "Upgrade 1 Selected")
        await s.upgradeFromBar(stale)
        #expect(queued(s) == Set([ups[0].id]))
    }

    /// The other way round: the bar rendered "Upgrade" (nothing selected),
    /// rows are selected afterwards, and the old button's click arrives.
    /// Its label said Upgrade, so it is an Upgrade All, through the plan
    /// the demo's full upgrade needs: not silently narrowed to the new
    /// selection, and not started without that plan.
    @Test func aStaleUpgradeAllButtonIsAnUpgradeAllThroughThePlan() async throws {
        let (s, envs) = try await store()
        let stale = s.upgradeBarButton
        #expect(stale.scope == .all)
        #expect(stale.title == "Upgrade")
        let ups = Array(s.upgradable.prefix(2))
        #expect(s.upgradable.count > ups.count)
        cmdClick(s, ups)
        #expect(s.upgradeBarButton.title == "Upgrade 2 Selected")
        await s.upgradeFromBar(stale)
        let plan = try #require(s.upgradePlan)
        #expect(Set(plan.rows.map(\.package.id)) == Set(s.upgradable.map(\.id)))
        #expect(s.showUpgradeSheet)
        #expect(s.upgrade == nil)
        #expect(envs.calls.isEmpty)
    }

    /// `upgradeFromBar()` with no button (tests, no view): the button and
    /// the action are computed at the same instant, so an earlier read of
    /// `upgradeBarButton` changes nothing. Here: read with no selection,
    /// then select; the call upgrades the selection, not everything.
    @Test func readingTheBarButtonLeavesNoStateBehind() async throws {
        let (s, _) = try await store()
        #expect(s.upgradeBarButton.scope == .all)
        let ups = Array(s.upgradable.prefix(2))
        #expect(s.upgradable.count > ups.count)
        cmdClick(s, ups)
        await s.upgradeFromBar()
        #expect(queued(s) == Set(ups.map(\.id)))
    }

    /// The store keeps no "last rendered button": the bar passes its own.
    @Test func theBarPassesTheButtonItRenderedAndTheStoreKeepsNone() throws {
        let bar = try String(contentsOf: packageRoot.appendingPathComponent("Sources/TankardApp/StatusBar.swift"), encoding: .utf8)
        #expect(bar.contains("let button = store.upgradeBarButton"))
        #expect(bar.contains("await store.upgradeFromBar(button)"))
        #expect(!bar.contains("await store.upgradeFromBar()"))
        for file in ["AppStore.swift", "MultiSelect.swift"] {
            let src = try String(contentsOf: packageRoot.appendingPathComponent("Sources/TankardAppModel/\(file)"), encoding: .utf8)
            #expect(!src.contains("upgradeBarShown"), "\(file): no recorded button")
        }
    }

    // MARK: Homebrew ▸ Upgrade (⌘U) and the context menu

    /// ⌘U acts on the targets its title named when the menu rendered,
    /// not on the selection re-read at the click: one snapshot (`shown`)
    /// for the title, the enabled state and the action.
    @Test func theUpgradeMenuCommandUpgradesTheTargetsItsTitleNamed() throws {
        let src = try String(contentsOf: packageRoot.appendingPathComponent("Sources/TankardApp/TankardApp.swift"), encoding: .utf8)
        let snapshot = "let shown = store.selectedUpgradeTargets\n"
        let begin = try #require(src.range(of: snapshot))
        let end = try #require(src.range(of: "Divider()", range: begin.upperBound..<src.endIndex))
        let command = src[begin.upperBound..<end.lowerBound]
        #expect(!command.contains("store.selectedUpgradeTargets"), "the title, the state and the click share the snapshot")
        #expect(command.contains("Button(UpgradeMenu.selectedTitle(shown, hidden: store.hiddenSelectedUpgradeTargets(among: shown))) {"))
        #expect(command.contains("await store.requestUpgrade(shown)"))
        // Not only that the call is there; it runs when the
        // snapshot is non-empty (an inverted condition still contains it).
        #expect(command.contains("if !shown.isEmpty { Task { await store.requestUpgrade(shown) } }"), "the click acts only on a non-empty snapshot")
        #expect(!command.contains("if shown.isEmpty"))
        #expect(command.contains(".keyboardShortcut(\"u\", modifiers: .command)"))
        #expect(command.contains(".disabled(shown.isEmpty || store.menuActionsBlocked || store.isRefreshing)"))
        #expect(!command.contains("requestUpgrade()"))
        #expect(!command.contains("requestUpgrade(nil)"))
    }

    /// What ⌘U and the context menu run with the targets they showed: only
    /// those still upgradable, nothing when none is left.
    @Test func shownTargetsThatStopBeingUpgradableStartNothing() async throws {
        let (s, envs) = try await store()
        let ups = Array(s.upgradable.prefix(2))
        cmdClick(s, ups)
        let shown = s.selectedUpgradeTargets
        try setPinned(s, ups, true)
        await s.requestUpgrade(shown)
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
        await s.requestUpgrade(shown)
        #expect(queued(s) == Set([ups[1].id]))
    }

    // MARK: controls

    @Test func noSelectionStillUpgradesEverything() async throws {
        let (s, _) = try await store()
        let shown = s.upgradeBarButton
        #expect(shown.scope == .all)
        await s.upgradeFromBar(shown)
        #expect(queued(s) == Set(s.upgradable.map(\.id)))
    }

    @Test func aSelectionWithoutUpgradesStillShowsAndRunsUpgradeAll() async throws {
        let (s, _) = try await store()
        let ups = Array(s.upgradable.prefix(2))
        try setPinned(s, [ups[0]], true)
        cmdClick(s, [ups[0]])
        let shown = s.upgradeBarButton
        #expect(shown.scope == .all)
        #expect(shown.title == "Upgrade")
        await s.upgradeFromBar(shown)
        #expect(queued(s) == Set(s.upgradable.map(\.id)))
        #expect(queued(s)?.contains(ups[0].id) == false)
    }

    @Test func aValidSelectionStillUpgradesOnlyThose() async throws {
        let (s, _) = try await store()
        let ups = Array(s.upgradable.prefix(2))
        cmdClick(s, ups)
        let shown = s.upgradeBarButton
        #expect(shown.title == "Upgrade 2 Selected")
        await s.upgradeFromBar(shown)
        #expect(queued(s) == Set(ups.map(\.id)))
    }
}
