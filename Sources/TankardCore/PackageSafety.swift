import Foundation

/// Safety and compatibility notices from Homebrew JSON (`conflicts_with`,
/// Linux / macOS / arch constraints, Rosetta, `post_install`). Pure: no I/O.
public enum PackageSafety {
    public struct Conflict: Sendable, Equatable {
        public var name: String
        public var reason: String?
        /// The conflicting package is already installed.
        public var installed: Bool
        /// The conflicting package is also in this install action.
        public var inInstallAction: Bool

        public init(name: String, reason: String? = nil, installed: Bool = false, inInstallAction: Bool = false) {
            self.name = name
            self.reason = reason
            self.installed = installed
            self.inInstallAction = inInstallAction
        }
    }

    public enum Notice: Sendable, Equatable {
        case conflicts([Conflict])
        case declaredConflicts([String])
        case linuxOnly
        case unsupportedMacOS(required: String, current: String, tooOld: Bool)
        case unsupportedArch(required: [String], current: String)
        case needsRosetta
        case postInstall
    }

    /// Metadata a formula or cask carries for the notices.
    public struct Metadata: Sendable, Equatable {
        public var name: String
        public var fullName: String
        public var tap: String?
        public var kind: PackageKind
        public var conflictsWith: [String]
        public var conflictsWithReasons: [String]
        public var requiresLinux: Bool
        public var macosMinimum: String?
        public var macosMaximum: String?
        public var macosExact: [String]
        public var requiredArch: [String]
        public var caveatsRosetta: Bool
        public var hasPostInstall: Bool
        public var supportedPlatforms: [String]

        public init(name: String, fullName: String, tap: String?, kind: PackageKind,
                    conflictsWith: [String] = [], conflictsWithReasons: [String] = [],
                    requiresLinux: Bool = false, macosMinimum: String? = nil, macosMaximum: String? = nil,
                    macosExact: [String] = [], requiredArch: [String] = [], caveatsRosetta: Bool = false,
                    hasPostInstall: Bool = false, supportedPlatforms: [String] = []) {
            self.name = name
            self.fullName = fullName
            self.tap = tap
            self.kind = kind
            self.conflictsWith = conflictsWith
            self.conflictsWithReasons = conflictsWithReasons
            self.requiresLinux = requiresLinux
            self.macosMinimum = macosMinimum
            self.macosMaximum = macosMaximum
            self.macosExact = macosExact
            self.requiredArch = requiredArch
            self.caveatsRosetta = caveatsRosetta
            self.hasPostInstall = hasPostInstall
            self.supportedPlatforms = supportedPlatforms
        }
    }

    public static func metadata(from f: BrewInfoJSON.Formula) -> Metadata {
        let macos = f.macosRequirement?.version
        return Metadata(name: f.name, fullName: f.fullName, tap: f.tap, kind: .formula,
                        conflictsWith: f.conflictsWith, conflictsWithReasons: f.conflictsWithReasons,
                        requiresLinux: f.requiresLinux, macosMinimum: macos, macosMaximum: f.macosMaximum,
                        requiredArch: f.requiredArch,
                        hasPostInstall: f.hasPostInstall)
    }

    public static func metadata(from c: BrewInfoJSON.Cask) -> Metadata {
        let macos = c.dependsOn?.macos ?? BrewInfoJSON.Cask.MacOSConstraint()
        return Metadata(name: c.token, fullName: c.fullToken, tap: c.tap, kind: .cask,
                        conflictsWith: c.conflictsWith,
                        macosMinimum: macos.minimum, macosMaximum: macos.maximum, macosExact: macos.exact,
                        requiredArch: c.dependsOn?.arch ?? [], caveatsRosetta: c.caveatsRosetta,
                        supportedPlatforms: c.supportedPlatforms)
    }

    /// Notices for Discover / package details. Empty when nothing applies.
    public static func notices(_ meta: Metadata, platform: BottlePlatform?,
                               installed: [Package], alsoInstalling: [String] = []) -> [Notice] {
        var out: [Notice] = []
        let hits = conflicts(meta, installed: installed, alsoInstalling: alsoInstalling)
        let blocking = hits.filter { $0.installed || $0.inInstallAction }
        if !blocking.isEmpty {
            out.append(.conflicts(blocking))
        } else if !meta.conflictsWith.isEmpty {
            out.append(.declaredConflicts(meta.conflictsWith))
        }
        if meta.requiresLinux { out.append(.linuxOnly) }
        if let platform {
            if let mac = macosNotice(meta, current: platform.macOSVersion) { out.append(mac) }
            if needsRosetta(meta, platform: platform) {
                out.append(.needsRosetta)
            } else if let arch = archNotice(meta, platform: platform) {
                out.append(arch)
            }
        } else if meta.caveatsRosetta {
            out.append(.needsRosetta)
        }
        if meta.hasPostInstall { out.append(.postInstall) }
        return out
    }

