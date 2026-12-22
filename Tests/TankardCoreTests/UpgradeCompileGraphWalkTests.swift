import Foundation
import Testing
@testable import TankardCore

// Bottles-only upgrades walk each dependency's own receipt. When a name
// appears on both the installed receipt and the new formula version, that
// dependency still has to be opened: a current mid-graph formula can hide
// an outdated child that would compile. Older receipts with
// `runtime_dependencies: null` fall back to declared names, which are not
// recursive, so the walk cannot rely on the parent receipt already listing
// the grandchild.
struct UpgradeCompileGraphWalkTests {
    let classifier = CompileClassifier()

    func formulaJSON(name: String, installed: String, stable: String, outdated: Bool,
                     bottle: Bool, deps: [String], runtime: String?) -> String {
        let bottleJSON: String
        if bottle {
            bottleJSON = """
            "bottle":{"stable":{"rebuild":0,"root_url":"https://ghcr.io/v2/homebrew/core","files":{
              "arm64_golden_gate":{"cellar":":any","url":"https://ghcr.io/v2/homebrew/core/\(name)/blobs/sha256:00","sha256":"00"}
            }}}
            """
        } else {
            bottleJSON = "\"bottle\":{}"
        }
        let runtimeJSON = runtime ?? "null"
        let depsJSON = deps.map { "\"\($0)\"" }.joined(separator: ",")
        return """
        {"name":"\(name)","full_name":"\(name)","tap":"homebrew/core","desc":"t",
         "versions":{"stable":"\(stable)","head":null,"bottle":\(bottle)},"revision":0,
         \(bottleJSON),
         "installed":[{"version":"\(installed)","poured_from_bottle":true,"installed_on_request":true,
           "runtime_dependencies":\(runtimeJSON)}],
         "linked_keg":"\(installed)","pinned":false,"outdated":\(outdated),"keg_only":false,
         "dependencies":[\(depsJSON)]}
        """
    }

    func classify(_ formulae: [String]) throws -> [Package] {
        let json = "{\"formulae\":[\(formulae.joined(separator: ","))],\"casks\":[]}"
        let info = try JSONDecoder().decode(BrewInfoJSON.self, from: Data(json.utf8))
        return StatusClassifier(platform: .armGoldenGate, intelbrewMode: false).classify(info: info)
    }

    /// `app` is outdated, `mid` is current and listed on both `app`'s
    /// receipt fallback and `app`'s new declared dependencies, `deep` is
    /// outdated with no bottle, and every keg has `runtime_dependencies: null`.
    @Test func nullRuntimeDependenciesStillWalksASharedMidReceipt() throws {
        let packages = try classify([
            formulaJSON(name: "app", installed: "1.0", stable: "1.1", outdated: true,
                        bottle: true, deps: ["mid"], runtime: nil),
            formulaJSON(name: "mid", installed: "1.0", stable: "1.0", outdated: false,
                        bottle: true, deps: ["deep"], runtime: nil),
            formulaJSON(name: "deep", installed: "1.0", stable: "1.1", outdated: true,
                        bottle: false, deps: [], runtime: nil),
        ])
        let app = try #require(packages["app"])
        let mid = try #require(packages["mid"])
        let deep = try #require(packages["deep"])
        #expect(app.dependencies == ["mid"])
        #expect(app.currentDependencies == ["mid"])
        #expect(mid.dependencies == ["deep"])
        #expect(mid.upgradeAvailable == false)
        #expect(deep.upgradeAvailable == true)
        #expect(deep.upgradeHasBottle == false)
        #expect(app.dependencies?.contains("deep") != true, "fallback receipt is not recursive, so deep must be reached through mid")

        let graph = DependencyGraph(packages)
        let closure = UpgradeCompileGraph.dependencyClosure(app, graph: graph)
        #expect(Set(closure.packages.map(\.name)) == ["mid", "deep"],
                "the walk must open mid's own receipt even though mid is on both lists")
        #expect(closure.unresolved.isEmpty)

