import Foundation
import Testing
@testable import TankardCore

// Bottle-only / "Upgrade without building from source" used each package's
// own bottle. brew upgrade also installs or upgrades dependencies, and
// follows a current mid-graph formula through its own receipt.
struct BottleOnlyUpgradeDependencyTests {
    let classifier = CompileClassifier()

    func formula(_ name: String, outdated: Bool = true, bottle: Bool = true,
                 deps: [String] = [], currentDeps: [String]? = nil,
                 installed: Bool = true) -> Package {
        var p = Package.command(name)
        p.id = "formula:homebrew/core/\(name)"
        p.kind = .formula
        p.name = name
        p.fullName = name
        p.tap = "homebrew/core"
        p.installedVersion = installed ? "1.0" : ""
        p.installedVersions = installed ? ["1.0"] : []
        p.currentVersion = "1.1"
        p.upgradeAvailable = outdated
        p.upgradeHasBottle = outdated ? bottle : nil
        p.currentHasBottle = bottle
        p.dependencies = deps
        p.currentDependencies = currentDeps ?? deps
        p.status = bottle ? .bottle : .source
        p.pinned = false
        return p
    }

    func cask(_ name: String) -> Package {
        var p = Package.command(name)
        p.id = "cask:homebrew/cask/\(name)"
        p.kind = .cask
        p.name = name
        p.fullName = name
        p.tap = "homebrew/cask"
        p.installedVersion = "1.0"
        p.installedVersions = ["1.0"]
        p.currentVersion = "1.1"
        p.upgradeAvailable = true
        p.upgradeHasBottle = nil
        p.status = .cask
        return p
    }

    func partition(_ packages: [Package], among inventory: [Package]? = nil) -> (bottled: [String], compiling: [String]) {
        let (bottled, compiling) = classifier.partitionUpgrades(packages, among: inventory ?? packages)
        return (bottled.map(\.name), compiling.map(\.name))
    }

    /// Bottled package whose dependencies are all bottled, or already
    /// installed at a satisfied version, stays in the bottle-only upgrade.
    @Test func bottledPackageWithBottledOrSatisfiedDependenciesIsIncluded() {
        let lib = formula("lib", outdated: false, bottle: true)
        var currentSource = formula("built", outdated: false, bottle: false)
        currentSource.upgradeHasBottle = nil
        currentSource.pouredFromBottle = false
        let app = formula("app", deps: ["lib", "built"])
        let inventory = [app, lib, currentSource]
        let split = partition([app], among: inventory)
        #expect(split.bottled == ["app"])
        #expect(split.compiling.isEmpty)
        #expect(classifier.upgradeWarning(app, among: inventory) == nil)
    }

    /// Direct outdated dependency with no bottle keeps the bottled parent
    /// out of the bottle-only upgrade.
    @Test func bottledPackageWithDirectUnbottledDependencyIsExcluded() {
        let lib = formula("lib", bottle: false)
        let app = formula("app", deps: ["lib"])
        let inventory = [app, lib]
        let split = partition([app, lib], among: inventory)
        #expect(split.bottled.isEmpty)
        #expect(Set(split.compiling) == ["app", "lib"])
        #expect(classifier.upgradeWarning(app, among: inventory)?.dependencyName == "lib")
        #expect(classifier.upgradeWarning(app, among: inventory)?.label == "its dependency lib would compile from source")
    }

