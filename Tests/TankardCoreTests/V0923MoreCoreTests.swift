import Foundation
import Testing
@testable import TankardCore

// Smaller problems from the 0.9.21 review: what Tankard reads from Homebrew.
struct V0923MoreCoreTests {
    let sonoma = BottlePlatform(arch: .x86_64, macOSVersion: "14", cellar: "/usr/local/Cellar")

    func formula(_ extra: String, tag: String? = nil) throws -> BrewInfoJSON.Formula {
        let d = JSONDecoder()
        if let tag { d.userInfo[.bottleTag] = tag }
        return try d.decode(BrewInfoJSON.Formula.self, from: Data(#"{"name":"foo","full_name":"foo","tap":"homebrew/core","versions":{"stable":"2.0"},"dependencies":["a"]\#(extra)}"#.utf8))
    }

    @Test func aFormulasLimitsAreShown() throws {
        let arch = try formula(#","requirements":[{"name":"arch","version":"arm64","contexts":[],"specs":["stable"]}]"#)
        #expect(PackageSafety.notices(PackageSafety.metadata(from: arch), platform: sonoma, installed: [])
            .contains(.unsupportedArch(required: ["arm64"], current: "x86_64")))
        let old = try formula(#","requirements":[{"name":"maximum_macos","version":"13","contexts":[],"specs":["stable"]}]"#)
        #expect(PackageSafety.notices(PackageSafety.metadata(from: old), platform: sonoma, installed: [])
            .contains(.unsupportedMacOS(required: "13", current: "14", tooOld: false)))
        let build = try formula(#","requirements":[{"name":"arch","version":"arm64","contexts":["build"],"specs":["stable"]}]"#)
        #expect(build.requiredArch.isEmpty)
        let entry = CatalogBuilder(platform: sonoma, intelbrewMode: false).entry(arch)
        #expect(entry.safetyMetadata.requiredArch == ["arm64"])
    }

    @Test func thisMacsVariationsAreUsed() throws {
        let v = #","variations":{"sonoma":{"dependencies":["a","b"]},"arm64_sonoma":{"dependencies":[]}}"#
        #expect(try formula(v, tag: "sonoma").dependencies == ["a", "b"])
        #expect(try formula(v, tag: "arm64_sonoma").dependencies == [])
        #expect(try formula(v, tag: "arm64_tahoe").dependencies == ["a"])
        #expect(try formula(v).dependencies == ["a"])
        let d = JSONDecoder()
        d.userInfo[.bottleTag] = "sonoma"
        let cask = try d.decode(BrewInfoJSON.Cask.self, from: Data(#"""
        {"token":"x","version":"2.0","url":"https://x.test/arm.dmg","variations":{"sonoma":{"version":"1.9","url":"https://x.test/intel.dmg"}}}
        """#.utf8))
        #expect(cask.version == "1.9" && cask.url == "https://x.test/intel.dmg")
    }

    @Test func anOlderVersionAskedForByNameCounts() throws {
        let f = try formula(#","installed":[{"version":"1.0","installed_on_request":true},{"version":"2.0","installed_on_request":false}]"#)
        let info = BrewInfoJSON(formulae: [f], casks: [])
        let p = try #require(StatusClassifier(platform: sonoma, intelbrewMode: false).classify(info: info).first)
        #expect(p.requested)
    }

    /// Homebrew's answer is "not on request"; its receipt doesn't say.
    @Test func aReceiptWithoutTheIntentIsKnown() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("keg-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        #expect(KegFiles.lacksIntent(dir.path), "no receipt")
        for (json, lacks) in [(#"{"installed_on_request":false}"#, false), (#"{"installed_on_request":true}"#, false),
                              (#"{"installed_on_request":null}"#, true), (#"{"time":1}"#, true)] {
            try Data(json.utf8).write(to: dir.appendingPathComponent("INSTALL_RECEIPT.json"))
            #expect(KegFiles.lacksIntent(dir.path) == lacks, "\(json)")
        }
    }

    @Test func prunedCachesAreListed() {
        let d = CleanupDryRun.parse("""
        Would prune 12 file(s) from: /Users/you/Library/Caches/Homebrew/npm_cache
        ==> This operation would free approximately 187.6MB of disk space.
        """)
        #expect(d.items.map(\.path) == ["/Users/you/Library/Caches/Homebrew/npm_cache"])
        #expect(d.items.first?.files == 12 && d.items.first?.kind == .download)
    }

    @Test func aScanThatSeesACompilerWins() {
        let b = CatalogBuilder(platform: sonoma, intelbrewMode: false)
        guard var scanned = try? b.entry(formula("")) else { return }
        scanned.bottle = .fromSource
        var details = scanned
        details.bottle = .prebuilt
        #expect(scanned.merging(details).bottle == .fromSource)
        scanned.bottle = .prebuilt
        details.bottle = .fromSource
        #expect(scanned.merging(details).bottle == .prebuilt)
    }

    @Test func servicesInTheHomeFolderAndWildcardsAreListed() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("zap-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        for f in ["LaunchDaemons/com.x.helper.plist", "LaunchAgents/com.homebrew.autoupdate.plist", "LaunchAgents/com.other.plist"] {
            let u = home.appendingPathComponent("Library/" + f)
            try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: u)
        }
        let plan = try CaskRemoval(rules: [], steps: [ZapStep(.launchctl, ["com.x.helper", "homebrew.*"])], hasZap: true).scan(home: home.path, protected: [])
        let names = Set(plan.items.map { ($0.path as NSString).lastPathComponent })
        #expect(names == ["com.x.helper.plist", "com.homebrew.autoupdate.plist"], "\(names)")
    }
}
