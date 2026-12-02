import Foundation
import Testing
import TankardCore
@testable import TankardAppModel

// 0.9.8 review follow-ups: an update that needs Linux in auto-update, in
// dependency checks, in the counts and in "Upgrade vulnerable packages".
struct V098PlatformFollowUpTests {
    let classifier = CompileClassifier()

    func linuxOnly(_ name: String, deps: [String] = []) -> Package {
        var p = pkg(name, deps: deps)
        p.upgradeNeedsOS = "Linux"
        return p
    }

    func plan(_ p: [Package]) -> AutoUpdatePlan {
        AutoUpdateSafeMode.plan(p, classifier: classifier, running: [], dontQuitApps: false)
    }

    // H1
    // M1
    // M2
    @Test func countsLeaveALinuxOnlyUpdateOut() {
        let all = [linuxOnly("hcxtools"), pkg("xz"), pkg("lib", bottle: false)]
        let c = StatusSummary(packages: all)
        #expect(c.upgrades == 2)
        #expect(c.upgradesWithBottle == 1)
        #expect(c.upgradesFromSource == 1)
        #expect(c.caskUpgrades == 0)
        var cask = pkg("app", kind: .cask)
        cask.upgradeNeedsOS = "Linux"
        #expect(StatusSummary(packages: [cask]).caskUpgrades == 0)
    }

    @Test func vulnerableUpgradeQueueSkipsALinuxOnlyUpdate() {
        func vuln(_ p: Package) -> Package {
            var p = p
            p.vulnerabilities = [PackageVulnerability(id: "CVE-1", severity: .high)]
            return p
        }
        let linux = vuln(linuxOnly("hcxtools"))
        let ok = vuln(pkg("xz"))
        #expect(VulnerabilityUpgrades.targets([linux, ok], isHeld: { _ in false }).map(\.name) == ["xz"])
        // No upgrade fixes it on a Mac, so it is listed as having none.
        #expect(VulnerabilityUpgrades.withoutUpgrade([linux, ok]).map(\.name) == ["hcxtools"])
    }
}
