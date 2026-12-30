import Darwin
import Foundation

// "Also remove its settings and data": what `brew uninstall --zap` would
// remove, read before it runs. Homebrew has no preview for it (`--dry-run
// --zap` names only the cask), so this follows brew's own code:
//
// - *Which definition.* brew zaps with the cask as it was installed, not
//   as the tap has it now (cask/installer.rb `load_installed_caskfile!`):
//   the newest `Caskroom/<token>/.metadata/<version>/<time>/Casks/<token>`
//   file, whose artifacts are in the file or, since brew 7, in
//   `INSTALL_RECEIPT.json`'s `uninstall_artifacts`.
// - *Which stanzas.* `uninstall` and `zap` both run (`dispatch_directives`).
// - *Which paths.* `each_resolved_path` in cask/artifact/abstract_uninstall.rb.
//
// Tankard deletes nothing here. Whatever it can't read or doesn't know is an
// error, never a shorter list.

/// What happens to a path. Ordered: more is worse.
public enum ZapFate: Int, Codable, Sendable, Comparable, CaseIterable {
    /// `rmdir`: only a folder with nothing but empty folders in it.
    case ifEmpty
    /// `trash`: moved to the Trash.
    case trash
    /// `delete`: `rm -rf`, with sudo.
    case forGood

    public static func < (a: ZapFate, b: ZapFate) -> Bool { a.rawValue < b.rawValue }
}

/// Something `uninstall` or `zap` does that isn't a path in the list.
public struct ZapStep: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case script, launchctl, quit, signal, loginItem, kext, pkgutil
        /// The cask's own uninstall commands (flight blocks and steps).
        case caskCommands
    }
    public var kind: Kind
    /// Services, bundle IDs, package IDs, or the script. Empty for `caskCommands`.
    public var names: [String]

    public init(_ kind: Kind, _ names: [String] = []) {
        self.kind = kind
        self.names = names
    }
}

/// Why there is no list, so no zap.
public enum ZapUnavailable: Error, Equatable, Sendable {
    /// No installed cask file, or no artifacts in it or the receipt: brew
    /// would fall back to the tap's current definition.
    case noRecord
    case unreadableRecord
    /// A directive this version of Tankard doesn't know.
    case unknownStep(String)
    /// A wildcard Tankard doesn't expand exactly as Ruby does.
    case unsupportedPattern(String)
    /// A Ruby cask file recorded on another macOS: brew evaluates it again,
    /// and it may name other files now.
    case otherMacOS
    /// It would remove a folder that holds much more than one app's files.
    case tooBroad(String)
}

/// The `uninstall` and `zap` stanzas of an installed cask.
public struct CaskRemoval: Codable, Equatable, Sendable {
    public struct Rule: Codable, Hashable, Sendable {
        public var fate: ZapFate
        public var pattern: String
        public init(_ fate: ZapFate, _ pattern: String) {
            self.fate = fate
            self.pattern = pattern
        }
    }

    public var rules: [Rule] = []
    public var steps: [ZapStep] = []
    /// The cask has a `zap` that does something (not `zap :not_required`).
    public var hasZap = false
    /// brew will, or may, run a part of it with sudo.
    public var needsPassword = false

    public init(rules: [Rule] = [], steps: [ZapStep] = [], hasZap: Bool = false, needsPassword: Bool = false) {
        self.rules = rules
        self.steps = steps
        self.hasZap = hasZap
        self.needsPassword = needsPassword
    }
}

public struct ZapItem: Codable, Hashable, Sendable, Identifiable {
    public var path: String
    public var fate: ZapFate
    public var id: String { path }
    public init(path: String, fate: ZapFate) {
        self.path = path
        self.fate = fate
    }
}

/// What a zap would remove now: shown in the sheet, and compared again
/// right before brew runs.
public struct ZapPlan: Codable, Equatable, Sendable {
    public var removal: CaskRemoval
    /// The paths that exist, sorted.
    public var items: [ZapItem]
    /// Patterns (as the cask writes them) under a folder Tankard can't read.
    public var unreadable: [String]

    public init(removal: CaskRemoval, items: [ZapItem] = [], unreadable: [String] = []) {
        self.removal = removal
        self.items = items
        self.unreadable = unreadable
    }

