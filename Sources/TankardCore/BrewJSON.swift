import Foundation

// Decodable mirrors of the parts of brew's JSON that Tankard reads.
// Shapes taken from real output (`brew info --json=v2 --installed`,
// `brew outdated --json=v2`, brew 7.0.14); see Tests/TankardCoreTests/Fixtures.
// Explicit CodingKeys rather than .convertFromSnakeCase: that strategy would
// also rewrite dictionary keys such as bottle tags ("arm64_sonoma").

public struct BrewInfoJSON: Decodable, Sendable {
    public var formulae: [Formula]
    public var casks: [Cask]

    public struct Formula: Decodable, Sendable {
        public var name: String
        public var fullName: String
        public var tap: String?
        public var desc: String?
        public var versions: Versions
        public var revision: Int
        public var versionScheme: Int?
        /// Keyed by spec, in practice only "stable".
        public var bottle: [String: BottleSpec]
        public var installed: [Installed]
        public var linkedKeg: String?
        public var pinned: Bool
        public var outdated: Bool
        public var kegOnly: Bool
        public var deprecated: Bool?
        public var disabled: Bool?
        /// Declared runtime dependencies (formula names, tap-qualified when not in core).
        public var dependencies: [String]?
        /// Build-only dependencies (needed when the formula compiles).
        public var buildDependencies: [String]?
        public var homepage: String?
        /// SPDX expression, flattened to text ("MIT", "Apache-2.0 or MIT").
        public var license: String?
        public var aliases: [String]?
        public var oldnames: [String]?
        /// 0.4: what brew prints after installing ("To start…", PATH notes).
        /// brew writes the prefix as `$HOMEBREW_PREFIX`.
        public var caveats: String?
        /// 0.6: deprecation/disable dates, reasons and replacements.
        public var lifecycle: PackageLifecycle?
        /// 0.6: `keg_only_reason` in words ("macOS provides BSD libedit",
        /// or brew's symbol turned into words).
        public var kegOnlyReason: String?
        /// 0.9.8: `requirements` of `brew info --json=v2` (seen on brew 7
        /// for hcxtools 8.1.0: `{"name": "linux", "cask": null, "download":
        /// null, "version": null, "contexts": [], "specs": ["stable",
        /// "head"]}`). Present on every formula, `[]` when none. The
        /// current formula's, so for an outdated package they are the new
        /// version's.
        public var requirements: [Requirement]
        /// Formulae this one can't be installed beside (`conflicts_with`).
        /// Empty when brew gives none, `[]`, or an unexpected shape.
        public var conflictsWith: [String]
        /// Parallel to `conflictsWith` when brew gives `conflicts_with_reasons`.
        public var conflictsWithReasons: [String]
        /// True when the formula defines a Ruby `post_install` method or
        /// declarative `post_install_steps`.
        public var hasPostInstall: Bool
        /// Download URLs (`urls.stable.url`). Used to tell a prebuilt
        /// release archive from a source tarball when there is no bottle.
        public var urls: URLs?

        public struct URLs: Decodable, Sendable {
            public var stable: Spec?
            public struct Spec: Decodable, Sendable {
                public var url: String?
                /// The git tag, when `url` is a repository.
                public var tag: String?
            }
        }

        /// The stable spec's download URL, if brew gave one.
        public var stableURL: String? { urls?.stable?.url }

        public struct Requirement: Decodable, Sendable, Equatable {
            public var name: String
            public var contexts: [String]
            public var specs: [String]
            /// macOS requirements carry a version ("14"); others leave it nil.
            public var version: String?

            enum CodingKeys: String, CodingKey { case name, contexts, specs, version }

            public init(name: String, contexts: [String] = [], specs: [String] = ["stable"], version: String? = nil) {
                self.name = name
                self.contexts = contexts
                self.specs = specs
                self.version = version
            }

            public init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                name = try c.decode(String.self, forKey: .name)
                contexts = (try? c.decodeIfPresent([String].self, forKey: .contexts)) ?? []
                specs = (try? c.decodeIfPresent([String].self, forKey: .specs)) ?? []
                version = Self.decodeVersion(c)
            }

            static func decodeVersion(_ c: KeyedDecodingContainer<CodingKeys>) -> String? {
                if let s = try? c.decodeIfPresent(String.self, forKey: .version), !s.isEmpty { return s }
                if let n = try? c.decodeIfPresent(Int.self, forKey: .version) { return String(n) }
                if let d = try? c.decodeIfPresent(Double.self, forKey: .version) {
                    return d == d.rounded() ? String(Int(d)) : String(d)
                }
                return nil
            }
        }

        /// Requirement contexts (Homebrew's `Dependable#tags`, serialized by
        /// `Formula#serialized_requirements` as "contexts") under which a
        /// requirement does not apply to installing the stable bottle:
        /// `build` (build-only: `Dependable#build?`), `test` (`brew test`
        /// only), `optional` (only with `--with-<name>`). `recommended` is
        /// on by default, so it still blocks.
        static let nonBlockingContexts: Set<String> = ["build", "test", "optional"]

        /// 0.9.8: the stable version needs Linux (a `linux` requirement that
        /// applies to a normal install, see `nonBlockingContexts`), so it
        /// can't be installed on a Mac.
        public var requiresLinux: Bool {
            requirements.contains { $0.name == "linux" && $0.specs.contains("stable") && Set($0.contexts).isDisjoint(with: Self.nonBlockingContexts) }
        }

