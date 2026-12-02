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

// 0.9.8 review M1: brew upgrade also upgrades outdated dependencies, so one
// that needs Linux keeps its parent out, like a pinned one.
extension V098AutoUpdateLinuxTests {
    @Test func aLinuxOnlyDependencyBlocksItsParent() {
        let r = plan([pkg("foo", deps: ["bar"]), linuxOnly("bar"), pkg("xz")])
        #expect(r.run.map(\.name) == ["xz"])
        let by = Dictionary(uniqueKeysWithValues: r.skipped.map { ($0.package.name, $0.reason) })
        #expect(by["foo"] == .dependencyUnsupportedPlatform("bar"))
        #expect(by["bar"] == .unsupportedPlatform("Linux"))
        #expect(AutoUpdateSkip.dependencyUnsupportedPlatform("bar").text.contains("bar no longer supports macOS"))
        let back = try? JSONDecoder().decode(AutoUpdateSkip.self, from: JSONEncoder().encode(AutoUpdateSkip.dependencyUnsupportedPlatform("bar")))
        #expect(back == .dependencyUnsupportedPlatform("bar"))
        // A dependency that is not outdated is no problem.
        var current = pkg("bar2", outdated: false)
        current.upgradeNeedsOS = "Linux"
        #expect(plan([pkg("foo2", deps: ["bar2"]), current]).run.map(\.name) == ["foo2"])
    }
}
