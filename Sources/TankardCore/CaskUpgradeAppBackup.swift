import Foundation

/// What a failed cask upgrade left after Homebrew moved an App artifact
/// into Caskroom and did not print a later `Reverting upgrade`.
///
/// Homebrew's `start_upgrade` copies the app to
/// `Caskroom/<token>/<old-version>/` and removes it from Applications
/// before `started_upgrade` is set. A failure in that window (for example
/// a Binary unlink that needed `sudo` after the password dialog was
/// cancelled) skips `revert_upgrade`, so the app stays out of Applications.
public struct CaskUpgradeAppBackup: Equatable, Sendable {
    /// Bundle name from `Backing up App '…'`, when the log has it.
    public var appFileName: String?
    /// Applications path from `Removing App '…'`, when the log has it.
    public var applicationsPath: String?
    /// Caskroom path from `Backing up App '…' to '…'`, when the log has it.
    public var caskroomPath: String?

    public init(appFileName: String? = nil, applicationsPath: String? = nil, caskroomPath: String? = nil) {
        self.appFileName = appFileName
        self.applicationsPath = applicationsPath
        self.caskroomPath = caskroomPath
    }

    /// The failure-sheet warning: the app may be gone from Applications,
    /// where the Caskroom copy is, and how to recover without relying on Retry.
    public func warning(for name: String) -> String {
        if let path = caskroomPath, !path.isEmpty {
            return String(localized: "\(name) may have been removed from Applications during the failed upgrade. The previous copy is at \(path). Move that app back to Applications to restore it. To download a fresh copy, use Reinstall; brew reinstall --cask removes the Caskroom folder first, so copy the backup aside before reinstalling. Retrying the upgrade will not put the app back while that backup is still in Caskroom.")
        }
        return String(localized: "\(name) may have been removed from Applications during the failed upgrade. Look in Homebrew's Caskroom for the previous copy and move it back to Applications. To download a fresh copy, use Reinstall; brew reinstall --cask removes the Caskroom folder first. Retrying the upgrade will not put the app back until the app is restored.")
    }

    /// Short next-step line for the failure sheet.
    public static var recoveryStep: String {
        String(localized: "Move the backed-up app from Caskroom back to Applications, or use Reinstall to download a fresh copy. Retrying the upgrade will not restore the app.")
    }

    /// Sheet subtitle when a failed cask upgrade left the app out of Applications.
    public static var subtitle: String {
        String(localized: "The app may have been removed from Applications")
    }
}

/// Reads Homebrew's cask-upgrade log for an App artifact that was backed
/// up or removed with no later `Reverting upgrade`, or one that failed.
public enum CaskUpgradeAppBackupParser {
    /// Leftover backup after a failed upgrade of `caskName`. Nil when the
    /// log never moved an App, or Homebrew reverted the upgrade afterwards
    /// (and that worked).
    /// `caskName` slices a multi-cask log at `==> Upgrading <token>` lines;
    /// a single-cask log with no such marker is read as a whole.
    public static func leftover(in lines: [String], caskName: String? = nil) -> CaskUpgradeAppBackup? {
        leftover(in: section(lines, caskName: caskName))
    }

