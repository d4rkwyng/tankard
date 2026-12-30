import Foundation
import TankardCore

// 0.8.3: Retry inside the sheet, and one plain next step for a failure
// Tankard recognises. Retry goes back through the normal, gated path for
// the action (as History's Retry does): an upgrade through requestUpgrade
// (compile plan, pins, rules), an install through startSession (the App
// Management explainer), a bottle swap through startReplaceWithBottle.
// Other actions show no Retry: they ask first from where they started.

extension UpgradeSession {
    /// The one thing to do next, for the last failure brew's output explains.
    /// Nil for App Management (its own explainer opens) and when not known.
    public var nextStep: String? {
        guard isFinished else { return nil }
        if !missingAppBackups.isEmpty { return CaskUpgradeAppBackup.recoveryStep }
        guard !failedItems.isEmpty else { return nil }
        guard let kind = failureKinds.last else { return nil }
        if kind == .untrustedTap, let r = untrustedTap { return Self.trustStep(r) }
        return Self.nextStep(kind)
    }

    nonisolated static func nextStep(_ kind: BrewFailureKind) -> String? {
        switch kind {
        case .locked: return String(localized: "Another Homebrew command kept brew's lock. Retry once it has finished.")
        case .network: return String(localized: "Check your internet connection, then retry.")
        case .diskFull: return String(localized: "Free up some space (Clean Up helps), then retry.")
        case .permissions: return String(localized: "Homebrew ▸ Health shows which folder isn't writable and how to fix it.")
        case .checksum: return String(localized: "Refresh (it runs brew update), then retry.")
        case .notFound: return String(localized: "Check Now (it runs brew update) to get the current download address, then upgrade again.")
        case .buildFailed: return String(localized: "The log shows where the build stopped. A later version may build; Skip Version keeps it out of Upgrade All until then.")
        case .appManagement: return nil
        case .untrustedTap: return BrewFailureKind.untrustedTap.explanation
        case .concurrentInstall: return BrewFailureKind.concurrentInstall.explanation
        case .pinnedDependency: return BrewFailureKind.pinnedDependency.explanation
        case .unsupportedPlatform: return String(localized: "Pin it (right-click ▸ Pin) so Tankard stops offering this update. The version you have keeps working.")
        case .installerFailed: return String(localized: "Retry runs the installer again, which usually finishes what the failed run left partly installed.")
        }
    }

    /// 0.8.7: "Run `brew trust --tap user/tap` (or Trust Tap…), then try again."
    nonisolated static func trustStep(_ r: UntrustedTapRefusal) -> String {
        String(localized: "\(r.tap) isn't trusted yet. Run `\(r.trustCommand)` in Terminal, or click Trust Tap…, then try again.")
    }

    /// The step failed only because the update needs Linux: nothing broke
    /// and the installed version still works, so it isn't shown in red.
    public func failedForPlatformOnly(_ item: Item) -> Bool {
        failureKindByItem[item.id] == .unsupportedPlatform
    }

    /// Whether this action can be retried from the sheet.
    public nonisolated static func retriesInSheet(_ action: SessionAction) -> Bool {
        switch action {
        case .upgrade, .install, .reinstall, .replaceBottle: return true
        default: return false
        }
    }

    /// The failed steps the sheet offers to retry (not the ones macOS
    /// blocked: the App Management explainer has its own retry).
    public var retryableItems: [Item] {
        guard isFinished, Self.retriesInSheet(action) else { return [] }
        // 0.8.6 (L1): not a 404: the same address fails the same way.
        return failedItems.filter { !appManagementBlocked.contains($0.id) && failureKindByItem[$0.id] != .notFound
            // 0.9.8: nor an update that needs Linux: a retry fails the same way.
            && failureKindByItem[$0.id] != .unsupportedPlatform
            // A leftover Caskroom App backup makes `brew upgrade` fail with
            // "already an App at …"; Retry would not restore Applications.
            && missingAppBackups[$0.id] == nil }
    }
}

extension AppStore {
    /// Retry (one failed step) or Retry Failed (all of them), through the
    /// action's normal path.
    public func retryInSheet(_ items: [UpgradeSession.Item]? = nil) async {
        // 0.9.4 (bug hunt R1 review): not while an automatic update runs
        // (its button waits; the run would be refused).
        guard let s = upgrade, s.isFinished, !newRunBlocked else { return }
        let chosen = items ?? s.retryableItems
        let ids = Set(s.retryableItems.map(\.id))
        // The package as brew lists it now (the run's copy may be stale).
        let pkgs = chosen.filter { ids.contains($0.id) }.map(\.package).map { p in packages.first { $0.id == p.id } ?? p }
        guard !pkgs.isEmpty else { return }
        switch s.action {
        case .upgrade:
            // 0.9.4 (bug hunt R5): only what the list has now, by ID (a
            // package removed meanwhile isn't run from the step's copy).
            if pkgs.count == 1, let p = pkgs.first, p.id == lastPinnedAnywayID,
               p.pinned, PinnedUpgradeAnyway.offered(for: p) {
                retryPinnedUpgradeAnyway(p)
                return
            }
            let targets = upgradeTargets(pkgs)
            guard !targets.isEmpty else {
                error = StoreError(title: String(localized: "Nothing to retry"),
                                   detail: String(localized: "\(pkgs.map(\.name).joined(separator: ", ")) has nothing left to upgrade."))
                return
            }
            let confirmedLeftOut = UpgradePlan.leftOutKeys(s.items.map(\.package))
            await requestUpgradeInActivity(targets, confirmedLeftOut: confirmedLeftOut)
        case .install:
            let left = pkgs.filter { !installedIDs.contains($0.id) }
            guard !left.isEmpty else { return }
            await startSession(.install, packages: left, fromActivity: true)
        case .replaceBottle:
            await startReplaceWithBottle(pkgs, fromActivity: true)
        case .reinstall:
            await startReinstall(pkgs, fromActivity: true)
        default:
            return
        }
    }
}
