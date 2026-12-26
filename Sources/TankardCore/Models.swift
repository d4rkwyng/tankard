import Foundation

public enum PackageKind: String, Codable, Sendable, CaseIterable {
    case formula
    case cask
}

/// One status per installed package. Precedence when several apply:
/// newer > noBottle > source > bottle (formulae); newer > cask (casks).
public enum PackageStatus: String, Codable, Sendable, CaseIterable {
    /// Poured from a bottle.
    case bottle
    /// Built from source (including HEAD installs).
    case source
    /// Installed version is newer than the tap's current version (for example
    /// installed from Homebrew's API before switching core to a fork).
    case newer
    /// The current version has no bottle for this macOS/arch/Cellar, so an
    /// upgrade or reinstall would compile.
    case noBottle
    /// A cask (casks have no bottles; they install the vendor's app).
    case cask
}

/// Who built the bottle the current formula version would pour.
public enum BottleOrigin: String, Codable, Sendable {
    /// Bottle URL on github.com/d4rkwyng/intelbrew-core.
    case intelbrew
    /// Bottle URL on ghcr.io/v2/homebrew/core.
    case homebrew
    case other
}

public struct Package: Codable, Sendable, Identifiable, Equatable {
    /// "formula:<tap>/<name>" or "cask:<tap>/<token>", e.g. "formula:homebrew/core/xz".
    /// Use this, not `name`, as the key: short names can collide across kinds and taps.
    public var id: String
    public var kind: PackageKind
    public var name: String
    public var fullName: String
    public var tap: String?
    public var desc: String?

    public var status: PackageStatus
    /// Human label: "bottle", "Intelbrew bottle", "Homebrew bottle", "source",
    /// "newer", "no bottle", "cask".
    public var statusLabel: String

    /// Newest installed version (formulae: with `_N` revision).
    public var installedVersion: String
    /// Every installed keg version (formulae can have several).
    public var installedVersions: [String]
    /// The tap's current version (formulae: with `_N` revision). nil for a
    /// formula with no stable spec (HEAD-only).
    public var currentVersion: String?

    /// Installed on request (true) or only as a dependency (false). Casks: always true.
    public var requested: Bool
    public var pinned: Bool
    public var kegOnly: Bool?
    public var deprecated: Bool
    public var disabled: Bool

    /// Formulae: whether the newest installed keg was poured from a bottle. nil for casks or unknown.
    public var pouredFromBottle: Bool?
    /// Formulae: whether the current version has a pourable bottle for this platform. nil for casks.
    public var currentHasBottle: Bool?
    /// Formulae: bottle tag that would be poured for the current version ("sonoma", "all", ...).
    public var bottleTag: String?
    /// Formulae: who built the current version's bottle. Set only when the
    /// installed version equals the current version (otherwise what was poured
    /// is unknown: receipts don't record the bottle URL).
    public var bottleOrigin: BottleOrigin?
    /// Formulae: URL of the bottle the current version would pour (set with `bottleTag`).
    public var bottleURL: String?
    /// When the newest installed keg (or the cask) was installed, if brew recorded it.
    public var installedAt: Date?

