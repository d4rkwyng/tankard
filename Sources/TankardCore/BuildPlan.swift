import Foundation

// One classification for "will this compile?", shared by the upgrade sheet,
// the Upgrades filter and Discover (v0.3). Everything here is pure.

/// How brew would get a formula onto this Mac.
public enum BuildMethod: Sendable, Equatable {
    /// Pours a bottle (whose, when known).
    case bottle(BottleOrigin?)
    /// No usable bottle: brew compiles from source.
    case compile
    /// Not known yet (Discover before brew info or the tap scan answered).
    case unknown
    /// Casks, and packages with nothing to install (no upgrade pending).
    case notApplicable
    /// No bottle, but the formula downloads a ready-made program.
    case prebuilt

    public var compiles: Bool { self == .compile }
}

/// Seconds a formula usually takes to build on this kind of Mac.
///
/// In Intelbrew mode the app uses `BuildTimeSource` (Intelbrew's
/// build-times.json, fetched when a compile warning is shown); otherwise
/// `NoBuildTimeEstimates`.
public protocol BuildTimeEstimating: Sendable {
    /// nil when unknown.
    func estimatedSeconds(forFormula name: String) -> Double?
}

/// The default: no estimates.
public struct NoBuildTimeEstimates: BuildTimeEstimating {
    public init() {}
    public func estimatedSeconds(forFormula name: String) -> Double? { nil }
}

/// A fixed map (tests, and the shape a future JSON file would decode into).
public struct BuildTimeTable: BuildTimeEstimating, Decodable {
    public var seconds: [String: Double]
    public init(seconds: [String: Double]) { self.seconds = seconds }
    public func estimatedSeconds(forFormula name: String) -> Double? { seconds[name] }
}

/// The orange "this compiles" mark.
public struct CompileWarning: Sendable, Equatable {
    public enum Context: Sendable { case upgrade, install }

    public var context: Context
    /// Present only when an estimator knew this formula.
    public var estimatedSeconds: Double?
    /// Set when this package has a bottle, but upgrading it would install
    /// or upgrade this dependency from source.
    public var dependencyName: String?

    public init(context: Context, estimatedSeconds: Double? = nil, dependencyName: String? = nil) {
        self.context = context
        self.estimatedSeconds = estimatedSeconds
        self.dependencyName = dependencyName
    }

    /// "No bottle: will compile from source" (upgrades) or
    /// "No bottle: compiles" (Discover rows and badges). A bottled upgrade
    /// that would still compile a dependency names that dependency.
    public var label: String {
        if context == .upgrade, let dependencyName {
            return String(localized: "its dependency \(dependencyName) would compile from source")
        }
        return context == .upgrade ? String(localized: "No bottle: will compile from source") : String(localized: "No bottle: compiles")
    }

    /// "at least ~25 min on the Intelbrew builder", or nil without an
    /// estimate. Rounded up, and never a precise single number: the builder
    /// is a fast Mac, older Macs take longer.
    public var estimateText: String? {
        // Finite and below ~116 days, or no estimate: Int() traps on huge values.
        guard let s = estimatedSeconds, s.isFinite, s > 0, s < 1e7 else { return nil }
        let min = Int((s / 60).rounded(.up))
        let amount = min >= 90 ? String(localized: "~\(String(Int((s / 3600).rounded(.up)))) h") : String(localized: "~\(max(1, min)) min")
        return String(localized: "at least \(amount) on the Intelbrew builder")
    }

    /// The label plus the estimate when there is one.
    public var text: String {
        estimateText.map { "\(label) (\($0))" } ?? label
    }
}

public struct CompileClassifier: Sendable {
    public var estimator: BuildTimeEstimating

    public init(estimator: BuildTimeEstimating = NoBuildTimeEstimates()) {
        self.estimator = estimator
    }

