import Foundation
import Testing
import TankardCore
@testable import TankardAppModel

/// 0.9.12.1 (sweep finding K1): 0.9.12 upgraded karabiner-elements while it
/// ran. Its cask is a pkg: no `app` artifact and no `uninstall quit`, so
/// Tankard had no path and no bundle ID to find the running app by, and the
/// no-quit setting let brew replace it open. A flagged cask whose app Tankard
/// can't confirm is closed (an app artifact, an ID to know it by, and none of
/// its processes running) is now HELD: never passed to brew.
///
/// Real data: Tests/TankardCoreTests/Fixtures/K1/<token>.json is the output
/// of `brew info --json=v2 --cask <token>` for every InputHookApps token,
/// captured in a throwaway VM on 2026-12-09 (never host brew).
let k1Tokens = Array(InputHookApps.caskTokens).sorted()
/// Casks whose JSON has an `uninstall quit` ID.
let k1QuitIDTokens = ["alfred", "bettertouchtool", "hammerspoon", "raycast", "superwhisper", "textexpander"]
/// Casks with an app artifact and no quit ID: the installed app's Info.plist is the only ID.
let k1NoQuitIDTokens = ["espanso", "homerow", "keyboard-maestro", "wispr-flow"]

extension V0912InputHookQuitStoreTests {
    static func k1Cask(_ token: String) throws -> BrewInfoJSON.Cask {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("TankardCoreTests/Fixtures/K1/\(token).json")
        let cask = try JSONDecoder().decode(BrewInfoJSON.self, from: Data(contentsOf: url)).casks.first
        return try #require(cask, "\(token): no cask in the fixture")
    }

    /// The rig's wispr-flow stand-in, replaced by the real cask's fields.
    func k1Rig(_ token: String, running: [RunningApp], resolver: (@Sendable (String) -> String?)? = { _ in nil },
               exit: Int32 = 0, other: Bool = false) async throws -> (Rig, Package) {
        let r = try await rig(running: running, exit: exit)
        let cask = try Self.k1Cask(token)
        var rep = try #require(r.store.report)
        let i = try #require(rep.packages.firstIndex { $0.name == "wispr-flow" })
        var np = StatusClassifier(platform: BottlePlatform(arch: .arm64, macOSVersion: "27", cellar: "/opt/homebrew/Cellar"), intelbrewMode: false).classify(cask: cask, outdated: true)
        let old = rep.packages[i]
        np.status = old.status
        np.statusLabel = old.statusLabel
        np.installedVersion = old.installedVersion
        np.installedVersions = old.installedVersions
        np.currentVersion = old.currentVersion
        rep.packages[i] = np
        r.store.report = rep
        r.store.bundleIDResolver = resolver ?? { Bundle(path: $0)?.bundleIdentifier }
        let p = try #require(r.store.packages.first { $0.name == token })
        try #require(p.isManualUpgradeTarget, "\(token) is not an upgrade target in the rig")
        return (r, p)
    }

    /// brew starts other than the prefetch (`brew fetch` only downloads).
    func k1BrewArgs(_ r: Rig) -> [[String]] {
        r.seen.starts.map(\.args).filter { $0.first != "fetch" }
    }

    // MARK: 4a: karabiner-elements with its menu app running is held

