import Foundation
import Testing
import TankardCore
@testable import TankardAppModel

// Multi-select package rows and the context-menu actions that follow:
// Reinstall and Uninstall for one package or a selection, and which
// single-item actions the multi-selection menu leaves out.

@MainActor
struct MultiSelectActionsTests {
    func store() async throws -> AppStore {
        let s = AppStore(deps: Demo.dependencies(.intelbrew, pace: 0), settings: testSettings())
        await s.start()
        #expect(s.packages.count >= 4)
        return s
    }

    func cmdClick(_ s: AppStore, _ ps: [Package]) {
        var ids: Set<Package.ID> = []
        for p in ps {
            ids.insert(p.id)
            s.selectRows(ids)
        }
    }

    func item(_ entries: [MenuEntry], _ id: String) -> MenuItemModel? {
        entries.lazy.compactMap(\.item).first { $0.id == id }
    }

    func ids(_ entries: [MenuEntry]) -> [String] {
        entries.map { $0.item?.id ?? "-" }
    }

    /// Two requested leaves that nothing else needs, so both can be uninstalled.
    func uninstallableLeaves(_ s: AppStore, count: Int) throws -> [Package] {
        let leaves = s.packages.filter {
            $0.kind == .formula && $0.requested && !$0.pinned && s.dependents(of: $0).isEmpty
        }
        try #require(leaves.count >= count, "the demo needs \(count) uninstallable formulae")
        return Array(leaves.prefix(count))
    }

    func bottledFormulae(_ s: AppStore, count: Int) throws -> [Package] {
        let found = s.packages.filter { $0.kind == .formula && $0.isReinstallTarget && !$0.reinstallCompiles }
        try #require(found.count >= count, "the demo needs \(count) bottled formulae")
        return Array(found.prefix(count))
    }

    // MARK: selection

    @Test func cmdClickKeepsEverySelectedRowAndTheLastClickedPrimary() async throws {
        let s = try await store()
        let rows = Array(s.packages.prefix(3))
        cmdClick(s, rows)
        #expect(s.selectedIDs == Set(rows.map(\.id)))
        #expect(s.selection == rows[2].id)
        #expect(s.selectedPackage?.id == rows[2].id)
        s.selectRows(Set(rows.prefix(2).map(\.id)), order: rows.map(\.id))
        #expect(s.selectedIDs.count == 2)
        #expect(s.selection == rows[0].id)
    }

    @Test func aFilterDropsHiddenRowsOfAMultiSelection() async throws {
        let s = try await store()
        let ups = Array(s.upgradable.prefix(2))
        try #require(ups.count == 2)
        let current = try #require(s.packages.first { !$0.upgradeAvailable })
        cmdClick(s, ups + [current])
        s.filter = .upgrades
        #expect(s.selectedIDs == Set(ups.map(\.id)))
    }

    // MARK: context menus

    @Test func aSingleRowMenuOffersReinstallAndTheSingleItemActions() async throws {
        let s = try await store()
        let p = try #require(s.packages.first { $0.kind == .formula && !$0.pinned && !$0.upgradeAvailable })
        let m = ContextMenus.installed(p, dependents: s.dependents(of: p),
                                       dependencies: Dependents.dependencies(of: p, among: s.packages),
                                       compileWarning: nil, busy: false, kegPath: nil)
        #expect(item(m, "reinstall") != nil)
        #expect(item(m, "uninstall") != nil)
        #expect(item(m, "copy-name") != nil)
        #expect(item(m, "show-dependencies") != nil)
        #expect(item(m, "reinstall-selected") == nil)
        #expect(item(m, "uninstall-selected") == nil)
    }

    @Test func aMultiSelectionMenuOffersBulkActionsAndOmitsSingleItemOnes() async throws {
        let s = try await store()
        let rows = Array(s.packages.prefix(3))
        let m = ContextMenus.installedSelection(packages: rows, among: s.packages, busy: false)
        #expect(item(m, "upgrade-selected") != nil)
        #expect(item(m, "reinstall-selected") != nil)
        #expect(item(m, "uninstall-selected") != nil)
        #expect(item(m, "copy-names") != nil)
        #expect(item(m, "copy-name") == nil)
        #expect(item(m, "homepage") == nil)
        #expect(item(m, "finder") == nil)
        #expect(item(m, "show-dependencies") == nil)
        #expect(item(m, "show-dependents") == nil)
        #expect(item(m, "skip-version") == nil)
        #expect(item(m, "reinstall") == nil)
        #expect(item(m, "uninstall") == nil)
        let names = rows.map(\.name).joined(separator: "\n")
        #expect(item(m, "copy-names")?.action == .copy(names))
    }

    @Test func busyDisablesTheMultiSelectionBrewActions() async throws {
        let s = try await store()
        let rows = Array(s.packages.prefix(2))
        let m = ContextMenus.installedSelection(packages: rows, among: s.packages, busy: true)
        #expect(item(m, "upgrade-selected")?.isEnabled == false)
        #expect(item(m, "reinstall-selected")?.isEnabled == false)
        if item(m, "uninstall-selected")?.isEnabled == true {
            Issue.record("uninstall stayed enabled while busy")
        }
        #expect(item(m, "copy-names")?.isEnabled == true)
    }