    /// A current mid-graph dependency is followed through its own receipt
    /// to a transitive formula that would compile.
    @Test func bottledPackageWithTransitiveUnbottledDependencyIsExcluded() {
        var app = formula("app", deps: ["mid"], currentDeps: ["mid"])
        app.dependencies = ["mid"]
        let mid = formula("mid", outdated: false, deps: ["deep"])
        let deep = formula("deep", bottle: false)
        let inventory = [app, mid, deep]
        #expect(app.dependencies?.contains("deep") != true, "the parent receipt must not already list deep")
        let graph = DependencyGraph(inventory)
        let closure = UpgradeCompileGraph.dependencyClosure(app, graph: graph)
        #expect(Set(closure.packages.map(\.name)) == ["mid", "deep"],
                "mid is on both lists, so the walk must still open mid and find deep")
        // Plan only `app`: `deep` compiling on its own must not hide a miss.
        let split = partition([app], among: inventory)
        #expect(split.bottled.isEmpty, "a transitive source build under a current dep must leave the bottle-only plan")
        #expect(split.compiling == ["app"])
        #expect(classifier.upgradeWarning(app, among: inventory)?.dependencyName == "deep")
    }

    /// The new formula version added a dependency that is not installed
    /// and has no bottle: installing it would compile.
    @Test func bottledPackageWhoseNewDependencyWouldInstallFromSourceIsExcluded() {
        var app = formula("app", deps: [], currentDeps: ["newlib"])
        app.dependencies = []
        var newlib = formula("newlib", outdated: false, bottle: false, installed: false)
        newlib.upgradeHasBottle = false
        newlib.currentHasBottle = false
        let inventory = [app, newlib]
        let split = partition([app], among: inventory)
        #expect(split.bottled.isEmpty)
        #expect(split.compiling == ["app"])
        #expect(classifier.upgradeWarning(app, among: inventory)?.dependencyName == "newlib")
    }

    /// An unresolved new dependency is treated as compiling: brew would
    /// install it, and the inventory cannot show a bottle.
    @Test func unresolvedNewDependencyKeepsTheBottledPackageOut() {
        var app = formula("app", deps: [], currentDeps: ["ghost"])
        app.dependencies = []
        let split = partition([app], among: [app])
        #expect(split.compiling == ["app"])
        #expect(classifier.upgradeWarning(app, among: [app])?.dependencyName == "ghost")
    }

    /// A prebuilt-binary formula has no bottle, but it does not compile.
    /// The bottle-only plan keeps it, and keeps a bottled parent that
    /// depends on it.
    @Test func prebuiltBinaryDependencyDoesNotHoldTheParentOut() {
        var tart = formula("tart", bottle: false)
        tart.prebuiltDownload = true
        tart.upgradeHasBottle = false
        let app = formula("app", deps: ["tart"])
        let inventory = [app, tart]
        let split = partition([app, tart], among: inventory)
        #expect(Set(split.bottled) == ["app", "tart"])
        #expect(split.compiling.isEmpty)
        #expect(classifier.upgradeWarning(app, among: inventory) == nil)
        #expect(classifier.upgradeMethod(tart) == .prebuilt)
    }

    /// Casks never compile, and a formula whose own upgrade has no bottle
    /// is still compiling.
    @Test func casksAndOwnBottleChecksStayIntact() {
        let chrome = cask("google-chrome")
        let ruby = formula("ruby", bottle: false)
        let xz = formula("xz", bottle: true)
        let split = partition([chrome, ruby, xz], among: [chrome, ruby, xz])
        #expect(Set(split.bottled) == ["google-chrome", "xz"])
        #expect(split.compiling == ["ruby"])
        #expect(classifier.upgradeWarning(chrome, among: [chrome, ruby, xz]) == nil)
        #expect(classifier.upgradeWarning(ruby)?.label == "No bottle: will compile from source")
        #expect(classifier.upgradeMethod(chrome) == .notApplicable)
    }

    /// The original two-argument partition still classifies by each
    /// package's own bottle when the list is the whole inventory.
    @Test func ownBottlePartitionWithoutExtraInventoryStillSplits() {
        let bottled = formula("xz", bottle: true)
        let compiling = formula("ruby", bottle: false)
        let (a, b) = classifier.partitionUpgrades([bottled, compiling])
        #expect(a.map(\.name) == ["xz"])
        #expect(b.map(\.name) == ["ruby"])
    }
}
