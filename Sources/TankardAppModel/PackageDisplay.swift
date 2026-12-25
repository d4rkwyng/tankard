import Foundation
import TankardCore

/// The segmented filter above the table.
public enum PackageFilter: String, CaseIterable, Identifiable, Sendable {
    case all, upgrades, source, newer
    /// Upgrades held by "Wait before upgrading".
    case waiting
    /// 0.3: source builds whose version has a bottle for this Mac.
    case bottleAvailable
    /// 0.4: pinned with `brew pin`.
    case pinned
    /// 0.4: "Installed by you" (0.4–0.8.1: "Requested only"): packages
    /// brew marks installed-on-request, not ones pulled in as dependencies.
    /// Every cask counts. 0.8.2: no longer also "needed by nothing" (`brew
    /// leaves -r`), which hid things you installed that something else uses.
    case leaves
    /// 0.4: open vulnerabilities from `brew vulns`; caveats from `brew info`.
    case vulnerable, hasNotes
    /// 0.6: deprecated or disabled by Homebrew.
    case deprecated

    public var id: String { rawValue }

    /// The segmented control's filters, in order; the others are in its
    /// "More" menu. 0.8.2: Bottle available moved up next to Upgrades (it
    /// is the other "something to do" filter). Which of them show:
    /// `visibleSegmented`.
    public static let segmented: [PackageFilter] = [.all, .upgrades, .waiting, .bottleAvailable, .source, .newer]
    /// 0.4: the "More" menu next to the segmented control. 0.8.2:
    /// Vulnerable first.
    public static let more: [PackageFilter] = [.vulnerable, .pinned, .leaves, .hasNotes, .deprecated]
    /// 0.8.2: the segments shown even when nothing matches.
    public static let alwaysShown: Set<PackageFilter> = [.all, .upgrades]

    /// 0.8.2: the segments to show: All and Upgrades always, the others
    /// only when something matches, so the bar isn't full of zeros
    /// ("Bottle available 0"). The selected filter stays while it is
    /// selected, even at 0 (an upgrade or a refresh can empty it), so the
    /// bar doesn't jump under the mouse; it goes once the user picks
    /// another filter.
    public static func visibleSegmented(selected: PackageFilter, count: (PackageFilter) -> Int) -> [PackageFilter] {
        segmented.filter { alwaysShown.contains($0) || $0 == selected || count($0) > 0 }
    }

    /// 0.8.2: one item of the More menu: its count, and whether it can be
    /// chosen (greyed at 0, except the selected filter).
    public struct MenuItem: Equatable, Sendable, Identifiable {
        public var filter: PackageFilter
        public var count: Int
        public var isEnabled: Bool
        public var id: PackageFilter { filter }
    }

    /// 0.8.2: the More menu's items, in `more` order.
    public static func moreItems(selected: PackageFilter, count: (PackageFilter) -> Int) -> [MenuItem] {
        more.map { f in
            let n = count(f)
            return MenuItem(filter: f, count: n, isEnabled: n > 0 || f == selected)
        }
    }

    public var title: String {
        switch self {
        case .all: return String(localized: "All")
        case .upgrades: return String(localized: "Upgrades")
        case .waiting: return String(localized: "Waiting")
        case .source: return String(localized: "Unbottled")
        case .newer: return String(localized: "Newer")
        case .bottleAvailable: return String(localized: "Bottle available")
        case .pinned: return String(localized: "Pinned")
        case .leaves: return String(localized: "Installed by you")
        case .vulnerable: return String(localized: "Vulnerable")
        case .hasNotes: return String(localized: "Has notes")
        case .deprecated: return String(localized: "Deprecated")
        }
    }

    /// 0.8.2: what a filter means, for tooltips (nil: the title says it).
    public var help: String? {
        switch self {
        case .leaves: return String(localized: "Packages you installed yourself, not ones pulled in as dependencies")
        case .pinned: return String(localized: "Packages brew won't upgrade (brew pin)")
        case .waiting: return String(localized: "New versions held by Settings ▸ Upgrades ▸ Wait before upgrading")
        default: return nil
        }
    }

