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

    /// Homebrew went back to an older version than the skipped one.
    @Test func anOlderOfferKeepsTheSkip() {
        let s = UpgradeRulesSettings(defaults: freshDefaults())
        let skipped = cask("app", installed: "1.8", offered: "1.10", autoUpdates: nil, outdated: true)
        s.skip(skipped)
        let older = cask("app", installed: "1.8", offered: "1.9", autoUpdates: nil, outdated: true)
        s.prune([older])
        #expect(s.skippedVersions[skipped.id] == "1.10")
        // The older version isn't the skipped one: it is offered.
        #expect(!s.isSkipped(older))
        #expect(s.isSkipped(skipped))
        // A newer one, or one that can't be compared, still ends the skip.
        for next in ["1.11", "latest"] {
            s.skip(skipped)
            s.prune([cask("app", installed: "1.8", offered: next, autoUpdates: nil, outdated: true)])
            #expect(s.skippedVersions.isEmpty)
        }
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

    @Test func anIncompleteInventoryPrunesNothing() {
        let s = UpgradeRulesSettings(defaults: freshDefaults())
        let gone = versioned("xz", "5.8.1", "5.8.2")
        let moved = versioned("zstd", "1.5.0", "1.5.1")
        s.skip(gone)
        s.skip(moved)
        // xz is missing; zstd is listed with another offer.
        let other = versioned("zstd", "1.5.0", "1.5.2")
        s.prune([other], inventoryComplete: false)
        #expect(s.skippedVersions.count == 2)
        s.prune([other], inventoryComplete: true)
        #expect(s.skippedVersions.isEmpty)
    }

    @Test func anUnreadableRowOfTheKindKeepsAMissingIdsSkip() {
        let s = UpgradeRulesSettings(defaults: freshDefaults())
        let renamed = versioned("notesmd-cli", "1.0", "2.0")
        let cask = versioned("tool", "1.0", "2.0", kind: .cask)
        s.skip(renamed)
        s.skip(cask)
        var row = pkg("obsidian-cli", outdated: false)   // the rack's old name
        row.unreadable = "untrusted tap"
        s.prune([row], inventoryComplete: true)
        #expect(s.skippedVersions[renamed.id] == "2.0", "a formula row couldn't be read: it may be that one")
        #expect(s.skippedVersions[cask.id] == nil, "no unreadable cask: gone")
    }

    /// Homebrew can still list an untrusted tap's cask from the installed
    /// cask file. That snapshot reports the installed version as current, so
    /// the cask is not outdated even though the skipped offer may still be
    /// on the tap. Prune must keep the skip.
    @Test func anUntrustedCaskListedFromItsInstalledSnapshotKeepsTheSkip() {
        let s = UpgradeRulesSettings(defaults: freshDefaults())
        var offered = cask("codexbar", installed: "1.0", offered: "2.0", autoUpdates: nil, outdated: true)
        offered.id = "cask:steipete/tap/codexbar"
        offered.fullName = "steipete/tap/codexbar"
        offered.tap = "steipete/tap"
        s.skip(offered)
        var snapshot = offered
        snapshot.upgradeAvailable = false
        snapshot.currentVersion = "1.0"
        s.prune([snapshot], greedyComplete: true)
        #expect(s.skippedVersions[offered.id] == "2.0")
        // Trust restored: the same offer is skipped again.
        s.prune([offered], greedyComplete: true)
        #expect(s.skippedVersions[offered.id] == "2.0")
        #expect(s.isSkipped(offered))
    }

    @Test func aKnownUntrustedTapKeepsTheSkipEvenIfTheOfferLooksGone() {
        let s = UpgradeRulesSettings(defaults: freshDefaults())
        let offered = thirdPartyCask()
        s.skip(offered)
        var listed = offered
        listed.upgradeAvailable = false
        listed.currentVersion = "1.5"
        s.prune([listed], greedyComplete: true, untrustedTaps: ["Steipete/Tap"])
        #expect(s.skippedVersions[offered.id] == "2.0")
    }

    @Test func reTrustingClearsTheSkipOnlyWhenANewerVersionIsOnOffer() {
        let s = UpgradeRulesSettings(defaults: freshDefaults())
        let offered = thirdPartyCask()
        s.skip(offered)
        var snapshot = offered
        snapshot.upgradeAvailable = false
        snapshot.currentVersion = "1.0"
        s.prune([snapshot], greedyComplete: true, untrustedTaps: ["steipete/tap"])
        #expect(s.skippedVersions[offered.id] == "2.0")
        var newer = offered
        newer.currentVersion = "3.0"
        s.prune([newer], greedyComplete: true)
        #expect(s.skippedVersions[offered.id] == nil)
    }

    @Test func upgradingAnUntrustedTapsPackageStillClearsTheSkip() {
        let s = UpgradeRulesSettings(defaults: freshDefaults())
        let offered = thirdPartyCask()
        s.skip(offered)
        var upgraded = offered
        upgraded.upgradeAvailable = false
        upgraded.installedVersion = "2.0"
        upgraded.installedVersions = ["2.0"]
        upgraded.currentVersion = "2.0"
        s.prune([upgraded], greedyComplete: true, untrustedTaps: ["steipete/tap"])
        #expect(s.skippedVersions.isEmpty)
    }

    @Test func uninstallingStillClearsTheSkipWhenTheTapIsUntrusted() {
        let s = UpgradeRulesSettings(defaults: freshDefaults())
        let offered = thirdPartyCask()
        s.skip(offered)
        s.prune([], greedyComplete: true, inventoryComplete: true, untrustedTaps: ["steipete/tap"])
        #expect(s.skippedVersions.isEmpty)
    }

    @Test func explicitUnskipStillClearsAfterTrustLoss() {
        let s = UpgradeRulesSettings(defaults: freshDefaults())
        let offered = thirdPartyCask()
        s.skip(offered)
        var snapshot = offered
        snapshot.upgradeAvailable = false
        snapshot.currentVersion = "1.0"
        s.prune([snapshot], greedyComplete: true)
        #expect(s.skippedVersions[offered.id] == "2.0")
        s.unskip(offered)
        #expect(s.skippedVersions.isEmpty)
    }

    func thirdPartyCask() -> Package {
        var p = cask("codexbar", installed: "1.0", offered: "2.0", autoUpdates: nil, outdated: true)
        p.id = "cask:steipete/tap/codexbar"
        p.fullName = "steipete/tap/codexbar"
        p.tap = "steipete/tap"
        return p
    }
}
