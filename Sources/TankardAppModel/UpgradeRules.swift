import Foundation
import Observation
import TankardCore

// v0.6 (part B): smarter auto-update rules on top of 0.5's AutoUpdate.
// "Skip this version" per package, snooze, and bump rules (all versions,
// minor and patch only, patch only). All local, all in UserDefaults.

// MARK: version bumps

/// How big a step an upgrade is, by brew's version strings.
public enum VersionBump: Equatable, Sendable {
    case patch, minor, major
    /// Dates, letters, or anything that isn't dotted numbers: can't be
    /// classified, so only "All versions" upgrades it automatically.
    case unknown

    public var title: String {
        switch self {
        case .patch: return "patch"
        case .minor: return "minor"
        case .major: return "major"
        case .unknown: return "unknown"
        }
    }

    /// Classifies `from` → `to` (installed → current). Formula revisions
    /// ("_1") are split off with the PkgVersion port: a revision-only change
    /// is a patch. Cask build suffixes after a comma ("1.2.3,456") are
    /// treated the same way.
    public static func classify(from: String, to: String) -> VersionBump {
        let a = PkgVersion(parsing: from), b = PkgVersion(parsing: to)
        guard a.version.compare(to: b.version) != nil else { return .unknown }
        if a.version.raw == b.version.raw { return a.revision == b.revision ? .unknown : .patch }
        func head(_ s: String) -> (String, String) {
            guard let i = s.firstIndex(of: ",") else { return (s, "") }
            return (String(s[..<i]), String(s[s.index(after: i)...]))
        }
        let (ha, ta) = head(a.version.raw), (hb, tb) = head(b.version.raw)
        guard let na = numbers(ha), let nb = numbers(hb) else { return .unknown }
        if na == nb { return ta != tb ? .patch : .unknown }
        // A date-like first part (2024, 20241101) isn't a major version.
        if (na.first ?? 0) >= 1000 || (nb.first ?? 0) >= 1000 { return .unknown }
        let x = na + Array(repeating: 0, count: max(0, 3 - na.count))
        let y = nb + Array(repeating: 0, count: max(0, 3 - nb.count))
        if x[0] != y[0] { return .major }
        if x[1] != y[1] { return .minor }
        return .patch
    }

    /// "1.2.3" → [1, 2, 3]; nil for anything else (letters, dashes, empty).
    static func numbers(_ s: String) -> [Int]? {
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        guard !parts.isEmpty else { return nil }
        var out: [Int] = []
        for p in parts {
            guard !p.isEmpty, p.allSatisfy(\.isASCII), p.allSatisfy(\.isNumber), let n = Int(p) else { return nil }
            out.append(n)
        }
        return out
    }
}

/// Which upgrades auto-update takes.
public enum BumpRule: String, CaseIterable, Identifiable, Sendable, Codable {
    case all, minorAndPatch, patchOnly
    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .all: return String(localized: "All versions")
        case .minorAndPatch: return String(localized: "Minor and patch only")
        case .patchOnly: return String(localized: "Patch only")
        }
    }

    /// Whether this rule lets auto-update take `bump`. An unknown bump
    /// counts as "All versions" only.
    public func allows(_ bump: VersionBump) -> Bool {
        switch (self, bump) {
        case (.all, _): return true
        case (_, .unknown): return false
        case (.minorAndPatch, .major): return false
        case (.minorAndPatch, _): return true
        case (.patchOnly, .patch): return true
        case (.patchOnly, _): return false
        }
    }
}

// MARK: snooze

public enum SnoozeLength: String, CaseIterable, Identifiable, Sendable {
    case day, week, untilResumed
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .day: return String(localized: "For 1 Day")
        case .week: return String(localized: "For 1 Week")
        case .untilResumed: return String(localized: "Until Turned Back On")
        }
    }
}

// MARK: self-updating apps (0.8)

/// Who updates a cask whose app updates itself (`auto_updates`).
///
/// brew 7 upgrades such a cask by default when the installed app's
/// Info.plist is older than the cask (cask.rb `outdated_version`,
/// HOMEBREW_NO_UPGRADE_AUTO_UPDATES_CASKS turns that off, but only for every
/// cask at once), and `brew outdated --greedy` lists every version
/// difference. The choice is per app and Tankard's own: it decides what
/// Upgrade all, the counts, notifications and auto-update take. brew run
/// from Terminal still does what brew does.
public enum SelfUpdatePolicy: String, CaseIterable, Identifiable, Sendable, Codable {
    /// No choice: what brew lists, plus `--greedy`'s list when "Include
    /// self-updating apps" is on.
    case automatic
    /// Left to the app's own updater: Tankard never counts or auto-updates it.
    case app
    /// Homebrew keeps it current: counted and auto-updated whenever the
    /// cask has a newer version (`--greedy`), whatever the global setting.
    case homebrew

