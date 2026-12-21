import Foundation
import Testing
import TankardCore
@testable import TankardAppModel

// Restore confirmation is pinned to the restore point that opened it.
// Switching the list, cancelling, or reopening must not retarget the
// confirmation or apply a stale plan.

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

@MainActor
struct RestoreConfirmationPinTests {
    func store() async throws -> (AppStore, RestorePoint, RestorePoint, CallLog) {
        let log = CallLog()
        var deps = Demo.dependencies(.intelbrew, pace: 0)
        deps.streamRunner = FakeStreamRunner(log: log) { _, _ in 0 }
        let store = AppStore(deps: deps, settings: testSettings())
        await store.start()
        Demo.seedRestorePoints(store, now: t0)
        try #require(store.restorePoints.points.count >= 2)
        return (store, store.restorePoints.points[0], store.restorePoints.points[1], log)
    }

    func plan(of store: AppStore, for point: RestorePoint, pinAfter: Bool = false) -> RestorePlan {
        var plan = RestorePlan.make(store.restoreDiff(point), installed: store.packages, pinAfter: pinAfter,
                                    keepPrevious: store.restorePoints.settings.keepPreviousVersion)
        plan.source = RestorePlan.Source(point: point, pinAfter: pinAfter,
                                         keepPrevious: store.restorePoints.settings.keepPreviousVersion)
        return plan
    }

    @Test func requestingARestorePinsTheConfirmationToThatPoint() async throws {
        let (store, a, b, _) = try await store()
        store.restorePoints.selection = b.id
        store.requestRestore(a, pinAfter: false)
        let pending = try #require(store.restorePoints.pendingPlan)
        #expect(pending.source?.point.id == a.id)
        #expect(store.restorePoints.pendingPointID == a.id)
        #expect(store.restorePoints.selection == a.id)
        #expect(pending.steps == plan(of: store, for: a).steps)
        #expect(pending.steps != plan(of: store, for: b).steps)
    }

    @Test func switchingRestorePointsBeforeConfirmationDoesNotOpenAPlan() async throws {
        let (store, a, b, _) = try await store()
        store.restorePoints.selection = a.id
        #expect(store.restorePoints.pendingPlan == nil)
        store.restorePoints.selection = b.id
        #expect(store.restorePoints.selected?.id == b.id)
        #expect(store.restorePoints.pendingPlan == nil)
        store.requestRestore(b, pinAfter: true)
        #expect(store.restorePoints.pendingPlan?.source?.point.id == b.id)
        #expect(store.restorePoints.pendingPlan?.source?.pinAfter == true)
    }

    @Test func switchingSelectionDuringConfirmationKeepsTheInitiatingPoint() async throws {
        let (store, a, b, _) = try await store()
        store.restorePoints.selection = a.id
        store.requestRestore(a, pinAfter: false)
        let opened = try #require(store.restorePoints.pendingPlan)
        store.restorePoints.selection = b.id
        let still = try #require(store.restorePoints.pendingPlan)
        #expect(still.source?.point.id == a.id)
        #expect(still.steps == opened.steps)
        #expect(store.restorePoints.selection == a.id)
        #expect(store.restorePoints.selected?.id == a.id)
    }

    @Test func confirmingAfterASelectionSwitchRestoresTheInitiatingPoint() async throws {
        let (store, a, b, log) = try await store()
        store.restorePoints.selection = a.id
        store.requestRestore(a, pinAfter: false)
        let opened = try #require(store.restorePoints.pendingPlan)
        store.restorePoints.selection = b.id
        store.confirmRestore()
        #expect(store.restorePoints.pendingPlan == nil)
        let session = try #require(store.upgrade)
        #expect(session.action == .restore)
        #expect(await waitUntil { session.isFinished })
        let ran = log.calls.filter { ["install", "uninstall", "link", "pin"].contains($0.first) }
        #expect(ran == opened.steps.map(\.arguments))
        #expect(opened.source?.point.id == a.id)
        #expect(!ran.isEmpty)
        let bPlan = plan(of: store, for: b)
        if bPlan.steps.map(\.arguments) != opened.steps.map(\.arguments) {
            #expect(ran != bPlan.steps.map(\.arguments))
        }
    }

    @Test func cancelClearsThePinnedConfirmation() async throws {
        let (store, a, _, _) = try await store()
        store.requestRestore(a, pinAfter: false)
        #expect(store.restorePoints.pendingPlan != nil)
        store.cancelRestore()
        #expect(store.restorePoints.pendingPlan == nil)
        #expect(store.restorePoints.pendingPointID == nil)
        #expect(store.upgrade == nil)
    }

