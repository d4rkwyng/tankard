import Foundation
import TankardCore

// 0.9.10: remote-session-safe upgrades.
//
// Upgrading an app that carries your remote connection (Tailscale, a VPN, a
// remote-desktop host) from the far end of that connection can cut you off
// with the password dialog on a screen you can't reach: brew quits the app
// first and asks for sudo second. Tankard knows when someone is connected
// (`RemoteSession`), keeps a list of connection-critical casks, and while a
// session is remote it
//   - runs an explicit upgrade of a class A cask with brew's `--no-quit`, so
//     the password dialog appears while the connection is still up;
//   - leaves class A and B casks out of Upgrade All;
//   - offers a class B cask only "Upgrade when at this Mac";
//   - reopens a critical app that is not running again after an upgrade.
//
// Measured (macOS 15.7.7, tailscale-app 1.104.5 to 1.106.3, brew 7.0.19):
// `--no-quit` keeps the app running while the password is asked, but the
// pkg's own preinstall quits it and its postinstall opens it again, so the
// process restarts about 0.3 s later. Tankard never says "stays connected".

/// How an upgrade of a connection-critical cask behaves.
public enum ConnectionClass: String, Sendable {
    /// brew quits the app, then asks for the password; `--no-quit` moves the
    /// password dialog ahead of any stop. The app still restarts briefly.
    case a
    /// The upgrade removes the background service the connection runs on
    /// (launchctl in the cask's uninstall stanza, or an app with no password
    /// step to reorder): the connection drops whatever the flags say.
    case b
}

public enum ConnectionCritical {
    /// Class A (cask API, 2026-12-03: `uninstall` has `quit`, no `launchctl`).
    public static let builtinA: Set<String> = ["tailscale-app", "anydesk", "parsec"]
    /// Class B: launchctl services (zerotier-one, nordvpn, mullvad-vpn,
    /// protonvpn, teamviewer, splashtop-streamer, jump-desktop-connect,
    /// chrome-remote-desktop-host) and rustdesk, which has no password step
    /// for `--no-quit` to reorder and bounces its own session.
    public static let builtinB: Set<String> = [
        "zerotier-one", "nordvpn", "mullvad-vpn", "protonvpn", "teamviewer", "splashtop-streamer",
        "jump-desktop-connect", "chrome-remote-desktop-host", "rustdesk",
    ]

    /// A cask's class: the built-in lists, then the user's own tokens (class
    /// B: Tankard can't know what an unlisted app's uninstall does, and
    /// never promises more than it measured). nil: not connection-critical.
    public static func classify(_ p: Package, userTokens: Set<String>) -> ConnectionClass? {
        guard p.kind == .cask else { return nil }
        let token = token(of: p)
        if builtinA.contains(token) { return .a }
        if builtinB.contains(token) || userTokens.contains(token) { return .b }
        return nil
    }

    /// A cask's token as brew names it ("tailscale-app"), lower case.
    public static func token(of p: Package) -> String {
        (p.name.contains("/") ? (p.name as NSString).lastPathComponent : p.name).lowercased()
    }

    /// Settings' list: cask tokens separated by commas, spaces or lines. A
    /// tap-qualified name ("homebrew/cask/foo") counts as its token.
    public static func tokens(from text: String) -> [String] {
        var seen = Set<String>()
        return text.split(whereSeparator: { ",; \t\n".contains($0) })
            .map { ($0.lowercased() as NSString).lastPathComponent }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }
}

/// What the store knows about the session when it builds or starts a run.
public struct RemotePolicy: Equatable, Sendable {
    public var remote: RemoteSession
    public var userTokens: Set<String>
    /// Tankard runs in the user's GUI session as the console user
    /// (`GUISession.allowsNoQuit`): the only place `--no-quit` is passed.
    public var guiSession: Bool

    public init(remote: RemoteSession = .none, userTokens: Set<String> = [], guiSession: Bool = false) {
        self.remote = remote
        self.userTokens = userTokens
        self.guiSession = guiSession
    }

    public static let off = RemotePolicy()
    public var isRemote: Bool { remote.isRemote }

    /// The class that applies now. Class A with no GUI session counts as B:
    /// without the guard `--no-quit` isn't passed, so brew would quit the
    /// app before asking for the password.
    public func effectiveClass(_ p: Package) -> ConnectionClass? {
        guard let c = ConnectionCritical.classify(p, userTokens: userTokens) else { return nil }
        return c == .a && !guiSession ? .b : c
    }
}

public enum RemoteUpgrade {
    /// Upgrade All: while remote, class A and B casks are left out.
    public static func filterUpgradeAll(_ packages: [Package], policy: RemotePolicy) -> (kept: [Package], leftOut: [Package]) {
        guard policy.isRemote else { return (packages, []) }
        var kept: [Package] = [], out: [Package] = []
        for p in packages { if policy.effectiveClass(p) != nil { out.append(p) } else { kept.append(p) } }
        return (kept, out)
    }

    /// An explicit selection: while remote, class B casks can't run (they
    /// are offered "Upgrade when at this Mac"); class A runs with a note.
    public static func splitExplicit(_ packages: [Package], policy: RemotePolicy)
        -> (run: [Package], safe: [Package], deferred: [Package]) {
        guard policy.isRemote else { return (packages, [], []) }
        var run: [Package] = [], safe: [Package] = [], deferred: [Package] = []
        for p in packages {
            switch policy.effectiveClass(p) {
            case .b: deferred.append(p)
            case .a: run.append(p); safe.append(p)
            case nil: run.append(p)
            }
        }
        return (run, safe, deferred)
    }