    static func leftover(in lines: [String]) -> CaskUpgradeAppBackup? {
        var lastMove = -1
        var backup = CaskUpgradeAppBackup()
        var sawMove = false
        for (i, raw) in lines.enumerated() {
            let line = stripHeading(raw)
            if let parsed = parseBackup(line) {
                sawMove = true
                lastMove = i
                if backup.appFileName == nil { backup.appFileName = parsed.appFileName }
                backup.caskroomPath = parsed.caskroomPath
            } else if let path = parseRemoval(line) {
                sawMove = true
                lastMove = i
                backup.applicationsPath = path
                if backup.appFileName == nil {
                    backup.appFileName = (path as NSString).lastPathComponent
                }
            }
        }
        guard sawMove else { return nil }
        // The copy to the Caskroom failed (a full disk): the app never moved.
        if backup.applicationsPath == nil, lines[(lastMove + 1)...].contains(where: {
            let line = stripHeading($0)
            return line.hasPrefix("Error: ") && line.contains("Failure while executing") && line.contains("/bin/cp") && line.contains(".homebrew-backup-")
        }) { return nil }
        guard let revert = lines.lastIndex(where: { stripHeading($0).localizedCaseInsensitiveContains("Reverting upgrade") }),
              revert > lastMove else { return backup }
        // "Rolling back the failed upgrade of foo also failed: …"
        // (cask/upgrade/installation.rb): the app isn't back.
        let failed = lines[revert...].contains { raw in
            let line = stripHeading(raw)
            return line.hasPrefix("Rolling back the failed upgrade of ") && line.contains(" also failed")
        }
        return failed ? backup : nil
    }

    /// Lines belonging to `caskName` in a log that upgrades several casks.
    /// No matching `==> Upgrading` marker: the whole log (one cask).
    public static func section(_ lines: [String], caskName: String?) -> [String] {
        guard let caskName, !caskName.isEmpty else { return lines }
        var starts: [(Int, String)] = []
        for (i, raw) in lines.enumerated() {
            if let token = upgradeMarker(raw) { starts.append((i, token)) }
        }
        guard !starts.isEmpty else { return lines }
        guard let idx = starts.firstIndex(where: { names($0.1, caskName) }) else { return [] }
        let from = starts[idx].0
        let to = idx + 1 < starts.count ? starts[idx + 1].0 : lines.count
        return Array(lines[from..<to])
    }

    /// `==> Upgrading firefox` (not `==> Upgrading 3 outdated packages:`).
    static func upgradeMarker(_ raw: String) -> String? {
        let line = stripHeading(raw)
        guard line.hasPrefix("Upgrading ") else { return nil }
        let words = line.dropFirst("Upgrading ".count).split(separator: " ")
        guard words.count == 1, let w = words.first else { return nil }
        return String(w)
    }

    static func parseBackup(_ line: String) -> (appFileName: String, caskroomPath: String)? {
        // Backing up App 'Firefox.app' to '/opt/homebrew/Caskroom/firefox/133.0/Firefox.app'
        guard line.hasPrefix("Backing up App '") else { return nil }
        let rest = line.dropFirst("Backing up App '".count)
        guard let nameEnd = rest.firstIndex(of: "'") else { return nil }
        let name = String(rest[..<nameEnd])
        let after = rest[rest.index(after: nameEnd)...]
        guard after.hasPrefix(" to '"), after.hasSuffix("'") else { return nil }
        let path = String(after.dropFirst(" to '".count).dropLast())
        guard !name.isEmpty, !path.isEmpty else { return nil }
        return (name, path)
    }

    static func parseRemoval(_ line: String) -> String? {
        // Removing App '/Applications/Firefox.app'
        guard line.hasPrefix("Removing App '"), line.hasSuffix("'") else { return nil }
        let path = String(line.dropFirst("Removing App '".count).dropLast())
        return path.isEmpty ? nil : path
    }

    /// Drop Homebrew's `==>` / `Warning:` prefix and surrounding space.
    static func stripHeading(_ raw: String) -> String {
        var line = raw.trimmingCharacters(in: .whitespaces)
        if line.hasPrefix("==>") {
            line = String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces)
        } else if line.hasPrefix("Warning:") {
            line = String(line.dropFirst("Warning:".count)).trimmingCharacters(in: .whitespaces)
        }
        return line
    }

    static func names(_ marker: String, _ caskName: String) -> Bool {
        if marker == caskName { return true }
        let markerTail = marker.split(separator: "/").last.map(String.init) ?? marker
        let nameTail = caskName.split(separator: "/").last.map(String.init) ?? caskName
        return markerTail == nameTail
    }
}
