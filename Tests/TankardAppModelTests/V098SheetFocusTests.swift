import Foundation
import Testing
import TankardCore
@testable import TankardAppModel

// 0.9.8: a sheet a background refresh opened never brings the app forward.

@MainActor
struct V098SheetFocusTests {
    let base = ParallelLoadTests()

    @Test func theInterruptedRunOfferIsABackgroundSheet() async throws {
        let r = try await base.rig(info: BackgroundUpdateStoreTests.before)
        defer { try? FileManager.default.removeItem(at: r.dir) }
        await r.store.start()
        #expect(!r.store.sheetOpenedByBackground)
        let p = try #require(r.store.packages.first)
        r.store.interruptedRun = InterruptedRunOffer(packages: [p], total: 1)
        #expect(r.store.sheetOpenedByBackground)
        r.store.interruptedRun = nil
        #expect(!r.store.sheetOpenedByBackground)
    }

    @Test func policyBringsOnlyUserSheetsForward() {
        #expect(SheetFocusPolicy.bringsToFront(openedByBackground: false))
        #expect(!SheetFocusPolicy.bringsToFront(openedByBackground: true))
    }

    @Test func aUserPlanIsNotABackgroundSheet() async throws {
        let r = try await base.rig(info: BackgroundUpdateStoreTests.before)
        defer { try? FileManager.default.removeItem(at: r.dir) }
        await r.store.start()
        await r.store.insights.waitForIdle()
        await r.store.requestUpgradeAllPlan()
        #expect(r.store.upgradePlan != nil)
        #expect(!r.store.sheetOpenedByBackground)
        #expect(SheetFocusPolicy.bringsToFront(openedByBackground: r.store.sheetOpenedByBackground))
    }
}