    @Test func pinnedRowsAreLeftOutOfReinstall() async throws {
        let s = try await store()
        var rows = Array(s.packages.filter { $0.kind == .formula }.prefix(2))
        try #require(rows.count == 2)
        let i = try #require(s.report?.packages.firstIndex { $0.id == rows[1].id })
        s.report?.packages[i].pinned = true
        rows = Array(s.packages.filter { $0.id == rows[0].id || $0.id == rows[1].id })
        #expect(s.reinstallTargets(Set(rows.map(\.id))).map(\.id) == [rows[0].id])
        let m = ContextMenus.installedSelection(packages: rows, among: s.packages, busy: false)
        #expect(item(m, "reinstall-selected")?.title == "Reinstall 1 Selected")
        let pinned = try #require(rows.first { $0.pinned })
        let single = ContextMenus.installed(pinned, dependents: [], dependencies: [], compileWarning: nil,
                                            busy: false, kegPath: nil)
        #expect(item(single, "reinstall")?.isEnabled == false)
        #expect(item(single, "reinstall")?.title == "Reinstall \(pinned.name) (pinned)")
    }

    // MARK: reinstall

    @Test func reinstallingOneBottledFormulaStartsTheQueue() async throws {
        let s = try await store()
        let p = try bottledFormulae(s, count: 1)[0]
        await s.requestReinstall([p])
        #expect(s.reinstallConfirmation == nil)
        #expect(await waitUntil { s.upgrade != nil })
        let session = try #require(s.upgrade)
        #expect(session.action == .reinstall)
        #expect(session.items.map(\.package.id) == [p.id])
        #expect(session.items[0].command.arguments.prefix(2) == ["reinstall", "--formula"])
        #expect(await waitUntil { session.isFinished })
        #expect(session.failedItems.isEmpty)
    }

    @Test func reinstallingASelectionQueuesOnlyThosePackages() async throws {
        let s = try await store()
        let rows = try bottledFormulae(s, count: 2)
        cmdClick(s, rows)
        await s.requestReinstall()
        #expect(s.reinstallConfirmation == nil)
        #expect(await waitUntil { s.upgrade != nil })
        let session = try #require(s.upgrade)
        #expect(session.action == .reinstall)
        #expect(Set(session.packages.map(\.id)) == Set(rows.map(\.id)))
        #expect(session.items.allSatisfy { $0.command.arguments.first == "reinstall" })
        #expect(await waitUntil { session.isFinished })
        #expect(session.failedItems.isEmpty)
    }

    @Test func aCompileReinstallAsksFirstAndStartsNothingUntilConfirmed() async throws {
        let s = try await store()
        var p = try #require(s.packages.first { $0.kind == .formula && $0.isReinstallTarget })
        p.currentHasBottle = false
        #expect(p.reinstallCompiles)
        #expect(ReinstallPlan.needsConfirmation([p]))
        let plan = ReinstallPlan(packages: [p])
        #expect(plan.title == "Reinstall \(p.name) (compiles)…")
        s.reinstallConfirmation = plan
        #expect(s.upgrade == nil)
        await s.startReinstall(plan.packages)
        #expect(s.reinstallConfirmation == nil)
        #expect(await waitUntil { s.upgrade != nil })
        #expect(s.upgrade?.action == .reinstall)
    }

    @Test func pinnedPackagesAreNotReinstallTargets() async throws {
        let s = try await store()
        let p = try bottledFormulae(s, count: 1)[0]
        let i = try #require(s.report?.packages.firstIndex { $0.id == p.id })
        s.report?.packages[i].pinned = true
        let pinned = try #require(s.packages.first { $0.id == p.id })
        await s.requestReinstall([pinned])
        #expect(s.upgrade == nil)
        #expect(s.reinstallConfirmation == nil)
    }

    // MARK: uninstall

    @Test func requestingAMultiUninstallOpensTheConfirmationAndStartsNothing() async throws {
        let s = try await store()
        let leaves = try uninstallableLeaves(s, count: 2)
        cmdClick(s, leaves)
        s.requestUninstall(leaves)
        #expect(s.uninstallCandidate?.id == leaves[0].id)
        #expect(s.uninstallPackages.map(\.id) == leaves.map(\.id))
        #expect(s.upgrade == nil)
        #expect(s.uninstallAutoremoveReview == nil)
        s.dismissUninstallSheet()
        #expect(s.uninstallCandidate == nil)
        #expect(s.uninstallPackages.isEmpty)
        #expect(s.upgrade == nil)
    }