    public func includes(_ p: Package) -> Bool {
        switch self {
        case .all: return true
        case .upgrades: return p.upgradeAvailable && p.waitingUntil == nil
        case .waiting: return p.waitingUntil != nil
        case .source: return p.status == .source
        case .newer: return p.status == .newer
        case .bottleAvailable: return BottleReplacement.isEligible(p)
        case .pinned: return p.pinned
        case .leaves: return p.requested
        case .vulnerable: return p.isVulnerable
        case .hasNotes: return p.hasCaveats
        case .deprecated: return p.isRetired
        }
    }
}

/// The Source column's badge.
public enum BadgeKind: Sendable, Equatable {
    case bottle      // green
    case source      // orange
    case newer       // blue
    case noBottle    // grey
    case cask        // purple
}

public extension Package {
    /// The tap-qualified name brew is given for commands, e.g.
    /// "homebrew/core/xz" or "homebrew/cask/iterm2" (the id without its kind
    /// prefix). Fully qualified so a formula and a cask, or two taps, with
    /// the same short name can't be confused.
    var qualifiedName: String {
        guard let colon = id.firstIndex(of: ":") else { return fullName }
        return String(id[id.index(after: colon)...])
    }

    /// The Installed version as the list and the detail pane show it:
    /// Homebrew's receipt, or, for a self-updating app that has moved on
    /// from it, the app's own version with the receipt beside it.
    var installedVersionDisplay: String {
        guard let app = appVersionBeyondReceipt else { return installedVersion }
        return String(localized: "\(app) (Homebrew record: \(installedVersion))")
    }

    var badgeKind: BadgeKind {
        switch status {
        case .bottle: return .bottle
        case .source: return .source
        case .newer: return .newer
        case .noBottle: return .noBottle
        case .cask: return .cask
        }
    }

    /// The badge text. In Intelbrew mode bottles say whose bottle it was.
    func badgeLabel(intelbrewMode: Bool) -> String {
        switch status {
        case .bottle:
            switch (intelbrewMode, bottleOrigin) {
            case (true, .intelbrew): return String(localized: "Intelbrew bottle")
            case (true, .homebrew): return String(localized: "Homebrew bottle")
            default: return String(localized: "Bottle")
            }
        case .source: return sourceBadgeText
        case .newer: return intelbrewMode ? String(localized: "Newer than Intelbrew") : String(localized: "Newer than tap")
        case .noBottle: return isThirdPartyTap ? String(localized: "No bottle") : String(localized: "No bottle yet")
        case .cask: return String(localized: "Cask")
        }
    }

    /// 0.9.15: no receipt field says a compile happened. A formula that
    /// downloads a prebuilt binary has the same receipt as a compiled one,
    /// and a HEAD formula may only copy scripts (nvm, zsh-completions). So
    /// the label says only what Homebrew recorded: a HEAD install, or an
    /// install that was not poured from a bottle.
    var isHeadInstall: Bool { BrewVersion(installedVersion).isHead }

    /// The detail pane's line for a `.source` install (the one in `sourceLine`).
    var sourceDetailText: String {
        sourceDetailText(runningMacOSMajor: BottleReplacement.currentMacOSMajor)
    }

    /// When pkgconf's bottle is for another macOS, Homebrew would rebuild it
    /// after a swap, so the line must not say a bottle exists for this Mac.
    func sourceDetailText(runningMacOSMajor: Int) -> String {
        if isHeadInstall { return String(localized: "Installed from HEAD") }
        let bottleForThisMac = currentHasBottle == true
            && !BottleReplacement.pkgconfSwapWouldLoop(self, runningMacOSMajor: runningMacOSMajor)
        return bottleForThisMac
            ? String(localized: "Installed without a bottle; a bottle exists for the current version")
            : String(localized: "Installed without a bottle")
    }

    /// The badge for a `.source` install.
    var sourceBadgeText: String {
        isHeadInstall ? String(localized: "Installed from HEAD") : String(localized: "Installed without a bottle")
    }

    /// 0.8.6 (walkthrough L8): from a tap outside Homebrew's own (and not
    /// Intelbrew's). Such taps rarely build bottles, so "yet" promised
    /// one that may never come.
    var isThirdPartyTap: Bool {
        guard let tap, !tap.isEmpty else { return false }
        return !TapIndexer.isHomebrewTap(tap) && !tap.lowercased().hasPrefix("d4rkwyng/")
    }

