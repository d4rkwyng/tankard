import Foundation
import Testing
@testable import TankardCore

struct PackageSafetyDecodingTests {
    @Test func formulaConflictsPostInstallAndLinuxDecode() throws {
        let json = #"""
        {"formulae":[{
          "name":"mariadb","full_name":"mariadb","tap":"homebrew/core","versions":{"stable":"13.1.2"},
          "conflicts_with":["mysql","percona-server"],
          "conflicts_with_reasons":["same binaries","same binaries"],
          "post_install_defined":false,
          "post_install_steps":[{"type":"init_data_dir"}],
          "requirements":[]
        },{
          "name":"hcxtools","full_name":"hcxtools","versions":{"stable":"8.1.0"},
          "conflicts_with":[],
          "post_install_defined":false,
          "post_install_steps":[],
          "requirements":[{"name":"linux","contexts":[],"specs":["stable"]}]
        },{
          "name":"plain","versions":{"stable":"1.0"}
        }],"casks":[]}
        """#
        let info = try JSONDecoder().decode(BrewInfoJSON.self, from: Data(json.utf8))
        #expect(info.formulae[0].conflictsWith == ["mysql", "percona-server"])
        #expect(info.formulae[0].conflictsWithReasons == ["same binaries", "same binaries"])
        #expect(info.formulae[0].hasPostInstall)
        #expect(!info.formulae[1].hasPostInstall)
        #expect(info.formulae[1].requiresLinux)
        #expect(info.formulae[2].conflictsWith.isEmpty)
        #expect(!info.formulae[2].hasPostInstall)
        #expect(!info.formulae[2].requiresLinux)
    }

    @Test func rubyPostInstallDefinedCountsEvenWithoutSteps() throws {
        let json = #"{"formulae":[{"name":"x","versions":{"stable":"1"},"post_install_defined":true,"post_install_steps":[]}],"casks":[]}"#
        let f = try #require(JSONDecoder().decode(BrewInfoJSON.self, from: Data(json.utf8)).formulae.first)
        #expect(f.hasPostInstall)
    }

    @Test func olderJSONWithoutNewKeysStillDecodes() throws {
        let json = #"{"formulae":[{"name":"xz","versions":{"stable":"5.8.4"}}],"casks":[{"token":"firefox","version":"160.0"}]}"#
        let info = try JSONDecoder().decode(BrewInfoJSON.self, from: Data(json.utf8))
        #expect(info.formulae[0].conflictsWith.isEmpty)
        #expect(!info.formulae[0].hasPostInstall)
        #expect(info.casks[0].conflictsWith.isEmpty)
        #expect(!info.casks[0].caveatsRosetta)
        #expect(info.casks[0].supportedPlatforms.isEmpty)
    }

    @Test func caskConflictsMacOSArchAndRosettaDecode() throws {
        let json = #"""
        {"formulae":[],"casks":[{
          "token":"alfred","full_token":"alfred","tap":"homebrew/cask","version":"6.0",
          "depends_on":{"macos":{">=":["12"]}},
          "conflicts_with":{"cask":["alfred@prerelease"]},
          "caveats_rosetta":null
        },{
          "token":"wine-stable","full_token":"wine-stable","version":"11.0",
          "depends_on":{"macos":{},"arch":["x86_64"]},
          "conflicts_with":{"cask":["wine@devel"]},
          "caveats_rosetta":true,
          "supported_platforms":["sonoma","arm64_sonoma"]
        },{
          "token":"null-conflicts","version":"1",
          "conflicts_with":null,
          "depends_on":{}
        }]}
        """#
        let info = try JSONDecoder().decode(BrewInfoJSON.self, from: Data(json.utf8))
        #expect(info.casks[0].conflictsWith == ["alfred@prerelease"])
        #expect(info.casks[0].dependsOn?.macos.minimum == "12")
        #expect(!info.casks[0].caveatsRosetta)
        #expect(info.casks[1].caveatsRosetta)
        #expect(info.casks[1].dependsOn?.arch == ["x86_64"])
        #expect(info.casks[2].conflictsWith.isEmpty)
    }

    @Test func realAlfredFixtureKeepsConflicts() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/K1/alfred.json")
        let data = try Data(contentsOf: url)
        struct Wrap: Decodable { var casks: [BrewInfoJSON.Cask] }
        let c = try #require(JSONDecoder().decode(Wrap.self, from: data).casks.first)
        #expect(c.conflictsWith == ["alfred@prerelease"])
    }

    @Test func macosRequirementVersionDecodes() throws {
        let json = #"{"formulae":[{"name":"x","versions":{"stable":"1"},"requirements":[{"name":"macos","version":"14","contexts":[],"specs":["stable"]}]}],"casks":[]}"#
        let f = try #require(JSONDecoder().decode(BrewInfoJSON.self, from: Data(json.utf8)).formulae.first)
        #expect(f.macosRequirement?.version == "14")
        #expect(!f.requiresLinux)
    }
}

struct PackageSafetyNoticeTests {
    func mysql() -> Package {
        Package(id: "formula:homebrew/core/mysql", kind: .formula, name: "mysql", fullName: "mysql",
                tap: "homebrew/core", desc: nil, status: .bottle, statusLabel: "bottle",
                installedVersion: "9", installedVersions: ["9"], currentVersion: "9",
                requested: true, pinned: false, kegOnly: nil, deprecated: false, disabled: false,
                pouredFromBottle: true, currentHasBottle: true, bottleTag: "arm64_sonoma", bottleOrigin: nil,
                bottleURL: nil, installedAt: nil, upgradeAvailable: false, upgradeHasBottle: nil, autoUpdates: nil)
    }

    @Test func installedConflictIsABlockingNotice() {
        let meta = PackageSafety.Metadata(name: "mariadb", fullName: "mariadb", tap: "homebrew/core", kind: .formula,
                                          conflictsWith: ["mysql"], conflictsWithReasons: ["same binaries"])
        let notices = PackageSafety.notices(meta, platform: .armGoldenGate, installed: [mysql()])
        #expect(PackageSafety.installNeedsConfirmation(meta, platform: .armGoldenGate, installed: [mysql()]))
        guard case .conflicts(let hits) = notices.first else {
            Issue.record("expected a conflict notice")
            return
        }
        #expect(hits.map(\.name) == ["mysql"])
        #expect(hits[0].installed)
        #expect(hits[0].reason == "same binaries")
    }

    @Test func declaredConflictWithoutAnInstalledMatchIsQuiet() {
        let meta = PackageSafety.Metadata(name: "mariadb", fullName: "mariadb", tap: "homebrew/core", kind: .formula,
                                          conflictsWith: ["mysql"])
        let notices = PackageSafety.notices(meta, platform: .armGoldenGate, installed: [])
        #expect(notices == [.declaredConflicts(["mysql"])])
        #expect(!PackageSafety.installNeedsConfirmation(meta, platform: .armGoldenGate, installed: []))
    }

    @Test func conflictWithAnotherPackageInTheInstallAction() {
        let meta = PackageSafety.Metadata(name: "mariadb", fullName: "mariadb", tap: "homebrew/core", kind: .formula,
                                          conflictsWith: ["mysql"])
        #expect(PackageSafety.installNeedsConfirmation(meta, platform: .armGoldenGate, installed: [],
                                                       alsoInstalling: ["mysql"]))
    }

    @Test func linuxOnlyFormulaIsUnsupportedHere() throws {
        let f = try #require(Fixture.info("hcxtools-linux-info").formulae.first)
        let meta = PackageSafety.metadata(from: f)
        #expect(meta.requiresLinux)
        let notices = PackageSafety.notices(meta, platform: .armGoldenGate, installed: [])
        #expect(notices.contains(.linuxOnly))
        #expect(PackageSafety.installNeedsConfirmation(meta, platform: .intelSonoma, installed: []))
    }

    @Test func caskMacOSMinimumAndRosetta() {
        let tooNew = PackageSafety.Metadata(name: "geekbench", fullName: "geekbench", tap: "homebrew/cask", kind: .cask,
                                            macosMinimum: "15")
        let sonoma = BottlePlatform(arch: .arm64, macOSVersion: "14", cellar: "/opt/homebrew/Cellar")
        let notices = PackageSafety.notices(tooNew, platform: sonoma, installed: [])
        #expect(notices.contains(.unsupportedMacOS(required: "15", current: "14", tooOld: true)))

        let wine = PackageSafety.Metadata(name: "wine-stable", fullName: "wine-stable", tap: "homebrew/cask", kind: .cask,
                                          requiredArch: ["x86_64"], caveatsRosetta: true)
        let arm = PackageSafety.notices(wine, platform: .armGoldenGate, installed: [])
        #expect(arm.contains(.needsRosetta))
        #expect(!PackageSafety.installNeedsConfirmation(wine, platform: .armGoldenGate, installed: []))
        let intel = PackageSafety.notices(wine, platform: .intelSonoma, installed: [])
        #expect(!intel.contains(.needsRosetta))
    }

    @Test func postInstallNoticeWhenDefined() {
        let meta = PackageSafety.Metadata(name: "openssl@3", fullName: "openssl@3", tap: "homebrew/core", kind: .formula,
                                          hasPostInstall: true)
        #expect(PackageSafety.notices(meta, platform: .armGoldenGate, installed: []) == [.postInstall])
        #expect(!PackageSafety.installNeedsConfirmation(meta, platform: .armGoldenGate, installed: []))
    }

    @Test func catalogAndClassifierCarryTheNewFields() throws {
        let json = #"""
        {"formulae":[{"name":"mariadb","full_name":"mariadb","tap":"homebrew/core","versions":{"stable":"1"},
          "conflicts_with":["mysql"],"post_install_defined":true,"caveats":"See my.cnf",
          "installed":[{"version":"1"}],"bottle":{"stable":{"files":{"arm64_golden_gate":{"cellar":":any"}}}}}],
         "casks":[{"token":"alfred","full_token":"alfred","tap":"homebrew/cask","version":"6","installed":"6",
          "conflicts_with":{"cask":["alfred@prerelease"]},"depends_on":{"macos":{">=":["12"]}},
          "caveats_rosetta":true}]}
        """#
        let info = try JSONDecoder().decode(BrewInfoJSON.self, from: Data(json.utf8))
        let builder = CatalogBuilder(platform: .armGoldenGate, intelbrewMode: false)
        let mariadb = builder.entry(info.formulae[0])
        #expect(mariadb.conflictsWith == ["mysql"])
        #expect(mariadb.hasPostInstall)
        #expect(mariadb.caveats == "See my.cnf")
        let alfred = builder.entry(info.casks[0])
        #expect(alfred.conflictsWith == ["alfred@prerelease"])
        #expect(alfred.macosMinimum == "12")
        #expect(alfred.caveatsRosetta)

        let classified = StatusClassifier(platform: .armGoldenGate, intelbrewMode: false).classify(info: info)
        #expect(classified["mariadb"]?.conflictsWith == ["mysql"])
        #expect(classified["mariadb"]?.hasPostInstall == true)
        #expect(classified["alfred"]?.conflictsWith == ["alfred@prerelease"])
        #expect(classified["alfred"]?.caveatsRosetta == true)
    }
}