    public var id: String { rawValue }

    /// The label says what happens: `.automatic` names the outcome of
    /// Settings ▸ Upgrades ▸ "Include self-updating apps" (`includeSelfUpdating`).
    public func title(includeSelfUpdating: Bool) -> String {
        switch self {
        case .automatic:
            return includeSelfUpdating ? String(localized: "Default (Homebrew updates it)")
                                       : String(localized: "Default (app updates itself)")
        case .app: return String(localized: "App updates itself")
        case .homebrew: return String(localized: "Homebrew updates it")
        }
    }

    public var help: String {
        switch self {
        case .automatic:
            return String(localized: "Default uses Settings ▸ Upgrades ▸ Include self-updating apps.")
        case .app:
            return String(localized: "Tankard leaves this app's upgrades out of Upgrade All, the counts and auto-update. Its own updater keeps it current. brew upgrade in Terminal can still upgrade it.")
        case .homebrew:
            return String(localized: "Tankard lists every newer version of this cask, upgrades it with Upgrade All and auto-update, and replaces the app the way brew does.")
        }
    }
}

// MARK: settings

/// v0.6 settings, in the same UserDefaults as `AppSettings`. Like every
/// 0.5 setting, a write of the value already there is ignored (no
/// notification, no defaults write).
@Observable @MainActor
public final class UpgradeRulesSettings {
    enum Key {
        static let skipped = "upgradeSkippedVersions"
        static let snoozeUntil = "autoUpdateSnoozeUntil"
        static let snoozeIndefinite = "autoUpdateSnoozeIndefinite"
        static let bumpRule = "autoUpdateBumpRule"
        static let selfUpdate = "selfUpdatePolicies"
        static let openApp = "openAppPolicies"
        static let waitDays = "upgradeWaitDays"
    }

    @ObservationIgnored public let defaults: UserDefaults
    /// Told after a skip is added or removed, or the wait is changed (the store re-decorates).
    @ObservationIgnored public var onSkipsChange: (() -> Void)?

    /// Package id → the exact version the user skipped.
    public var skippedVersions: [String: String] {
        get { access(keyPath: \.skippedVersions); return _skipped }
        set {
            guard newValue != _skipped else { return }
            withMutation(keyPath: \.skippedVersions) { _skipped = newValue }
            defaults.set(newValue, forKey: Key.skipped)
            onSkipsChange?()
        }
    }
    @ObservationIgnored private var _skipped: [String: String]

    /// Auto-update paused until this time.
    public var snoozeUntil: Date? {
        get { access(keyPath: \.snoozeUntil); return _snoozeUntil }
        set {
            guard newValue != _snoozeUntil else { return }
            withMutation(keyPath: \.snoozeUntil) { _snoozeUntil = newValue }
            defaults.set(newValue, forKey: Key.snoozeUntil)
        }
    }
    @ObservationIgnored private var _snoozeUntil: Date?

    /// Auto-update paused until turned back on.
    public var snoozedIndefinitely: Bool {
        get { access(keyPath: \.snoozedIndefinitely); return _snoozeIndefinite }
        set {
            guard newValue != _snoozeIndefinite else { return }
            withMutation(keyPath: \.snoozedIndefinitely) { _snoozeIndefinite = newValue }
            defaults.set(newValue, forKey: Key.snoozeIndefinite)
        }
    }
    @ObservationIgnored private var _snoozeIndefinite: Bool

    public var bumpRule: BumpRule {
        get { access(keyPath: \.bumpRule); return _bumpRule }
        set {
            guard newValue != _bumpRule else { return }
            withMutation(keyPath: \.bumpRule) { _bumpRule = newValue }
            defaults.set(newValue.rawValue, forKey: Key.bumpRule)
        }
    }
    @ObservationIgnored private var _bumpRule: BumpRule

    /// Wait before upgrading: the days a version waits, counted from when
    /// Tankard first saw it (`FirstSeenVersions`). 0: off.
    public static let waitChoices = [0, 1, 3, 7, 14]
    public var waitDays: Int {
        get { access(keyPath: \.waitDays); return _waitDays }
        set {
            let new = Self.waitChoices.contains(newValue) ? newValue : 0
            guard new != _waitDays else { return }
            withMutation(keyPath: \.waitDays) { _waitDays = new }
            defaults.set(new, forKey: Key.waitDays)
            onSkipsChange?()
        }
    }
    @ObservationIgnored private var _waitDays: Int