    /// What `brew upgrade` would do for an installed package. Uses
    /// `upgradeHasBottle` from the status report.
    public func upgradeMethod(_ p: Package) -> BuildMethod {
        guard p.kind == .formula, p.upgradeAvailable else { return .notApplicable }
        if p.upgradeHasBottle == true {
            return .bottle(p.bottleURL.map { StatusClassifier.bottleOrigin(url: $0) })
        }
        if p.prebuiltDownload == true { return .prebuilt }
        return .compile
    }

    /// What `brew install` would do for a Discover entry.
    public func installMethod(_ e: CatalogEntry) -> BuildMethod {
        switch e.bottle {
        case .cask: return .notApplicable
        case .prebuilt: return .prebuilt
        case .unknown: return .unknown
        case .fromSource: return .compile
        case .intelbrew: return .bottle(.intelbrew)
        case .forThisMac: return .bottle(e.bottleURL.map { StatusClassifier.bottleOrigin(url: $0) })
        }
    }

    public func upgradeWarning(_ p: Package) -> CompileWarning? {
        // 0.9.8: an update that needs Linux is not built from source here.
        guard !p.upgradeUnsupportedHere, upgradeMethod(p).compiles else { return nil }
        return CompileWarning(context: .upgrade, estimatedSeconds: estimator.estimatedSeconds(forFormula: p.name))
    }

    /// The upgrade-plan and bottle-only warning: the formula's own missing
    /// bottle, or a dependency `brew upgrade` would install or upgrade from
    /// source. Casks never compile. `inventory` is every installed (or
    /// looked-up) package, not only the ones being upgraded: a current
    /// mid-graph formula still has to be followed to a compiling dependency.
    public func upgradeWarning(_ p: Package, among inventory: [Package]) -> CompileWarning? {
        if let own = upgradeWarning(p) { return own }
        guard p.kind == .formula, p.upgradeAvailable, !p.upgradeUnsupportedHere else { return nil }
        let graph = DependencyGraph(inventory)
        let compiles: (Package) -> Bool = { self.upgradeMethod($0).compiles }
        if let name = UpgradeCompileGraph.compilingDependency(of: p, graph: graph, compiles: compiles) {
            return CompileWarning(context: .upgrade, dependencyName: name)
        }
        return nil
    }

    public func installWarning(_ e: CatalogEntry) -> CompileWarning? {
        guard installMethod(e).compiles else { return nil }
        return CompileWarning(context: .install, estimatedSeconds: estimator.estimatedSeconds(forFormula: e.name))
    }

    /// Splits an upgrade list into (pours a bottle or is a cask, compiles).
    /// Uses each package's own bottle only. Prefer `partitionUpgrades(_:among:)`
    /// for the bottle-only plan: a bottled formula whose upgrade would
    /// compile a dependency belongs on the compiling side.
    public func partitionUpgrades(_ packages: [Package]) -> (bottled: [Package], compiling: [Package]) {
        partitionUpgrades(packages, among: packages)
    }

    /// Splits an upgrade list using the full inventory so a bottled package
    /// is treated as compiling when `brew upgrade` would install or upgrade
    /// an unbottled dependency.
    public func partitionUpgrades(_ packages: [Package], among inventory: [Package]) -> (bottled: [Package], compiling: [Package]) {
        var a: [Package] = [], b: [Package] = []
        for p in packages {
            // Own missing bottle stays on the compiling side even when the
            // plan warning is hidden (an upgrade that needs Linux). A
            // bottled formula joins it when the graph would compile.
            if upgradeMethod(p).compiles || upgradeWarning(p, among: inventory) != nil {
                b.append(p)
            } else {
                a.append(p)
            }
        }
        return (a, b)
    }

