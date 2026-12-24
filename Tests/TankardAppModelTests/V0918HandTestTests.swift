import Foundation
import Testing
@testable import TankardCore
@testable import TankardAppModel

// 0.9.18: found by using 0.9.17 by hand on clean macOS 15 and 26 machines.

@MainActor
struct V0918HandTestTests {
    static let chrome = V085RunningAppsTests.chrome

    /// brew quits only what `uninstall quit:` names. Without one the app
    /// stays open on the old version, so the plan must not say it closes.
    @Test func aCaskThatQuitsNothingKeepsRunning() async throws {
        let store = await V085RunningAppsTests().rig(running: [Self.chrome])
        var chrome = try V085RunningAppsTests().chromeCask(store)
        chrome.quitBundleIDs = []
        #expect(store.runningCaskApps([chrome]).isEmpty)
        #expect(store.keepsRunningCaskApps([chrome]).map(\.name) == ["Google Chrome"])
    }

    @Test func aCaskThatQuitsItsAppIsClosed() async throws {
        let store = await V085RunningAppsTests().rig(running: [Self.chrome])
        var chrome = try V085RunningAppsTests().chromeCask(store)
        chrome.quitBundleIDs = ["com.google.Chrome"]
        #expect(store.runningCaskApps([chrome]).map(\.name) == ["Google Chrome"])
        #expect(store.keepsRunningCaskApps([chrome]).isEmpty)
    }

    /// Not read (an older saved list): say it closes, so work gets saved.
    @Test func anUnreadStanzaCountsAsClosed() async throws {
        let store = await V085RunningAppsTests().rig(running: [Self.chrome])
        var chrome = try V085RunningAppsTests().chromeCask(store)
        chrome.quitBundleIDs = nil
        #expect(store.runningCaskApps([chrome]).map(\.name) == ["Google Chrome"])
        #expect(store.keepsRunningCaskApps([chrome]).isEmpty)
    }

    /// The notification's Upgrade All says what stays open too.
    @Test func theNotificationPlanNamesAppsThatStayOpen() async throws {
        let store = await V085RunningAppsTests().rig(running: [Self.chrome])
        store.insights.settings.dontQuitAppsDuringUpgrade = true
        await store.requestUpgradeAllPlan()
        let note = try #require(store.upgradePlan).keepsRunningNote
        #expect(note?.contains("Google Chrome") == true)
    }

    func formula(_ name: String, prebuilt: Bool) async throws -> Package {
        let packages = await V085RunningAppsTests().rig(running: []).packages
        var p = try #require(packages.first { $0.kind == .formula && $0.upgradeAvailable && $0.upgradeHasBottle == true })
        p.name = name
        if prebuilt { p.upgradeHasBottle = false; p.prebuiltDownload = true }
        return p
    }

    /// "37 upgrades ready (29 with bottles, 3 compile, 3 casks)" left two out.
    @Test func readyMadeUpgradesAreCounted() async throws {
        let s = StatusSummary(packages: [try await formula("a", prebuilt: false), try await formula("b", prebuilt: true)])
        #expect(s.upgradesReadyMade == 1)
        #expect(SummaryText.upgrades(s)?.1 == "(1 with bottles, 1 ready-made program)")
        #expect(s.line.contains("1 ready-made"))
    }

    @Test func aReadyMadeUpgradeIsNotCalledABottle() async throws {
        let ready = UpgradePlan.Row(package: try await formula("b", prebuilt: true), warning: nil).badge(intelbrew: false)
        #expect(ready.label == "Downloads a ready-made program")
        let bottle = UpgradePlan.Row(package: try await formula("a", prebuilt: false), warning: nil).badge(intelbrew: false)
        #expect(bottle.label == "Bottle")
    }

    /// buildkite/buildkite's caveats carry colour codes.
    @Test func caveatsLoseTheirColourCodes() throws {
        let json = #"{"name":"b","full_name":"x/y/b","versions":{"stable":"1","bottle":false},"installed":[],"caveats":"\u001b[32mb is now installed!\u001b[0m\n"}"#
        let f = try JSONDecoder().decode(BrewInfoJSON.Formula.self, from: Data(json.utf8))
        #expect(f.caveats == "b is now installed!\n")
    }

    /// Settings → Upgrades had a line that said only "Off".
    @Test func noScheduleLineWhileAutomaticUpdatesAreOff() async throws {
        let store = await V085RunningAppsTests().rig(running: [])
        store.autoUpdate.settings.enabled = false
        #expect(store.autoUpdate.settingsLine(now: Date()) == nil)
        store.autoUpdate.settings.enabled = true
        #expect(store.autoUpdate.settingsLine(now: Date()) != nil)
    }
}
