import Foundation
import Testing
import TankardCore
@testable import TankardAppModel

/// After `brew trust`, the status on screen is marked stale before the tap
/// list is read again: a status read already running must not count as newer
/// than the change while brew tap-info is still out.
@MainActor
struct TrustMarksStaleFirstTests {
    final class TapInfoGate: CommandRunning, @unchecked Sendable {
        let inner: CommandRunning
        let reached = Latch(), gate = Latch()
        private let lock = NSLock()
        private var armed = false
        init(_ inner: CommandRunning) { self.inner = inner }
        func arm() { lock.withLock { armed = true } }
        func run(_ executable: String, _ arguments: [String], environment: [String: String]) async throws -> ProcessResult {
            if arguments == TapCommands.infoArguments, lock.withLock({ armed }) {
                reached.release()
                await gate.wait()
            }
            return try await inner.run(executable, arguments, environment: environment)
        }
    }

    func rig() async throws -> (AppStore, TapInfoGate) {
        var deps = Demo.dependencies(.arm64, pace: 0)
        var client = try deps.makeClient()
        let gate = TapInfoGate(client.runner)
        client.runner = gate
        let fixed = client
        deps.makeClient = { fixed }
        let store = AppStore(deps: deps, settings: testSettings())
        await store.start()
        store.openTaps()
        try #require(await waitUntil { store.taps.phase == .ready })
        try #require(await waitUntil { !store.isRefreshing && store.refreshTask == nil && !store.statusStale })
        return (store, gate)
    }

    func expectStaleWhileTapsLoad(_ store: AppStore, _ gate: TapInfoGate, _ change: () -> Void) async throws {
        defer { gate.gate.release() }
        gate.arm()
        change()
        try #require(await waitUntil { gate.reached.isOpen }, "brew tap-info was asked again")
        #expect(store.statusStale, "marked only after the tap list was read")
        gate.gate.release()
        #expect(await waitUntil { !store.statusStale && store.refreshTask == nil }, "the read after the change clears it")
    }

    @Test func trustTapMarksFirst() async throws {
        let (store, gate) = try await rig()
        let tap = try #require(store.taps.taps.first { !$0.official })
        try await expectStaleWhileTapsLoad(store, gate) { store.trustTap(named: tap.name) }
    }

    @Test func theTapsSheetMarksFirst() async throws {
        let (store, gate) = try await rig()
        let tap = try #require(store.taps.taps.first { !$0.official })
        try await expectStaleWhileTapsLoad(store, gate) {
            store.taps.requestTrust(tap)
            store.confirmTrustTap()
        }
    }
}