    /// Install asks first when a conflict or an unsupported platform applies.
    /// Rosetta and post-install are notices only.
    public static func installNeedsConfirmation(_ meta: Metadata, platform: BottlePlatform?,
                                                installed: [Package], alsoInstalling: [String] = []) -> Bool {
        notices(meta, platform: platform, installed: installed, alsoInstalling: alsoInstalling).contains { n in
            switch n {
            case .conflicts, .linuxOnly, .unsupportedMacOS, .unsupportedArch: return true
            case .declaredConflicts, .needsRosetta, .postInstall: return false
            }
        }
    }

    public static func conflicts(_ meta: Metadata, installed: [Package], alsoInstalling: [String] = []) -> [Conflict] {
        meta.conflictsWith.enumerated().map { i, name in
            let reason = i < meta.conflictsWithReasons.count ? BrewInfoJSON.Formula.nonEmpty(meta.conflictsWithReasons[i]) : nil
            let hit = installed.first { names(name, package: $0) && !isSelf(meta, $0) }
            let inAction = alsoInstalling.contains { actionName in
                actionName == name || actionName.hasSuffix("/" + name) || name.hasSuffix("/" + actionName)
            }
            return Conflict(name: hit?.name ?? name, reason: reason, installed: hit != nil, inInstallAction: inAction)
        }
    }

    static func macosNotice(_ meta: Metadata, current: String) -> Notice? {
        if !meta.macosExact.isEmpty {
            let ok = meta.macosExact.contains { BottlePlatform.compareOSVersions(current, $0) == 0
                || current.split(separator: ".").first == $0.split(separator: ".").first }
            if !ok {
                return .unsupportedMacOS(required: meta.macosExact.joined(separator: ", "), current: current, tooOld: false)
            }
        }
        if let min = meta.macosMinimum, BottlePlatform.compareOSVersions(current, min) < 0 {
            return .unsupportedMacOS(required: min, current: current, tooOld: true)
        }
        if let max = meta.macosMaximum, BottlePlatform.compareOSVersions(current, max) > 0 {
            return .unsupportedMacOS(required: max, current: current, tooOld: false)
        }
        return nil
    }

    static func needsRosetta(_ meta: Metadata, platform: BottlePlatform) -> Bool {
        guard platform.arch == .arm64 else { return false }
        if meta.caveatsRosetta { return true }
        let arch = Set(meta.requiredArch)
        if arch == ["x86_64"] { return true }
        if !meta.supportedPlatforms.isEmpty {
            let arm = meta.supportedPlatforms.contains { $0.hasPrefix("arm64_") }
            let intel = meta.supportedPlatforms.contains { !$0.hasPrefix("arm64_") && BottlePlatform.parse(tag: $0) != nil }
            if intel && !arm { return true }
        }
        return false
    }

    static func archNotice(_ meta: Metadata, platform: BottlePlatform) -> Notice? {
        let current = platform.arch.rawValue
        if !meta.requiredArch.isEmpty, !meta.requiredArch.contains(current) {
            return .unsupportedArch(required: meta.requiredArch, current: current)
        }
        if let tag = platform.bottleTag, !meta.supportedPlatforms.isEmpty,
           !meta.supportedPlatforms.contains(tag),
           !meta.supportedPlatforms.contains(platform.codename ?? "") {
            // A missing exact tag can still be an older compatible macOS;
            // only flag when no tag of this architecture is listed.
            let sameArch = meta.supportedPlatforms.contains { t in
                if platform.arch == .arm64 { return t.hasPrefix("arm64_") }
                return !t.hasPrefix("arm64_") && BottlePlatform.parse(tag: t) != nil
            }
            if !sameArch {
                return .unsupportedArch(required: meta.supportedPlatforms, current: current)
            }
        }
        return nil
    }

    static func names(_ declared: String, package: Package) -> Bool {
        Dependents.names(declared, package)
    }

    static func isSelf(_ meta: Metadata, _ p: Package) -> Bool {
        p.kind == meta.kind && (p.name == meta.name || p.fullName == meta.fullName)
    }
}

public extension CatalogEntry {
    var safetyMetadata: PackageSafety.Metadata {
        PackageSafety.Metadata(name: name, fullName: fullName, tap: tap, kind: kind,
                               conflictsWith: conflictsWith, conflictsWithReasons: conflictsWithReasons,
                               requiresLinux: requiresLinux, macosMinimum: macosMinimum, macosMaximum: macosMaximum,
                               macosExact: macosExact, requiredArch: requiredArch, caveatsRosetta: caveatsRosetta,
                               hasPostInstall: hasPostInstall, supportedPlatforms: supportedPlatforms)
    }
}

public extension Package {
    var safetyMetadata: PackageSafety.Metadata {
        PackageSafety.Metadata(name: name, fullName: fullName, tap: tap, kind: kind,
                               conflictsWith: conflictsWith ?? [], conflictsWithReasons: conflictsWithReasons ?? [],
                               requiresLinux: requiresLinux ?? false, macosMinimum: macosMinimum, macosMaximum: macosMaximum,
                               macosExact: macosExact ?? [], requiredArch: requiredArch ?? [],
                               caveatsRosetta: caveatsRosetta ?? false, hasPostInstall: hasPostInstall ?? false,
                               supportedPlatforms: supportedPlatforms ?? [])
    }
}
