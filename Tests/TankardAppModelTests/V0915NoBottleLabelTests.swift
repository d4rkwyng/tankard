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

    /// A HEAD install builds from the development source spec, but a HEAD
    /// formula may only copy scripts (nvm, zsh-completions): nothing says it
    /// compiled either.
    @Test func aHeadInstallSaysInstalledFromHeadNotBuilt() async throws {
        var p = try await vim()
        p.installedVersion = "HEAD-1a2b3c4"
        for hasBottle in [true, false] {
            p.currentHasBottle = hasBottle
            for intelbrew in [true, false] {
                #expect(p.badgeLabel(intelbrewMode: intelbrew) == "Installed from HEAD")
            }
            #expect(p.sourceDetailText == "Installed from HEAD")
        }
    }

    @Test func theBottleNoticeBodyDoesNotCallTheInstallASourceBuild() {
        var vim = Package.command("vim")
        vim.id = "formula:homebrew/core/vim"
        vim.status = .source
        vim.installedVersion = "9.2"
        vim.installedVersions = ["9.2"]
        vim.currentVersion = "9.2"
        vim.pouredFromBottle = false
        vim.currentHasBottle = true
        let keys = BottleAvailableNotificationDiff.keys([vim])
        let m = BottleAvailableNotificationDiff.decide(previous: [], current: keys, packages: [vim])
        #expect(m?.body.localizedCaseInsensitiveContains("source") == false, "\(m?.body ?? "nil")")
    }

    @Test func theCommandLineSummaryUsesTheNeutralWord() async throws {
        let r = try await makeClient(FakeInfoRunner(log: CallLog(), info: demoIntelInfo())).status()
        #expect(r.summary.line.contains(" 1 unbottled · "), "\(r.summary.line)")
        #expect(!r.summary.line.contains(" source "), "\(r.summary.line)")
    }
}
