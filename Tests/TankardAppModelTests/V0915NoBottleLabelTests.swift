import Foundation
import Testing
import TankardCore
@testable import TankardAppModel

/// 0.9.15: `poured_from_bottle: false` means "not poured from a bottle", not
/// "compiled here". A formula that downloads a prebuilt binary (mlx-serve,
/// tart, axe, softnet) has the same receipt as one that built from source
/// (`built_as_bottle: false`, `compiler: clang`, `source.spec: stable`), so
/// Tankard must say "Installed without a bottle" and claim a compile only
/// for a HEAD install, which can never be poured.
@MainActor
struct V0915NoBottleLabelTests {
    func vim() async throws -> Package {
        let r = try await makeClient(FakeInfoRunner(log: CallLog(), info: demoIntelInfo())).status()
        let p = try #require(r.packages.first { $0.name == "vim" })
        try #require(p.status == .source && p.pouredFromBottle == false)
        return p
    }

    @Test func aNonBottleInstallIsNeverCalledBuiltFromSource() async throws {
        let p = try await vim()
        for intelbrew in [true, false] {
            #expect(p.badgeLabel(intelbrewMode: intelbrew) == "Installed without a bottle")
        }
        for hasBottle in [true, false] {
            var q = p
            q.currentHasBottle = hasBottle
            let line = q.sourceDetailText
            #expect(!line.localizedCaseInsensitiveContains("built from source"), "\(line)")
            #expect(line.hasPrefix("Installed without a bottle"), "\(line)")
        }
    }

    @Test func aHeadInstallStillSaysBuiltFromSource() async throws {
        var p = try await vim()
        p.installedVersion = "HEAD-1a2b3c4"
        #expect(p.badgeLabel(intelbrewMode: false) == "Built from source")
        #expect(p.sourceDetailText == "Built from source")
    }
}