    @Test func k1KarabinerWithItsMenuAppRunningIsHeldAndNeverReachesBrew() async throws {
        let menu = RunningApp(path: "/Applications/Karabiner-Elements.app/Contents/Library/Karabiner-Menu.app",
                              bundleID: "org.pqrs.Karabiner-Menu")
        let (r, p) = try await k1Rig("karabiner-elements", running: [menu])
        let s = try await run(r, [p])
        #expect(!k1BrewArgs(r).contains { $0.contains { $0.hasSuffix("karabiner-elements") } },
                "brew was given the held token: \(k1BrewArgs(r))")
        #expect(r.seen.caskStarts("karabiner-elements").isEmpty)
        #expect(state(s, "karabiner-elements") == .skipped)
        #expect(r.conditions.calls.isEmpty, "a held step sends nothing to the app, no quit and no signal: \(r.conditions.calls)")
        #expect(s.appNotices.contains { $0.contains("brew upgrade --cask karabiner-elements") }, "\(s.appNotices)")
    }

    // MARK: 4b: no app artifact and nothing running: can't tell, so held

    @Test func k1AFlaggedCaskWithNoAppArtifactAndNothingRunningIsHeld() async throws {
        let (r, p) = try await k1Rig("karabiner-elements", running: [])
        #expect(p.appPaths?.isEmpty == true, "the real cask has no app artifact")
        let s = try await run(r, [p])
        #expect(!k1BrewArgs(r).contains { $0.contains { $0.hasSuffix("karabiner-elements") } },
                "brew was given the held token: \(k1BrewArgs(r))")
        #expect(state(s, "karabiner-elements") == .skipped)
        #expect(s.appNotices.count == 1, "\(s.appNotices)")
        #expect(s.appNotices.first?.contains("Karabiner Elements") == true, "\(s.appNotices)")
        #expect(s.appNotices.first?.contains("brew upgrade --cask karabiner-elements") == true, "\(s.appNotices)")
        #expect(s.failedItems.isEmpty, "a held step is not a failure")
    }

    // MARK: 8a: every listed token, real data, never upgraded open

    /// Each token's real cask JSON, its app running (by path, or for the pkg
    /// cask by its signal-listed menu app): brew is never started while the
    /// app is open, and a step that is held says so.
    @Test(arguments: k1Tokens)
    func k1EveryListedTokenIsNeverUpgradedOpen(token: String) async throws {
        let cask = try Self.k1Cask(token)
        let path = try #require(cask.appPaths?.first ?? (token == "karabiner-elements"
            ? "/Applications/Karabiner-Elements.app/Contents/Library/Karabiner-Menu.app" : nil))
        let id = cask.quitBundleIDs?.first ?? (token == "karabiner-elements" ? "org.pqrs.Karabiner-Menu" : "stub.\(token)")
        let app = RunningApp(path: path, bundleID: id)
        let (r, p) = try await k1Rig(token, running: [app], resolver: { _ in "stub.\(token)" })
        #expect(InputHookApps.isFlagged(cask: p.name, quitBundleIDs: p.quitBundleIDs))
        let s = try await run(r, [p])
        let starts = r.seen.caskStarts(token)
        #expect(starts.allSatisfy { !$0.appRunning }, "\(token): brew started while the app was open")
        if starts.isEmpty {
            #expect(state(s, token) == .skipped)
            #expect(!s.appNotices.isEmpty, "\(token): held with no notice")
        } else {
            #expect(!r.conditions.quitRequests.isEmpty, "\(token): upgraded without a quit")
            #expect(state(s, token) == .done)
        }
    }

    // MARK: guards: pass before and after the fix

    /// An app artifact, an ID to know it by, not running: upgraded as ever.
    @Test func k1AFlaggedCaskWithAnAppAndAnIDThatIsNotRunningUpgradesNormally() async throws {
        let (r, p) = try await k1Rig("alfred", running: [])
        let s = try await run(r, [p])
        #expect(r.seen.caskStarts("alfred").count == 1, "\(k1BrewArgs(r))")
        #expect(r.conditions.calls.isEmpty)
        #expect(state(s, "alfred") == .done)
        #expect(s.appNotices.isEmpty, "\(s.appNotices)")
    }

    /// The four casks whose JSON names no quit ID, with the installed app's
    /// ID resolved (stubbed): quit, then upgraded.
    @Test(arguments: k1NoQuitIDTokens)
    func k1NoQuitIDTokensWithAResolvedIDAreQuitThenUpgraded(token: String) async throws {
        let cask = try Self.k1Cask(token)
        let app = RunningApp(path: try #require(cask.appPaths?.first), bundleID: "stub.\(token)")
        let (r, p) = try await k1Rig(token, running: [app], resolver: { _ in "stub.\(token)" })
        let s = try await run(r, [p])
        #expect(r.conditions.quitRequests == [app])
        let starts = r.seen.caskStarts(token)
        #expect(starts.count == 1 && starts.first?.appRunning == false, "\(starts)")
        #expect(state(s, token) == .done)
    }

    /// The six casks whose JSON has a quit ID keep their result.
    @Test(arguments: k1QuitIDTokens)
    func k1QuitIDTokensKeepTheirResult(token: String) async throws {
        let cask = try Self.k1Cask(token)
        let app = RunningApp(path: nil, bundleID: try #require(cask.quitBundleIDs?.first))
        let (r, p) = try await k1Rig(token, running: [app])
        let s = try await run(r, [p])
        #expect(r.conditions.quitRequests == [app])
        let starts = r.seen.caskStarts(token)
        #expect(starts.count == 1 && starts.first?.appRunning == false, "\(starts)")
        #expect(state(s, token) == .done)
    }

    // MARK: 8b: the held line, in every outcome a session can end in

    /// The held notice in a session where another step succeeds, one fails,
    /// and the held one stays held: it is never worded as an update, a close
    /// or a failure, and brew never gets its token.
    @Test(arguments: [Int32(0), Int32(1)])
    func k1HeldNoticeInEveryOutcome(exit: Int32) async throws {
        let (r, p) = try await k1Rig("karabiner-elements", running: [], exit: exit)
        // iterm2, made outdated like the stand-in (see aFlaggedAppThatIsNotRunning...).
        var rep = try #require(r.store.report)
        let k = try #require(rep.packages.firstIndex { $0.kind == .cask && $0.name == "iterm2" })
        rep.packages[k].upgradeAvailable = true
        rep.packages[k].installedVersion = p.installedVersion
        rep.packages[k].installedVersions = p.installedVersions
        rep.packages[k].currentVersion = p.currentVersion
        r.store.report = rep
        let other = try #require(r.store.packages.first { $0.kind == .cask && $0.name == "iterm2" && $0.isManualUpgradeTarget })
        let s = try await run(r, [p, other])
        #expect(state(s, "iterm2") == (exit == 0 ? .done : .failed(1)), "the other step's own outcome: exit \(exit)")
        #expect(state(s, "karabiner-elements") == .skipped)
        #expect(s.failedItems.map(\.package.name) == (exit == 0 ? [] : ["iterm2"]), "a held step is not a failure")
        let notice = try #require(s.appNotices.first { $0.contains("karabiner-elements") }, "\(s.appNotices)")
        #expect(!notice.contains("updated") && !notice.contains("closed") && !notice.contains("failed"), "\(notice)")
        #expect(notice.contains("Quit") && notice.contains("brew upgrade --cask karabiner-elements"), "\(notice)")
        #expect(s.appNotices.filter { $0.contains("karabiner-elements") }.count == 1, "not repeated: \(s.appNotices)")
        #expect(!k1BrewArgs(r).contains { $0.contains { $0.hasSuffix("karabiner-elements") } }, "exit \(exit)")
    }
}