    /// brew's own `outdated` flag from `brew info --json=v2 --installed`.
    public var upgradeAvailable: Bool
    /// Formulae with an upgrade: whether the upgrade pours a bottle (false = compiles). nil otherwise.
    public var upgradeHasBottle: Bool?
    /// Casks: the app updates itself (brew skips these in `outdated` unless --greedy).
    public var autoUpdates: Bool?
    /// Formulae this package needs: for a formula, the newest keg's receipt
    /// (recursive runtime dependencies), else its declared dependencies; for
    /// a cask, `depends_on` formulae. Names as brew gives them. nil only in
    /// reports written before Tankard 0.2.
    public var dependencies: [String]? = nil
    /// Casks: `depends_on` casks. nil for formulae.
    public var caskDependencies: [String]? = nil
    /// The formula's or cask's homepage, from `brew info`. nil in reports
    /// written before Tankard 0.3, or when brew gives none.
    public var homepage: String? = nil
    /// The GitHub project its download comes from (`urls.stable`, a cask's
    /// `url`), for "What's Changed". nil when it comes from elsewhere, and
    /// in older reports.
    public var github: GitHubProject? = nil
    /// 0.4: the formulae this one declares directly (receipt entries with
    /// `declared_directly`, in brew's order), for the dependency tree. nil
    /// for casks (their `dependencies` are already direct) and in reports
    /// written before Tankard 0.4.
    public var directDependencies: [String]? = nil
    /// Formulae: the tap's current version's declared dependencies (`brew
    /// info`'s `dependencies`). For an outdated formula these are the new
    /// version's, which can add names the installed receipt (`dependencies`)
    /// does not list. nil for casks, when brew gave none, and in older reports.
    public var currentDependencies: [String]? = nil
    /// 0.4: brew's caveats for this formula or cask (`$HOMEBREW_PREFIX`
    /// as brew writes it). nil when there are none.
    public var caveats: String? = nil
    /// 0.4: bytes on disk, from `brew info --sizes`. Filled in by the app,
    /// not by `tankard status`.
    public var diskBytes: Int64? = nil
    /// 0.4: open vulnerabilities from `brew vulns` (formulae only). nil when
    /// there is no scan result for it. Filled in by the app.
    public var vulnerabilities: [PackageVulnerability]? = nil
    /// 0.4: a cask upgrade that only `brew outdated --greedy` reports (it
    /// updates itself, or is `version :latest`). Filled in by the app when
    /// "Include self-updating apps" is on.
    public var selfUpdatingUpgrade: Bool? = nil
    /// 0.5, casks: where its apps are installed ("/Applications/Cursor.app")
    /// and the bundle ids it quits on uninstall, from `brew info`'s
    /// artifacts. nil for formulae and in reports written before 0.5.
    public var appPaths: [String]? = nil
    public var quitBundleIDs: [String]? = nil
    /// 0.9.13, casks: the bundle IDs its `uninstall signal` stanza names
    /// (the processes brew would signal on uninstall). Read to recognise a
    /// running app only; Tankard never sends a signal. nil when brew gave no
    /// artifacts, and in reports written before 0.9.13.
    public var signalBundleIDs: [String]? = nil
    /// 0.9.10, casks: brew's display name (`name[0]`, "Tailscale"), for
    /// words shown to the user. nil when brew gives none.
    public var displayName: String? = nil
    /// 0.6: brew's deprecation and disable details (dates, reason,
    /// replacement). nil when brew gives none, and in older reports.
    public var lifecycle: PackageLifecycle? = nil
    /// 0.6, formulae: why it's keg-only (`keg_only_reason`, in words), and
    /// whether a keg is linked into the prefix (`linked_keg`). nil for
    /// casks and in older reports.
    public var kegOnlyReason: String? = nil
    public var linked: Bool? = nil
    /// 0.6: the user chose "Skip this version" for exactly the version on
    /// offer. Filled in by the app; auto-update and the upgrade counts
    /// leave it out, a manual Upgrade still works.
    public var versionSkipped: Bool? = nil
    /// "Wait before upgrading": the version on offer is held until then.
    /// Filled in by the app, only for a package nothing else holds; the
    /// upgrade counts, Upgrade All and auto-update leave it out, a manual
    /// Upgrade still works.
    public var waitingUntil: Date? = nil
    /// 0.8, casks that update themselves: the user chose "App updates
    /// itself" for this one, so Upgrade all, the counts and auto-update
    /// leave its upgrade out (a manual Upgrade still works). Filled in by
    /// the app.
    public var selfUpdateHeld: Bool? = nil
    /// 0.8, casks: the suite folders it installs ("/Applications/KiCad")
    /// and whether it runs a `.pkg` installer, from `brew info`'s
    /// artifacts (with `appPaths`, what decides whether a change touches
    /// apps). nil for formulae and in reports written before 0.8.
    public var suitePaths: [String]? = nil
    public var installsPkg: Bool? = nil
    /// 0.8.3, casks: an `installer` script that brew runs with sudo
    /// (`installer script: {…, sudo: true}`). With `installsPkg`, what says
    /// a change needs the administrator password. nil for formulae, when
    /// brew gave no artifacts, and in older reports.
    public var sudoInstaller: Bool? = nil
    /// 0.8.8 (gauntlet 3, B2), casks: its `uninstall` stanza has a step brew
    /// runs with sudo (`CaskUninstallSudo`): a launchctl service, a pkg
    /// receipt, a kernel extension, or files in a system folder. An upgrade
    /// runs the old version's uninstall, so it asks for the password too
    /// (hiddenbar: brew's `sudo launchctl list`). nil for formulae, when brew
    /// gave no artifacts, and in older reports.
    public var sudoUninstall: Bool? = nil
    /// 0.8.4, casks: the kinds of `artifacts` stanza it has ("app",
    /// "font", "binary", "pkg", …; not uninstall/zap/flight blocks), for
    /// the detail pane's "installs …" line (`CaskContents`). nil for
    /// formulae, when brew gave no artifacts, and in older reports.
    public var caskArtifacts: [String]? = nil
    /// 0.8.5, casks: what ties an app on disk to this cask besides
    /// `appPaths` (receipts, uninstall paths, ids), for Adopt Apps. nil for
    /// formulae, when brew gave no artifacts, and in older reports.
    public var caskOwnership: CaskAppOwnership? = nil
    /// 0.8.6 (walkthrough M1): brew can't load this installed package (an
    /// untrusted or renamed tap), so `brew info --installed` leaves it out
    /// and Tankard found it in the Cellar or Caskroom instead. brew's
    /// reason, or "" when brew gave none. nil for every readable package.
    public var unreadable: String? = nil
    /// 0.9.8, formulae: the version on offer needs another operating system
    /// ("Linux"), from `requirements` in `brew info` (hcxtools 8.1.0). Set
    /// only for an outdated package; its upgrade can't work on a Mac.
    public var upgradeNeedsOS: String? = nil
    /// 0.8.6 (VM test L3): an install from a tap formula that downloads a
    /// ready-made program (no bottle, nothing compiles).
    public var prebuiltDownload: Bool? = nil
    /// Casks: the installed app bundle's short and build versions
    /// (`bundle_short_version`, `bundle_version` in `brew info`). An app
    /// that updates itself moves these, not `installedVersion` (Homebrew's
    /// receipt). nil for formulae, when brew gives none, and in older
    /// reports.
    public var bundleShortVersion: String? = nil
    public var bundleVersion: String? = nil
    /// Homebrew `conflicts_with` names. nil in older reports.
    public var conflictsWith: [String]? = nil
    public var conflictsWithReasons: [String]? = nil
    /// Formula needs Linux for a normal install.
    public var requiresLinux: Bool? = nil
    public var macosMinimum: String? = nil
    public var macosMaximum: String? = nil
    public var macosExact: [String]? = nil
    public var requiredArch: [String]? = nil
    /// Cask needs Rosetta 2 on Apple silicon (`caveats_rosetta` or Intel-only).
    public var caveatsRosetta: Bool? = nil
    /// Formula defines a `post_install` step.
    public var hasPostInstall: Bool? = nil
    public var supportedPlatforms: [String]? = nil
    /// An uninstall step's copy only: the user confirmed "Also remove its
    /// settings and data" for exactly this list, so the step runs with
    /// `--zap`. Never set on a package of the list; without it an uninstall
    /// is a plain one.
    public var confirmedZap: ZapPlan? = nil
    /// An uninstall step's copy only: an earlier uninstall stopped partway
    /// in exactly this state, and the user confirmed to finish it.
    public var confirmedFinish: HalfRemovedCask? = nil
    /// The ids this package had before Homebrew renamed it, so what was
    /// saved under one (a skipped version) can follow. nil: never renamed.
    public var formerIDs: [String]? = nil

