import Foundation
import Testing
import TankardCore
@testable import TankardAppModel

// Derek's report against 0.9.13: Unpin needed two clicks. setPinned ended in
// `refresh(manual: false)`, which JOINS a status read already running; a read
// that began before `brew unpin` landed still said pinned. setPinned now marks
// the status stale and reads again after the change (`refreshAfterChange`),
// which never joins an older read. Fakes only: nothing here runs brew.

/// `brew info --json=v2 --installed` answers from `inner` as it was when the
/// read BEGAN; while armed, the next such read is held at a gate after taking
/// that answer (a read in flight across a pin change).
final class V0914MidReadRunner: CommandRunning, @unchecked Sendable {
    let inner: FakeInfoRunner
    let sampled = Latch()
    let gate = Latch()
    private let lock = NSLock()
    private var armed = false

    init(_ inner: FakeInfoRunner) { self.inner = inner }

    func arm() { lock.withLock { armed = true } }

    func run(_ executable: String, _ arguments: [String], environment: [String: String]) async throws -> ProcessResult {
        let hold = arguments == ["info", "--json=v2", "--installed"] && lock.withLock {
            defer { armed = false }
            return armed
        }
        let r = try await inner.run(executable, arguments, environment: environment)   // the answer as of now
        if hold {
            sampled.release()
            await gate.wait()
        }
        return r
    }
}

@MainActor
struct V0914UnpinOnceTests {
    static let caskToken = "probe-pinnable"

    /// The Intel fixture (it has no casks) plus one installed cask whose `pinned` is set.
    static func info(caskPinned pinned: Bool) throws -> Data {
        var root = try #require(try JSONSerialization.jsonObject(with: demoIntelInfo()) as? [String: Any])
        root["casks"] = [[
            "token": caskToken, "full_token": caskToken, "name": ["Probe Pinnable"], "tap": "homebrew/cask",
            "version": "1.0", "installed": "1.0", "installed_time": 1_800_000_000, "outdated": false,
            "pinned": pinned,
        ] as [String: Any]]
        return try JSONSerialization.data(withJSONObject: root)
    }

    /// A store whose one cask starts as `from`; its `pin`/`unpin` flips what brew reports to `to`.
    func rig(from: Bool) async throws -> (AppStore, CallLog, V0914MidReadRunner, Package) {
        let start = try Self.info(caskPinned: from)
        let end = try Self.info(caskPinned: !from)
        let log = CallLog()
        let infoRunner = FakeInfoRunner(log: log, info: start)
        let mid = V0914MidReadRunner(infoRunner)
        let client = makeClient(mid)
        let runner = FakeStreamRunner(log: log) { args, _ in
            if args.first == "pin" || args.first == "unpin" { infoRunner.info = end }
            return 0
        }
        let store = AppStore(deps: AppStore.Dependencies(makeClient: { client }, streamRunner: runner, cache: nil, logURL: nil),
                             settings: testSettings())
        await store.start()
        let cask = try #require(store.packages.first { $0.kind == .cask && $0.name == Self.caskToken })
        try #require(cask.pinned == from, "the fixture cask starts \(from ? "pinned" : "unpinned")")
        return (store, log, mid, cask)
    }

    /// Runs `setPinned(cask, to)` while an automatic status read (which saw `from`) is in flight.
    func change(_ store: AppStore, _ mid: V0914MidReadRunner, _ cask: Package, to: Bool, command: String, log: CallLog) async throws {
        mid.arm()
        let reading = Task { await store.refresh(manual: false) }
        try #require(await waitUntil { mid.sampled.isOpen }, "the read has its (old) answer")
        store.setPinned(cask, to)
        try #require(await waitUntil(timeout: .seconds(10)) { log.count(command) == 1 && store.quickAction == nil },
                     "brew \(command) ran and the queue is free")
        mid.gate.release()
        await reading.value
        #expect(await waitUntil(timeout: .seconds(10)) { !store.isRefreshing && store.refreshWaiters == 0 })
    }

    @Test func unpinDuringAReadShowsUnpinnedAfterOneUnpin() async throws {
        let (store, log, mid, cask) = try await rig(from: true)
        defer { mid.gate.release() }
        try await change(store, mid, cask, to: false, command: "unpin", log: log)
        #expect(await waitUntil(timeout: .seconds(10)) { store.packages.first { $0.id == cask.id }?.pinned == false },
                "the cask shows unpinned after one click")
        #expect(log.count("unpin") == 1)
        #expect(log.count("pin") == 0)
    }

    @Test func pinDuringAReadShowsPinnedAfterOnePin() async throws {
        let (store, log, mid, cask) = try await rig(from: false)
        defer { mid.gate.release() }
        try await change(store, mid, cask, to: true, command: "pin", log: log)
        #expect(await waitUntil(timeout: .seconds(10)) { store.packages.first { $0.id == cask.id }?.pinned == true },
                "the cask shows pinned after one click")
        #expect(log.count("pin") == 1)
        #expect(log.count("unpin") == 0)
    }
}
