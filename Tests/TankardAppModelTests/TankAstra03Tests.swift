import Foundation
import Testing
import TankardCore
@testable import TankardAppModel

// tank-astra-03: `brew upgrade` of a formula also upgrades outdated
// dependencies and outdated installed dependents (and their own
// dependencies and dependents). Skip-this-version and the bump rule must
// hold the target when any package in that upgrade graph is held, and the
// skip reason must name the held package. A direct hold on the target
// still reports its own reason.

struct TankAstra03Tests {
    let classifier = CompileClassifier()

    func plan(_ packages: [Package], rules: UpgradeRuleSnapshot = UpgradeRuleSnapshot()) -> AutoUpdatePlan {
        AutoUpdateSafeMode.plan(packages, classifier: classifier, running: [], dontQuitApps: false, rules: rules)
    }

    func reasons(_ plan: AutoUpdatePlan) -> [String: AutoUpdateSkip] {
        Dictionary(uniqueKeysWithValues: plan.skipped.map { ($0.package.name, $0.reason) })
    }

    func major(_ name: String, deps: [String] = [], bottle: Bool = true, pinned: Bool = false) -> Package {
        var p = pkg(name, bottle: bottle, pinned: pinned, deps: deps)
        p.installedVersion = "1.0"
        p.currentVersion = "2.0"
        return p
    }

    @Test func outdatedDependencyHeldBySkipVersionKeepsTheParentOut() {
        let app = pkg("app", deps: ["lib"])
        let lib = pkg("lib")
        let rules = UpgradeRuleSnapshot(skipped: [lib.id: "1.1"])
        let r = plan([app, lib], rules: rules)
        #expect(!r.run.map(\.name).contains("app"), "brew upgrade app would also upgrade the skipped lib")
        #expect(reasons(r)["lib"] == .versionSkipped("1.1"))
        #expect(reasons(r)["app"] == .dependencyHeldByRules("lib"))
        #expect(AutoUpdateSkip.dependencyHeldByRules("lib").text == "its dependency lib is held by the upgrade rules")
    }

    @Test func outdatedDependencyHeldByMajorBumpKeepsTheParentOut() {
        var app = pkg("app", deps: ["lib"])
        app.installedVersion = "1.2.3"
        app.currentVersion = "1.2.4"
        let lib = major("lib")
        let rules = UpgradeRuleSnapshot(bumpRule: .patchOnly)
        let r = plan([app, lib], rules: rules)
        #expect(!r.run.map(\.name).contains("app"))
        #expect(reasons(r)["lib"] == .bumpRule(from: "1.0", to: "2.0", bump: "major"))
        #expect(reasons(r)["app"] == .dependencyHeldByRules("lib"))
    }

    @Test func outdatedInstalledDependentHeldBySkipVersionKeepsTheParentOut() {
        let lib = pkg("lib")
        let tool = pkg("tool", deps: ["lib"])
        let rules = UpgradeRuleSnapshot(skipped: [tool.id: "1.1"])
        let r = plan([lib, tool], rules: rules)
        #expect(!r.run.map(\.name).contains("lib"), "brew's installed-dependents check would upgrade the skipped tool")
        #expect(reasons(r)["tool"] == .versionSkipped("1.1"))
        #expect(reasons(r)["lib"] == .dependentHeldByRules("tool"))
        let text = AutoUpdateSkip.dependentHeldByRules("tool").text
        #expect(text.contains("tool"))
        #expect(text.contains("held by the upgrade rules"))
    }

    @Test func outdatedInstalledDependentHeldByMajorBumpKeepsTheParentOut() {
        var lib = pkg("lib")
        lib.installedVersion = "1.2.3"
        lib.currentVersion = "1.2.4"
        let tool = major("tool", deps: ["lib"])
        let rules = UpgradeRuleSnapshot(bumpRule: .patchOnly)
        let r = plan([lib, tool], rules: rules)
        #expect(!r.run.map(\.name).contains("lib"))
        #expect(reasons(r)["tool"] == .bumpRule(from: "1.0", to: "2.0", bump: "major"))
        #expect(reasons(r)["lib"] == .dependentHeldByRules("tool"))
    }