    /// A placeholder row for a sheet run that isn't about one package
    /// (`brew cleanup`). Not a real package: its id starts with "command:".
    public static func command(_ title: String) -> Package {
        Package(id: "command:\(title)", kind: .formula, name: title, fullName: title, tap: nil, desc: nil,
                status: .bottle, statusLabel: "", installedVersion: "", installedVersions: [], currentVersion: nil,
                requested: true, pinned: false, kegOnly: nil, deprecated: false, disabled: false,
                pouredFromBottle: nil, currentHasBottle: nil, bottleTag: nil, bottleOrigin: nil, bottleURL: nil,
                installedAt: nil, upgradeAvailable: false, upgradeHasBottle: true, autoUpdates: nil)
    }
}

public extension Package {
    /// 0.9.8: the version on offer no longer supports macOS (it needs Linux).
    var upgradeUnsupportedHere: Bool { upgradeAvailable && upgradeNeedsOS != nil }

    /// 0.8.5: Remove Unused Dependencies' first step when some are kept:
    /// `brew tab --installed-on-request` for those (their names in `desc`).
    static let autoremoveKeepID = "command:keep"

    static func autoremoveKeep(_ names: [String]) -> Package {
        var p = command("brew tab --installed-on-request")
        p.id = autoremoveKeepID
        p.desc = names.joined(separator: " ")
        return p
    }

