import Foundation
import Testing
import TankardCore
@testable import TankardAppModel

/// 0.9.11: the build list says why pkgconf has no bottle swap (brew's
/// pkgconf.rb would rebuild it), in words, not as a failed swap.
struct V0911PkgconfTests {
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
        if (15..<28).contains(major) {
            #expect(p.subtitle == "Homebrew rebuilds pkgconf for this macOS, so it stays built from source")
            #expect(!BottleReplacement.isEligible(p))
        } else {
            #expect(p.subtitle != "Homebrew rebuilds pkgconf for this macOS, so it stays built from source")
        }
    }

    @Test func wordingAndOtherFormulae() {
        let p = pkgconf(tag: "sonoma")
        #expect(BottleReplacement.stayBuiltNote(p, runningMacOSMajor: 26) == "Homebrew rebuilds pkgconf for this macOS, so it stays built from source")
        var other = p; other.name = "vim"
        #expect(BottleReplacement.stayBuiltNote(other, runningMacOSMajor: 26) == nil)
    }
}
