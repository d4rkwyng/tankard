import Foundation
import Testing
@testable import TankardCore

// tank-astra-70: the installed receipt and the new formula version's
// declared dependencies can differ. Auto-update needs the new list.
struct TankAstra70ClassifierTests {
    @Test func outdatedFormulaKeepsReceiptAndCurrentDependenciesApart() throws {
        let json = """
        {"formulae":[{
          "name":"app","full_name":"app","tap":"homebrew/core","desc":"t",
          "versions":{"stable":"2.0","head":null,"bottle":true},"revision":0,
          "bottle":{"stable":{"rebuild":0,"root_url":"https://ghcr.io/v2/homebrew/core","files":{
            "arm64_golden_gate":{"cellar":":any","url":"https://ghcr.io/v2/homebrew/core/app/blobs/sha256:00","sha256":"00"}
          }}},
          "installed":[{"version":"1.0","poured_from_bottle":true,"installed_on_request":true,
            "runtime_dependencies":[{"full_name":"oldlib","declared_directly":true}]}],
          "linked_keg":"1.0","pinned":false,"outdated":true,"keg_only":false,
          "dependencies":["oldlib","newlib"]
        }],"casks":[]}
        """
        let info = try JSONDecoder().decode(BrewInfoJSON.self, from: Data(json.utf8))
        let pkgs = StatusClassifier(platform: .armGoldenGate, intelbrewMode: false).classify(info: info)
        let app = try #require(pkgs.first { $0.name == "app" })
        #expect(app.dependencies == ["oldlib"])
        #expect(app.currentDependencies == ["oldlib", "newlib"])
    }
}
