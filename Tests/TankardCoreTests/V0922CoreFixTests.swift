import Foundation
import Testing
@testable import TankardCore

/// Problems found in 0.9.21 by reading the code: brew's output, its options
/// and its keep list. Each test failed before its fix.
struct V0922CoreFixTests {
    @Test func stopNowLetsAutoremoveFinish() {
        #expect(StopPolicy.of(executable: "/opt/homebrew/bin/brew", arguments: ["uninstall", "xz"]) == .safePoints)
        #expect(StopPolicy.of(executable: "/opt/homebrew/bin/brew", arguments: ["autoremove"]) == .safePoints)
    }

    @Test func aRevertThatFailedStillWarns() {
        let log = """
        ==> Upgrading foo
        ==> Backing up App 'Foo.app' to '/opt/homebrew/Caskroom/foo/1.0/Foo.app'
        ==> Removing App '/Applications/Foo.app'
        Warning: Reverting upgrade for Cask foo
        Warning: Rolling back the failed upgrade of foo also failed: Cask::CaskError: It seems there is already an App at '/Applications/Foo.app'.
        Error: foo: It seems the App source '/opt/homebrew/Caskroom/foo/2.0/Foo.app' is not there.
        """
        #expect(CaskUpgradeAppBackupParser.leftover(in: log.components(separatedBy: "\n"), caskName: "foo") != nil)
    }

    @Test func appdirWithoutDashesIsRead() {
        #expect(CaskOptions.appFolder("appdir=/Users/me/Apps") == "/Users/me/Apps")
    }

    @Test(arguments: [("--appdir=/A", "/A"), ("appdir=/A", "/A"), ("--appdir=/A appdir=/B", "/B"), ("--fontdir=/A", nil), ("noappdir=/A", nil)])
    func theLastAppdirCounts(value: String, folder: String?) {
        #expect(CaskOptions.appFolder(value) == folder)
    }

    /// brew's autoremove keeps the listed formulae and what they need.
    @Test func noCleanupFormulaeStayWithWhatTheyNeed() {
        let t = OrphanTests()
        let app = t.pkg("app", ["lib", "base", "loose"], requested: true)
        let all = [app, t.pkg("lib", ["base"]), t.pkg("base"), t.pkg("loose")]
        let g = DependencyGraph(all)
        #expect(Set(g.orphans(afterRemoving: [app]).map(\.name)) == ["lib", "base", "loose"])
        #expect(g.orphans(afterRemoving: [app], keeping: ["lib"]).map(\.name) == ["loose"])
        #expect(Set(g.orphans(afterRemoving: [app], keeping: ["app"]).map(\.name)) == ["lib", "base", "loose"], "a removed one keeps nothing")
        let left = all.filter { $0.name != "app" }
        #expect(DependencyGraph.recheckOrphan(all[2], live: [all[2]], keeping: ["lib"]) == nil)
        #expect(DependencyGraph.recheckOrphan(all[1], live: left, keeping: ["lib"])?.contains("HOMEBREW_NO_CLEANUP_FORMULAE") == true)
    }
}