    /// The detail pane's line for a formula with no bottle.
    var noBottleDetail: String {
        // 0.9.8: its update can't be built here, so don't promise a compile.
        if upgradeUnsupportedHere { return String(localized: "No bottle for this Mac.") }
        if prebuiltDownload == true {
            return isThirdPartyTap
                ? String(localized: "Its tap has no bottle for this Mac. Reinstalling or upgrading downloads a ready-made program.")
                : String(localized: "No bottle for this Mac. Reinstalling or upgrading downloads a ready-made program.")
        }
        return isThirdPartyTap
            ? String(localized: "Its tap has no bottle for this Mac, so reinstalling or upgrading builds it from source.")
            : String(localized: "No bottle for this Mac yet. Reinstalling or upgrading compiles from source.")
    }

    /// A short second line under the name, only when it says something the
    /// columns don't.
    var subtitle: String? {
        var parts: [String] = []
        // Pinned is the "pinned" badge next to the name (PinnedBadge), not text here.
        if disabled { parts.append(String(localized: "Disabled")) } else if deprecated { parts.append(String(localized: "Deprecated")) }
        if upgradeUnsupportedHere {
            parts.append(String(localized: "Update needs Linux"))
        } else if upgradeAvailable && kind == .formula && upgradeHasBottle != true {
            parts.append(prebuiltDownload == true
                         ? String(localized: "Upgrade installs without a bottle")
                         : String(localized: "Upgrade builds from source"))
        } else if BottleReplacement.isEligible(self) {
            parts.append(bottleOrigin(of: bottleURL) == .intelbrew ? String(localized: "Bottle available (Intelbrew)") : String(localized: "Bottle available"))
        } else if let stays = BottleReplacement.stayBuiltNote(self) {
            parts.append(stays)
        } else if status == .noBottle {
            parts.append(prebuiltDownload == true
                         ? String(localized: "No bottle for this Mac; reinstalling downloads a ready-made program")
                         : String(localized: "No bottle for this Mac; reinstalling compiles"))
        }
        if status == .newer, let current = currentVersion {
            parts.append(String(localized: "Tap has \(current)"))
        }
        // A self-updating cask is marked with a symbol next to the name
        // (selfUpdates/selfUpdateHelp), not with text here.
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// 0.8.1: a cask whose `auto_updates` is set. The Installed list marks it
    /// with a small symbol next to the name; the detail pane's Kind row says it in words.
    var selfUpdates: Bool { autoUpdates == true && kind == .cask }

    /// The tooltip for that symbol: what it means and who updates the app
    /// (the per-app choice in the detail pane).
    func selfUpdateHelp(policy: SelfUpdatePolicy, includeSelfUpdating: Bool) -> String {
        String(localized: "Updates itself (auto_updates).\nUpdates: \(policy.title(includeSelfUpdating: includeSelfUpdating))")
    }

    private func bottleOrigin(of url: String?) -> BottleOrigin? {
        url.map { StatusClassifier.bottleOrigin(url: $0) }
    }

    /// The release page for a bottle hosted on GitHub releases
    /// (…/releases/download/<tag>/<file> → …/releases/tag/<tag>). nil for
    /// other hosts (ghcr.io blobs have no page).
    var releasePageURL: URL? {
        guard let s = bottleURL, let url = URL(string: s), url.host?.lowercased() == "github.com" else { return nil }
        let parts = url.pathComponents // ["/", owner, repo, "releases", "download", tag, file]
        guard parts.count >= 7, parts[3] == "releases", parts[4] == "download" else { return nil }
        var c = URLComponents()
        c.scheme = "https"
        c.host = "github.com"
        c.path = "/" + [parts[1], parts[2], "releases", "tag", parts[5]].joined(separator: "/")
        return c.url
    }

    /// "d4rkwyng/intelbrew-core" from a GitHub release bottle URL.
    var bottleRepository: String? {
        guard let s = bottleURL, let url = URL(string: s), url.host?.lowercased() == "github.com" else { return nil }
        let parts = url.pathComponents
        return parts.count >= 3 ? "\(parts[1])/\(parts[2])" : nil
    }
}

/// Builds the commands the app runs. Arguments are literal argv, never a
/// shell string.
public enum BrewCommands {
    /// `brew upgrade --formula homebrew/core/xz` (or `--cask`). The kind
    /// flag plus the qualified name keeps formula/cask name clashes apart.
    public static func upgradeArguments(for p: Package) -> [String] {
        ["upgrade", p.kind == .cask ? "--cask" : "--formula"] + operand(p.qualifiedName)
    }