    /// Dependencies of `entry` that installing it would also compile: not
    /// installed, no bottle. Walks the graph: a formula that compiles needs
    /// its build dependencies too; one that pours a bottle needs only its
    /// runtime dependencies. Dependencies `lookup` can't find are skipped
    /// (counted in `unknown`). Sorted by name.
    public func dependenciesThatCompile(_ entry: CatalogEntry,
                                        lookup: (String) -> CatalogEntry?,
                                        isInstalled: (CatalogEntry) -> Bool) -> (compiling: [CatalogEntry], unknown: [String]) {
        var seen: Set<String> = [entry.id]
        var compiling: [CatalogEntry] = []
        var unknown: [String] = []
        var queue = Self.needs(entry, compiles: installMethod(entry).compiles)
        while !queue.isEmpty {
            let name = queue.removeFirst()
            guard let dep = lookup(name) else {
                if !unknown.contains(name) { unknown.append(name) }
                continue
            }
            guard seen.insert(dep.id).inserted, !isInstalled(dep) else { continue }
            let compiles = installMethod(dep).compiles
            if compiles { compiling.append(dep) }
            queue += Self.needs(dep, compiles: compiles)
        }
        return (compiling.sorted { $0.name < $1.name }, unknown)
    }

    static func needs(_ e: CatalogEntry, compiles: Bool) -> [String] {
        compiles ? e.dependencies + e.buildDependencies : e.dependencies
    }
}

// MARK: replace a source build with a bottle

/// A formula built from source whose installed version has a bottle this
/// Mac can pour: `brew reinstall --force-bottle` swaps the build for it.
public enum BottleReplacement {
    /// Eligible: a formula, not poured from a bottle (the receipt says so,
    /// not merely unknown), not a HEAD install, installed version equal to
    /// the current one (otherwise it's an upgrade, not a reinstall), no
    /// upgrade pending, and the current version has a usable bottle here.
    ///
    /// 0.9.11: pkgconf is excluded where `pkgconfSwapWouldLoop` (below).
    public static func isEligible(_ p: Package) -> Bool {
        isEligible(p, runningMacOSMajor: currentMacOSMajor)
    }

    /// Injectable OS major for tests (no default, so `isEligible` stays usable as a plain function reference).
    public static func isEligible(_ p: Package, runningMacOSMajor: Int) -> Bool {
        baseEligible(p) && !pkgconfSwapWouldLoop(p, runningMacOSMajor: runningMacOSMajor)
    }

    public static var currentMacOSMajor: Int { ProcessInfo.processInfo.operatingSystemVersion.majorVersion }

    static func baseEligible(_ p: Package) -> Bool {
        guard p.kind == .formula, p.pouredFromBottle == false, p.currentHasBottle == true else { return false }
        guard !p.upgradeAvailable, p.status == .source else { return false }
        guard !BrewVersion(p.installedVersion).isHead, let current = p.currentVersion else { return false }
        return p.installedVersion == current
    }

    /// Homebrew's `extend/os/mac/pkgconf.rb` (`macos_sdk_mismatch`) compares
    /// the installed pkgconf's Tab `built_on.os_version` major with the
    /// running macOS major, and `brew upgrade` / `brew update-report` then
    /// rebuild pkgconf from source ("Reinstalled pkgconf due to macOS version
    /// mismatch"). Swapping in a bottle built for another major (Intelbrew's
    /// only pkgconf bottle is Sonoma, 14) would be undone by the next
    /// upgrade, forever, so Tankard does not offer it.
    ///
    /// Which major: the bottle's own build major, read from its tag
    /// ("sonoma" = 14), because a poured keg's `built_on` is the builder's
    /// OS. `brew info --json=v2` carries no `built_on` for the installed
    /// keg (checked in brew's formula.rb), and the currently installed
    /// keg was produced on this Mac, so its `built_on` matches; the
    /// question is only what the swap would install. Tags with no macOS
    /// ("all", or none) never mismatch.
    ///
    /// Brew's early return: `macos_sdk_mismatch` does nothing on an outdated
    /// release (`self < HOMEBREW_MACOS_OLDEST_SUPPORTED`, 15 in brew 7.0.14)
    /// or a prerelease (`self >= HOMEBREW_MACOS_NEWEST_UNSUPPORTED`, 28).
    /// Only the lower bound is mirrored. When brew raises it, Tankard just
    /// withholds a swap on a macOS brew no longer checks: harmless. The upper
    /// bound is deliberately not mirrored: brew raises it every year, and a
    /// stale copy would re-offer the swap on the newly supported macOS and
    /// bring the loop back. Withholding a pkgconf swap on a prerelease costs
    /// nothing.
    /// `runningMacOSMajor` is injectable for tests.
    public static func pkgconfSwapWouldLoop(_ p: Package, runningMacOSMajor: Int) -> Bool {
        guard p.kind == .formula, p.name == "pkgconf" else { return false }
        guard runningMacOSMajor >= brewOldestSupportedMacOSMajor else { return false }
        return bottleMajorDiffers(p, from: runningMacOSMajor)
    }

