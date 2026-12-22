import AskpassSupport
import Foundation
import Testing
import TankardCore
@testable import TankardAppModel

// 0.9.8: Stop Now never waits behind the password dialog.
@MainActor
struct V098StopUnderPasswordTests {
    typealias Box = AwaitingPasswordTests.Box

    func rig(_ box: Box) async -> (AppStore, Latch) {
        let latch = Latch()
        var deps = Demo.dependencies(.arm64, pace: 0)
        deps.appManagementGate = false
        deps.askpassHelper = AdminPasswordTests.helper
        deps.streamRunner = FakeStreamRunner(log: CallLog()) { args, _ in
            if args.first == "upgrade" { await latch.wait() }
            return 0
        }
        deps.askpassFocus = AskpassFocus(find: { box.find() }, yield: { _ in }, interval: .milliseconds(20))
        let store = AppStore(deps: deps, settings: testSettings())
        await store.start()
        return (store, latch)
    }

    @Test func stopNowWithTheDialogUpAsksNothing() async throws {
        let box = Box()
        let (store, latch) = await rig(box)
        let chrome = try #require(store.packages.first { $0.name == "google-chrome" })
        await store.startUpgrade([chrome])
        let s = try #require(store.upgrade)
        await #expect(waitUntil { s.current != nil && box.finds > 1 })
        // Without the dialog the confirmation still asks (unchanged).
        #expect(s.stopNowNeedsConfirmation)
        box.pid = 4242
        await #expect(waitUntil { s.awaitingPassword })
        s.requestStopNow()
        #expect(!s.confirmingStop, "a confirmation would sit under the dialog")
        #expect(s.stopRequested)
        latch.release()
        await #expect(waitUntil { s.isFinished })
    }

    @Test func aConfirmationOpenWhenTheDialogAppearsIsWithdrawn() async throws {
        let box = Box()
        let (store, latch) = await rig(box)
        let chrome = try #require(store.packages.first { $0.name == "google-chrome" })
        await store.startUpgrade([chrome])
        let s = try #require(store.upgrade)
        await #expect(waitUntil { s.current != nil && box.finds > 1 })
        s.requestStopNow()
        #expect(s.confirmingStop)
        #expect(!s.stopRequested)
        box.pid = 4242
        await #expect(waitUntil { s.awaitingPassword })
        #expect(!s.confirmingStop)
        #expect(!s.stopRequested, "withdrawn, not turned into a stop")
        latch.release()
        await #expect(waitUntil { s.isFinished })
    }
}
