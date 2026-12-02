import Foundation
import Testing
import TankardCore
@testable import TankardAppModel

// 0.9.8 review H1: auto-update leaves an update that needs Linux out of its
// run, with its own skip reason, so the log says why.
struct V098AutoUpdateLinuxTests {
    let classifier = CompileClassifier()

    func linuxOnly(_ name: String, deps: [String] = []) -> Package {
        var p = pkg(name, deps: deps)
        p.upgradeNeedsOS = "Linux"
        return p
    }

    func plan(_ p: [Package]) -> AutoUpdatePlan {
        AutoUpdateSafeMode.plan(p, classifier: classifier, running: [], dontQuitApps: false)
    }

    @Test func autoUpdateSkipsALinuxOnlyUpdateWithItsOwnReason() {
        let r = plan([linuxOnly("hcxtools"), pkg("xz")])
        #expect(r.run.map(\.name) == ["xz"])
        #expect(r.skipped.map(\.package.name) == ["hcxtools"])
        #expect(r.skipped.first?.reason == .unsupportedPlatform("Linux"))
        #expect(AutoUpdateSkip.unsupportedPlatform("Linux").text == "the new version no longer supports macOS (it needs Linux)")
        var pinned = linuxOnly("pinnedtool")
        pinned.pinned = true
        #expect(plan([pinned]).skipped.first?.reason == .pinned)
    }

    @Test func theSkipReasonSurvivesCodable() throws {
        let r = AutoUpdateSkip.unsupportedPlatform("Linux")
        #expect(try JSONDecoder().decode(AutoUpdateSkip.self, from: JSONEncoder().encode(r)) == r)
    }
}