    /// 0.8: the cask's qualified name ("homebrew/cask/foo",
    /// "user/tap/foo": `SelfUpdateRule.key`) → `SelfUpdatePolicy` raw
    /// value (`app` or `homebrew`; no entry is `.automatic`).
    public var selfUpdatePolicies: [String: String] {
        get { access(keyPath: \.selfUpdatePolicies); return _selfUpdate }
        set {
            guard newValue != _selfUpdate else { return }
            withMutation(keyPath: \.selfUpdatePolicies) { _selfUpdate = newValue }
            defaults.set(newValue, forKey: Key.selfUpdate)
            onPolicyChange?()
        }
    }
    @ObservationIgnored private var _selfUpdate: [String: String]
    /// Told after a self-update choice changes (the store re-decorates,
    /// and asks brew for `--greedy` when a cask became "Homebrew updates it").
    @ObservationIgnored public var onPolicyChange: (() -> Void)?

    public func selfUpdatePolicy(_ token: String) -> SelfUpdatePolicy {
        selfUpdatePolicies[token].flatMap(SelfUpdatePolicy.init(rawValue:)) ?? .automatic
    }

    public func setSelfUpdatePolicy(_ token: String, _ policy: SelfUpdatePolicy) {
        var m = selfUpdatePolicies
        m[token] = policy == .automatic ? nil : policy.rawValue
        selfUpdatePolicies = m
    }

    /// The cask's qualified name → `OpenAppPolicy` raw value (no entry is
    /// `.automatic`).
    public var openAppPolicies: [String: String] {
        get { access(keyPath: \.openAppPolicies); return _openApp }
        set {
            guard newValue != _openApp else { return }
            withMutation(keyPath: \.openAppPolicies) { _openApp = newValue }
            defaults.set(newValue, forKey: Key.openApp)
        }
    }
    @ObservationIgnored private var _openApp: [String: String]

    public func openAppPolicy(_ token: String) -> OpenAppPolicy {
        openAppPolicies[token].flatMap(OpenAppPolicy.init(rawValue:)) ?? .automatic
    }

    public func setOpenAppPolicy(_ token: String, _ policy: OpenAppPolicy) {
        var m = openAppPolicies
        m[token] = policy == .automatic ? nil : policy.rawValue
        openAppPolicies = m
    }

    /// Tokens with "Homebrew updates it".
    public var homebrewUpdatedTokens: Set<String> { Set(_selfUpdate.filter { $0.value == SelfUpdatePolicy.homebrew.rawValue }.keys) }
    /// Tokens with "App updates itself".
    public var appUpdatedTokens: Set<String> { Set(_selfUpdate.filter { $0.value == SelfUpdatePolicy.app.rawValue }.keys) }

    public init(defaults: UserDefaults) {
        self.defaults = defaults
        _skipped = defaults.dictionary(forKey: Key.skipped) as? [String: String] ?? [:]
        _snoozeUntil = defaults.object(forKey: Key.snoozeUntil) as? Date
        _snoozeIndefinite = defaults.bool(forKey: Key.snoozeIndefinite)
        _bumpRule = BumpRule(rawValue: defaults.string(forKey: Key.bumpRule) ?? "") ?? .all
        let days = defaults.integer(forKey: Key.waitDays)
        _waitDays = Self.waitChoices.contains(days) ? days : 0
        _selfUpdate = defaults.dictionary(forKey: Key.selfUpdate) as? [String: String] ?? [:]
        _openApp = defaults.dictionary(forKey: Key.openApp) as? [String: String] ?? [:]
    }

    // MARK: skip this version

    /// The skipped version for this package, if it is still the one on offer.
    public func isSkipped(_ p: Package) -> Bool {
        guard let v = skippedVersions[p.id], let current = p.currentVersion else { return false }
        return v == current
    }

    /// Skip the version currently on offer.
    public func skip(_ p: Package) {
        guard p.upgradeAvailable, let v = p.currentVersion else { return }
        skippedVersions[p.id] = v
    }

    public func unskip(_ p: Package) {
        guard skippedVersions[p.id] != nil else { return }
        skippedVersions[p.id] = nil
    }