    /// `brew install --formula homebrew/core/xz` (or `--cask`).
    public static func installArguments(kind: PackageKind, qualifiedName: String) -> [String] {
        ["install", kind == .cask ? "--cask" : "--formula"] + operand(qualifiedName)
    }

    /// 0.8.8 (security review #5): a package name as the last argument.
    /// Installed and Discover names are tap-qualified ("user/tap/x") and
    /// Brewfile names are checked, so none starts with "-"; if one ever did,
    /// `--` keeps brew from reading it as an option.
    /// 0.8.9: the rule itself is TankardCore's BrewOperand (F2).
    static func operand(_ name: String) -> [String] {
        BrewOperand.one(name)
    }

    public static func installArguments(for e: CatalogEntry) -> [String] {
        installArguments(kind: e.kind, qualifiedName: e.qualifiedName)
    }

    /// `brew uninstall --formula homebrew/core/xz` (or `--cask`). No
    /// `--ignore-dependencies`: brew refuses too if something needs it.
    /// `--zap` only on a cask's step that carries the list the user confirmed.
    public static func uninstallArguments(for p: Package) -> [String] {
        ["uninstall", p.kind == .cask ? "--cask" : "--formula"] + (p.kind == .cask && p.confirmedZap != nil ? ["--zap"] : []) + operand(p.qualifiedName)
    }

    /// `brew reinstall --formula homebrew/core/vim` (or `--cask`).
    public static func reinstallArguments(for p: Package) -> [String] {
        ["reinstall", p.kind == .cask ? "--cask" : "--formula"] + operand(p.qualifiedName)
    }

    /// `brew reinstall --force-bottle --formula homebrew/core/vim`.
    public static func replaceWithBottleArguments(for p: Package) -> [String] {
        BottleReplacement.arguments(qualifiedName: p.qualifiedName)
    }

    /// `brew cleanup` (the real run) and `brew cleanup -n` (the dry run).
    public static let cleanupArguments = ["cleanup"]
    public static let cleanupDryRunArguments = ["cleanup", "-n"]

    public static func arguments(_ action: SessionAction, for p: Package) -> [String] {
        switch action {
        case .upgrade: return upgradeArguments(for: p)
        case .install: return installArguments(kind: p.kind, qualifiedName: p.qualifiedName)
        case .uninstall: return uninstallArguments(for: p)
        case .reinstall: return reinstallArguments(for: p)
        case .replaceBottle: return replaceWithBottleArguments(for: p)
        case .cleanup: return cleanupArguments
        case .autoremove: return p.autoremoveKeptNames.map(AutoremovePlan.keepArguments) ?? AutoremovePlan.runArguments
        case .tap: return TapCommands.tap(p.fullName, url: p.desc)
        // 0.8.5 (L8): Remove's first step for a third-party tap.
        case .untap: return p.id.hasPrefix("untrust:") ? TapCommands.trust(p.fullName, false) : TapCommands.untap(p.fullName)
        // A restore's commands come from its plan (RestorePoints.swift).
        case .restore: return []
        case .adopt: return AdoptCommands.arguments(qualifiedName: p.qualifiedName)
        case .replaceApp: return AdoptCommands.replaceArguments(qualifiedName: p.qualifiedName)
        }
    }

    public static func display(_ arguments: [String]) -> String {
        (["brew"] + arguments.map(shellQuoted)).joined(separator: " ")
    }