        /// The stable version's `depends_on macos:` / macos requirement, when
        /// it applies to a normal install.
        public var macosRequirement: Requirement? { requirement("macos") }

        /// `depends_on maximum_macos:`.
        public var macosMaximum: String? { requirement("maximum_macos")?.version }

        /// `depends_on arch:` (brew puts the architecture in `version`).
        public var requiredArch: [String] {
            requirement("arch")?.version.map { [$0 == "intel" ? "x86_64" : $0 == "arm" ? "arm64" : $0] } ?? []
        }

        private func requirement(_ name: String) -> Requirement? {
            requirements.first { $0.name == name && $0.specs.contains("stable") && Set($0.contexts).isDisjoint(with: Self.nonBlockingContexts) }
        }

        struct KegOnlyReason: Decodable {
            var reason: String?
            var explanation: String?
        }

        enum CodingKeys: String, CodingKey {
            case kegOnlyReason = "keg_only_reason"
            case name, tap, desc, versions, revision, bottle, installed, pinned, outdated, deprecated, disabled
            case dependencies, homepage, license, aliases, oldnames, caveats, requirements, urls
            case conflictsWith = "conflicts_with"
            case conflictsWithReasons = "conflicts_with_reasons"
            case postInstallDefined = "post_install_defined"
            case postInstallSteps = "post_install_steps"
            case fullName = "full_name"
            case buildDependencies = "build_dependencies"
            case versionScheme = "version_scheme"
            case linkedKeg = "linked_keg"
            case kegOnly = "keg_only"
            case variations
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            name = try c.decode(String.self, forKey: .name)
            fullName = try c.decodeIfPresent(String.self, forKey: .fullName) ?? name
            tap = try c.decodeIfPresent(String.self, forKey: .tap)
            desc = try c.decodeIfPresent(String.self, forKey: .desc)
            versions = try c.decode(Versions.self, forKey: .versions)
            revision = try c.decodeIfPresent(Int.self, forKey: .revision) ?? 0
            versionScheme = try c.decodeIfPresent(Int.self, forKey: .versionScheme)
            bottle = try c.decodeIfPresent([String: BottleSpec].self, forKey: .bottle) ?? [:]
            installed = try c.decodeIfPresent([Installed].self, forKey: .installed) ?? []
            linkedKeg = try c.decodeIfPresent(String.self, forKey: .linkedKeg)
            pinned = try c.decodeIfPresent(Bool.self, forKey: .pinned) ?? false
            outdated = try c.decodeIfPresent(Bool.self, forKey: .outdated) ?? false
            kegOnly = try c.decodeIfPresent(Bool.self, forKey: .kegOnly) ?? false
            deprecated = try c.decodeIfPresent(Bool.self, forKey: .deprecated)
            disabled = try c.decodeIfPresent(Bool.self, forKey: .disabled)
            dependencies = try c.decodeIfPresent([String].self, forKey: .dependencies)
            buildDependencies = try? c.decodeIfPresent([String].self, forKey: .buildDependencies)
            homepage = try c.decodeIfPresent(String.self, forKey: .homepage)
            license = (try? c.decodeIfPresent(LicenseExpression.self, forKey: .license))?.topLevel
            aliases = try? c.decodeIfPresent([String].self, forKey: .aliases)
            oldnames = try? c.decodeIfPresent([String].self, forKey: .oldnames)
            caveats = Self.nonEmpty((try? c.decodeIfPresent(String.self, forKey: .caveats)).map(TerminalEscapes.strip))
            lifecycle = PackageLifecycle.decodeBrew(from: decoder)
            requirements = (try? c.decodeIfPresent([Requirement].self, forKey: .requirements)) ?? []
            conflictsWith = ConflictsWith.decodeFormula(from: c, key: .conflictsWith)
            conflictsWithReasons = (try? c.decodeIfPresent([String].self, forKey: .conflictsWithReasons)) ?? []
            let defined = (try? c.decodeIfPresent(Bool.self, forKey: .postInstallDefined)) ?? false
            let steps = (try? c.decodeIfPresent([IgnoredJSON].self, forKey: .postInstallSteps)) ?? []
            hasPostInstall = defined || !steps.isEmpty
            urls = try? c.decodeIfPresent(URLs.self, forKey: .urls)
            // formulae.brew.sh: what differs on the Mac asked about.
            if let v = c.variation(decoder) {
                if let d = try? v.decodeIfPresent([String].self, forKey: .dependencies) { dependencies = d }
                if let d = try? v.decodeIfPresent([String].self, forKey: .buildDependencies) { buildDependencies = d }
                if let r = try? v.decodeIfPresent([Requirement].self, forKey: .requirements) { requirements = r }
            }
            if kegOnly, let r = (try? c.decodeIfPresent(KegOnlyReason.self, forKey: .kegOnlyReason)) ?? nil {
                kegOnlyReason = Self.kegOnlyText(reason: r.reason, explanation: r.explanation)
            }
        }

