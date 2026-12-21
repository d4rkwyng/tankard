import Foundation
import Testing
import TankardCore
@testable import TankardAppModel

/// User-facing copy for unbottled formulae: bottled stays bottled, a
/// source build keeps the compile warning, and a prebuilt-binary formula
/// is not told it will compile.
@MainActor
struct PrebuiltBinaryDisplayTests {
    func package(name: String, tap: String, bottled: Bool, prebuilt: Bool, outdated: Bool) -> Package {
        var p = Package.command(name)
        p.id = "formula:\(tap)/\(name)"
        p.kind = .formula
        p.name = name
        p.fullName = tap == "homebrew/core" ? name : "\(tap)/\(name)"
        p.tap = tap
        p.status = bottled ? .bottle : .noBottle
        p.pouredFromBottle = bottled
        p.currentHasBottle = bottled
        p.upgradeAvailable = outdated
        p.upgradeHasBottle = outdated ? bottled : nil
        p.prebuiltDownload = prebuilt ? true : nil
        p.installedVersion = "1.0"
        p.installedVersions = ["1.0"]
        p.currentVersion = outdated ? "1.1" : "1.0"
        return p
    }

    @Test func bottledFormulaHasNoCompileCopy() {
        let p = package(name: "xz", tap: "homebrew/core", bottled: true, prebuilt: false, outdated: true)
        #expect(p.badgeLabel(intelbrewMode: false) == "Bottle")
        #expect(CompileClassifier().upgradeWarning(p) == nil)
        #expect(p.subtitle != "Upgrade builds from source")
    }

    @Test func sourceBuildKeepsTheCompileWarning() {
        let p = package(name: "walk", tap: "example/tap", bottled: false, prebuilt: false, outdated: true)
        #expect(CompileClassifier().upgradeWarning(p)?.label == "No bottle: will compile from source")
        #expect(p.subtitle == "Upgrade builds from source")
        #expect(p.noBottleDetail.localizedCaseInsensitiveContains("builds it from source")
                || p.noBottleDetail.localizedCaseInsensitiveContains("compiles from source"))
        let e = CatalogEntry(kind: .formula, name: "walk", fullName: "example/tap/walk", tap: "example/tap",
                             desc: nil, buildDependencies: ["go"], bottle: .fromSource)
        #expect(e.badgeLabel == "No bottle: compiles")
        #expect(CompileClassifier().installWarning(e) != nil)
    }

    @Test func prebuiltBinaryFormulaIsNotLabeledAsCompiling() {
        for name in ["tart", "mlx-serve"] {
            let tap = name == "tart" ? "openai/tools" : "ddalcu/mlx-serve"
            let p = package(name: name, tap: tap, bottled: false, prebuilt: true, outdated: true)
            #expect(p.badgeLabel(intelbrewMode: false) == "No bottle")
            #expect(CompileClassifier().upgradeWarning(p) == nil)
            #expect(p.subtitle == "Upgrade installs without a bottle")
            #expect(!p.subtitle!.localizedCaseInsensitiveContains("compile"))
            #expect(!p.subtitle!.localizedCaseInsensitiveContains("from source"))
            #expect(p.noBottleDetail.localizedCaseInsensitiveContains("ready-made program"))
            #expect(!p.noBottleDetail.localizedCaseInsensitiveContains("from source"))
            #expect(!p.noBottleDetail.localizedCaseInsensitiveContains("compile"))
            let e = CatalogEntry(kind: .formula, name: name, fullName: "\(tap)/\(name)", tap: tap,
                                 desc: nil, bottle: .prebuilt)
            #expect(e.badgeLabel == "Downloads a ready-made program")
            #expect(CompileClassifier().installWarning(e) == nil)
            #expect(!e.badgeLabel.localizedCaseInsensitiveContains("compile"))
        }
    }
}