        let compiles: (Package) -> Bool = { self.classifier.upgradeMethod($0).compiles }
        #expect(UpgradeCompileGraph.compilingDependency(of: app, graph: graph, compiles: compiles) == "deep")
        #expect(classifier.upgradeWarning(app, among: packages)?.dependencyName == "deep")
        let split = classifier.partitionUpgrades([app], among: packages)
        #expect(split.bottled.isEmpty)
        #expect(split.compiling.map(\.name) == ["app"])
    }

    /// A cycle must not keep the walk from finishing, and must still
    /// surface a compiling formula reached through the cycle.
    @Test func cyclicReceiptsStillFindACompilingDependency() {
        var app = Package.command("app")
        app.id = "formula:homebrew/core/app"
        app.kind = .formula
        app.name = "app"
        app.fullName = "app"
        app.tap = "homebrew/core"
        app.installedVersion = "1.0"
        app.installedVersions = ["1.0"]
        app.currentVersion = "1.1"
        app.upgradeAvailable = true
        app.upgradeHasBottle = true
        app.dependencies = ["mid"]
        app.currentDependencies = ["mid"]

        var mid = app
        mid.id = "formula:homebrew/core/mid"
        mid.name = "mid"
        mid.fullName = "mid"
        mid.upgradeAvailable = false
        mid.upgradeHasBottle = nil
        mid.currentVersion = "1.0"
        mid.dependencies = ["deep", "app"]
        mid.currentDependencies = ["deep", "app"]

        var deep = app
        deep.id = "formula:homebrew/core/deep"
        deep.name = "deep"
        deep.fullName = "deep"
        deep.upgradeHasBottle = false
        deep.dependencies = ["mid"]
        deep.currentDependencies = ["mid"]

        let packages = [app, mid, deep]
        let graph = DependencyGraph(packages)
        let closure = UpgradeCompileGraph.dependencyClosure(app, graph: graph)
        #expect(Set(closure.packages.map(\.name)) == ["mid", "deep"])
        let compiles: (Package) -> Bool = { self.classifier.upgradeMethod($0).compiles }
        #expect(UpgradeCompileGraph.compilingDependency(of: app, graph: graph, compiles: compiles) == "deep")
    }

    /// Receipt names and declared names can differ (`homebrew/core/mid` vs
    /// `mid`). Seeing `mid` once must not skip opening that formula.
    @Test func aliasNamesStillWalkTheSharedDependency() {
        var app = Package.command("app")
        app.id = "formula:homebrew/core/app"
        app.kind = .formula
        app.name = "app"
        app.fullName = "app"
        app.tap = "homebrew/core"
        app.installedVersion = "1.0"
        app.installedVersions = ["1.0"]
        app.currentVersion = "1.1"
        app.upgradeAvailable = true
        app.upgradeHasBottle = true
        app.dependencies = ["homebrew/core/mid"]
        app.currentDependencies = ["mid"]

        var mid = app
        mid.id = "formula:homebrew/core/mid"
        mid.name = "mid"
        mid.fullName = "mid"
        mid.upgradeAvailable = false
        mid.upgradeHasBottle = nil
        mid.currentVersion = "1.0"
        mid.dependencies = ["deep"]
        mid.currentDependencies = ["deep"]

        var deep = app
        deep.id = "formula:homebrew/core/deep"
        deep.name = "deep"
        deep.fullName = "deep"
        deep.upgradeHasBottle = false
        deep.dependencies = []
        deep.currentDependencies = []

        let packages = [app, mid, deep]
        let graph = DependencyGraph(packages)
        let closure = UpgradeCompileGraph.dependencyClosure(app, graph: graph)
        #expect(Set(closure.packages.map(\.name)) == ["mid", "deep"])
        let compiles: (Package) -> Bool = { self.classifier.upgradeMethod($0).compiles }
        #expect(UpgradeCompileGraph.compilingDependency(of: app, graph: graph, compiles: compiles) == "deep")
    }
}