        /// brew's explanation when it gives one, else its reason symbol in words.
        static func kegOnlyText(reason: String?, explanation: String?) -> String? {
            if let e = nonEmpty(explanation) { return e }
            guard let r = nonEmpty(reason) else { return nil }
            switch r {
            case ":provided_by_macos": return String(localized: "macOS already provides this software")
            case ":shadowed_by_macos": return String(localized: "macOS provides a similar version, which this would shadow")
            case ":versioned_formula": return String(localized: "it is a versioned formula")
            default: return r.hasPrefix(":") ? String(r.dropFirst()).replacingOccurrences(of: "_", with: " ") : r
            }
        }

        static func nonEmpty(_ s: String?) -> String? {
            guard let s, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return s
        }

        /// stable version plus `_revision`, as brew prints it ("1.5.7_1").
        public var currentPkgVersion: String? {
            guard let stable = versions.stable else { return nil }
            return revision > 0 ? "\(stable)_\(revision)" : stable
        }
    }

    public struct Versions: Decodable, Sendable {
        public var stable: String?
        public var head: String?
        /// True when the formula has a bottle block at all (any platform).
        public var bottle: Bool?
    }

    public struct BottleSpec: Decodable, Sendable, Equatable {
        public var rebuild: Int?
        public var rootURL: String?
        /// Keyed by bottle tag: "sonoma", "arm64_sonoma", "all", "x86_64_linux", ...
        public var files: [String: BottleFile]

        enum CodingKeys: String, CodingKey {
            case rebuild, files
            case rootURL = "root_url"
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            rebuild = try c.decodeIfPresent(Int.self, forKey: .rebuild)
            rootURL = try c.decodeIfPresent(String.self, forKey: .rootURL)
            files = try c.decodeIfPresent([String: BottleFile].self, forKey: .files) ?? [:]
        }

        public init(rootURL: String?, files: [String: BottleFile]) {
            self.rebuild = 0
            self.rootURL = rootURL
            self.files = files
        }
    }

    public struct BottleFile: Decodable, Sendable, Equatable {
        /// ":any", ":any_skip_relocation", or an absolute Cellar path.
        public var cellar: String?
        public var url: String?
        public var sha256: String?

        public init(cellar: String?, url: String?, sha256: String? = nil) {
            self.cellar = cellar
            self.url = url
            self.sha256 = sha256
        }
    }

    public struct Installed: Decodable, Sendable {
        public var version: String
        /// Absent or null in some receipts; treated as unknown.
        public var pouredFromBottle: Bool?
        public var builtAsBottle: Bool?
        public var installedOnRequest: Bool?
        /// Older brews only; current brew removed the field (always use installedOnRequest).
        public var installedAsDependency: Bool?
        public var time: Double?
        /// Every runtime dependency this keg was linked against (recursive), from its receipt.
        public var runtimeDependencies: [RuntimeDependency]?

        public struct RuntimeDependency: Decodable, Sendable {
            public var fullName: String
            /// 0.4: the formula declares it itself (not only through
            /// another dependency). nil in receipts that don't say.
            public var declaredDirectly: Bool?
            enum CodingKeys: String, CodingKey {
                case fullName = "full_name"
                case declaredDirectly = "declared_directly"
            }
        }

        enum CodingKeys: String, CodingKey {
            case version, time
            case runtimeDependencies = "runtime_dependencies"
            case pouredFromBottle = "poured_from_bottle"
            case builtAsBottle = "built_as_bottle"
            case installedOnRequest = "installed_on_request"
            case installedAsDependency = "installed_as_dependency"
        }
    }

    public struct Cask: Decodable, Sendable {
        public var token: String
        public var fullToken: String
        /// Tokens this cask had before a rename (`old_tokens`).
        public var oldTokens: [String]?
        public var name: [String]?
        public var desc: String?
        public var tap: String?
        public var version: String
        public var installed: String?
        public var installedTime: Double?
        public var outdated: Bool
        public var autoUpdates: Bool?
        /// The installed app bundle's versions, as brew reads them from
        /// the app itself (not the Caskroom receipt). nil when brew gives
        /// none (pkg casks, fonts, command-line tools, older brew).
        public var bundleShortVersion: String?
        public var bundleVersion: String?
        public var pinned: Bool?
        public var deprecated: Bool?
        public var disabled: Bool?
        public var homepage: String?
        public var dependsOn: DependsOn?
        /// 0.4: the cask's caveats, as text.
        public var caveats: String?
        /// 0.5: the apps the cask installs (`artifacts` → `app`: the
        /// target path brew gives, e.g. "/Applications/Cursor.app"), and
        /// the bundle ids its `uninstall` stanza quits. Auto-update uses
        /// them to tell whether the app is running. Empty when the cask
        /// lists none (fonts, CLI tools); nil when brew gave no artifacts.
        public var appPaths: [String]?
        public var quitBundleIDs: [String]?
        /// 0.9.13: the bundle IDs `uninstall`'s `signal` names (["TERM",
        /// "org.pqrs.Karabiner-Menu"] pairs: the signal names are dropped).
        /// For matching running apps only. nil when brew gave no artifacts.
        public var signalBundleIDs: [String]?
        /// 0.6: deprecation/disable dates, reasons and replacements.
        public var lifecycle: PackageLifecycle?
        /// 0.6: the cask runs a `.pkg` installer (`artifacts` → `pkg`), so
        /// macOS asks for an administrator password. nil when brew gave no artifacts.
        public var installsPkg: Bool?
        /// 0.8.3: an `installer` stanza whose script brew runs with sudo.
        /// nil when brew gave no artifacts.
        public var sudoInstaller: Bool?
        /// 0.8.8 (gauntlet 3, B2): an `uninstall` step brew runs with sudo
        /// (`CaskUninstallSudo`). nil when brew gave no artifacts.
        public var sudoUninstall: Bool?
        /// 0.8: what "Adopt Apps" needs from `artifacts`: each app's and
        /// suite's installed target, whether a pkg runs, and every string
        /// in the `uninstall` and `zap` stanzas (where bundle ids are). nil
        /// when brew gave no artifacts.
        public var adoptArtifacts: AdoptArtifacts?
        /// 0.8: the download URL (formulae.brew.sh and `brew info` give it).
        public var url: String?
        /// Casks this one can't be installed beside (`conflicts_with.cask`).
        public var conflictsWith: [String]
        /// Homebrew's `caveats_rosetta`: the cask needs Rosetta 2 on Apple silicon.
        public var caveatsRosetta: Bool
        /// formulae.brew.sh's `supported_platforms` bottle tags, when present.
        public var supportedPlatforms: [String]
        /// 0.8.4: the stanza keys of `artifacts` ("app", "font", "binary",
        /// "pkg", …), in order, without uninstall/zap and the flight
        /// blocks. nil when brew gave no artifacts.
        public var artifactKinds: [String]?
        /// 0.8.5: what says an app on disk belongs to this cask when the
        /// cask has no `app` stanza (pkg casks such as microsoft-word).
        /// nil when brew gave no artifacts.
        public var ownership: CaskAppOwnership?

        public struct AdoptArtifacts: Sendable, Equatable {
            /// One installed app: `source` is the name in the download
            /// ("Foo.app"), `target` where brew puts it ("/Applications/Bar.app").
            public struct App: Sendable, Equatable {
                public var source: String
                public var target: String
                public init(source: String, target: String) {
                    self.source = source
                    self.target = target
                }
            }
            public var apps: [App]
            /// Suite folders' targets ("/Applications/KiCad").
            public var suites: [String]
            public var pkg: Bool
            public var idStrings: [String]
            /// 0.8.6: the strings of `uninstall`'s quit, launchctl, signal,
            /// pkgutil and login_item only: what the cask's own app runs
            /// as, not the files a cleanup deletes (bookends' zap names
            /// Word's Application Scripts folder).
            public var ownIDStrings: [String]

            public init(apps: [App] = [], suites: [String] = [], pkg: Bool = false, idStrings: [String] = [],
                        ownIDStrings: [String] = []) {
                self.apps = apps
                self.suites = suites
                self.pkg = pkg
                self.idStrings = idStrings
                self.ownIDStrings = ownIDStrings
            }
        }

        /// The parts of `depends_on` Tankard reads: other packages, plus
        /// macOS and CPU constraints.
        public struct DependsOn: Decodable, Sendable {
            public var formula: [String]
            public var cask: [String]
            public var macos: MacOSConstraint
            /// "arm64", "x86_64", or Homebrew's older arch hashes flattened to those names.
            public var arch: [String]

            public init(formula: [String] = [], cask: [String] = [], macos: MacOSConstraint = MacOSConstraint(), arch: [String] = []) {
                self.formula = formula
                self.cask = cask
                self.macos = macos
                self.arch = arch
            }

            enum CodingKeys: String, CodingKey { case formula, cask, macos, arch }

            public init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                func list(_ k: CodingKeys) -> [String] {
                    if let a = try? c.decodeIfPresent([String].self, forKey: k) { return a }
                    if let s = try? c.decodeIfPresent(String.self, forKey: k) { return [s] }
                    return []
                }
                formula = list(.formula)
                cask = list(.cask)
                macos = (try? c.decodeIfPresent(MacOSConstraint.self, forKey: .macos)) ?? MacOSConstraint()
                arch = MacOSConstraint.decodeArch(c, key: .arch)
            }
        }

        /// A cask's `depends_on macos:` bounds. Empty when unconstrained.
        public struct MacOSConstraint: Decodable, Sendable, Equatable {
            public var minimum: String?
            public var maximum: String?
            public var exact: [String]

            public init(minimum: String? = nil, maximum: String? = nil, exact: [String] = []) {
                self.minimum = minimum
                self.maximum = maximum
                self.exact = exact
            }

            public var isEmpty: Bool { minimum == nil && maximum == nil && exact.isEmpty }

            enum CodingKeys: String, CodingKey {
                case minimum = ">="
                case maximum = "<="
                case exact = "=="
            }

            public init(from decoder: Decoder) throws {
                guard let c = try? decoder.container(keyedBy: CodingKeys.self) else {
                    minimum = nil
                    maximum = nil
                    exact = []
                    return
                }
                minimum = Self.firstVersion(c, .minimum)
                maximum = Self.firstVersion(c, .maximum)
                exact = Self.versions(c, .exact)
            }

            static func firstVersion(_ c: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) -> String? {
                versions(c, key).first
            }

            static func versions(_ c: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) -> [String] {
                if let a = try? c.decodeIfPresent([String].self, forKey: key) { return a.filter { !$0.isEmpty } }
                if let s = try? c.decodeIfPresent(String.self, forKey: key), !s.isEmpty { return [s] }
                if let a = try? c.decodeIfPresent([Int].self, forKey: key) { return a.map(String.init) }
                if let n = try? c.decodeIfPresent(Int.self, forKey: key) { return [String(n)] }
                return []
            }

            static func decodeArch(_ c: KeyedDecodingContainer<DependsOn.CodingKeys>, key: DependsOn.CodingKeys) -> [String] {
                if let a = try? c.decodeIfPresent([String].self, forKey: key) {
                    return a.compactMap(normalizeArch)
                }
                if let s = try? c.decodeIfPresent(String.self, forKey: key), let n = normalizeArch(s) {
                    return [n]
                }
                if let hashes = try? c.decodeIfPresent([ArchHash].self, forKey: key) {
                    return hashes.compactMap(\.normalized)
                }
                return []
            }

            struct ArchHash: Decodable {
                var type: String?
                var bits: Int?
                var normalized: String? {
                    if let t = type?.lowercased() {
                        if t == "intel" || t == "x86_64" { return "x86_64" }
                        if t == "arm" || t == "arm64" || t == "aarch64" { return "arm64" }
                    }
                    return nil
                }
            }

            static func normalizeArch(_ raw: String) -> String? {
                switch raw.lowercased() {
                case "x86_64", "intel", "x64": return "x86_64"
                case "arm64", "arm", "aarch64", "apple_silicon": return "arm64"
                default: return raw.isEmpty ? nil : raw
                }
            }
        }

        enum CodingKeys: String, CodingKey {
            case token, name, desc, tap, version, installed, outdated, pinned, deprecated, disabled, homepage, caveats, artifacts, url, variations
            case dependsOn = "depends_on"
            case conflictsWith = "conflicts_with"
            case caveatsRosetta = "caveats_rosetta"
            case supportedPlatforms = "supported_platforms"
            case fullToken = "full_token"
            case oldTokens = "old_tokens"
            case installedTime = "installed_time"
            case autoUpdates = "auto_updates"
            case bundleShortVersion = "bundle_short_version"
            case bundleVersion = "bundle_version"
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            token = try c.decode(String.self, forKey: .token)
            fullToken = try c.decodeIfPresent(String.self, forKey: .fullToken) ?? token
            oldTokens = try? c.decodeIfPresent([String].self, forKey: .oldTokens)
            name = try c.decodeIfPresent([String].self, forKey: .name)
            desc = try c.decodeIfPresent(String.self, forKey: .desc)
            tap = try c.decodeIfPresent(String.self, forKey: .tap)
            version = try c.decode(String.self, forKey: .version)
            installed = try c.decodeIfPresent(String.self, forKey: .installed)
            installedTime = try c.decodeIfPresent(Double.self, forKey: .installedTime)
            outdated = try c.decodeIfPresent(Bool.self, forKey: .outdated) ?? false
            autoUpdates = try c.decodeIfPresent(Bool.self, forKey: .autoUpdates)
            bundleShortVersion = Formula.nonEmpty(try? c.decodeIfPresent(String.self, forKey: .bundleShortVersion))
            bundleVersion = Formula.nonEmpty(try? c.decodeIfPresent(String.self, forKey: .bundleVersion))
            pinned = try c.decodeIfPresent(Bool.self, forKey: .pinned)
            deprecated = try c.decodeIfPresent(Bool.self, forKey: .deprecated)
            disabled = try c.decodeIfPresent(Bool.self, forKey: .disabled)
            homepage = try? c.decodeIfPresent(String.self, forKey: .homepage)
            dependsOn = try? c.decodeIfPresent(DependsOn.self, forKey: .dependsOn)
            caveats = Formula.nonEmpty((try? c.decodeIfPresent(String.self, forKey: .caveats)).map(TerminalEscapes.strip))
            conflictsWith = ConflictsWith.decodeCask(from: c, key: .conflictsWith)
            caveatsRosetta = (try? c.decodeIfPresent(Bool.self, forKey: .caveatsRosetta)) ?? false
            supportedPlatforms = (try? c.decodeIfPresent([String].self, forKey: .supportedPlatforms)) ?? []
            lifecycle = PackageLifecycle.decodeBrew(from: decoder)
            if let list = try? c.decodeIfPresent([Artifact].self, forKey: .artifacts) {
                appPaths = list.flatMap(\.appPaths)
                quitBundleIDs = list.flatMap(\.quit)
                signalBundleIDs = list.flatMap(\.signal)
                installsPkg = list.contains(where: \.pkg)
                sudoInstaller = list.contains(where: \.sudoInstaller)
                sudoUninstall = list.contains(where: \.sudoUninstall)
                artifactKinds = CaskContents.kinds(list.flatMap(\.keys))
                ownership = CaskAppOwnership(names: name ?? [], receiptIDs: list.flatMap(\.pkgutil),
                                             deletePaths: list.flatMap(\.delete),
                                             idStrings: list.flatMap(\.idStrings))
                adoptArtifacts = AdoptArtifacts(apps: list.flatMap(\.apps), suites: list.flatMap(\.suites),
                                                pkg: installsPkg ?? false, idStrings: list.flatMap(\.idStrings),
                                                ownIDStrings: list.flatMap(\.ownIDStrings))
            }
            url = try? c.decodeIfPresent(String.self, forKey: .url)
            if let v = c.variation(decoder) {
                if let s = try? v.decodeIfPresent(String.self, forKey: .version) { version = s }
                if let s = try? v.decodeIfPresent(String.self, forKey: .url) { url = s }
                if let d = try? v.decodeIfPresent(DependsOn.self, forKey: .dependsOn) { dependsOn = d }
            }
        }

        /// One entry of `artifacts`: an object with one stanza key ("app",
        /// "binary", "uninstall", "zap", …) and sometimes "target". Only
        /// `app` and `uninstall`'s `quit` are read; anything else, or any
        /// shape not expected here, is ignored rather than failing the cask.
        struct Artifact: Decodable {
            var appPaths: [String] = []
            var quit: [String] = []
            /// 0.9.13: `uninstall`'s `signal` bundle IDs (`[["TERM", "id"]]`).
            var signal: [String] = []
            /// 0.8.5: `uninstall`'s `pkgutil` (receipt ids) and `delete` paths.
            var pkgutil: [String] = []
            var delete: [String] = []
            var pkg = false
            /// 0.8.3: `"installer": [{"script": {"executable": …, "sudo": true}}]`
            /// (cask/artifact/installer.rb: `requires_sudo?` is `args[:sudo] == true`;
            /// the older `{"script": "path", "sudo": true}` form too).
            var sudoInstaller = false
            /// 0.8.8: `uninstall` has a step brew runs with sudo.
            var sudoUninstall = false
            var apps: [AdoptArtifacts.App] = []
            var suites: [String] = []
            var idStrings: [String] = []
            /// 0.8.6: `uninstall`'s quit, launchctl, signal, pkgutil, login_item strings.
            var ownIDStrings: [String] = []
            /// 0.8.4: every stanza key in this entry.
            var keys: [String] = []

            struct Key: CodingKey {
                var stringValue: String
                var intValue: Int? { nil }
                init(stringValue: String) { self.stringValue = stringValue }
                init?(intValue: Int) { nil }
            }

            /// `"app": ["Foo.app"]` or `["Foo.app", {"target": "Bar.app"}]`.
            struct AppItem: Decodable {
                var name: String?
                var target: String?
                init(from decoder: Decoder) throws {
                    if let s = try? decoder.singleValueContainer().decode(String.self) {
                        name = s
                    } else if let c = try? decoder.container(keyedBy: Key.self) {
                        target = try? c.decodeIfPresent(String.self, forKey: Key(stringValue: "target"))
                    }
                }
            }

            /// One `installer` argument: `{"script": {…, "sudo": true}}`,
            /// `{"script": "path", "sudo": true}`, or `{"manual": "X.app"}`.
            struct InstallerItem: Decodable {
                var sudo = false
                init(from decoder: Decoder) throws {
                    guard let c = try? decoder.container(keyedBy: Key.self) else { return }
                    let sudoKey = Key(stringValue: "sudo")
                    if (try? c.decodeIfPresent(Bool.self, forKey: sudoKey)) == true { sudo = true }
                    if let script = try? c.nestedContainer(keyedBy: Key.self, forKey: Key(stringValue: "script")),
                       (try? script.decodeIfPresent(Bool.self, forKey: sudoKey)) == true {
                        sudo = true
                    }
                }
            }

            /// `"uninstall": [{"quit": "com.example.app"}]` (a string or a list).
            struct Uninstall: Decodable {
                var quit: [String] = []
                var signal: [String] = []
                var pkgutil: [String] = []
                var delete: [String] = []
                var ownIDs: [String] = []
                var sudo = false
                init(from decoder: Decoder) throws {
                    guard let c = try? decoder.container(keyedBy: Key.self) else { return }
                    var directives: [String: [String]] = [:]
                    for k in c.allKeys {
                        directives[k.stringValue] = (try? c.decode(JSONStrings.self, forKey: k))?.strings ?? []
                    }
                    var scriptSudo = false
                    for k in ["script", "early_script"] {
                        if let script = try? c.nestedContainer(keyedBy: Key.self, forKey: Key(stringValue: k)),
                           (try? script.decodeIfPresent(Bool.self, forKey: Key(stringValue: "sudo"))) == true {
                            scriptSudo = true
                        }
                    }
                    sudo = scriptSudo || CaskUninstallSudo.mayNeedSudo(directives)
                    for k in ["quit", "launchctl", "signal", "pkgutil", "login_item"] {
                        if let all = try? c.decodeIfPresent(JSONStrings.self, forKey: Key(stringValue: k)) { ownIDs += all.strings }
                    }
                    func list(_ name: String) -> [String] {
                        let k = Key(stringValue: name)
                        if let a = try? c.decodeIfPresent([String].self, forKey: k) { return a }
                        if let s = try? c.decodeIfPresent(String.self, forKey: k) { return [s] }
                        return []
                    }
                    quit = list("quit")
                    // `signal` pairs a signal name with a bundle ID; a bundle
                    // ID has a dot, a signal name ("TERM", "KILL") never does.
                    signal = (try? c.decodeIfPresent(JSONStrings.self, forKey: Key(stringValue: "signal")))?
                        .strings.filter { $0.contains(".") } ?? []
                    pkgutil = list("pkgutil")
                    delete = list("delete")
                }
            }

            init(from decoder: Decoder) throws {
                guard let c = try? decoder.container(keyedBy: Key.self) else { return }
                keys = c.allKeys.map(\.stringValue).filter { $0 != "target" }
                pkg = c.contains(Key(stringValue: "pkg"))
                if let items = try? c.decodeIfPresent([InstallerItem].self, forKey: Key(stringValue: "installer")) {
                    sudoInstaller = items.contains(where: \.sudo)
                }
                let top = try? c.decodeIfPresent(String.self, forKey: Key(stringValue: "target"))
                if let items = try? c.decodeIfPresent([AppItem].self, forKey: Key(stringValue: "app")) {
                    // brew writes the installed path as "target"; a renamed
                    // app's item carries its own target name.
                    if let top {
                        appPaths = [top]
                    } else {
                        // A renamed app: the target is its installed name.
                        let targets = items.compactMap(\.target)
                        appPaths = (targets.isEmpty ? items.compactMap(\.name) : targets)
                            .map { $0.hasPrefix("/") ? $0 : "/Applications/" + $0 }
                    }
                    // 0.8: source name and target, paired, for Adopt Apps.
                    let names = items.compactMap(\.name)
                    if let first = names.first, names.count == 1 || top != nil {
                        apps = [AdoptArtifacts.App(source: first, target: appPaths.first ?? "/Applications/" + first)]
                    } else {
                        apps = zip(names, appPaths).map { AdoptArtifacts.App(source: $0, target: $1) }
                    }
                }
                if c.contains(Key(stringValue: "suite")) {
                    let names = (try? c.decodeIfPresent([AppItem].self, forKey: Key(stringValue: "suite")))?.compactMap(\.name) ?? []
                    if let t = top ?? names.first.map({ "/Applications/" + $0 }) { suites = [t] }
                }
                if let u = try? c.decodeIfPresent([Uninstall].self, forKey: Key(stringValue: "uninstall")) {
                    quit = u.flatMap(\.quit)
                    signal = u.flatMap(\.signal)
                    pkgutil = u.flatMap(\.pkgutil)
                    delete = u.flatMap(\.delete)
                    ownIDStrings = u.flatMap(\.ownIDs)
                    sudoUninstall = u.contains(where: \.sudo)
                }
                for k in ["uninstall", "zap"] {
                    if let all = try? c.decodeIfPresent(JSONStrings.self, forKey: Key(stringValue: k)) {
                        idStrings += all.strings
                    }
                }
            }
        }
    }
}