    /// Drops skips that no longer apply: a newer version (or one that can't
    /// be compared) is on offer, or the package was upgraded or removed. Only called with a
    /// fresh read of every installed package, never from a decoration, a
    /// cache load, a setting change or a tap-trust change.
    ///
    /// A skip is kept (a stale one is harmless, a lost one is not) for a
    /// package brew couldn't read (also when its row has another id),
    /// for a package whose tap is untrusted, for a package brew listed
    /// from its installed snapshot (current version equals the installed
    /// one, so the tap's offer is unknown), and, unless `greedyComplete`
    /// (the setting is on and `brew outdated --greedy` answered and exited
    /// 0), for a self-updating or `latest` cask that isn't listed as
    /// outdated: its upgrade may be one only --greedy shows.
    public func prune(_ packages: [Package], greedyComplete: Bool = true, inventoryComplete: Bool = true, notify: Bool = true,
                      untrustedTaps: Set<String> = []) {
        // An inventory that may be partial proves nothing about any package.
        guard !_skipped.isEmpty, inventoryComplete else { return }
        let byID = Dictionary(packages.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        // Rows brew couldn't read can carry another id than the readable one
        // (no receipt, no tap, a renamed formula): any of that kind may be it.
        let unreadableKinds = Set(packages.filter { $0.unreadable != nil }.map { $0.kind.rawValue })
        let untrusted = Set(untrustedTaps.map { $0.lowercased() })
        // 0.9.17: a renamed package takes its skip along to its new id.
        var moved = _skipped
        for p in packages {
            for old in p.formerIDs ?? [] where byID[old] == nil {
                guard let v = moved.removeValue(forKey: old), moved[p.id] == nil else { continue }
                moved[p.id] = v
            }
        }
        let kept = moved.filter { id, v in
            guard let p = byID[id] else {
                // Missing from the read: gone, unless brew couldn't read a package of this
                // kind (a renamed one has another id there).
                return unreadableKinds.contains(String(id.prefix(while: { $0 != ":" })))
            }
            if p.unreadable != nil { return true }
            // An older version on offer (Homebrew went back from the skipped
            // one) doesn't end the skip: the skipped version may come again.
            if p.upgradeAvailable, let current = p.currentVersion {
                return current == v || (v != "latest" && current != "latest" && RollbackPolicy.isOlder(current, than: v))
            }
            // Not outdated: upgraded by hand (its installed version is the skipped one) ...
            if v != "latest", p.installedVersions.contains(v) || p.installedVersion == v { return false }
            // ... or the tap is untrusted, so this read cannot see the offer ...
            if let tap = p.tap?.lowercased(), untrusted.contains(tap) { return true }
            // ... or brew listed the installed snapshot, so the tap's offer is unknown
            // (an untrusted cask loaded from its Caskroom file looks like this) ...
            if Self.listedFromInstalledSnapshot(p) { return true }
            // ... or, for a cask --greedy may have listed, unknown without that answer.
            let greedyOnly = p.kind == .cask && (p.autoUpdates == true || p.currentVersion == "latest" || p.installedVersion == "latest")
            return !greedyComplete && greedyOnly
        }
        guard kept != _skipped else { return }
        let hook = onSkipsChange
        if !notify { onSkipsChange = nil }
        skippedVersions = kept
        onSkipsChange = hook
    }

    /// brew listed the installed copy, not the tap's current version: the
    /// current version is missing or the same as the installed one, and
    /// nothing is marked outdated. An untrusted tap's cask loaded from its
    /// Caskroom file looks like this, so a skip of a newer offer must stay.
    static func listedFromInstalledSnapshot(_ p: Package) -> Bool {
        guard !p.upgradeAvailable else { return false }
        guard let current = p.currentVersion, !current.isEmpty else { return true }
        return current == p.installedVersion
    }

    /// Marks the report's packages whose offered version is skipped, and
    /// the casks left to their own updater. 0.8.6 (M5): with "Include
    /// self-updating apps" off (`includeSelfUpdating` false), that is every
    /// self-updating cask on the default choice, not only those set to "App
    /// updates itself": brew 7 lists them by itself whenever the app bundle
    /// is older than the cask, which the setting said it left out.
    public func decorate(_ report: StatusReport, includeSelfUpdating: Bool = true) -> StatusReport {
        var r = report
        let leftToApp = appUpdatedTokens
        let keptByHomebrew = homebrewUpdatedTokens
        for i in r.packages.indices {
            let skipped = isSkippedRaw(r.packages[i])
            if r.packages[i].versionSkipped != skipped { r.packages[i].versionSkipped = skipped }
            let p = r.packages[i]
            let byDefault = !includeSelfUpdating && p.kind == .cask && p.autoUpdates == true
                && !SelfUpdateRule.keptByHomebrew(p, homebrewTokens: keptByHomebrew)
            let held: Bool? = SelfUpdateRule.leftToApp(p, appTokens: leftToApp) || byDefault ? true : nil
            if r.packages[i].selfUpdateHeld != held { r.packages[i].selfUpdateHeld = held }
        }
        return r
    }

    private func isSkippedRaw(_ p: Package) -> Bool? {
        guard let v = _skipped[p.id], let current = p.currentVersion, p.upgradeAvailable, v == current else { return nil }
        return true
    }

    // MARK: snooze

    public func snooze(_ length: SnoozeLength, now: Date) {
        switch length {
        case .day: snoozedIndefinitely = false; snoozeUntil = now.addingTimeInterval(86_400)
        case .week: snoozedIndefinitely = false; snoozeUntil = now.addingTimeInterval(7 * 86_400)
        case .untilResumed: snoozeUntil = nil; snoozedIndefinitely = true
        }
    }

    public func resume() {
        snoozeUntil = nil
        snoozedIndefinitely = false
    }

    /// Paused at `now`. A snooze whose time has passed has expired.
    public func isSnoozed(now: Date) -> Bool {
        if snoozedIndefinitely { return true }
        if let until = snoozeUntil { return now < until }
        return false
    }

    /// When the snooze ends (nil: until turned back on). Only meaningful
    /// while `isSnoozed`.
    public var snoozeEnds: Date? { snoozedIndefinitely ? nil : snoozeUntil }
}

// MARK: the plan's extra rules

/// What the auto-update plan needs from the rules, as values (pure).
public struct UpgradeRuleSnapshot: Equatable, Sendable {
    public var bumpRule: BumpRule
    public var skipped: [String: String]
    /// 0.8: casks set to "App updates itself".
    public var appUpdates: Set<String>
    public init(bumpRule: BumpRule = .all, skipped: [String: String] = [:], appUpdates: Set<String> = []) {
        self.bumpRule = bumpRule
        self.skipped = skipped
        self.appUpdates = appUpdates
    }

