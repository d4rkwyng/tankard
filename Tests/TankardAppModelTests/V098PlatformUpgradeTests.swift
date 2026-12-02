import Foundation
import Testing
import TankardCore
@testable import TankardAppModel

// 0.9.8: Upgrade All, the counts, the banner and the row menu for an update
// that needs Linux.
struct V098PlatformUpgradeTests {
    // The requirement object is verbatim from `brew info --json=v2 hcxtools`
    // (brew 7, 2026-12-02); the rest is the least a formula needs.
    func hcx(pinned: Bool = false) throws -> Package {
        let json = #"""
        {"formulae":[{"name":"hcxtools","full_name":"hcxtools","tap":"homebrew/core",
         "versions":{"stable":"8.1.0","head":"HEAD","bottle":false},"revision":0,
         "installed":[{"version":"8.0.0","poured_from_bottle":false,"installed_on_request":true}],
         "requirements":[{"name":"linux","cask":null,"download":null,"version":null,"contexts":[],"specs":["stable","head"]}]}],"casks":[]}
        """#
        let info = try JSONDecoder().decode(BrewInfoJSON.self, from: Data(json.utf8))
        var p = StatusClassifier(platform: BottlePlatform(arch: .arm64, macOSVersion: "27", cellar: "/opt/homebrew/Cellar"), intelbrewMode: false)
            .classify(formula: try #require(info.formulae.first), outdated: true)
        p.pinned = pinned
        return p
    }

    @Test func notAnUpgradeTargetAndNotManuallyUpgradable() throws {
        let p = try hcx()
        #expect(p.upgradeAvailable && p.upgradeNeedsOS == "Linux")
        #expect(!p.isUpgradeTarget)
        #expect(!p.isManualUpgradeTarget)
    }

    @Test func bannerAndMenuSayItAndOfferPin() throws {
        let p = try hcx()
        let text = UpgradeBanner.text(p)
        #expect(text.contains("no longer supports macOS") && text.contains("Pin hcxtools"))
        let menu = ContextMenus.installed(p, dependents: [], dependencies: [], compileWarning: nil, busy: false, kegPath: nil)
        let items = menu.compactMap(\.item)
        let up = try #require(items.first { $0.id == "upgrade" })
        #expect(up.title.contains("no longer supports macOS") && !up.isEnabled)
        #expect(items.contains { $0.id == "pin" })
    }

    @Test func pinningMovesItToTheOrdinaryPinnedWording() throws {
        let p = try hcx(pinned: true)
        #expect(UpgradeBanner.text(p).contains("pinned"))
    }
}
