import Foundation

/// 0.9.12: apps that watch or inject keyboard input (dictation, shortcut
/// and key-remapping tools). Upgrading one while it runs replaces the app
/// under macOS's Accessibility and Input Monitoring grants; the new build
/// asks for them again while the old one's event tap is still live, and the
/// system prompt can take focus while the keyboard is being rewritten (Derek's
/// Mac, 2026-12-09, Wispr Flow). Tankard quits such an app itself, gracefully,
/// before its upgrade, and never reopens it.
///
/// This list is curated, not derived: no cask field says "installs an
/// input hook". Source: the tokens of well-known dictation, launcher,
/// key-remapping and text-expansion tools, each checked to exist in the
/// Homebrew cask index (cask_names.txt, 2026-12-09). `CGGetEventTapList` was
/// evaluated and is not used: it names the process that owns a tap, not its
/// cask, so a list built from it would be partial and look complete. A cask
/// missing here upgrades as before.
public enum InputHookApps {
    /// Cask tokens (the part after any `tap/` prefix).
    public static let caskTokens: Set<String> = [
        "wispr-flow", "superwhisper", "karabiner-elements", "hammerspoon",
        "bettertouchtool", "keyboard-maestro", "raycast", "alfred",
        "textexpander", "espanso", "homerow",
    ]

    /// Bundle IDs (exact, or ending in one `*`, see `QuitID`) that flag a
    /// cask whose `uninstall quit` stanza lists them, whatever its token.
    /// Only the one given for Wispr Flow is listed: the others could not be
    /// read from a cask here, and an unread ID is not shipped.
    public static let bundleIDs: [String] = [
        "com.electron.wispr-flow*",
    ]

    /// The token of `name` ("homebrew/cask/wispr-flow" -> "wispr-flow").
    static func token(_ name: String) -> String {
        name.split(separator: "/").last.map(String.init)?.lowercased() ?? name.lowercased()
    }

    /// Whether a cask is on the list: by token, or because one of the
    /// bundle IDs its uninstall stanza quits is.
    public static func isFlagged(cask name: String, quitBundleIDs: [String]?) -> Bool {
        if caskTokens.contains(token(name)) { return true }
        return (quitBundleIDs ?? []).contains { id in bundleIDs.contains { QuitID.matches(pattern: $0, bundleID: id) || $0 == id } }
    }

    /// Whether a running app (by bundle ID) is on the list.
    public static func isFlagged(runningBundleID id: String) -> Bool {
        bundleIDs.contains { QuitID.matches(pattern: $0, bundleID: id) }
    }
}

/// A bundle ID as a cask's `uninstall quit` stanza writes it: an exact ID,
/// or an ID ending in a single `*` (Homebrew expands a `*` anywhere against
/// the running apps; Tankard supports only the trailing form, and treats any
/// other `*` as matching nothing, never as a wider pattern).
public enum QuitID {
    /// DELIBERATELY NARROWER than Homebrew's `expand_bundle_id` (a plain
    /// prefix glob, so `x.app*` also names `x.appfoo`): an unrelated ID that
    /// merely starts the same way is never taken for the cask's app (HK-47,
    /// 2026-12-09).
    /// The boundary is a dot: `com.electron.wispr-flow*` matches the ID
    /// itself and `com.electron.wispr-flow.helper`, and not
    /// `com.electron.other`, `com.electron.wispr-flowx-unrelated` or
    /// `org.com.electron.wispr-flow`. A pattern whose prefix already ends in
    /// a dot (`com.example.*`) is a plain prefix of what follows the dot.
    /// Case-insensitive, as Homebrew's `expand_bundle_id` is.
    public static func matches(pattern: String, bundleID: String) -> Bool {
        let stars = pattern.filter { $0 == "*" }.count
        guard stars > 0 else { return pattern.caseInsensitiveCompare(bundleID) == .orderedSame }
        guard stars == 1, pattern.hasSuffix("*") else { return false }
        let prefix = String(pattern.dropLast()).lowercased()
        guard !prefix.isEmpty else { return false }
        let id = bundleID.lowercased()
        if prefix.hasSuffix(".") { return id.hasPrefix(prefix) && id.count > prefix.count }
        return id == prefix || id.hasPrefix(prefix + ".")
    }
}