/// Formula `conflicts_with` is an array of names; cask `conflicts_with` is
/// `{ "cask": [...] }` or null. Unexpected shapes decode as no conflicts.
enum ConflictsWith {
    static func decodeFormula<K: CodingKey>(from c: KeyedDecodingContainer<K>, key: K) -> [String] {
        if let a = try? c.decodeIfPresent([String].self, forKey: key) { return a.filter { !$0.isEmpty } }
        if let s = try? c.decodeIfPresent(String.self, forKey: key), !s.isEmpty { return [s] }
        return decodeCask(from: c, key: key)
    }

    static func decodeCask<K: CodingKey>(from c: KeyedDecodingContainer<K>, key: K) -> [String] {
        if (try? c.decodeIfPresent(IgnoredJSON.self, forKey: key)) == nil { return [] }
        if let obj = try? c.decodeIfPresent(CaskConflicts.self, forKey: key) { return obj.names }
        if let a = try? c.decodeIfPresent([String].self, forKey: key) { return a.filter { !$0.isEmpty } }
        return []
    }

    struct CaskConflicts: Decodable {
        var names: [String]
        enum CodingKeys: String, CodingKey { case cask, formula }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            func list(_ k: CodingKeys) -> [String] {
                if let a = try? c.decodeIfPresent([String].self, forKey: k) { return a }
                if let s = try? c.decodeIfPresent(String.self, forKey: k) { return [s] }
                return []
            }
            names = (list(.cask) + list(.formula)).filter { !$0.isEmpty }
        }
    }
}