    /// Why the rules keep `p` out of an automatic run, or nil.
    public func skipReason(_ p: Package) -> AutoUpdateSkip? {
        if SelfUpdateRule.leftToApp(p, appTokens: appUpdates) { return .appUpdatesItself }
        guard let current = p.currentVersion else { return nil }
        if skipped[p.id] == current { return .versionSkipped(current) }
        if let until = p.waitingUntil { return .waiting(until) }
        let bump = VersionBump.classify(from: p.installedVersion, to: current)
        if !bumpRule.allows(bump) {
            return .bumpRule(from: p.installedVersion, to: current, bump: bump.title)
        }
        return nil
    }
}

public extension UpgradeRulesSettings {
    var snapshot: UpgradeRuleSnapshot {
        UpgradeRuleSnapshot(bumpRule: bumpRule, skipped: skippedVersions, appUpdates: appUpdatedTokens)
    }
}

public extension AutoUpdateText {
    /// "Snoozed until tomorrow 21:45", "Snoozed until turned back on".
    static func snoozed(until: Date?, now: Date, calendar: Calendar = .current) -> String {
        guard let until else { return String(localized: "Snoozed until turned back on") }
        return String(localized: "Snoozed until \(when(until, now: now, calendar: calendar))")
    }
}

/// 0.8: the per-app self-update rule, pure.
public enum SelfUpdateRule {
    /// The policy's key: the qualified name, so a cask from another tap
    /// with the same token doesn't share the choice.
    public static func key(_ p: Package) -> String { p.qualifiedName }

    /// A cask whose app updates itself, set to "App updates itself".
    public static func leftToApp(_ p: Package, appTokens: Set<String>) -> Bool {
        p.kind == .cask && p.autoUpdates == true && appTokens.contains(key(p))
    }

    /// A cask set to "Homebrew updates it": its `--greedy` upgrade stays
    /// listed even with "Include self-updating apps" off.
    public static func keptByHomebrew(_ p: Package, homebrewTokens: Set<String>) -> Bool {
        p.kind == .cask && homebrewTokens.contains(key(p))
    }

    /// Whether the status read needs `brew outdated --greedy`.
    public static func needsGreedy(includeSelfUpdating: Bool, packages: [Package], homebrewTokens: Set<String>) -> Bool {
        guard packages.contains(where: { $0.kind == .cask }) else { return false }
        return includeSelfUpdating || packages.contains { keptByHomebrew($0, homebrewTokens: homebrewTokens) }
    }
}