    /// target -> dependent -> that dependent's outdated dependency.
    @Test func dependentsChainReachingARuleHeldDependencyKeepsTheParentOut() {
        let lib = pkg("lib")
        let tool = pkg("tool", deps: ["lib", "other"])
        let other = pkg("other")
        let rules = UpgradeRuleSnapshot(skipped: [other.id: "1.1"])
        let r = plan([lib, tool, other], rules: rules)
        #expect(!r.run.map(\.name).contains("lib"), "upgrading lib would upgrade tool, which would upgrade skipped other")
        #expect(reasons(r)["other"] == .versionSkipped("1.1"))
        #expect(reasons(r)["lib"] == .dependentHeldByRules("other"))
        #expect(reasons(r)["tool"] == .dependencyHeldByRules("other"))
    }

    /// target -> dependency -> that dependency's installed dependent.
    @Test func dependencyThenDependentHeldByRulesKeepsTheParentOut() {
        var app = pkg("app", deps: ["lib"])
        app.installedVersion = "1.2.3"
        app.currentVersion = "1.2.4"
        var lib = pkg("lib")
        lib.installedVersion = "1.2.3"
        lib.currentVersion = "1.2.4"
        let tool = major("tool", deps: ["lib"])
        let rules = UpgradeRuleSnapshot(bumpRule: .patchOnly)
        let r = plan([app, lib, tool], rules: rules)
        #expect(!r.run.map(\.name).contains("app"))
        #expect(reasons(r)["tool"] == .bumpRule(from: "1.0", to: "2.0", bump: "major"))
        #expect(reasons(r)["lib"] == .dependentHeldByRules("tool"))
        #expect(reasons(r)["app"] == .dependentHeldByRules("tool"))
    }

    @Test func cycleDoesNotLoopAndAHeldPeerStillBlocks() {
        let a = pkg("a", deps: ["b"])
        let b = pkg("b", deps: ["a"])
        let rules = UpgradeRuleSnapshot(skipped: [b.id: "1.1"])
        let r = plan([a, b], rules: rules)
        #expect(reasons(r)["b"] == .versionSkipped("1.1"))
        #expect(!r.run.map(\.name).contains("a"))
        let aReason = reasons(r)["a"]
        let heldByDep = aReason == .dependencyHeldByRules("b")
        let heldByDependent = aReason == .dependentHeldByRules("b")
        #expect(heldByDep || heldByDependent)
    }

    @Test func cycleWithNoHeldPackageStillUpgrades() {
        let a = pkg("a", deps: ["b"])
        let b = pkg("b", deps: ["a"])
        let r = plan([a, b])
        let names = Set(r.run.map(\.name))
        #expect(names == ["a", "b"])
        #expect(r.skipped.isEmpty)
    }

    @Test func nonOutdatedDependentDoesNotBlock() {
        let lib = pkg("lib")
        let tool = pkg("tool", outdated: false, deps: ["lib"])
        let rules = UpgradeRuleSnapshot(skipped: [tool.id: "1.1"])
        let r = plan([lib, tool], rules: rules)
        let names = r.run.map(\.name)
        #expect(names == ["lib"])
        #expect(r.skipped.isEmpty)
    }

    @Test func directHoldKeepsItsOwnReasonRatherThanAChainReason() {
        let lib = pkg("lib")
        let tool = pkg("tool", deps: ["lib"])
        let rules = UpgradeRuleSnapshot(skipped: [lib.id: "1.1", tool.id: "1.1"])
        let r = plan([lib, tool], rules: rules)
        #expect(reasons(r)["lib"] == .versionSkipped("1.1"))
        #expect(reasons(r)["tool"] == .versionSkipped("1.1"))
        #expect(r.run.isEmpty)
    }

    @Test func pinnedDependentDoesNotBlockEvenWhenRulesWouldHoldIt() {
        let lib = pkg("lib")
        let held = pkg("held", pinned: true, deps: ["lib"])
        let rules = UpgradeRuleSnapshot(skipped: [held.id: "1.1"])
        let r = plan([lib, held], rules: rules)
        let names = r.run.map(\.name)
        #expect(names == ["lib"])
        #expect(reasons(r)["held"] == .pinned)
    }

    @Test func pinnedDependencyStillReportsPinnedRatherThanRules() {
        let app = pkg("app", deps: ["lib"])
        let lib = pkg("lib", pinned: true)
        let rules = UpgradeRuleSnapshot(skipped: [lib.id: "1.1"])
        let r = plan([app, lib], rules: rules)
        #expect(reasons(r)["lib"] == .pinned)
        #expect(reasons(r)["app"] == .dependencyPinned("lib"))
        #expect(!r.run.map(\.name).contains("app"))
    }