    public func count(_ fate: ZapFate) -> Int { items.lazy.filter { $0.fate == fate }.count }
}

// MARK: the definition

extension CaskRemoval {
    /// The stanzas in a cask's `artifacts` (brew's JSON, a list of
    /// one-key objects). Both run on a zap, whatever order they are in.
    public static func parse(artifacts: Any?) throws -> CaskRemoval {
        guard let list = artifacts as? [Any] else { throw ZapUnavailable.unreadableRecord }
        var out = CaskRemoval()
        for entry in list {
            guard let entry = entry as? [String: Any] else { throw ZapUnavailable.unreadableRecord }
            for key in entry.keys.sorted() {
                switch key {
                case "uninstall", "zap":
                    let zap = key == "zap"
                    if entry[key] is NSNull { continue }
                    guard let stanzas = entry[key] as? [Any] else { throw ZapUnavailable.unreadableRecord }
                    for stanza in stanzas {
                        guard let stanza = stanza as? [String: Any] else { throw ZapUnavailable.unreadableRecord }
                        for name in stanza.keys.sorted() {
                            if try out.add(name, stanza[name]!), zap { out.hasZap = true }
                        }
                    }
                case "uninstall_preflight", "uninstall_postflight", "uninstall_preflight_steps", "uninstall_postflight_steps":
                    out.addStep(ZapStep(.caskCommands))
                    // They can call sudo themselves.
                    out.needsPassword = true
                default:
                    // Its app, fonts and so on go with any uninstall.
                    break
                }
            }
        }
        return out
    }

    private mutating func addStep(_ s: ZapStep) {
        if !steps.contains(s) { steps.append(s) }
    }

    /// One directive. Returns whether it does anything.
    private mutating func add(_ name: String, _ value: Any?) throws -> Bool {
        let fates: [String: ZapFate] = ["trash": .trash, "delete": .forGood, "rmdir": .ifEmpty]
        if let fate = fates[name] {
            let paths = try Self.strings(value)
            for p in paths where !rules.contains(Rule(fate, p)) { rules.append(Rule(fate, p)) }
            // brew deletes with sudo wherever the file is; the other two only where they must.
            if !paths.isEmpty, fate == .forGood || paths.contains(where: { $0.hasPrefix("/") }) { needsPassword = true }
            return !paths.isEmpty
        }
        let named: [String: (ZapStep.Kind, sudo: Bool)] = ["launchctl": (.launchctl, true), "quit": (.quit, false),
                                                           "kext": (.kext, true), "pkgutil": (.pkgutil, true)]
        if let (kind, sudo) = named[name] {
            let names = try Self.strings(value)
            guard !names.isEmpty else { return false }
            addStep(ZapStep(kind, names))
            if sudo { needsPassword = true }
            return true
        }
        switch name {
        case "on_upgrade":
            return false
        case "signal":
            // ["TERM", "id"] or a list of those.
            guard let list = value as? [Any] else { throw ZapUnavailable.unreadableRecord }
            let pairs = list.first is String ? [list] : list
            let ids = try pairs.map { pair -> String in
                guard let pair = pair as? [Any], pair.count == 2, let id = pair[1] as? String else { throw ZapUnavailable.unreadableRecord }
                return id
            }
            if !ids.isEmpty { addStep(ZapStep(.signal, ids)) }
            return !ids.isEmpty
        case "login_item":
            let items = (value as? [Any]) ?? [value as Any]
            let names = try items.map { item -> String in
                if let s = item as? String { return s }
                if let path = (item as? [String: Any])?["path"] as? String { return path }
                throw ZapUnavailable.unreadableRecord
            }
            if !names.isEmpty { addStep(ZapStep(.loginItem, names)) }
            return !names.isEmpty
        case "script", "early_script":
            let info = value as? [String: Any]
            guard let run = (value as? String) ?? (info?["executable"] as? String), !run.isEmpty else { throw ZapUnavailable.unreadableRecord }
            addStep(ZapStep(.script, [run]))
            if info?["sudo"] as? Bool == true { needsPassword = true }
            return true
        default:
            throw ZapUnavailable.unknownStep(name)
        }
    }