    /// The names an `autoremoveKeep` row keeps.
    var autoremoveKeptNames: [String]? {
        id == Self.autoremoveKeepID ? (desc ?? "").split(separator: " ").map(String.init) : nil
    }
}

public struct StatusSummary: Codable, Sendable, Equatable {
    public var installed: Int
    public var formulae: Int
    public var casks: Int
    /// status == bottle
    public var bottled: Int
    /// status == bottle and bottleOrigin == intelbrew
    public var intelbrewBottled: Int
    public var source: Int
    public var newer: Int
    public var noBottle: Int
    /// Formulae with an upgrade, plus outdated casks.
    public var upgrades: Int
    /// Formula upgrades that pour a bottle.
    public var upgradesWithBottle: Int
    /// Formula upgrades that would compile.
    public var upgradesFromSource: Int
    public var caskUpgrades: Int
    /// Formula upgrades that download a ready-made program: no bottle, and
    /// nothing compiles. What the other three leave of `upgrades`.
    public var upgradesReadyMade: Int { max(0, upgrades - upgradesWithBottle - upgradesFromSource - caskUpgrades) }
    public var requested: Int
    public var dependencies: Int

    public init(packages: [Package]) {
        func count(_ p: (Package) -> Bool) -> Int { packages.lazy.filter(p).count }
        installed = packages.count
        formulae = count { $0.kind == .formula }
        casks = count { $0.kind == .cask }
        bottled = count { $0.status == .bottle }
        intelbrewBottled = count { $0.status == .bottle && $0.bottleOrigin == .intelbrew }
        source = count { $0.status == .source }
        newer = count { $0.status == .newer }
        noBottle = count { $0.status == .noBottle }
        // 0.9.8: an update that needs another OS is not actionable, so it is
        // not counted (the banner and row menu still say why).
        upgrades = count { $0.upgradeAvailable && !$0.upgradeUnsupportedHere }
        upgradesWithBottle = count { $0.upgradeAvailable && !$0.upgradeUnsupportedHere && $0.kind == .formula && $0.upgradeHasBottle == true }
        upgradesFromSource = count { $0.upgradeAvailable && !$0.upgradeUnsupportedHere && $0.kind == .formula && $0.upgradeHasBottle != true && $0.prebuiltDownload != true }
        caskUpgrades = count { $0.upgradeAvailable && !$0.upgradeUnsupportedHere && $0.kind == .cask }
        requested = count { $0.requested }
        dependencies = count { !$0.requested }
    }

    /// "142 installed · 128 bottled · 9 source · 5 newer · 5 upgrades (4 with bottles)".
    /// Segments for no-bottle, casks, compiling upgrades and cask upgrades
    /// appear only when non-zero, so the status segments always add up to
    /// "installed".
    public var line: String {
        var parts = ["\(installed) installed", "\(bottled) bottled", "\(source) unbottled", "\(newer) newer"]
        if noBottle > 0 { parts.append("\(noBottle) no bottle") }
        // A cask newer than its tap is counted as newer, not here too.
        let otherCasks = installed - bottled - source - newer - noBottle
        if otherCasks > 0 { parts.append("\(otherCasks) casks") }
        var detail = ["\(upgradesWithBottle) with bottles"]
        if upgradesFromSource > 0 { detail.append("\(upgradesFromSource) compile") }
        if upgradesReadyMade > 0 { detail.append("\(upgradesReadyMade) ready-made") }
        if caskUpgrades > 0 { detail.append("\(caskUpgrades) casks") }
        parts.append("\(upgrades) upgrades (\(detail.joined(separator: ", ")))")
        return parts.joined(separator: " · ")
    }
}

