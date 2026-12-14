import Foundation
import Testing
@testable import TankardCore
@testable import TankardAppModel

// UpgradeRulesSettings.prune(_:greedyComplete:): what a complete fresh read
// keeps and clears.

@MainActor
struct V0914SkipPruneRulesTests {
    func cask(_ name: String, installed: String, offered: String, autoUpdates: Bool?, outdated: Bool) -> Package {
        var p = pkg(name, kind: .cask, outdated: outdated)
        p.installedVersion = installed
        p.installedVersions = [installed]
        p.currentVersion = offered
        p.autoUpdates = autoUpdates
        return p
    }

    @Test func incompleteGreedyKeepsOnlyWhatGreedyMayHide() {
        let s = UpgradeRulesSettings(defaults: freshDefaults())
        let greedy = cask("greedyapp", installed: "1.0", offered: "2.0", autoUpdates: true, outdated: true)
        s.skip(greedy)
        // The read without --greedy no longer lists it: kept.
        var unlisted = greedy
        unlisted.upgradeAvailable = false
        s.prune([unlisted], greedyComplete: false)
        #expect(s.skippedVersions[greedy.id] == "2.0")
        // With --greedy answered and no longer listing it: cleared.
        s.prune([unlisted], greedyComplete: true)
        #expect(s.skippedVersions.isEmpty)
    }

    @Test func aCaskUpgradedByHandClearsEvenWithoutGreedy() {
        let s = UpgradeRulesSettings(defaults: freshDefaults())
        let plain = cask("plainapp", installed: "1.0", offered: "2.0", autoUpdates: nil, outdated: true)
        let selfUpdating = cask("selfapp", installed: "1.0", offered: "2.0", autoUpdates: true, outdated: true)
        s.skip(plain)
        s.skip(selfUpdating)
        // Both are now installed at the skipped version; no --greedy answer.
        var plainDone = plain
        plainDone.upgradeAvailable = false
        plainDone.installedVersion = "2.0"
        plainDone.installedVersions = ["2.0"]
        var selfDone = selfUpdating
        selfDone.upgradeAvailable = false
        selfDone.installedVersion = "2.0"
        selfDone.installedVersions = ["2.0"]
        s.prune([plainDone, selfDone], greedyComplete: false)
        #expect(s.skippedVersions.isEmpty)
        // Not outdated, installed at an older version, not self-updating: brew's plain list is complete.
        s.skip(plain)
        var plainGone = plain
        plainGone.upgradeAvailable = false
        s.prune([plainGone], greedyComplete: false)
        #expect(s.skippedVersions.isEmpty)
    }

    @Test func anUnreadableRowKeepsTheSkipWhateverItsId() {
        let s = UpgradeRulesSettings(defaults: freshDefaults())
        let p = versioned("mull", "1.0", "2.0")
        s.skip(p)
        var row = pkg("mull", outdated: false)
        row.id = "formula:mull"          // no receipt tap: another id than the readable row
        row.unreadable = "untrusted tap"
        s.prune([row], greedyComplete: true)
        #expect(s.skippedVersions[p.id] == "2.0")
        // A package that is simply gone still clears.
        s.prune([], greedyComplete: true)
        #expect(s.skippedVersions.isEmpty)
    }

    @Test func anIncompleteInventoryKeepsASkipForAPackageMissingFromTheRead() {
        let s = UpgradeRulesSettings(defaults: freshDefaults())
        let p = versioned("xz", "5.8.1", "5.8.2")
        s.skip(p)
        s.prune([], inventoryComplete: false)
        #expect(s.skippedVersions[p.id] == "5.8.2")
        s.prune([], inventoryComplete: true)
        #expect(s.skippedVersions.isEmpty)
    }
}