    /// Quotes for display/copy only (commands are never run through a shell).
    public static func shellQuoted(_ s: String) -> String {
        let safe = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789@%+=:,./_-")
        if !s.isEmpty && s.unicodeScalars.allSatisfy({ safe.contains($0) }) { return s }
        return "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    public static func upgradeDisplay(for p: Package) -> String {
        display(upgradeArguments(for: p))
    }
}

/// Spots brew output that means a step needed sudo and didn't get it. brew
/// has no terminal (stdin is /dev/null); 0.8.3: for cask changes Tankard's
/// password dialog answers sudo (AdminPassword.swift), and when that was
/// cancelled, the password was wrong, or there was no dialog, the sheet
/// offers the command for Terminal.
public enum SudoDetector {
    static let markers = [
        // 0.8.3: sudo -A after the dialog: cancelled, or wrong three times.
        "sudo: no password was provided",
        "incorrect password attempt",
        // 0.8.3: automatic updates set HOMEBREW_NO_SUDO (cask/installer.rb,
        // system_command.rb).
        "but homebrew_no_sudo is set",
        "sudo is disabled by homebrew_no_sudo",
        "sudo: a terminal is required",
        "sudo: a password is required",
        "sudo: no tty present",
        "a terminal is required to read the password",
        "sudo: unable to read password",
        "need sudo access",
        "requires administrator",
    ]

    public static func needsSudo(_ lines: some Sequence<String>) -> Bool {
        lines.contains { line in
            let l = line.lowercased()
            return markers.contains { l.contains($0) } || l.hasPrefix("password:")
        }
    }
}

/// The text in the summary strip and the status bar.
public enum SummaryText {
    /// "20 installed · 8 Intelbrew bottles · 9 Homebrew bottles · 1 from source · 1 newer"
    public static func line(_ s: StatusSummary, intelbrewMode: Bool) -> String {
        var parts = [String(localized: "\(s.installed) installed")]
        if intelbrewMode {
            parts.append(String(localized: "\(s.intelbrewBottled) Intelbrew bottles", bundle: L10n.bundle))
            let others = s.bottled - s.intelbrewBottled
            if others > 0 { parts.append(String(localized: "\(others) Homebrew bottles", bundle: L10n.bundle)) }
        } else {
            parts.append(String(localized: "\(s.bottled) bottles", bundle: L10n.bundle))
        }
        parts.append(String(localized: "\(s.source) unbottled"))
        if s.newer > 0 || intelbrewMode { parts.append(String(localized: "\(s.newer) newer")) }
        if s.noBottle > 0 { parts.append(String(localized: "\(s.noBottle) no bottle")) }
        if s.casks > 0 { parts.append(String(localized: "\(s.casks) casks", bundle: L10n.bundle)) }
        return parts.joined(separator: " · ")
    }

    /// 0.6.2: `line`, then shorter forms for a narrow strip (a wide More
    /// picker, a scan in progress, a longer language), least important parts
    /// dropped first: "no bottle" and "newer", then the bottle split
    /// becomes one count, then source and casks go, leaving "20 installed".
    /// The strip shows the first that fits; hovering shows the full line.
    public static func lines(_ s: StatusSummary, intelbrewMode: Bool) -> [String] {
        let installed = String(localized: "\(s.installed) installed")
        let bottles = String(localized: "\(s.bottled) bottles", bundle: L10n.bundle)
        let source = String(localized: "\(s.source) unbottled")
        let casks = s.casks > 0 ? (String(localized: "\(s.casks) casks", bundle: L10n.bundle)) : nil
        var parts = [installed]
        if intelbrewMode {
            parts.append(String(localized: "\(s.intelbrewBottled) Intelbrew bottles", bundle: L10n.bundle))
            let others = s.bottled - s.intelbrewBottled
            if others > 0 { parts.append(String(localized: "\(others) Homebrew bottles", bundle: L10n.bundle)) }
        } else {
            parts.append(bottles)
        }
        parts.append(source)
        if let casks { parts.append(casks) }
        let candidates = [
            line(s, intelbrewMode: intelbrewMode),
            parts.joined(separator: " · "),
            ([installed, bottles, source] + (casks.map { [$0] } ?? [])).joined(separator: " · "),
            [installed, bottles].joined(separator: " · "),
            installed,
        ]
        // Drop repeats (a summary with nothing to drop has fewer forms).
        var seen = Set<String>()
        return candidates.filter { seen.insert($0).inserted }
    }