/// Where Homebrew/brew and homebrew/core point, read from their git checkouts.
public struct ForkStatus: Codable, Sendable, Equatable {
    /// homebrew/core tap checkout; nil when brew runs in API mode (no local core tap).
    public var coreTapPath: String?
    public var coreOrigin: String?
    public var coreBranch: String?
    public var coreIsFork: Bool
    public var brewRepository: String
    public var brewOrigin: String?
    public var brewIsFork: Bool
    /// `git describe --tags` of Homebrew/brew ("7.0.14", or "7.0.10-16-g41f40de" between tags).
    public var brewVersion: String?
    /// The release tag HEAD sits exactly on, if any.
    public var brewTag: String?
    /// Newest N.N.N tag known locally (or on the remote when checked with --remote).
    public var brewNewestTag: String?
    /// "local" or "remote": where brewNewestTag came from.
    public var brewNewestTagSource: String?
    /// brewTag == brewNewestTag. nil when either is unknown.
    public var brewAtNewestTag: Bool?

    public init(coreTapPath: String? = nil, coreOrigin: String? = nil, coreBranch: String? = nil,
                coreIsFork: Bool = false, brewRepository: String, brewOrigin: String? = nil,
                brewIsFork: Bool = false, brewVersion: String? = nil, brewTag: String? = nil,
                brewNewestTag: String? = nil, brewNewestTagSource: String? = nil, brewAtNewestTag: Bool? = nil) {
        self.coreTapPath = coreTapPath
        self.coreOrigin = coreOrigin
        self.coreBranch = coreBranch
        self.coreIsFork = coreIsFork
        self.brewRepository = brewRepository
        self.brewOrigin = brewOrigin
        self.brewIsFork = brewIsFork
        self.brewVersion = brewVersion
        self.brewTag = brewTag
        self.brewNewestTag = brewNewestTag
        self.brewNewestTagSource = brewNewestTagSource
        self.brewAtNewestTag = brewAtNewestTag
    }
}

public struct HostInfo: Codable, Sendable, Equatable {
    public var brewPath: String
    public var prefix: String
    public var repository: String
    public var platform: BottlePlatform
    public var bottleTag: String?
}

/// Everything `tankard status --json` prints. schemaVersion bumps on any
/// breaking change; fields are only ever added within a version.
public struct StatusReport: Codable, Sendable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var generatedAt: Date
    public var host: HostInfo
    public var intelbrew: IntelbrewDetection
    public var fork: ForkStatus
    public var summary: StatusSummary
    public var packages: [Package]
    /// Wall-clock milliseconds per step ("detect", "info", "git", "total").
    public var timingsMs: [String: Int]
    /// Non-fatal problems (a brew call that failed, unreadable git checkout, ...).
    public var warnings: [String]
    /// Not stored: whether this read saw every installed package (see
    /// `InventoryHealth`). A report loaded from the cache never claims it.
    public var inventoryComplete = false

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, generatedAt, host, intelbrew, fork, summary, packages, timingsMs, warnings
    }

    public init(generatedAt: Date, host: HostInfo, intelbrew: IntelbrewDetection, fork: ForkStatus,
                packages: [Package], timingsMs: [String: Int] = [:], warnings: [String] = []) {
        self.schemaVersion = Self.currentSchemaVersion
        self.generatedAt = generatedAt
        self.host = host
        self.intelbrew = intelbrew
        self.fork = fork
        self.summary = StatusSummary(packages: packages)
        self.packages = packages
        self.timingsMs = timingsMs
        self.warnings = warnings
    }

    public static func jsonEncoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        e.dateEncodingStrategy = .iso8601
        return e
    }

    public static func jsonDecoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
}