    @Test func confirmingAMultiUninstallQueuesThosePackagesThroughTheSamePath() async throws {
        let s = try await store()
        let leaves = try uninstallableLeaves(s, count: 2)
        s.requestUninstall(leaves)
        s.uninstallRemovesOrphans = false
        let reads = s.refreshesCompleted
        await s.startUninstall(leaves)
        #expect(s.uninstallCandidate == nil)
        #expect(await waitUntil { s.upgrade != nil || s.uninstallAutoremoveReview != nil || s.brewTooOldForUninstall })
        if s.uninstallAutoremoveReview != nil {
            s.confirmUninstallAutoremoveReview()
        }
        #expect(await waitUntil { s.upgrade != nil })
        let session = try #require(s.upgrade)
        #expect(session.action == .uninstall)
        #expect(Set(session.packages.map(\.id)).isSuperset(of: Set(leaves.map(\.id))))
        #expect(session.items.allSatisfy { $0.command.arguments.first == "uninstall" })
        #expect(session.items.allSatisfy { $0.command.environment[RestorePlan.noAutoremoveKey] == "1" })
        #expect(await waitUntil { session.isFinished })
        #expect(session.failedItems.isEmpty)
        #expect(await waitForRead(s, after: reads))
        for p in leaves { #expect(!s.packages.contains { $0.id == p.id }, "\(p.name)") }
    }

    @Test func aMultiUninstallLeavesPackagesSomethingElseStillNeeds() async throws {
        let s = try await store()
        let needed = try #require(s.packages.first { !$0.requested && !s.dependents(of: $0).isEmpty && $0.kind == .formula })
        let leaf = try uninstallableLeaves(s, count: 1)[0]
        let plan = s.uninstallSelection([needed.id, leaf.id])
        #expect(plan.blocked.map(\.id) == [needed.id])
        #expect(plan.removable.map(\.id) == [leaf.id])
        let m = ContextMenus.installedSelection(packages: [needed, leaf], among: s.packages, busy: false)
        #expect(item(m, "uninstall-selected")?.isEnabled == true)
        #expect(item(m, "uninstall-selected")?.title == "Uninstall 1 Selected…")
    }

    @Test func uninstallingADependentAndItsDependencyOrdersTheDependentFirst() async throws {
        let s = try await store()
        let parent = try #require(s.packages.first {
            $0.kind == .formula && !Dependents.dependencies(of: $0, among: s.packages).isEmpty
        })
        let dep = try #require(Dependents.dependencies(of: parent, among: s.packages).first)
        let plan = UninstallSelectionPlan.make([dep, parent], among: s.packages)
        if plan.removable.map(\.id).contains(parent.id), plan.removable.map(\.id).contains(dep.id) {
            let parentIndex = try #require(plan.removable.firstIndex { $0.id == parent.id })
            let depIndex = try #require(plan.removable.firstIndex { $0.id == dep.id })
            #expect(parentIndex < depIndex)
        } else {
            // The dependency is still needed by something outside the pair:
            // it stays, and the parent (if nothing else needs it) can go.
            #expect(plan.blocked.contains { $0.id == dep.id } || plan.pinned.contains { $0.id == dep.id })
        }
    }

    func formula(_ name: String, deps: [String] = [], pinned: Bool = false) -> Package {
        var p = CatalogEntry(kind: .formula, name: name, fullName: name, tap: "homebrew/core",
                             desc: nil, bottle: .intelbrew).asPackage()
        p.dependencies = deps
        p.pinned = pinned
        p.requested = true
        return p
    }

    @Test func aPinnedSelectedDependentKeepsWhatItNeeds() {
        let needed = formula("libb")
        let dependent = formula("appa", deps: ["libb"], pinned: true)
        let plan = UninstallSelectionPlan.make([dependent, needed], among: [dependent, needed])
        #expect(plan.pinned.map(\.name) == ["appa"])
        #expect(plan.blocked.map(\.name) == ["libb"])
        #expect(plan.removable.isEmpty)
    }

    @Test func aBlockedSelectedDependentKeepsWhatItNeeds() {
        let needed = formula("libb")
        let dependent = formula("appa", deps: ["libb"])
        let outsider = formula("appd", deps: ["appa"])
        let plan = UninstallSelectionPlan.make([dependent, needed], among: [dependent, needed, outsider])
        #expect(plan.blocked.map(\.name) == ["appa", "libb"])
        #expect(plan.removable.isEmpty)
        #expect(plan.pinned.isEmpty)
    }

    @Test func aPinnedPackageStaysOutOfAMultiUninstall() async throws {
        let s = try await store()
        var leaves = try uninstallableLeaves(s, count: 2)
        let i = try #require(s.report?.packages.firstIndex { $0.id == leaves[1].id })
        s.report?.packages[i].pinned = true
        leaves = leaves.compactMap { p in s.packages.first { $0.id == p.id } }
        let plan = UninstallSelectionPlan.make(leaves, among: s.packages)
        #expect(plan.pinned.map(\.id) == [leaves[1].id])
        #expect(plan.removable.map(\.id) == [leaves[0].id])
    }

    @Test func bulkUninstallCommandsMatchTheSingleUninstallShape() async throws {
        let s = try await store()
        let leaves = try uninstallableLeaves(s, count: 2)
        let text = AppStore.uninstallDisplay(leaves)
        for p in leaves {
            #expect(text.contains(BrewCommands.display(BrewCommands.uninstallArguments(for: p),
                                                       environment: AppStore.uninstallEnvironment(.uninstall))))
        }
        #expect(BrewCommands.reinstallArguments(for: leaves[0]).prefix(2) == ["reinstall", "--formula"])
    }
}