    private static func strings(_ value: Any?) throws -> [String] {
        if let s = value as? String { return [s] }
        guard let list = value as? [Any] else { throw ZapUnavailable.unreadableRecord }
        return try list.map {
            guard let s = $0 as? String else { throw ZapUnavailable.unreadableRecord }
            return s
        }
    }

    /// What brew will load for `brew uninstall --zap <token>`: never the
    /// tap's current definition, which can name other files.
    public static func installed(caskroom: String, token: String, prefix: String, home: String, macOSMajor: Int) throws -> CaskRemoval {
        guard !token.isEmpty, token != ".", token != "..", !token.contains("/") else { throw ZapUnavailable.noRecord }
        let folder = caskroom + "/" + token
        var st = stat()
        // brew passes over a linked folder (a renamed cask).
        guard lstat(folder, &st) == 0, st.st_mode & S_IFMT == S_IFDIR else { throw ZapUnavailable.noRecord }
        let found = try BrewGlob.expandLiteral(folder + "/.metadata", "*/*")
        guard !found.unreadable else { throw ZapUnavailable.unreadableRecord }
        guard let newest = found.matches.map({ ($0 as NSString).lastPathComponent }).max() else { throw ZapUnavailable.noRecord }
        let latest = found.matches.filter { ($0 as NSString).lastPathComponent == newest }
        let base = latest[0] + "/Casks/" + token
        let files = ["json", "internal.json", "rb"].filter { access(base + "." + $0, F_OK) == 0 }
        guard !files.isEmpty else { throw ZapUnavailable.noRecord }
        guard latest.count == 1, files.count == 1, files[0] != "internal.json" else { throw ZapUnavailable.unreadableRecord }

        let receipt = try object(folder + "/.metadata/INSTALL_RECEIPT.json")
        var artifacts: Any?
        if files[0] == "json" {
            guard let file = try object(base + ".json") else { throw ZapUnavailable.unreadableRecord }
            if let v = file["variations"] as? [String: Any], !v.isEmpty { throw ZapUnavailable.unreadableRecord }
            artifacts = file["artifacts"].flatMap { $0 is NSNull ? nil : $0 }
        } else {
            let built = (receipt?["built_on"] as? [String: Any])?["os_version"] as? String ?? ""
            let major = built.split(separator: " ").last?.split(separator: ".").first.flatMap { Int($0) }
            guard major == macOSMajor else { throw ZapUnavailable.otherMacOS }
        }
        if artifacts == nil { artifacts = receipt?["uninstall_artifacts"] }
        if artifacts == nil || artifacts is NSNull || (artifacts as? [Any])?.isEmpty == true { throw ZapUnavailable.noRecord }

        var out = try parse(artifacts: artifacts)
        if receipt?["uninstall_flight_blocks"] as? Bool == true {
            out.addStep(ZapStep(.caskCommands))
            out.needsPassword = true
        }
        // The placeholders of brew's API (global.rb). An app folder other
        // than the default would be a guess.
        for i in out.rules.indices {
            let p = out.rules[i].pattern.replacingOccurrences(of: "$HOMEBREW_PREFIX", with: prefix)
                .replacingOccurrences(of: "$HOMEBREW_CELLAR", with: prefix + "/Cellar").replacingOccurrences(of: "/$HOME", with: home)
            if p.contains("$APPDIR") || p.contains("$HOMEBREW_") { throw ZapUnavailable.unreadableRecord }
            out.rules[i].pattern = p
        }
        return out
    }

    /// nil: no such file.
    private static func object(_ path: String) throws -> [String: Any]? {
        guard access(path, F_OK) == 0 else { return nil }
        guard let data = FileManager.default.contents(atPath: path),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { throw ZapUnavailable.unreadableRecord }
        return object
    }
}

// MARK: the files

extension CaskRemoval {
    /// Folders that hold many apps' files or the user's own. brew skips
    /// most of them itself; a cask that names one is not one to follow.
    static let sharedHomeFolders = ["Applications", "Desktop", "Documents", "Downloads", "Library", "Movies", "Music", "Pictures", "Public",
                                    ".config", ".local", ".ssh"]
        + ["Application Scripts", "Application Support", "Caches", "Containers", "Group Containers", "HTTPStorages", "Keychains", "LaunchAgents",
           "Logs", "Mobile Documents", "Preferences", "Saved Application State", "WebKit"].map { "Library/" + $0 }

