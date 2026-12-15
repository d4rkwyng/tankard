import Foundation

// 0.9.16: `systemextensionsctl list` as text, and whether a cask's system
// extension is still the old one. The tool itself runs in the app model
// (no privileges, off the main thread). An unreadable list is `.unknown`
// and is never treated as stale.

public struct SystemExtensionEntry: Equatable, Sendable {
    public var enabled: Bool
    public var active: Bool
    public var teamID: String
    public var bundleID: String
    /// "1.106.5/101.106.5" as the tool prints it.
    public var version: String
    public var shortVersion: String
    public var buildVersion: String
    public var name: String
    /// The bracketed state, for example "[activated enabled]".
    public var state: String

    public init(enabled: Bool, active: Bool, teamID: String, bundleID: String, version: String,
                shortVersion: String, buildVersion: String, name: String, state: String) {
        self.enabled = enabled
        self.active = active
        self.teamID = teamID
        self.bundleID = bundleID
        self.version = version
        self.shortVersion = shortVersion
        self.buildVersion = buildVersion
        self.name = name
        self.state = state
    }
}

public enum SystemExtensionList {
    public enum Parsed: Equatable, Sendable {
        /// The tool didn't run, or its output wasn't a list.
        case unknown
        /// A list was read. Empty for "0 extension(s)".
        case entries([SystemExtensionEntry])
    }

    /// Parses `systemextensionsctl list`. Empty or unrecognizable text is
    /// `.unknown`. "0 extension(s)" is an empty list, not a failure to read.
    public static func parse(_ text: String) -> Parsed {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.contains("extension(s)") else { return .unknown }
        var rows: [SystemExtensionEntry] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if let entry = entry(String(line)) { rows.append(entry) }
        }
        return .entries(rows)
    }

    private static func entry(_ line: String) -> SystemExtensionEntry? {
        let trimmed = line.trimmingCharacters(in: .newlines)
        if trimmed.hasPrefix("---") || trimmed.contains("extension(s)") { return nil }
        let cols = trimmed.split(separator: "\t", omittingEmptySubsequences: false).map {
            $0.trimmingCharacters(in: .whitespaces)
        }
        guard let bundleCol = cols.firstIndex(where: isBundleColumn), bundleCol >= 1, cols.count > bundleCol + 2 else { return nil }
        let team = cols[bundleCol - 1]
        let field = cols[bundleCol]
        guard let open = field.lastIndex(of: "("), let close = field.lastIndex(of: ")"), open < close else { return nil }
        let bundleID = field[..<open].trimmingCharacters(in: .whitespaces)
        let version = String(field[field.index(after: open)..<close])
        let parts = version.split(separator: "/", maxSplits: 1).map(String.init)
        guard !team.isEmpty, !bundleID.isEmpty, !version.isEmpty else { return nil }
        let enabled = bundleCol >= 3 && cols[bundleCol - 3] == "*"
        let active = cols[bundleCol - 2] == "*"
        return SystemExtensionEntry(enabled: enabled, active: active, teamID: team, bundleID: String(bundleID),
                                    version: version, shortVersion: parts.first ?? version,
                                    buildVersion: parts.count > 1 ? parts[1] : "",
                                    name: cols[bundleCol + 1], state: cols[bundleCol + 2])
    }

    /// "id (1.106.5/101.106.5)", and not the header "bundleID (version)".
    private static func isBundleColumn(_ field: String) -> Bool {
        guard let open = field.lastIndex(of: "("), let close = field.lastIndex(of: ")"), open < close else { return false }
        return field[field.index(after: open)..<close].contains(where: \.isNumber)
    }
}

public enum SystemExtensionVerdict: Equatable, Sendable {
    /// The activated extension matches the bundle. `rebootNote` is set when
    /// an older one is only waiting to be removed on reboot: that is not a
    /// failure and does not need a restart.
    case current(rebootNote: String?)
    /// Activated on an older version, or only waiting for the user on an
    /// older version, or left terminated with nothing newer enabled.
    case stale
    /// The list was read and has no extension of this app: nothing to check.
    case absent
    /// The list couldn't be read, or the bundle's versions are missing.
    case unknown
}

public enum SystemExtensionCheck {
    /// `appBundleID` is the app's id (`io.tailscale.ipn.macsys`). An
    /// extension of that app has that id or that id plus a suffix
    /// (`.network-extension`). Versions are the bundle on disk. When both
    /// are missing the verdict is unknown: never stale.
    public static func verdict(parsed: SystemExtensionList.Parsed, appBundleID: String,
                               shortVersion: String?, buildVersion: String?) -> SystemExtensionVerdict {
        // Only a list that couldn't be read is unknown here. No known app id
        // (a cask nothing names a running app for) leaves nothing to check.
        guard case .entries(let all) = parsed else { return .unknown }
        guard !appBundleID.isEmpty else { return .absent }
        let prefix = appBundleID + "."
        let family = all.filter { $0.bundleID == appBundleID || $0.bundleID.hasPrefix(prefix) }
        guard !family.isEmpty else { return .absent }
        let disk = [shortVersion, buildVersion].compactMap { $0 }.filter { !$0.isEmpty }
        guard !disk.isEmpty else { return .unknown }

        func matches(_ entry: SystemExtensionEntry) -> Bool {
            // Both of the bundle's versions and both of the extension's are
            // known: both must match, so a build-only (or short-only) match
            // can't hide an old extension.
            if let short = shortVersion, let build = buildVersion, !short.isEmpty, !build.isEmpty,
               !entry.shortVersion.isEmpty, !entry.buildVersion.isEmpty {
                return entry.shortVersion == short && entry.buildVersion == build
            }
            return disk.contains(entry.shortVersion) || disk.contains(entry.buildVersion) || disk.contains(entry.version)
        }
        func enabled(_ entry: SystemExtensionEntry) -> Bool { entry.state.contains("[activated enabled]") }
        func waiting(_ entry: SystemExtensionEntry) -> Bool { entry.state.contains("[activated waiting for user]") }
        func terminated(_ entry: SystemExtensionEntry) -> Bool { entry.state.contains("[terminated waiting to uninstall on reboot]") }

        if family.contains(where: { enabled($0) && !matches($0) }) { return .stale }
        if family.contains(where: { enabled($0) && matches($0) }) {
            let old = family.filter { terminated($0) && !matches($0) }
            guard let first = old.first else { return .current(rebootNote: nil) }
            let versions = old.map { $0.shortVersion.isEmpty ? $0.version : $0.shortVersion }.joined(separator: ", ")
            let note = old.count == 1
                ? String(localized: "An older \(first.name) (\(versions)) is waiting to be removed on reboot.")
                : String(localized: "Older \(first.name) extensions (\(versions)) are waiting to be removed on reboot.")
            return .current(rebootNote: note)
        }
        // Nothing current is activated and enabled.
        if family.contains(where: { waiting($0) && !matches($0) }) { return .stale }
        if family.contains(where: terminated) { return .stale }
        if family.contains(where: { waiting($0) && matches($0) }) { return .current(rebootNote: nil) }
        return .unknown
    }
}