    /// 0.8.6 (UI details M3): counted from what Upgrade All takes
    /// (`targets`, the store's `upgradable`), like the Upgrade button and the
    /// menu bar; the upgrades it leaves out (pinned, a skipped version, an
    /// app left to its own updater) are named after the detail. nil when
    /// nothing is listed as an upgrade.
    /// 0.9.8 (gauntlet F5): `unsupported` is the updates that need another
    /// OS; the summary leaves them out, but the Upgrades tab lists them, so
    /// they count as "not included" and the two totals agree.
    /// `waiting`: those held by Wait before upgrading, named on their own.
    public static func upgrades(_ s: StatusSummary, targets: [Package], unsupported: Int = 0, waiting: Int = 0) -> (String, String)? {
        let total = s.upgrades + unsupported
        let left = max(0, total - targets.count - waiting)
        if targets.isEmpty {
            if waiting > 0 {
                return (String(localized: "\(waiting) upgrades waiting", bundle: L10n.bundle),
                        left > 0 ? "(" + String(localized: "\(left) not included") + ")" : "")
            }
            guard total > 0 else { return nil }
            if total == 1 {
                return (String(localized: "1 upgrade not included", bundle: L10n.bundle), "")
            }
            return (String(localized: "\(total) upgrades not included", bundle: L10n.bundle), "")
        }
        guard let (ready, base) = upgrades(StatusSummary(packages: targets)) else { return nil }
        var detail = base
        if waiting > 0 { detail += " · " + String(localized: "\(waiting) waiting") }
        if left > 0 { detail += " · " + String(localized: "\(left) not included") }
        return (ready, detail)
    }

    /// ("5 upgrades ready", "(4 with bottles, 1 compiles)"), or nil when none.
    public static func upgrades(_ s: StatusSummary) -> (String, String)? {
        guard s.upgrades > 0 else { return nil }
        var detail = [String(localized: "\(s.upgradesWithBottle) with bottles")]
        if s.upgradesFromSource > 0 { detail.append(String(localized: "\(s.upgradesFromSource) compile", bundle: L10n.bundle)) }
        if s.upgradesReadyMade > 0 { detail.append(String(localized: "\(s.upgradesReadyMade) ready-made programs", bundle: L10n.bundle)) }
        if s.caskUpgrades > 0 { detail.append(String(localized: "\(s.caskUpgrades) casks", bundle: L10n.bundle)) }
        return (String(localized: "\(s.upgrades) upgrades ready", bundle: L10n.bundle), "(\(detail.joined(separator: ", ")))")
    }
}

/// The pinned panel's sentence under "Pinned at X".
public enum PinnedNote {
    public static func text(_ p: Package) -> String {
        // 0.9.8 (gauntlet F4): unpinning would not help; keep the real reason.
        if p.upgradeAvailable && p.upgradeUnsupportedHere {
            return String(localized: "\(p.currentVersion ?? String(localized: "A newer version")) is available, but it no longer supports macOS (it needs \(p.upgradeNeedsOS ?? "another system")). Unpinning won't make it upgrade.")
        }
        return p.upgradeAvailable
            ? String(localized: "\(p.currentVersion ?? String(localized: "A newer version")) is available, but this package is pinned: brew upgrade and Upgrade All skip it. Use Upgrade Anyway to unpin, upgrade, and pin it again, or unpin it to upgrade.")
            : String(localized: "brew won't upgrade it, and Upgrade All leaves it out.")
    }
}

/// 0.8.6 (UI details M3, L1): the detail pane's upgrade line, one whole
/// sentence. A pinned, skipped or held package says why Upgrade All leaves
/// it (it said "Upgrade ready" while the header and button didn't count it).
public enum UpgradeBanner {
    public static func text(_ p: Package) -> String {
        let from = p.installedVersion, to = p.currentVersion ?? "?"
        if p.upgradeUnsupportedHere && !p.pinned {
            return String(localized: "Newer version: \(from) → \(to). This update no longer supports macOS (it needs \(p.upgradeNeedsOS ?? "another system")). Pin \(p.name) to stop it being offered.")
        }
        if p.isUpgradeTarget { return String(localized: "Upgrade ready: \(from) → \(to)") }
        if p.pinned { return String(localized: "Newer version: \(from) → \(to) (pinned: upgrades leave it)") }
        if p.versionSkipped == true { return String(localized: "Newer version: \(from) → \(to) (you skipped this version)") }
        if let until = p.waitingUntil { return String(localized: "Newer version: \(from) → \(to) (waiting until \(WaitText.day(until)))") }
        if p.selfUpdateHeld == true { return String(localized: "Newer version: \(from) → \(to) (left to the app's own updater)") }
        return String(localized: "Upgrade ready: \(from) → \(to)")
    }
}

/// 0.8.6 (UI details M2): a sheet's height. Sheets had fixed heights up
/// to 620 pt, taller than the 480 pt minimum window (and at the default
/// size Adopt's buttons were cut off). Now each is its usual height when
/// the window has room, and shorter when it hasn't (its list scrolls, the
/// buttons stay), down to `minimum`.
public enum SheetHeight {
    public static let minimum: Double = 340
    /// Room left between the sheet's bottom and the window's.
    public static let margin: Double = 16

