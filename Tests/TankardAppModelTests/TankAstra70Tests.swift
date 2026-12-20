import Foundation
import Testing
import TankardCore
@testable import TankardAppModel

// tank-astra-70: auto-update's bottles-only rule walked only the installed
// receipt. A bottled upgrade whose new formula version adds a dependency
// that compiles from source was still planned. tank-astra-70b: a new
// dependency already named on the old receipt must still be followed
// through that dependency's own receipt, or a transitive source build is
// missed.

struct TankAstra70Tests {
    let classifier = CompileClassifier()

    func plan(_ packages: [Package], rules: UpgradeRuleSnapshot = UpgradeRuleSnapshot()) -> AutoUpdatePlan {
        AutoUpdateSafeMode.plan(packages, classifier: classifier, running: [], dontQuitApps: false, rules: rules)
    }

    func reasons(_ plan: AutoUpdatePlan) -> [String: AutoUpdateSkip] {
        Dictionary(uniqueKeysWithValues: plan.skipped.map { ($0.package.name, $0.reason) })
    }

    /// Old receipt has no `newlib`. The new formula version depends on
    /// `newlib`, whose upgrade has no bottle.
    @Test func newDependencyThatCompilesKeepsTheUpgradeOut() {
        var app = pkg("app", deps: [])
        app.currentDependencies = ["newlib"]
        let newlib = pkg("newlib", bottle: false)
        let r = plan([app, newlib])
        #expect(!r.run.map(\.name).contains("app"), "a new source-build dependency must skip the bottled upgrade")
        #expect(reasons(r)["app"] == .dependencyCompiles("newlib"))
        #expect(reasons(r)["newlib"] == .compiles)
    }

    /// The same new dependency is bottled, but the bump rule holds it.
    /// `brew upgrade app` would still upgrade `newlib`.
    @Test func newDependencyHeldByRulesKeepsTheUpgradeOut() {
        var app = pkg("app", deps: [])
        app.installedVersion = "1.2.3"
        app.currentVersion = "1.2.4"
        app.currentDependencies = ["newlib"]
        var newlib = pkg("newlib")
        newlib.installedVersion = "1.0"
        newlib.currentVersion = "2.0"
        let rules = UpgradeRuleSnapshot(bumpRule: .patchOnly)
        let r = plan([app, newlib], rules: rules)
        #expect(!r.run.map(\.name).contains("app"), "a new dependency held by the bump rule must skip the parent")
        #expect(reasons(r)["newlib"] == .bumpRule(from: "1.0", to: "2.0", bump: "major"))
        #expect(reasons(r)["app"] == .dependencyHeldByRules("newlib"))
    }

    /// Skip this version on the new dependency also holds the parent.
    @Test func newDependencyWithSkippedVersionKeepsTheUpgradeOut() {
        var app = pkg("app", deps: [])
        app.currentDependencies = ["newlib"]
        let newlib = pkg("newlib")
        let rules = UpgradeRuleSnapshot(skipped: [newlib.id: "1.1"])
        let r = plan([app, newlib], rules: rules)
        #expect(!r.run.map(\.name).contains("app"))
        #expect(reasons(r)["newlib"] == .versionSkipped("1.1"))
        #expect(reasons(r)["app"] == .dependencyHeldByRules("newlib"))
    }

    /// tank-astra-70b: `mid` is already on the old receipt, and the new
    /// version still depends on it. `mid` is current, so a check that only
    /// looks at outdated receipt names never opens `mid`'s own receipt,
    /// where `deep` compiles.
    @Test func knownReceiptDependencyIsFollowedThroughItsOwnClosure() {
        var app = pkg("app", deps: ["mid"])
        app.currentDependencies = ["mid"]
        let mid = pkg("mid", outdated: false, deps: ["deep"])
        let deep = pkg("deep", bottle: false)
        let r = plan([app, mid, deep])
        #expect(!r.run.map(\.name).contains("app"), "a transitive source build under a known receipt dep must skip the parent")
        #expect(reasons(r)["app"] == .dependencyCompiles("deep"))
        #expect(reasons(r)["deep"] == .compiles)
    }

    /// A bottled new dependency with a bottle of its own still upgrades.
    @Test func bottledNewDependencyStillUpgrades() {
        var app = pkg("app", deps: [])
        app.currentDependencies = ["newlib"]
        let newlib = pkg("newlib")
        let r = plan([app, newlib])
        #expect(r.run.map(\.name) == ["app", "newlib"])
        #expect(r.skipped.isEmpty)
    }
}