public extension CodingUserInfoKey {
    /// The bottle tag ("sonoma", "arm64_tahoe") whose `variations` apply.
    static let bottleTag = CodingUserInfoKey(rawValue: "tankard.bottleTag")!
}

protocol VariedKey: CodingKey { static var variations: Self { get } }
extension BrewInfoJSON.Formula.CodingKeys: VariedKey {}
extension BrewInfoJSON.Cask.CodingKeys: VariedKey {}

private struct TagKey: CodingKey {
    var stringValue: String
    var intValue: Int? { nil }
    init(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}

extension KeyedDecodingContainer where Key: VariedKey {
    /// The fields formulae.brew.sh gives for the decoder's bottle tag.
    func variation(_ decoder: Decoder) -> KeyedDecodingContainer<Key>? {
        guard let tag = decoder.userInfo[.bottleTag] as? String else { return nil }
        return try? nestedContainer(keyedBy: TagKey.self, forKey: .variations).nestedContainer(keyedBy: Key.self, forKey: TagKey(stringValue: tag))
    }
}

/// Accepts any JSON value so an unexpected `post_install_steps` entry
/// still counts as a step without failing the formula.
struct IgnoredJSON: Decodable {
    init(from decoder: Decoder) throws {}
}

/// Every string anywhere inside a JSON value (objects' values, arrays,
/// nested), in order. Numbers, booleans and nulls are skipped.
struct JSONStrings: Decodable {
    var strings: [String] = []

