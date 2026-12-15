import Foundation
import Testing
import TankardCore
@testable import TankardAppModel

// tank-astra-04: an open Upgrade All plan re-validates its rows with
// isManualUpgradeTarget, which ignores "Skip Version". A version skipped
// while the plan sheet is open (or between the plan and Upgrade) stays in
// the plan and gets upgraded, although Upgrade All leaves it out.
@MainActor
struct TankAstra04PlanRevalidateSkipTests {
    @Test func aVersionSkippedWhileThePlanIsOpenLeavesThePlan() async throws {
        let s = AppStore(deps: Demo.dependencies(.intelbrew, pace: 0), settings: testSettings())
        await s.start()
        #expect(s.upgradable.count >= 2, "the demo needs several upgrades")
        s.requestUpgradeAllPlan()
        let before = try #require(s.upgradePlan)
        let victim = try #require(before.rows.first?.package)
        s.setVersionSkipped(victim, true)
        let skippedNow = try #require(s.packages.first { $0.id == victim.id })
        #expect(skippedNow.versionSkipped == true, "the skip took effect on the package")
        s.revalidateUpgradePlan()
        let after = try #require(s.upgradePlan)
        #expect(!after.rows.map(\.package.id).contains(victim.id), "skipped \(victim.name) is still in the open plan")
    }
}