    public static func fit(_ ideal: Double, room: Double?) -> Double {
        guard let room, room > 0 else { return ideal }
        return min(ideal, max(minimum, room - margin))
    }
}

/// 0.8.8 (gauntlet 15): the run sheet (UpgradeSheet) in a short window.
/// A finished 15-step Restore was 721 pt tall in a 660 pt window, Done
/// below its edge: its chips now scroll past `chipsMaxHeight` (about five
/// rows), and the sheet is at most the window's room, its log shrinking
/// down to `logMinHeight` to fit.
public enum SessionSheetLayout {
    public static let chipsMaxHeight: Double = 140
    public static let logHeight: Double = 236
    public static let logMinHeight: Double = 96

    /// nil: no limit (the window hasn't laid out yet).
    public static func maxHeight(room: Double?) -> Double? {
        guard let room, room > 0 else { return nil }
        return max(SheetHeight.minimum, room - SheetHeight.margin)
    }
}

/// 0.8.6 (UI details M8): at the minimum window width (820 pt) the table's
/// columns couldn't fit beside a 272 pt detail pane: sizes lost digits
/// from the middle ("77…5"), a header read "Grö". Below 900 pt the pane
/// is 224 pt.
public enum DetailPaneWidth {
    public static let regular: Double = 272
    public static let narrow: Double = 224
    public static let narrowBelow: Double = 900

    public static func width(window: Double?) -> Double {
        guard let w = window, w < narrowBelow else { return regular }
        return narrow
    }
}

/// 0.8.6 (UI details L1): Discover's "Install … from source?" text, one
/// whole sentence per case for the translations.
public enum InstallCompileText {
    public static func message(name: String, intelbrew: Bool, deps: [String], estimate: String?) -> String {
        let names = deps.prefix(4).joined(separator: ", ")
        let n = deps.count
        var m: String
        switch (intelbrew, n) {
        case (true, 0): m = String(localized: "\(name) has no Intelbrew bottle for this Mac, so brew compiles it. That can take a long time on older Macs.")
        case (false, 0): m = String(localized: "\(name) has no bottle for this Mac, so brew compiles it. That can take a long time on older Macs.")
        case (true, 1): m = String(localized: "\(name) has no Intelbrew bottle for this Mac, so brew compiles it and 1 dependency (\(names)). That can take a long time on older Macs.")
        case (false, 1): m = String(localized: "\(name) has no bottle for this Mac, so brew compiles it and 1 dependency (\(names)). That can take a long time on older Macs.")
        case (true, _): m = String(localized: "\(name) has no Intelbrew bottle for this Mac, so brew compiles it and \(n) dependencies (\(names)). That can take a long time on older Macs.")
        case (false, _): m = String(localized: "\(name) has no bottle for this Mac, so brew compiles it and \(n) dependencies (\(names)). That can take a long time on older Macs.")
        }
        if let estimate { m += " " + String(localized: "It took \(estimate).") }
        return m
    }

