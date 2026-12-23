import Foundation
import TankardCore

// 0.9.12: input-hook apps (`InputHookApps`: dictation, shortcut and
// key-remapping tools) are quit by Tankard, gracefully, before their cask's
// upgrade, and never reopened. Why: on 2026-12-09 Tankard 0.9.11 let brew
// replace Wispr Flow while it ran; macOS's Accessibility prompt for the new
// build took focus while the old build's event tap was still live, and the
// keyboard became unusable. brew's own quit-and-reopen is switched off for
// these casks (HOMEBREW_NO_UPGRADE_QUIT_CASKS, see InsightSettings), so brew
// has no app of its own to reopen: cask/upgrade.rb reopens only bundle IDs
// its quit step recorded (`bundle_ids_to_reopen`, read at brew 7's
// abstract_uninstall.rb `uninstall_quit`), and `--no-quit` skips that step.

extension AppStore {
    /// Whether a package is a cask on the input-hook list.
    nonisolated static func isInputHook(_ p: Package) -> Bool {
        p.kind == .cask && InputHookApps.isFlagged(cask: p.name, quitBundleIDs: p.quitBundleIDs)
    }

    /// The app's name as the user knows it ("Wispr Flow").
    nonisolated static func inputHookDisplayName(_ p: Package) -> String {
        guard let path = p.appPaths?.first else { return p.name }
        let file = (path as NSString).lastPathComponent
        return file.hasSuffix(".app") ? String(file.dropLast(4)) : file
    }

    /// How a held notice names the app: its app file when it has one, else
    /// brew's display name for the cask ("Karabiner-Elements"), else the token.
    nonisolated static func inputHookHeldName(_ p: Package) -> String {
        if p.appPaths?.first != nil { return inputHookDisplayName(p) }
        return p.displayName ?? p.name
    }

    /// 0.9.17: what to type after `brew upgrade --cask`: the short token, with
    /// its tap when that isn't homebrew/cask (another tap can have the same one).
    nonisolated static func terminalToken(_ p: Package) -> String {
        guard let tap = p.tap, !tap.isEmpty, tap.lowercased() != "homebrew/cask" else { return p.name }
        return p.qualifiedName
    }

    /// The step's last look before it starts (after every step before it
    /// finished): an input-hook cask whose app is open now has the app quit,
    /// and is held, not started, when it can't be. `other`: the caller's own
    /// skip check, asked next.
    func inputHookSkipCheck(_ action: SessionAction, then other: ((Package) -> CommandQueue.SkipCheck?)?)
        -> ((Package) -> CommandQueue.SkipCheck?)? {
        guard action == .upgrade else { return other }
        let dontQuit = insights.settings.dontQuitAppsDuringUpgrade
        return { [weak self] p in
            guard Self.isInputHook(p) else { return other?(p) }
            let next = other?(p)
            return { [weak self] in
                if let held = await self?.quitInputHookApps(of: p, dontQuit: dontQuit) { return held }
                return await next?()
            }
        }
    }

    /// The bundle IDs of a cask's installed apps, read from their Info.plist.
    func resolvedBundleIDs(_ p: Package) -> [String] {
        (p.appPaths ?? []).compactMap(bundleIDResolver)
    }

    /// nil: the step may start (the app wasn't open, or is gone now). A
    /// reason: the step is held; the same words go to the sheet.
    func quitInputHookApps(of p: Package, dontQuit: Bool) async -> String? {
        let ids = resolvedBundleIDs(p)
        let running = autoUpdate.conditions.runningApps()
        let open = AutoUpdateSafeMode.matchingRunningApps(p, running: running, resolved: ids)
        let name = Self.inputHookDisplayName(p)
        func hold(_ text: String) -> String {
            upgrade?.appNotices.append(text)
            return text
        }
        // 0.9.13 (sweep K1): fail closed. A process the cask's `uninstall
        // signal` stanza names is its app, open, though nothing else finds
        // it: held, and nothing is sent to it. Held steps never reach brew.
        let signalOpen = AutoUpdateSafeMode.matchingSignalApps(p, running: running).filter { !open.contains($0) }
        if !signalOpen.isEmpty {
            let shown = Self.inputHookHeldName(p)
            return hold(String(localized: "\(shown) upgrade held: it is running. Quit it, then run in Terminal: brew upgrade --cask \(Self.terminalToken(p))"))
        }
        guard !open.isEmpty else {
            // Nothing found running. That only means "closed" when Tankard
            // could have found it: the cask has an app, and an ID (from its
            // Info.plist or its quit stanza) to know it by. A pkg cask with
            // no app artifact, or an app with no ID, can't be told: held.
            if !(p.appPaths ?? []).isEmpty, !(ids.isEmpty && (p.quitBundleIDs ?? []).isEmpty) { return nil }
            let shown = Self.inputHookHeldName(p)
            return hold(String(localized: "\(shown) upgrade held: Tankard can't safely tell if it's running. Quit it if it's open, then run in Terminal: brew upgrade --cask \(Self.terminalToken(p))"))
        }
        // "Don't quit running apps during upgrades" is the user's word: the
        // app isn't quit. Replaced while running is what locked a Mac, so
        // the step waits instead.
        if dontQuit {
            return hold(String(localized: "\(name) is running and \"Don't quit running apps during upgrades\" is on, so its upgrade was held. Quit it, then upgrade again."))
        }
        // Open (found by its path) but with no ID to know it by, from the
        // installed app or the cask's quit stanza: not quit blindly, and
        // never upgraded while open.
        if ids.isEmpty, (p.quitBundleIDs ?? []).isEmpty {
            return hold(String(localized: "\(name) is running, but Tankard can't tell which app to quit, so its upgrade was held. Quit it yourself, then upgrade again."))
        }
        let result = await InputHookQuit.run(open, conditions: autoUpdate.conditions, timing: inputHookQuitTiming)
        guard result.stillRunning.isEmpty else {
            return hold(String(localized: "\(name) didn't quit, so its upgrade was held. Quit it yourself, then upgrade again."))
        }
        inputHookClosed[p.id] = name
        return nil
    }

    /// The notice for a finished step of an app Tankard closed (see
    /// `UpgradeSession.appNoticeAfter`); each app once.
    func inputHookNotice(_ p: Package, succeeded: Bool) -> String? {
        guard let name = inputHookClosed.removeValue(forKey: p.id) else { return nil }
        return succeeded
            ? String(localized: "\(name) was updated and is closed. Reopen it when ready; macOS may ask you to grant Accessibility again.")
            : String(localized: "\(name) was closed for its upgrade, which didn't finish, and is still closed. Reopen it when ready.")
    }
}