    /// `HOMEBREW_NO_UPGRADE_QUIT_CASKS=1` for a cask upgrade of class A
    /// while remote, and only in the user's GUI session. Never otherwise,
    /// and never for a package whose class is B (those don't run remotely).
    public static func environment(_ action: SessionAction, _ p: Package, policy: RemotePolicy) -> [String: String] {
        guard action == .upgrade, p.kind == .cask, policy.isRemote, policy.guiSession,
              ConnectionCritical.classify(p, userTokens: policy.userTokens) == .a else { return [:] }
        return [InsightSettings.noQuitKey: "1"]
    }

    // MARK: words

    /// Class A, while remote. Never claims a duration or that the connection stays up.
    public static var classANote: String {
        String(localized: "Asks for your password first, while you're still connected. The app restarts briefly afterward; your remote session may drop for a moment and reconnect.")
    }

    public static func classBNote(_ names: [String]) -> String {
        String(localized: "This will drop your remote connection: \(ListFormatter.localizedString(byJoining: names)) stops its service during the upgrade. Upgrade it when you're at this Mac.")
    }

    public static func leftOutNote(_ names: [String]) -> String {
        String(localized: "Left out because you're connected remotely: \(ListFormatter.localizedString(byJoining: names)).")
    }

    /// 0.9.11: how to do the held upgrades. `runnable`: the left-out casks a
    /// single-package upgrade can run from here (class A); it never says the
    /// connection stays up.
    public static func leftOutHow(runnable: [String]) -> String {
        let list = ListFormatter.localizedString(byJoining: runnable)
        switch runnable.count {
        case 0:
            return String(localized: "At this Mac, Tankard upgrades these as usual. Upgrading them from here would drop your connection.")
        case 1:
            return String(localized: "At this Mac, Tankard upgrades these as usual. From here, upgrade \(list) on its own; it may drop your connection for a moment, so do it when you can reconnect.")
        default:
            return String(localized: "At this Mac, Tankard upgrades these as usual. From here, upgrade \(list) each on its own; it may drop your connection for a moment, so do it when you can reconnect.")
        }
    }

    public static var nothingFromHereTitle: String { String(localized: "Nothing to upgrade from here") }

    public static var waitsTitle: String { String(localized: "Not while you're connected remotely") }

    public static var deferButton: String { String(localized: "Upgrade when at this Mac") }

    public static func deferredNotice(_ names: [String]) -> String {
        String(localized: "Waiting for this Mac: \(ListFormatter.localizedString(byJoining: names)) will be offered when you're no longer connected remotely.")
    }

    public static func reopenedNote(_ app: String) -> String {
        String(localized: "\(app) was not running after the upgrade, so Tankard opened it again.")
    }

    public static func reopenFailedNote(_ app: String) -> String {
        String(localized: "\(app) is not running and Tankard could not open it again. Open it from the Applications folder when you are at this Mac.")
    }
}

// MARK: reopen safety net

/// A critical app that was open when an upgrade started.
public struct ReopenTarget: Equatable, Sendable {
    public var packageID: String
    public var appName: String
    public var bundleID: String
    public init(packageID: String, appName: String, bundleID: String) {
        self.packageID = packageID
        self.appName = appName
        self.bundleID = bundleID
    }
}

public enum ReopenWatch {
    public enum Outcome: Equatable, Sendable {
        case running
        case reopened
        case failed
    }

    /// The connection-critical casks among `packages` whose app (by the
    /// bundle id its uninstall stanza quits) is running now. An app that
    /// wasn't open isn't opened by an upgrade.
    public static func targets(_ packages: [Package], userTokens: Set<String>, running: Set<String>) -> [ReopenTarget] {
        packages.compactMap { p in
            guard ConnectionCritical.classify(p, userTokens: userTokens) != nil,
                  let id = (p.quitBundleIDs ?? []).first(where: running.contains) else { return nil }
            let file = p.appPaths?.first.map { ($0 as NSString).lastPathComponent }
            let fromPath = file.map { $0.hasSuffix(".app") ? String($0.dropLast(4)) : $0 }
            // brew's display name ("Tailscale") first; else the app's file name; else the token.
            let name = p.displayName ?? fromPath ?? p.name
            return ReopenTarget(packageID: p.id, appName: name, bundleID: id)
        }
    }

    /// Polls `isRunning` every `poll` for up to `grace`; if the app never
    /// shows up, `reopen` (`open -b`) and look again for `verify`. Failure
    /// (the open failed or the app still isn't running) is reported, never
    /// swallowed.
    @MainActor
    public static func run(_ target: ReopenTarget, grace: Duration, poll: Duration, verify: Duration,
                           isRunning: (String) -> Bool,
                           reopen: (String) async -> Bool,
                           sleep: (Duration) async -> Void) async -> Outcome {
        var waited: Duration = .zero
        while true {
            if isRunning(target.bundleID) { return .running }
            if waited >= grace { break }
            await sleep(poll)
            waited += poll
        }
        guard await reopen(target.bundleID) else { return .failed }
        var verified: Duration = .zero
        while verified < verify {
            await sleep(poll)
            verified += poll
            if isRunning(target.bundleID) { return .reopened }
        }
        return isRunning(target.bundleID) ? .reopened : .failed
    }
}