    /// 0.9.4 (bug hunt R4): `brew info` didn't say whether `name` has a
    /// bottle (it failed or left it out): it may compile, or may not.
    public static func unverifiedMessage(name: String, intelbrew: Bool) -> String {
        intelbrew
            ? String(localized: "Tankard couldn't check whether \(name) has an Intelbrew bottle for this Mac. If it has none, brew compiles it, which can take a long time on older Macs.")
            : String(localized: "Tankard couldn't check whether \(name) has a bottle for this Mac. If it has none, brew compiles it, which can take a long time on older Macs.")
    }
}

/// The Intelbrew fork line in the status bar.
public struct ForkSummary: Equatable, Sendable {
    public enum Level: Sendable { case ok, warning, problem }
    public var level: Level
    public var text: String
    public var help: String

    public init(_ fork: ForkStatus) {
        let version = fork.brewVersion.map { "Homebrew \($0)" } ?? "Homebrew"
        let core = fork.coreOrigin ?? String(localized: "none (API mode)")
        help = "core: \(core)\(fork.coreBranch.map { " (\($0))" } ?? "")\nbrew: \(fork.brewOrigin ?? "unknown")"
            + (fork.brewNewestTag.map { "\nnewest brew tag: \($0) (\(fork.brewNewestTagSource ?? "local"))" } ?? "")
        if !fork.coreIsFork {
            level = .problem
            text = fork.coreTapPath == nil ? String(localized: "Core: API mode, not the Intelbrew fork") : String(localized: "Core: not the Intelbrew fork")
        } else if !fork.brewIsFork {
            level = .warning
            text = String(localized: "Core: Intelbrew fork · brew: upstream (\(version))")
        } else if fork.brewAtNewestTag == false, let newest = fork.brewNewestTag {
            level = .warning
            text = String(localized: "Intelbrew update available (\(version); \(newest) is out)")
        } else if fork.brewTag == nil {
            level = .warning
            text = String(localized: "Fork: not on a release tag (\(version))")
        } else {
            level = .ok
            text = String(localized: "Intelbrew is up to date (\(version))")
        }
    }
}

/// "just now", "2 min ago", "3 h ago", "2 days ago".
public func updatedAgo(_ date: Date, now: Date) -> String {
    let s = max(0, now.timeIntervalSince(date))
    switch s {
    case ..<60: return String(localized: "just now")
    case ..<3600: return String(localized: "\(Int(s / 60)) min ago")
    case ..<86400: return String(localized: "\(Int(s / 3600)) h ago")
    default:
        let d = Int(s / 86400)
        return String(localized: "\(d) days ago", bundle: L10n.bundle)
    }
}

public extension CatalogEntry {
    /// Discover's bottle badge colour.
    var badgeKind: BadgeKind {
        switch bottle {
        case .forThisMac, .intelbrew, .prebuilt: return .bottle
        case .fromSource: return .source
        case .cask: return .cask
        case .unknown: return .noBottle
        }
    }

    /// Discover's bottle badge text.
    var badgeLabel: String {
        switch bottle {
        case .forThisMac: return String(localized: "Bottle for your Mac")
        case .intelbrew: return String(localized: "Intelbrew bottle ✓")
        case .fromSource: return CompileWarning(context: .install).label
        case .cask: return String(localized: "Cask")
        case .prebuilt: return String(localized: "Downloads a ready-made program")
        case .unknown: return detailsLoaded ? String(localized: "Unknown") : String(localized: "Checking…")
        }
    }

    /// `brew install --formula homebrew/core/xz`
    var installDisplay: String { BrewCommands.display(BrewCommands.installArguments(for: self)) }
}

public extension UpgradePlan.Row {
    /// The badge of a plan row that compiles nothing: what brew will fetch.
    func badge(intelbrew: Bool) -> (kind: BadgeKind, label: String) {
        if package.kind == .cask { return (.cask, String(localized: "Cask")) }
        if package.prebuiltDownload == true, package.upgradeHasBottle != true {
            return (.bottle, String(localized: "Downloads a ready-made program"))
        }
        let ours = intelbrew && package.bottleURL.map { StatusClassifier.bottleOrigin(url: $0) } == .intelbrew
        return (.bottle, ours ? String(localized: "Intelbrew bottle") : String(localized: "Bottle"))
    }
}
