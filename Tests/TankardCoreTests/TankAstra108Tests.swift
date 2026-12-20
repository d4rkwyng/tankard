import Foundation
import Testing
@testable import TankardCore

// tank-astra-108: `upgradedNames` treated any `==> Upgrading` body that
// started with a digit as a count heading, so casks and formulae such as
// 1password, 7zip, 3d-coat and 1password-cli were dropped. Only
// `<digits> <word>` (brew's "1 outdated package:", "2 outdated packages:")
// is a count heading.
struct TankAstra108Tests {
    @Test func digitLeadingSingleTokenNamesAreExtracted() {
        let got = BrewRefusal.upgradedNames([
            "==> Upgrading 1password",
            "==> Upgrading 7zip",
            "==> Upgrading 3d-coat",
            "==> Upgrading 1password-cli",
        ])
        #expect(got == ["1password", "7zip", "3d-coat", "1password-cli"])
    }

    @Test func digitLeadingNamesWithVersionArrowsAreExtracted() {
        let got = BrewRefusal.upgradedNames([
            "==> Upgrading 7zip 24.08 -> 24.09",
            "==> Upgrading 1password 8.10.0 -> 8.11.0",
            "==> Upgrading 1password-cli 2.30.0 -> 2.31.0",
            "==> Upgrading 3d-coat 2025.01 -> 2025.02",
        ])
        #expect(got == ["7zip", "1password", "1password-cli", "3d-coat"])
    }

    @Test func countHeadingsAreNotNames() {
        let one = BrewRefusal.upgradedNames([
            "==> Upgrading 1 outdated package:",
            "wget 1.25.0 -> 1.25.1",
        ])
        #expect(one == ["wget"])
        #expect(!one.contains("1"))
        #expect(!one.contains("outdated"))

        let two = BrewRefusal.upgradedNames([
            "==> Upgrading 2 outdated packages:",
            "yq 4.54.2 -> 4.54.3",
            "gh 2.103.3 -> 2.105.0",
        ])
        #expect(two == ["yq", "gh"])
        #expect(!two.contains("2"))

        let dependent = BrewRefusal.upgradedNames([
            "==> Upgrading 1 dependent of upgraded formulae:",
            "awscli 2.39.6 -> 2.41.1",
        ])
        #expect(dependent == ["awscli"])
        #expect(!dependent.contains("1"))
    }

    @Test func countHeadingListingKeepsDigitLeadingNames() {
        let got = BrewRefusal.upgradedNames([
            "==> Upgrading 2 outdated packages:",
            "1password 8.10.0 -> 8.11.0",
            "7zip 24.08 -> 24.09",
            "==> Caveats",
        ])
        #expect(got == ["1password", "7zip"])
    }

    @Test func mixedDigitLeadingNamesAndCountHeadings() {
        let got = BrewRefusal.upgradedNames([
            "==> Upgrading 1password",
            "  8.10.0 -> 8.11.0",
            "==> Pouring 1password--8.11.0.bottle.tar.gz",
            "==> Upgrading 2 outdated packages:",
            "7zip 24.08 -> 24.09",
            "1password-cli 2.30.0 -> 2.31.0",
            "==> Upgrading 3d-coat 2025.01 -> 2025.02",
            "==> Upgraded 1 requested outdated package",
            "1password 8.10.0 -> 8.11.0",
        ])
        #expect(got == ["1password", "7zip", "1password-cli", "3d-coat"])
    }

    @Test func digitLeadingDependencyNameIsExtracted() {
        let got = BrewRefusal.upgradedNames([
            "==> Upgrading wget dependency: 1password-cli (2.30.0 -> 2.31.0)",
        ])
        #expect(got == ["1password-cli"])
    }

    @Test func letterLeadingSingleTokenStillExtracted() {
        let got = BrewRefusal.upgradedNames(["==> Upgrading wget"])
        #expect(got == ["wget"])
    }
}
