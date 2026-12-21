import Foundation
import Testing
@testable import TankardCore

// Stop Now at safe points: download-only commands stop at once; install,
// upgrade, reinstall and uninstall hold while brew is changing a package.

struct StopNowSafePointsTests {
    @Test func downloadAndUpdateStopAtOnce() {
        #expect(StopPolicy.of(executable: "/opt/homebrew/bin/brew", arguments: ["update"]) == .interruptAtOnce)
        #expect(StopPolicy.of(executable: "/opt/homebrew/bin/brew", arguments: ["fetch", "--formula", "xz"]) == .interruptAtOnce)
        #expect(StopPolicy.of(executable: "/usr/local/bin/brew", arguments: ["fetch", "--cask", "rectangle"]) == .interruptAtOnce)
    }

    @Test func packageChangesHoldUntilASafePoint() {
        #expect(StopPolicy.of(executable: "/opt/homebrew/bin/brew", arguments: ["upgrade", "xz"]) == .safePoints)
        #expect(StopPolicy.of(executable: "/opt/homebrew/bin/brew", arguments: ["install", "--formula", "xz"]) == .safePoints)
        #expect(StopPolicy.of(executable: "/opt/homebrew/bin/brew", arguments: ["reinstall", "xz"]) == .safePoints)
        #expect(StopPolicy.of(executable: "/opt/homebrew/bin/brew", arguments: ["uninstall", "xz"]) == .safePoints)
        #expect(StopPolicy.of(executable: "/opt/homebrew/bin/brew", arguments: ["uninstall", "--cask", "rectangle"]) == .safePoints)
    }

    @Test func pouringAndLinkingAreNotSafePoints() {
        var phase = PhaseDetector()
        phase.see("==> Pouring xz--1.1.arm64_sequoia.bottle.tar.gz")
        #expect(phase.phase == .installing)
        #expect(StopSafety.decide(tree: [], phase: phase.phase, helperPath: nil, formulaBuild: false) == .hold(.installing))

        var linking = PhaseDetector()
        linking.see("==> Linking xz")
        #expect(linking.phase == .installing)
        #expect(StopSafety.decide(tree: [], phase: linking.phase, helperPath: nil, formulaBuild: false) == .hold(.installing))
    }

    @Test func fetchingOutputAloneIsStillNotASafePointInsideAnInstall() {
        var phase = PhaseDetector()
        phase.see("==> Fetching downloads for: xz")
        #expect(phase.phase == .fetching)
        #expect(StopSafety.decide(tree: [], phase: phase.phase, helperPath: nil, formulaBuild: false) == .hold(.unknownPhase),
                "a download inside an install step still holds: brew's stdout can lag")
    }
}