    @Test func cancelThenSelectingAnotherPointOpensANewPinnedConfirmation() async throws {
        let (store, a, b, log) = try await store()
        store.requestRestore(a, pinAfter: false)
        store.cancelRestore()
        store.restorePoints.selection = b.id
        store.requestRestore(b, pinAfter: false)
        let pending = try #require(store.restorePoints.pendingPlan)
        #expect(pending.source?.point.id == b.id)
        #expect(store.restorePoints.selection == b.id)
        store.confirmRestore()
        if pending.steps.isEmpty {
            #expect(store.upgrade == nil)
        } else {
            let session = try #require(store.upgrade)
            #expect(await waitUntil { session.isFinished })
            let ran = log.calls.filter { ["install", "uninstall", "link", "pin"].contains($0.first) }
            #expect(ran == pending.steps.map(\.arguments))
        }
    }

    @Test func reopeningConfirmationForTheSamePointUsesAFreshPlan() async throws {
        let (store, a, _, _) = try await store()
        store.requestRestore(a, pinAfter: false)
        store.cancelRestore()
        store.requestRestore(a, pinAfter: true)
        let pending = try #require(store.restorePoints.pendingPlan)
        #expect(pending.source?.point.id == a.id)
        #expect(pending.source?.pinAfter == true)
        #expect(pending.steps == plan(of: store, for: a, pinAfter: true).steps)
    }

    @Test func requestingAnotherPointReplacesThePinnedConfirmation() async throws {
        let (store, a, b, _) = try await store()
        store.requestRestore(a, pinAfter: false)
        #expect(store.restorePoints.pendingPlan?.source?.point.id == a.id)
        store.requestRestore(b, pinAfter: true)
        let pending = try #require(store.restorePoints.pendingPlan)
        #expect(pending.source?.point.id == b.id)
        #expect(pending.source?.pinAfter == true)
        #expect(store.restorePoints.selection == b.id)
        #expect(pending.steps == plan(of: store, for: b, pinAfter: true).steps)
    }

    @Test func confirmingAStaleShownPlanDoesNothing() async throws {
        let (store, a, b, _) = try await store()
        store.requestRestore(a, pinAfter: false)
        let stale = try #require(store.restorePoints.pendingPlan)
        store.requestRestore(b, pinAfter: false)
        store.confirmRestore(shown: stale)
        #expect(store.restorePoints.pendingPlan?.source?.point.id == b.id)
        #expect(store.upgrade == nil)
    }

    @Test func requestingAPointThatIsNotSavedDoesNotOpenAConfirmation() async throws {
        let (store, a, _, _) = try await store()
        store.requestRestore(a, pinAfter: false)
        let stranger = RestorePoint.capture(store.packages, at: t0.addingTimeInterval(-99), reason: .manual)
        store.requestRestore(stranger, pinAfter: false)
        #expect(store.restorePoints.pendingPlan?.source?.point.id == a.id)
    }

    @Test func deletingThePinnedPointClosesTheConfirmation() async throws {
        let (store, a, b, _) = try await store()
        store.requestRestore(a, pinAfter: false)
        store.restorePoints.delete(a.id)
        #expect(store.restorePoints.pendingPlan == nil)
        #expect(!store.restorePoints.points.contains { $0.id == a.id })
        store.restorePoints.selection = b.id
        store.requestRestore(b, pinAfter: false)
        #expect(store.restorePoints.pendingPlan?.source?.point.id == b.id)
    }

    @Test func deletingAnotherPointLeavesThePinnedConfirmationOpen() async throws {
        let (store, a, b, _) = try await store()
        store.requestRestore(a, pinAfter: false)
        store.restorePoints.delete(b.id)
        #expect(store.restorePoints.pendingPlan?.source?.point.id == a.id)
        #expect(store.restorePoints.selection == a.id)
    }

    @Test func confirmingThePinnedPlanIgnoresTheListSelection() async throws {
        let (store, a, b, _) = try await store()
        store.requestRestore(a, pinAfter: false)
        store.restorePoints.selection = b.id
        #expect(store.restorePoints.planBelongsToPendingPoint(try #require(store.restorePoints.pendingPlan)))
        store.confirmRestore()
        #expect(store.upgrade?.action == .restore)
    }
}
