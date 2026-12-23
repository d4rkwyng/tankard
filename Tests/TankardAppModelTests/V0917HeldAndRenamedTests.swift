import Foundation
import os
import Testing
@testable import TankardCore
@testable import TankardAppModel

// 0.9.17: what a held upgrade says, who upgraded what, and choices that
// were lost (a skip after a rename, "Upgrade when at this Mac" after a quit).

extension V0912InputHookQuitStoreTests {
    /// Queue rows U1, U3, U4: karabiner-elements is a pkg, so Tankard can
    /// never tell; the words say what works, for the cask that was held.
    @Test func aHeldUpgradeNamesTheTerminalCommandAndTheRunIsNotComplete() async throws {
        let (r, p) = try await k1Rig("karabiner-elements", running: [])
        var rep = try #require(r.store.report)
        let i = try #require(rep.packages.firstIndex { $0.id == p.id })
        rep.packages[i].tap = "me/tools"
        rep.packages[i].id = "cask:me/tools/karabiner-elements"
        rep.packages[i].fullName = "me/tools/karabiner-elements"
        r.store.report = rep
        let mine = rep.packages[i]
        let s = try await run(r, [mine])
        #expect(state(s, "karabiner-elements") == .skipped)
        let notice = try #require(s.appNotices.first)
        #expect(notice.hasSuffix("Quit it if it's open, then run in Terminal: brew upgrade --cask me/tools/karabiner-elements"), "\(notice)")
        #expect(s.title == "Upgrade held")
    }

    /// GUARD: one step held, one done: the run did upgrade something.
    @Test func aRunThatUpgradedSomethingIsStillComplete() async throws {
        let (r, p) = try await k1Rig("karabiner-elements", running: [])
        let other = try k1Other(r, like: p)
        let s = try await run(r, [p, other])
        #expect(state(s, "karabiner-elements") == .skipped && state(s, "iterm2") == .done)
        #expect(s.title == "Upgrade complete")
    }

    @Test func anAutomaticRunSaysWhatToDoAboutAnAppItCannotSee() {
        #expect(AutoUpdateSkip.appUnknown.text == "couldn't tell whether its app is running; upgrade it by hand")
    }
}

extension AppSelfUpdatedTests {
    // tank-astra-23
    @Test func theNotificationLeavesOutWhatTerminalUpgraded() async throws {
        var other = try brave()
        other.id = "cask:homebrew/cask/other-app"
        other.name = "other-app"
        let s = session([try brave(), other]) { args in
            args.last == "brave-browser" ? "Warning: brave-browser 1.100.59.0 already installed\n"
                : "==> Upgrading other-app\n==> Moving App 'Other.app' to '/Applications/Other.app'\n"
        }
        #expect(await waitUntil { s.isFinished })
        try #require(s.doneElsewhere == [s.items[0].id])
        #expect(s.doneNotification?.body == "other-app")
    }

    // tank-skip-rename-01
    @Test func aRenamedCaskKeepsItsSkippedVersion() throws {
        var old = try brave()
        old.upgradeAvailable = true
        let rules = UpgradeRulesSettings(defaults: testSettings().defaults)
        rules.skip(old)
        let v = try #require(old.currentVersion)
        try #require(rules.skippedVersions == [old.id: v])
        var root = try #require(try JSONSerialization.jsonObject(with: info()) as? [String: Any])
        var casks = try #require(root["casks"] as? [[String: Any]])
        casks[0]["token"] = "brave"
        casks[0]["full_token"] = "brave"
        casks[0]["old_tokens"] = ["brave-browser"]
        root["casks"] = casks
        let decoded = try JSONDecoder().decode(BrewInfoJSON.self, from: JSONSerialization.data(withJSONObject: root))
        var renamed = try #require(StatusClassifier(platform: intelPlatform, intelbrewMode: false).classify(info: decoded).first)
        renamed.upgradeAvailable = true
        rules.prune([renamed])
        #expect(rules.skippedVersions == ["cask:homebrew/cask/brave": v])
    }

    @Test func aRenamedFormulaKeepsItsSkippedVersion() throws {
        var root = try #require(try JSONSerialization.jsonObject(with: demoIntelInfo()) as? [String: Any])
        var formulae = try #require(root["formulae"] as? [[String: Any]])
        let i = try #require(formulae.firstIndex { $0["name"] as? String == "xz" })
        func xz() throws -> Package {
            root["formulae"] = [formulae[i]]
            root["casks"] = [Any]()
            let decoded = try JSONDecoder().decode(BrewInfoJSON.self, from: JSONSerialization.data(withJSONObject: root))
            var p = try #require(StatusClassifier(platform: intelPlatform, intelbrewMode: false).classify(info: decoded).first)
            p.upgradeAvailable = true
            return p
        }
        let old = try xz()
        let rules = UpgradeRulesSettings(defaults: testSettings().defaults)
        rules.skip(old)
        let v = try #require(rules.skippedVersions[old.id])
        formulae[i]["name"] = "xz-utils"
        formulae[i]["full_name"] = "xz-utils"
        formulae[i]["oldnames"] = ["xz"]
        let renamed = try xz()
        try #require(renamed.id != old.id)
        rules.prune([renamed])
        #expect(rules.skippedVersions == [renamed.id: v])
        // GUARD: a package that is really gone still loses its skip.
        rules.prune([])
        #expect(rules.skippedVersions.isEmpty)
    }
}

/// tank-astra-30
@MainActor
struct V0917DeferredUpgradeTests {
    @Test func upgradeWhenAtThisMacSurvivesAQuit() async throws {
        var deps = Demo.dependencies(.arm64, pace: 0)
        deps.appManagementGate = false
        deps.askpassHelper = AdminPasswordTests.helper
        deps.remoteProbe = { RemoteSession.none }
        deps.guiSession = { true }
        deps.remoteProbeTTL = 0
        deps.activationOfferGap = 3600
        let settings = testSettings()
        settings.appManagementExplained = true
        InsightSettings(defaults: settings.defaults).includeSelfUpdatingApps = true
        let first = AppStore(deps: deps, settings: settings)
        await first.start()
        let chrome = try #require(first.packages.first { $0.name == "google-chrome" })
        first.deferUpgradesUntilLocal([chrome])

        let second = AppStore(deps: deps, settings: AppSettings(defaults: settings.defaults))
        // Forward before the list is there: nothing is concluded from that.
        await second.appDidBecomeActive()
        await second.start()
        #expect(second.deferredUpgrades == [chrome.id: "google-chrome"])
        await second.appDidBecomeActive()
        #expect(second.upgradePlan?.rows.map(\.package.name) == ["google-chrome"], "offered, not run")
        #expect(second.upgrade == nil)
        #expect(second.deferredUpgrades.isEmpty)
        let third = AppStore(deps: deps, settings: AppSettings(defaults: settings.defaults))
        #expect(third.deferredUpgrades.isEmpty, "offered once")
    }
}
