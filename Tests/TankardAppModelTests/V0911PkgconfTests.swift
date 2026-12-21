import Foundation
import Testing
import TankardCore
@testable import TankardAppModel

/// 0.9.11: the build list says why pkgconf has no bottle swap (brew's
/// pkgconf.rb would rebuild it), in words, not as a failed swap.
/// 0.9.15: the note does not claim the keg was built from source.
struct V0911PkgconfTests {
    let sonomaNote = "The available bottle is for another macOS version (sonoma, macOS 14). Homebrew rebuilds pkgconf on this macOS after upgrades, so Tankard leaves it unbottled."

    func pkgconf(tag: String) -> Package {
        var p = Package.command("pkgconf")
        p.id = "formula:homebrew/core/pkgconf"
        p.status = .source
        p.installedVersion = "2.5.1"; p.installedVersions = ["2.5.1"]; p.currentVersion = "2.5.1"
        p.pouredFromBottle = false; p.currentHasBottle = true
        p.bottleTag = tag
        return p
    }

    @Test func subtitleSaysWhyOnThisMac() {
        let p = pkgconf(tag: "sonoma")
        let major = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
        if major >= 15 {
            #expect(p.subtitle == sonomaNote)
            #expect(!BottleReplacement.isEligible(p))
            #expect(p.sourceDetailText == "Installed without a bottle")
            #expect(p.sourceDetailText != "Installed without a bottle; a bottle exists for the current version")
        } else {
            #expect(p.subtitle != sonomaNote)
        }
        #expect(PackageFilter.source.includes(p))
        #expect(p.status == .source)
    }

    @Test func wordingAndOtherFormulae() {
        let p = pkgconf(tag: "sonoma")
        #expect(BottleReplacement.stayBuiltNote(p, runningMacOSMajor: 26) == sonomaNote)
        #expect(BottleReplacement.stayBuiltNote(p, runningMacOSMajor: 26)?.localizedCaseInsensitiveContains("built from source") == false)
        #expect(p.sourceDetailText(runningMacOSMajor: 26) == "Installed without a bottle")
        #expect(p.sourceDetailText(runningMacOSMajor: 14) == "Installed without a bottle; a bottle exists for the current version")
        var other = p; other.name = "vim"
        #expect(BottleReplacement.stayBuiltNote(other, runningMacOSMajor: 26) == nil)
        #expect(other.sourceDetailText(runningMacOSMajor: 26) == "Installed without a bottle; a bottle exists for the current version")
    }
}