    @Test func compilingDependentStillReportsBottlesOnly() {
        let lib = pkg("lib")
        let tool = pkg("tool", bottle: false, deps: ["lib"])
        let r = plan([lib, tool])
        #expect(reasons(r)["tool"] == .compiles)
        #expect(reasons(r)["lib"] == .dependentCompiles(package: "lib", dependent: "tool"))
        #expect(r.run.isEmpty)
        // Direct skip-version still wins over compiles on the dependent
        // itself; the parent stays out either way.
        let held = plan([lib, tool], rules: UpgradeRuleSnapshot(skipped: [tool.id: "1.1"]))
        #expect(reasons(held)["tool"] == .versionSkipped("1.1"))
        #expect(!held.run.map(\.name).contains("lib"))
        #expect(reasons(held)["lib"] == .dependentCompiles(package: "lib", dependent: "tool"))
    }

    @Test func bottledDependentHeldByRulesIsNotTreatedAsACompile() {
        let lib = pkg("lib")
        let tool = pkg("tool", bottle: true, deps: ["lib"])
        let rules = UpgradeRuleSnapshot(bumpRule: .minorAndPatch)
        var bumped = tool
        bumped.installedVersion = "1.0"
        bumped.currentVersion = "2.0"
        let r = plan([lib, bumped], rules: rules)
        #expect(reasons(r)["tool"] == .bumpRule(from: "1.0", to: "2.0", bump: "major"))
        #expect(reasons(r)["lib"] == .dependentHeldByRules("tool"))
        #expect(r.run.isEmpty)
    }

    /// A dependent's new formula version can add a dependency the receipt
    /// does not list. brew would still upgrade that dependency with the
    /// dependent, so a rule hold there must keep the original target out.
    @Test func dependentNewDependencyHeldByRulesKeepsTheParentOut() {
        let lib = pkg("lib")
        var tool = pkg("tool", deps: ["lib"])
        tool.currentDependencies = ["lib", "newlib"]
        let newlib = pkg("newlib")
        let rules = UpgradeRuleSnapshot(skipped: [newlib.id: "1.1"])
        let r = plan([lib, tool, newlib], rules: rules)
        #expect(!r.run.map(\.name).contains("lib"), "upgrading lib would upgrade tool, whose new version needs skipped newlib")
        #expect(reasons(r)["newlib"] == .versionSkipped("1.1"))
        #expect(reasons(r)["tool"] == .dependencyHeldByRules("newlib"))
        #expect(reasons(r)["lib"] == .dependentHeldByRules("newlib"))
        // The same new dependency with no bottle is a bottles-only skip.
        let compiling = pkg("newlib", bottle: false)
        let bottled = plan([lib, tool, compiling])
        #expect(reasons(bottled)["newlib"] == .compiles)
        #expect(reasons(bottled)["tool"] == .dependencyCompiles("newlib"))
        #expect(reasons(bottled)["lib"] == .dependentCompiles(package: "lib", dependent: "newlib"))
        #expect(!bottled.run.map(\.name).contains("lib"))
    }

    @Test func minorBumpOnADependentKeepsTheParentOutUnderPatchOnly() {
        var lib = pkg("lib")
        lib.installedVersion = "1.2.3"
        lib.currentVersion = "1.2.4"
        var tool = pkg("tool", deps: ["lib"])
        tool.installedVersion = "1.0"
        tool.currentVersion = "1.1"
        let rules = UpgradeRuleSnapshot(bumpRule: .patchOnly)
        let r = plan([lib, tool], rules: rules)
        #expect(reasons(r)["tool"] == .bumpRule(from: "1.0", to: "1.1", bump: "minor"))
        #expect(reasons(r)["lib"] == .dependentHeldByRules("tool"))
        #expect(r.run.isEmpty)
    }

    @Test func skipReasonSurvivesCodable() throws {
        let r = AutoUpdateSkip.dependentHeldByRules("tool")
        let data = try JSONEncoder().encode(r)
        let back = try JSONDecoder().decode(AutoUpdateSkip.self, from: data)
        #expect(back == r)
    }
}
