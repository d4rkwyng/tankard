import Foundation
import TankardCore

// Reinstall from the Installed table's context menu: one package or a
// multi-selection. `brew reinstall` goes through the same queue and
// activity sheet as Replace with Bottle. A formula with no bottle for
// this Mac, or a cask whose installer asks for the password, confirms
// first.

extension Package {
    /// `brew reinstall` of this installed package would build from source.
    public var reinstallCompiles: Bool {
        kind == .formula && prebuiltDownload != true && currentHasBottle != true
    }

    /// brew refuses to reinstall a pinned formula; a cask pin is the same
    /// hold. Unreadable packages are left out: brew cannot load them.
    public var isReinstallTarget: Bool {
        !pinned && !isUnreadable
    }
}

extension AppStore {
    /// The packages among `ids` a Reinstall can run, in the list's order.
    public func reinstallTargets(_ ids: Set<Package.ID>) -> [Package] {
        guard !ids.isEmpty else { return [] }
        return packages.filter { ids.contains($0.id) && $0.isReinstallTarget }
    }

    /// The selected packages a Reinstall can run (Installed tab).
    public var selectedReinstallTargets: [Package] {
        guard tab == .installed else { return [] }
        return reinstallTargets(selectedIDs)
    }

    /// Opens Reinstall for `packages` (nil: the current selection, or the
    /// primary package). Confirms first when a formula would compile or a
    /// cask would ask for the password; otherwise starts at once.
    public func requestReinstall(_ packages: [Package]? = nil) async {
        guard !progressPanelHoldsActivity else { return }
        guard !newRunBlocked else { return }
        let chosen = packages ?? (selectedReinstallTargets.isEmpty
            ? selectedPackage.map { [$0] } ?? []
            : selectedReinstallTargets)
        let targets = reinstallTargets(Set(chosen.map(\.id)))
        guard !targets.isEmpty else { return }
        if ReinstallPlan.needsConfirmation(targets) {
            reinstallConfirmation = ReinstallPlan(packages: targets)
        } else {
            await startReinstall(targets)
        }
    }

    /// The confirmation's Reinstall button, and the path that starts
    /// without a confirmation.
    public func startReinstall(_ packages: [Package]? = nil, fromActivity: Bool = false) async {
        reinstallConfirmation = nil
        let targets = reinstallTargets(Set((packages ?? []).map(\.id)))
        guard !targets.isEmpty else { return }
        await startSession(.reinstall, packages: targets, fromActivity: fromActivity)
    }

    /// The confirmation's command list.
    public nonisolated static func reinstallDisplay(_ packages: [Package]) -> String {
        packages.map { BrewCommands.display(BrewCommands.reinstallArguments(for: $0)) }.joined(separator: "\n")
    }
}

/// The Reinstall confirmation: the packages, whether any compiles, and
/// whether any cask asks for the password.
public struct ReinstallPlan: Equatable, Sendable, Identifiable {
    public var packages: [Package]
    public var id: String { packages.map(\.id).joined(separator: ",") }

    public init(packages: [Package]) {
        self.packages = packages
    }

    public var compiling: [Package] { packages.filter(\.reinstallCompiles) }
    public var passwordPackages: [Package] { packages.filter(AdminPassword.required) }

    public static func needsConfirmation(_ packages: [Package]) -> Bool {
        packages.contains { $0.reinstallCompiles || AdminPassword.required($0) }
    }

    public var title: String {
        if packages.count == 1, let p = packages.first {
            return p.reinstallCompiles
                ? String(localized: "Reinstall \(p.name) (compiles)…")
                : String(localized: "Reinstall \(p.name)?")
        }
        return String(localized: "Reinstall \(packages.count) packages?")
    }
}
