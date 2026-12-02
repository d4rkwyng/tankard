import Foundation
import Testing
@testable import TankardCore

// 0.9.8: an update whose new version needs Linux (hcxtools 8.0.0 -> 8.1.0).
// The fixture is `brew info --json=v2 hcxtools` as brew 7 printed it on
// 2026-12-02 (its `requirements` is `[{"name": "linux", ...}]`); only the
// installed keg (8.0.0) and `outdated: true` were added by hand, since
// hcxtools isn't installed on a Mac.
struct V098PlatformIncompatibleTests {
    func formula() throws -> BrewInfoJSON.Formula {
        try #require(Fixture.info("hcxtools-linux-info").formulae.first)
    }

    @Test func readsTheLinuxRequirementFromRealBrewJSON() throws {
        let f = try formula()
        #expect(f.requirements.map(\.name) == ["linux"])
        #expect(f.requirements[0].specs.contains("stable"))
        #expect(f.requiresLinux)
    }

    @Test func anOutdatedLinuxOnlyFormulaIsMarked() throws {
        let f = try formula()
        let c = StatusClassifier(platform: .intelSonoma, intelbrewMode: false)
        let out = c.classify(formula: f, outdated: true)
        #expect(out.upgradeNeedsOS == "Linux")
        #expect(out.upgradeAvailable)
        // Not outdated: nothing on offer, so nothing to mark.
        #expect(c.classify(formula: f, outdated: false).upgradeNeedsOS == nil)
    }

    @Test func otherRequirementsAndBuildOnlyLinuxAreNotMarked() throws {
        let json = #"""
        {"formulae":[{"name":"x","full_name":"x","versions":{"stable":"1.0","head":null,"bottle":false},"revision":0,
         "installed":[{"version":"0.9"}],
         "requirements":[{"name":"macos","version":"14","contexts":[],"specs":["stable"]},
                         {"name":"linux","contexts":["build"],"specs":["stable"]},
                         {"name":"linux","contexts":[],"specs":["head"]}]}],"casks":[]}
        """#
        let f = try #require(JSONDecoder().decode(BrewInfoJSON.self, from: Data(json.utf8)).formulae.first)
        #expect(!f.requiresLinux)
    }

    // L1: Homebrew serializes `Requirement#tags` as "contexts"
    // (Library/Homebrew/formula.rb `serialized_requirements`); `Dependable`
    // defines build?/optional?/recommended?/test? from those tags. Only a
    // requirement that applies to a normal bottle install blocks.
    @Test func onlyContextsThatApplyToANormalInstallBlock() throws {
        func requiresLinux(_ contexts: String) throws -> Bool {
            let json = #"{"formulae":[{"name":"x","versions":{"stable":"1.0"},"installed":[{"version":"0.9"}],"requirements":[{"name":"linux","contexts":\#(contexts),"specs":["stable"]}]}],"casks":[]}"#
            return try #require(JSONDecoder().decode(BrewInfoJSON.self, from: Data(json.utf8)).formulae.first).requiresLinux
        }
        #expect(try requiresLinux("[]"))
        #expect(try requiresLinux(#"["recommended"]"#)) // on by default
        #expect(try !requiresLinux(#"["build"]"#))
        #expect(try !requiresLinux(#"["test"]"#))
        #expect(try !requiresLinux(#"["optional"]"#))
        #expect(try !requiresLinux(#"["recommended","build"]"#))
        // A context list with a non-string entry (Homebrew's cask/download hashes) decodes as no contexts.
        #expect(try requiresLinux(#"[{"cask":"x"}]"#))
    }

    @Test func aFormulaWithoutRequirementsKeyDecodes() throws {
        let json = #"{"formulae":[{"name":"x","versions":{"stable":"1.0"},"installed":[{"version":"1.0"}]}],"casks":[]}"#
        let f = try #require(JSONDecoder().decode(BrewInfoJSON.self, from: Data(json.utf8)).formulae.first)
        #expect(f.requirements.isEmpty && !f.requiresLinux)
    }

    // brew's real lines for this failure (from the report, 2026-12-02).
    @Test func theRunFailureIsClassifiedToTheSameState() {
        let lines = ["==> Upgrading hcxtools", "Error: Linux is required for this software.",
                     "An unsatisfied requirement failed this build."]
        #expect(BrewFailure.classify(lines) == .unsupportedPlatform)
        #expect(BrewFailureKind.unsupportedPlatform.title == "This update no longer supports macOS")
        // An ordinary build failure is not swallowed.
        #expect(BrewFailure.classify(["Error: An exception occurred within a child process:", "BuildError: Failed executing: make"]) == .buildFailed)
    }
}