    static let brewOldestSupportedMacOSMajor = 15

    /// The one line the build list and detail pane show instead of an offer:
    /// set only when the swap would otherwise have been offered.
    /// 0.9.15: the receipt does not say the keg was built from source, so
    /// the note names the bottle's macOS and why Tankard leaves pkgconf
    /// unbottled.
    public static func stayBuiltNote(_ p: Package) -> String? { stayBuiltNote(p, runningMacOSMajor: currentMacOSMajor) }

    public static func stayBuiltNote(_ p: Package, runningMacOSMajor: Int) -> String? {
        guard baseEligible(p), pkgconfSwapWouldLoop(p, runningMacOSMajor: runningMacOSMajor) else { return nil }
        guard let tag = p.bottleTag, let (_, version) = BottlePlatform.parse(tag: tag) else { return nil }
        let osName = bottleOSName(tag)
        return String(localized: "The available bottle is for another macOS version (\(osName), macOS \(version)). Homebrew rebuilds pkgconf on this macOS after upgrades, so Tankard leaves it unbottled.")
    }

    /// "sonoma" from "sonoma" or "arm64_sonoma".
    static func bottleOSName(_ tag: String) -> String {
        if tag.hasPrefix("arm64_") { return String(tag.dropFirst("arm64_".count)) }
        if tag.hasPrefix("x86_64_") { return String(tag.dropFirst("x86_64_".count)) }
        return tag
    }

    /// True when the bottle's tag names a macOS whose major differs from
    /// `major`. Tags without a macOS (nil, "all") never differ.
    static func bottleMajorDiffers(_ p: Package, from major: Int) -> Bool {
        guard let tag = p.bottleTag, let (_, version) = BottlePlatform.parse(tag: tag) else { return false }
        // "10.15" style versions: the major is "10".
        let tagMajor = Int(version.split(separator: ".").first ?? "") ?? major
        return tagMajor != major
    }

    /// Whose bottle it would pour (from the current version's bottle URL).
    public static func origin(_ p: Package) -> BottleOrigin? {
        p.bottleURL.map { StatusClassifier.bottleOrigin(url: $0) }
    }

    /// "Intelbrew bottle available" in Intelbrew mode when the bottle is on
    /// intelbrew-core, otherwise "Bottle available".
    public static func badge(_ p: Package, intelbrewMode: Bool) -> String {
        intelbrewMode && origin(p) == .intelbrew ? String(localized: "Intelbrew bottle available") : String(localized: "Bottle available")
    }

    /// `brew reinstall --force-bottle --formula homebrew/core/vim`.
    /// `--force-bottle` (checked in `brew reinstall --help`, brew 7.0.14)
    /// makes brew pour even when the keg was built with options; `--formula`
    /// and the tap-qualified name keep a same-named cask out of it.
    public static func arguments(qualifiedName: String) -> [String] {
        ["reinstall", "--force-bottle", "--formula"] + BrewOperand.one(qualifiedName)
    }
}
