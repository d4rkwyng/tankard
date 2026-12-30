import Foundation
import TankardCore

// Uninstall of a multi-selection. The confirmation, dry-run, password and
// queue are the same as a single uninstall: packages that something
// outside the selection still needs stay, pinned packages stay, and
// dependents in the selection are removed before what they need.

/// What a multi-selection uninstall would do.
public struct UninstallSelection: Equatable, Sendable {
    /// Every package the user selected, in the list's order.
    public var requested: [Package]
    /// The ones that can be uninstalled now.
    public var removable: [Package]
    /// Selected packages something outside the selection still needs.
    public var blocked: [Package]
    /// Selected packages that are pinned.
    public var pinned: [Package]
    /// Dependencies nothing would need after `removable` is gone.
    public var orphans: [Package]

    public init(requested: [Package], removable: [Package], blocked: [Package],
                pinned: [Package], orphans: [Package]) {
        self.requested = requested
        self.removable = removable
        self.blocked = blocked
        self.pinned = pinned
        self.orphans = orphans
    }

    public var canUninstall: Bool { !removable.isEmpty }

    /// "Uninstall 3 Selected…", or why it cannot run.
    public var menuTitle: String {
        if removable.isEmpty {
            if !pinned.isEmpty && blocked.isEmpty {
                return String(localized: "Uninstall… (pinned)")
            }
            return String(localized: "Uninstall… (needed by other packages)")
        }
        return String(localized: "Uninstall \(removable.count) Selected…", bundle: L10n.bundle)
    }
}

public enum UninstallSelectionPlan {
    /// Builds the plan for `requested` against the installed `among` list.
    /// Candidates start as the non-pinned selected packages. A candidate
    /// that still has a dependent outside the current candidate set moves
    /// to `blocked`, and that can block what it depends on, until the set
    /// is stable. List order is kept.
    public static func make(_ requested: [Package], among: [Package], keeping: Set<String> = []) -> UninstallSelection {
        let graph = DependencyGraph(among)
        let pinned = requested.filter(\.pinned)
        var candidates = requested.filter { !$0.pinned }
        var blocked: [Package] = []
        var changed = true
        while changed {
            changed = false
            let candidateIDs = Set(candidates.map(\.id))
            var next: [Package] = []
            for p in candidates {
                if graph.dependents(of: p).contains(where: { !candidateIDs.contains($0.id) }) {
                    blocked.append(p)
                    changed = true
                } else {
                    next.append(p)
                }
            }
            candidates = next
        }
        let blockedIDs = Set(blocked.map(\.id))
        blocked = requested.filter { blockedIDs.contains($0.id) }
        let ordered = uninstallOrder(candidates, graph: graph)
        let orphans = graph.orphans(afterRemoving: ordered, keeping: keeping)
        return UninstallSelection(requested: requested, removable: ordered, blocked: blocked,
                                  pinned: pinned, orphans: orphans)
    }

    /// Dependents before the packages they need, so brew's own dependent
    /// check never refuses a later step of the same run.
    public static func uninstallOrder(_ packages: [Package], graph: DependencyGraph) -> [Package] {
        var remaining = packages
        var ordered: [Package] = []
        while !remaining.isEmpty {
            let ids = Set(remaining.map(\.id))
            let leaves = remaining.filter { p in
                graph.dependents(of: p).allSatisfy { !ids.contains($0.id) }
            }
            if leaves.isEmpty {
                ordered.append(contentsOf: remaining)
                break
            }
            ordered.append(contentsOf: leaves)
            let gone = Set(leaves.map(\.id))
            remaining.removeAll { gone.contains($0.id) }
        }
        return ordered
    }
}

extension AppStore {
    /// The uninstall plan for `ids` (a right-click's rows).
    public func uninstallSelection(_ ids: Set<Package.ID>) -> UninstallSelection {
        let requested = packages.filter { ids.contains($0.id) }
        return UninstallSelectionPlan.make(requested, among: packages, keeping: noCleanupFormulae)
    }

    /// The selected packages' uninstall plan (Installed tab).
    public var selectedUninstallPlan: UninstallSelection {
        uninstallSelection(tab == .installed ? selectedIDs : [])
    }

    /// Opens the uninstall confirmation for one package or a selection.
    public func requestUninstall(_ packages: [Package]) {
        guard !progressPanelHoldsActivity else { return }
        let live = packages.compactMap { p in self.packages.first { $0.id == p.id } }
        guard !live.isEmpty else { return }
        if live.count == 1, let p = live.first {
            requestUninstall(p)
            return
        }
        clearLeftovers()
        uninstallRemovesOrphans = true
        uninstallPackages = live
        uninstallCandidate = live.first
    }

    /// The confirmation's Uninstall for a multi-selection: the same
    /// dry-run, password and queue as a single uninstall.
    public func startUninstall(_ packages: [Package]) async {
        guard appManagementGrantCheck == nil else { return }
        uninstallCandidate = nil
        uninstallPackages = []
        guard !progressPanelHoldsActivity else { return }
        let plan = UninstallSelectionPlan.make(
            packages.compactMap { p in self.packages.first { $0.id == p.id } },
            among: self.packages, keeping: noCleanupFormulae)
        guard plan.canUninstall else { return }
        let orphans = uninstallRemovesOrphans ? plan.orphans : []
        let ids = Set(orphans.map(\.id))
        var skipCheck: ((Package) -> CommandQueue.SkipCheck?)?
        if let check = orphanRecheck() {
            skipCheck = { pkg in
                guard ids.contains(pkg.id) else { return nil }
                let skip: CommandQueue.SkipCheck = { await check(pkg) }
                return skip
            }
        }
        uninstallRootIDs = Set(plan.removable.map(\.id))
        await startSession(.uninstall, packages: Self.uninstallSteps(plan.removable + orphans), skipCheck: skipCheck)
        upgrade?.uninstallRootIDs = uninstallRootIDs
    }

    /// The commands a multi-selection uninstall would run.
    public nonisolated static func uninstallDisplay(_ packages: [Package], orphans: [Package] = []) -> String {
        uninstallSteps(packages + orphans).map {
            BrewCommands.display(BrewCommands.uninstallArguments(for: $0), environment: uninstallEnvironment(.uninstall))
        }.joined(separator: "\n")
    }
}