    /// What a zap would remove now. `protected`: folders it must not reach
    /// (Tankard's own, with the previous versions it keeps). `prefix`:
    /// Homebrew's, which must not go as a whole.
    public func scan(home: String, prefix: String? = nil, protected: [String]) throws -> ZapPlan {
        let kept = protected.map(Self.resolved)
        let guarded = kept + ([home] + (prefix.map { [$0, $0 + "/Caskroom"] } ?? [])).map(Self.resolved)
        let shared = Set(Self.sharedHomeFolders.map { Self.resolved(home + "/" + $0) } + ["/applications", "/library", "/users"])
        var fates: [String: ZapFate] = [:]
        var unreadable: [String] = []

        func look(_ rule: Rule, shown: String) throws {
            var path = rule.pattern
            if path == "~" || path.hasPrefix("~/") { path = home + path.dropFirst() }
            guard path.hasPrefix("/") else { return } // brew skips it
            let parts = path.split(separator: "/")
            guard !parts.contains("."), !parts.contains("..") else { return } // and this
            let found = try BrewGlob.expand(path)
            if found.unreadable, !unreadable.contains(shown) { unreadable.append(shown) }
            for p in found.matches {
                if rule.fate == .ifEmpty {
                    var st = stat()
                    guard lstat(p, &st) == 0, st.st_mode & S_IFMT == S_IFDIR else { continue }
                } else {
                    let me = Self.resolved(p)
                    let inside = me == "/" ? "/" : me + "/"
                    if shared.contains(me) || guarded.contains(where: { $0 == me || $0.hasPrefix(inside) })
                        || kept.contains(where: { me.hasPrefix($0 + "/") }) { throw ZapUnavailable.tooBroad(shown) }
                }
                fates[p] = max(fates[p] ?? rule.fate, rule.fate)
            }
        }

        for r in rules { try look(r, shown: r.pattern) }
        // `launchctl` ends the service, then `rm -f`s its file. A wildcard
        // there means the running services it matches: their files may go.
        for service in steps.filter({ $0.kind == .launchctl }).flatMap(\.names) {
            // brew looks for a wildcard anywhere in a running service's name.
            let name = service.contains("*") ? "*" + service.trimmingCharacters(in: ["*"]) + "*" : service
            for folder in ["~/Library/LaunchAgents/", "~/Library/LaunchDaemons/", "/Library/LaunchAgents/", "/Library/LaunchDaemons/"] {
                try look(Rule(.forGood, folder + name + ".plist"), shown: folder + service + ".plist")
            }
        }
        // What is in a folder goes where the folder goes.
        for p in fates.keys {
            var parent = (p as NSString).deletingLastPathComponent
            while parent.count > 1 {
                if let f = fates[parent], f != .ifEmpty { fates[p] = max(fates[p]!, f) }
                parent = (parent as NSString).deletingLastPathComponent
            }
        }
        return ZapPlan(removal: self, items: fates.map { ZapItem(path: $0.key, fate: $0.value) }.sorted { $0.path < $1.path }, unreadable: unreadable)
    }

    /// The path with links in its parent folders followed, in lower case
    /// (the disk usually ignores case; a match too many only refuses).
    static func resolved(_ path: String) -> String {
        let clean = "/" + path.split(separator: "/").joined(separator: "/")
        guard clean != "/" else { return "/" }
        let parent = (clean as NSString).deletingLastPathComponent, name = (clean as NSString).lastPathComponent
        let real = realpath(parent, nil).map { p -> String in
            defer { free(p) }
            return String(cString: p)
        }
        if let real { return ((real == "/" ? "" : real) + "/" + name).lowercased() }
        return clean.lowercased()
    }
}

extension ZapPlan {
    /// Whether what was confirmed no longer covers this: a file more, a
    /// worse end for one, something new that can't be read, or another
    /// definition.
    public func needsNewConsent(after confirmed: ZapPlan) -> Bool {
        guard removal == confirmed.removal, Set(unreadable).isSubset(of: confirmed.unreadable) else { return true }
        let seen = Dictionary(confirmed.items.map { ($0.path, $0.fate) }, uniquingKeysWith: max)
        return items.contains { i in seen[i.path].map { i.fate > $0 } ?? true }
    }
}