    struct Key: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    init(from decoder: Decoder) throws {
        if let s = try? decoder.singleValueContainer().decode(String.self) {
            strings = [s]
        } else if var a = try? decoder.unkeyedContainer() {
            while !a.isAtEnd {
                if let v = try? a.decode(JSONStrings.self) { strings += v.strings } else { _ = try? a.decode(Skip.self) }
            }
        } else if let o = try? decoder.container(keyedBy: Key.self) {
            for k in o.allKeys {
                if let v = try? o.decode(JSONStrings.self, forKey: k) { strings += v.strings }
            }
        }
    }

    /// Consumes one element of any shape (so an unkeyed container moves on).
    private struct Skip: Decodable { init(from decoder: Decoder) throws {} }
}

/// brew's `license` field: an SPDX id, or nested `any_of` / `all_of`
/// objects, or `{"GPL-2.0-only": {"with": "exception"}}`.
struct LicenseExpression: Decodable {
    var text: String

    init(from decoder: Decoder) throws {
        if let s = try? decoder.singleValueContainer().decode(String.self) {
            text = s
            return
        }
        struct Key: CodingKey {
            var stringValue: String
            var intValue: Int? { nil }
            init(stringValue: String) { self.stringValue = stringValue }
            init?(intValue: Int) { nil }
        }
        let c = try decoder.container(keyedBy: Key.self)
        var parts: [String] = []
        for key in c.allKeys.sorted(by: { $0.stringValue < $1.stringValue }) {
            switch key.stringValue {
            case "any_of", "all_of":
                let items = (try? c.decode([LicenseExpression].self, forKey: key))?.map(\.text) ?? []
                let joined = items.joined(separator: key.stringValue == "any_of" ? " or " : " and ")
                parts.append(items.count > 1 ? "(\(joined))" : joined)
            default:
                struct With: Decodable { var with: String? }
                let with = (try? c.decode(With.self, forKey: key))?.with
                parts.append(with.map { "\(key.stringValue) with \($0)" } ?? key.stringValue)
            }
        }
        text = parts.joined(separator: " and ")
    }

