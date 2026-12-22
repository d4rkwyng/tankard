import Foundation
import Testing
import TankardCore
@testable import TankardAppModel

// Auto-update's bottles-only rule walked only the installed
// receipt. A bottled upgrade whose new formula version adds a dependency
// that compiles from source was still planned. A new
// dependency already named on the old receipt must still be followed
// through that dependency's own receipt, or a transitive source build is
// missed.

struct AutoUpdateDependencyClosureTests {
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

    /// `mid` is already on the old receipt, and the new
    /// version still depends on it. `mid` is current, so a check that only
    /// looks at outdated receipt names never opens `mid`'s own receipt,
    /// where `deep` compiles. The parent receipt lists only `mid`, not
    /// `deep`, so the test fails if the walk skips `mid`'s own edges.
    @Test func knownReceiptDependencyIsFollowedThroughItsOwnClosure() {
        var app = pkg("app", deps: ["mid"])
        app.currentDependencies = ["mid"]
        var mid = pkg("mid", outdated: false, deps: ["deep"])
        mid.currentDependencies = ["deep"]
        let deep = pkg("deep", bottle: false)
        #expect(app.dependencies == ["mid"])
        #expect(app.dependencies?.contains("deep") != true)
        let graph = DependencyGraph([app, mid, deep])
        let closure = AutoUpdateSafeMode.upgradeDependencyClosure(app, graph: graph)
        #expect(Set(closure.packages.map(\.name)) == ["mid", "deep"],
                "mid is on both lists, so the walk must still open mid and find deep")
        let r = plan([app, mid, deep])
        #expect(!r.run.map(\.name).contains("app"), "a transitive source build under a known receipt dep must skip the parent")
        #expect(reasons(r)["app"] == .dependencyCompiles("deep"))
        #expect(reasons(r)["deep"] == .compiles)
        #expect(r.run.isEmpty)
    }

    /// Older keg receipts can omit `runtime_dependencies`. Classification
    /// then falls back to declared names, which are not recursive: `app`
    /// lists `mid` on both the fallback receipt and the new version, `mid`
    /// is current, and `deep` is outdated with no bottle.
    @Test func nullRuntimeDependenciesFallbackStillBlocksTheParent() throws {
        let packages = try classifiedNullRuntimeGraph()
        let app = try #require(packages.first { $0.name == "app" })
        #expect(app.dependencies == ["mid"])
        #expect(app.currentDependencies == ["mid"])
        #expect(app.dependencies?.contains("deep") != true)
        let r = plan(packages)
        #expect(!r.run.map(\.name).contains("app"), "bottle-only auto-update must not upgrade app when deep would compile")
        #expect(reasons(r)["app"] == .dependencyCompiles("deep"))
        #expect(reasons(r)["deep"] == .compiles)
        #expect(r.run.isEmpty)
    }

    func classifiedNullRuntimeGraph() throws -> [Package] {
        func formula(name: String, installed: String, stable: String, outdated: Bool,
                     bottle: Bool, deps: [String]) -> String {
            let bottleJSON = bottle
                ? """
                  "bottle":{"stable":{"rebuild":0,"root_url":"https://ghcr.io/v2/homebrew/core","files":{
                    "arm64_sequoia":{"cellar":":any","url":"https://ghcr.io/v2/homebrew/core/\(name)/blobs/sha256:00","sha256":"00"}
                  }}}
                  """
                : "\"bottle\":{}"
            let depsJSON = deps.map { "\"\($0)\"" }.joined(separator: ",")
            return """
            {"name":"\(name)","full_name":"\(name)","tap":"homebrew/core","desc":"t",
             "versions":{"stable":"\(stable)","head":null,"bottle":\(bottle)},"revision":0,
             \(bottleJSON),
             "installed":[{"version":"\(installed)","poured_from_bottle":true,"installed_on_request":true,
               "runtime_dependencies":null}],
             "linked_keg":"\(installed)","pinned":false,"outdated":\(outdated),"keg_only":false,
             "dependencies":[\(depsJSON)]}
            """
        }
        let json = """
        {"formulae":[
          \(formula(name: "app", installed: "1.0", stable: "1.1", outdated: true, bottle: true, deps: ["mid"])),
          \(formula(name: "mid", installed: "1.0", stable: "1.0", outdated: false, bottle: true, deps: ["deep"])),
          \(formula(name: "deep", installed: "1.0", stable: "1.1", outdated: true, bottle: false, deps: []))
        ],"casks":[]}
        """
        let info = try JSONDecoder().decode(BrewInfoJSON.self, from: Data(json.utf8))
        let platform = BottlePlatform(arch: .arm64, macOSVersion: "15", cellar: "/opt/homebrew/Cellar")
        return StatusClassifier(platform: platform, intelbrewMode: false).classify(info: info)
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
