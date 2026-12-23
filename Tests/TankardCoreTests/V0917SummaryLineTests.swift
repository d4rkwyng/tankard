import Testing
@testable import TankardCore

/// tank-astra-25: `tankard status` counted a newer cask as "newer" and as a cask.
struct V0917SummaryLineTests {
    @Test func theSegmentsAddUpToInstalled() throws {
        func cask(_ name: String, _ status: PackageStatus) -> Package {
            var p = Package.command(name)
            p.kind = .cask
            p.status = status
            return p
        }
        let newer = cask("a", .newer), plain = cask("b", .cask)
        let line = StatusSummary(packages: [newer, plain]).line
        #expect(line.hasPrefix("2 installed · 0 bottled · 0 unbottled · 1 newer · 1 casks · "))
    }
}