    /// The text without the outer brackets of a top-level `any_of`/`all_of`.
    var topLevel: String {
        guard text.hasPrefix("("), text.hasSuffix(")") else { return text }
        var depth = 0
        for (i, ch) in text.enumerated() {
            if ch == "(" { depth += 1 } else if ch == ")" { depth -= 1 }
            if depth == 0 && i < text.count - 1 { return text } // "(a) and (b)"
        }
        return String(text.dropFirst().dropLast())
    }
}

public struct BrewOutdatedJSON: Decodable, Sendable {
    public var formulae: [Entry]
    public var casks: [Entry]

    public struct Entry: Decodable, Sendable {
        public var name: String
        public var installedVersions: [String]
        public var currentVersion: String
        public var pinned: Bool?
        public var pinnedVersion: String?

        enum CodingKeys: String, CodingKey {
            case name, pinned
            case installedVersions = "installed_versions"
            case currentVersion = "current_version"
            case pinnedVersion = "pinned_version"
        }
    }

    public init(formulae: [Entry] = [], casks: [Entry] = []) {
        self.formulae = formulae
        self.casks = casks
    }

    public init(from decoder: Decoder) throws {
        enum K: String, CodingKey { case formulae, casks }
        let c = try decoder.container(keyedBy: K.self)
        formulae = try c.decodeIfPresent([Entry].self, forKey: .formulae) ?? []
        casks = try c.decodeIfPresent([Entry].self, forKey: .casks) ?? []
    }
}

/// 0.8.8 (gauntlet 3, B2): which `uninstall` directives make brew run sudo
/// (Homebrew's cask/artifact/abstract_uninstall.rb). An upgrade runs the old
/// version's uninstall too, so these casks may ask for the administrator
/// password beyond the ones with a `pkg` or a sudo `installer`:
/// - `launchctl`: brew lists each service with and without sudo
///   (`sudo launchctl list <id>`) and removes it with sudo when it is a
///   system service (hiddenbar asked three times);
/// - `pkgutil`: brew forgets the receipts and removes their files with sudo;
/// - `kext`: kextunload and removal, with sudo;
/// - `delete`, `rmdir`, `trash` of system paths (/Library, /usr, /private,
///   /etc, /opt outside Homebrew, /System): brew retries with sudo when
///   the user can't remove them;
/// - `script`/`early_script` with `sudo: true` (checked by the caller).
/// `quit`, `signal` and `login_item` don't use sudo.
public enum CaskUninstallSudo {
    static let sudoDirectives: Set<String> = ["launchctl", "pkgutil", "kext"]
    static let pathDirectives: Set<String> = ["delete", "rmdir", "trash"]
    static let systemPrefixes = ["/Library/", "/usr/", "/private/", "/etc/", "/System/", "/var/", "/opt/"]
    static let homebrewPrefixes = ["/opt/homebrew/", "/usr/local/"]

    /// `directives`: each key of one `uninstall` entry with every string in
    /// its value.
    public static func mayNeedSudo(_ directives: [String: [String]]) -> Bool {
        for (key, values) in directives {
            if sudoDirectives.contains(key), values.contains(where: { !$0.isEmpty }) { return true }
            if pathDirectives.contains(key), values.contains(where: isSystemPath) { return true }
        }
        return false
    }

    static func isSystemPath(_ path: String) -> Bool {
        guard path.hasPrefix("/") else { return false }
        if homebrewPrefixes.contains(where: path.hasPrefix) { return false }
        return systemPrefixes.contains(where: path.hasPrefix)
    }
}
