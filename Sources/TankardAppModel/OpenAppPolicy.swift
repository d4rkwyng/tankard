import Foundation
import TankardCore

// What an upgrade does with one app (cask) that is open. The per-app choice
// goes before "Don't quit running apps during upgrades", which stays what
// Default means.

public enum OpenAppPolicy: String, CaseIterable, Identifiable, Sendable, Codable {
    /// No choice: "Don't quit running apps during upgrades" decides.
    case automatic
    /// Quit for the upgrade, whatever the setting says.
    case quit
    /// Left running on the old version, whatever the setting says.
    case keepOpen
    /// Left out of Upgrade All and automatic updates while it is open.
    case skip

    public var id: String { rawValue }

    /// `defaultLeavesOpen`: what Default does for this app now.
    public func title(defaultLeavesOpen: Bool) -> String {
        switch self {
        case .automatic:
            return defaultLeavesOpen ? String(localized: "Default (leave it open)") : String(localized: "Default (quit it)")
        case .quit: return String(localized: "Quit it")
        case .keepOpen: return String(localized: "Leave it open")
        case .skip: return String(localized: "Skip it")
        }
    }

    public var help: String {
        switch self {
        case .automatic:
            return String(localized: "Default uses Settings ▸ Upgrades ▸ Don't quit running apps during upgrades.")
        case .quit:
            return String(localized: "An upgrade you start quits this app first. Automatic updates never quit an app: they wait until it is closed.")
        case .keepOpen:
            return String(localized: "Upgrades don't quit this app. It keeps running the old version until you restart it.")
        case .skip:
            return String(localized: "Upgrade All and automatic updates leave this app out while it is open. You can still upgrade it by itself.")
        }
    }

    /// What can be chosen for a cask; empty when there is nothing to choose
    /// (no app, or Tankard itself). An app that watches the keyboard is never
    /// replaced while open, and one Homebrew has no way to quit can't be quit.
    static func choices(for p: Package) -> [OpenAppPolicy] {
        guard p.kind == .cask, !SelfInstall.isTankardCask(p),
              !(p.appPaths ?? []).isEmpty || !(p.quitBundleIDs ?? []).isEmpty || !(p.signalBundleIDs ?? []).isEmpty else { return [] }
        if AppStore.isInputHook(p) { return [.automatic, .quit, .skip] }
        if stanzaQuitsNothing(p) { return [.automatic, .skip] }
        return allCases
    }

    /// The cask's `uninstall quit:` was read and names nothing: brew leaves
    /// the app open whatever is asked.
    static func stanzaQuitsNothing(_ p: Package) -> Bool { p.quitBundleIDs?.isEmpty == true }
}

extension AppStore {
    public func openAppChoices(_ p: Package) -> [OpenAppPolicy] { OpenAppPolicy.choices(for: p) }

    /// The choice in effect: one that no longer fits the cask is Default.
    public func openAppPolicy(_ p: Package) -> OpenAppPolicy {
        let stored = upgradeRules.openAppPolicy(SelfUpdateRule.key(p))
        return stored == .automatic || OpenAppPolicy.choices(for: p).contains(stored) ? stored : .automatic
    }

    public func setOpenAppPolicy(_ p: Package, _ policy: OpenAppPolicy) {
        guard OpenAppPolicy.choices(for: p).contains(policy) else { return }
        upgradeRules.setOpenAppPolicy(SelfUpdateRule.key(p), policy)
    }

    /// What Default does for this app (the picker's label).
    public func defaultLeavesOpen(_ p: Package) -> Bool {
        insights.settings.dontQuitAppsDuringUpgrade || (OpenAppPolicy.stanzaQuitsNothing(p) && !Self.isInputHook(p))
    }

    /// Whether an upgrade the user starts tells brew not to quit this app.
    /// Skip has nothing to say here: asked for by name, the app is upgraded
    /// as the setting says.
    func leavesOpen(_ p: Package) -> Bool {
        switch openAppPolicy(p) {
        case .keepOpen: return true
        case .quit: return false
        case .automatic, .skip: return insights.settings.dontQuitAppsDuringUpgrade
        }
    }

    /// Whether an automatic run may upgrade this app while it is open. It
    /// never quits one, so Quit and Skip both wait.
    func upgradesWhileOpenUnattended(_ p: Package) -> Bool {
        switch openAppPolicy(p) {
        case .keepOpen: return true
        case .quit, .skip: return false
        case .automatic: return insights.settings.dontQuitAppsDuringUpgrade
        }
    }

    /// Set to Skip, and open now: Upgrade All leaves it out.
    func skippedWhileOpen(_ p: Package) -> Bool {
        guard openAppPolicy(p) == .skip else { return false }
        let running = autoUpdate.conditions.runningApps()
        return !AutoUpdateSafeMode.matchingRunningApps(p, running: running, resolved: resolvedBundleIDs(p)).isEmpty
            || !AutoUpdateSafeMode.matchingSignalApps(p, running: running).isEmpty
    }

    /// The last look before an Upgrade All step: a Skip app opened since the
    /// plan is left alone. Asked before anything that would quit it.
    func openAppSkipCheck(_ action: SessionAction, upgradeAll: Bool, then other: ((Package) -> CommandQueue.SkipCheck?)?)
        -> ((Package) -> CommandQueue.SkipCheck?)? {
        guard action == .upgrade, upgradeAll else { return other }
        return { [weak self] p in
            let next = other?(p)
            guard p.kind == .cask else { return next }
            return { [weak self] in
                if let held = await self?.heldWhileOpen(p) { return held }
                return await next?()
            }
        }
    }

    private func heldWhileOpen(_ p: Package) -> String? {
        guard skippedWhileOpen(p) else { return nil }
        let text = String(localized: "\(Self.inputHookHeldName(p)) is open, so its upgrade was skipped, as you chose for it.")
        upgrade?.appNotices.append(text)
        return text
    }

    /// Whether a password cask can share one brew with the others: brew takes
    /// one answer about open apps for the whole command, and a Skip app needs
    /// a step of its own to be looked at.
    func joinsPasswordGroup(_ p: Package) -> Bool {
        !keepsCopy(of: p) && openAppPolicy(p) != .skip && leavesOpen(p) == insights.settings.dontQuitAppsDuringUpgrade
    }
}
