import Foundation
import Testing
import TankardCore
@testable import TankardAppModel

// tank-astra-59: the Clean Up preview resolves `brew --cache` once. Its
// staleness check (inventory, keep list, config home, autoremove refusal)
// did not include the cache, so an edit of HOMEBREW_CACHE in brew.env with
// the sheet open cleaned a different cache than the one previewed.

final class V0916BrewEnvBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _files: [(String, [String: String])]
    init(_ files: [(String, [String: String])] = []) { _files = files }
    var files: [(String, [String: String])] {
        get { lock.withLock { _files } }
        set { lock.withLock { _files = newValue } }
    }
}

@MainActor
struct V0916CleanupCacheTests {
    func rig(_ box: V0916BrewEnvBox) async -> (AppStore, CallLog) {
        var deps = Demo.dependencies(.intelbrew, pace: 0)
        let log = CallLog()
        deps.streamRunner = FakeStreamRunner(log: log) { _, _ in 0 }
        deps.brewEnvFiles = { _ in box.files }
        let store = AppStore(deps: deps, settings: testSettings())
        await store.start()
        return (store, log)
    }

    @Test func editingHomebrewCacheWithTheSheetOpenMakesANewPreview() async throws {
        let userFile = "/Users/demo/.homebrew/brew.env"
        let box = V0916BrewEnvBox([(userFile, ["HOMEBREW_CACHE": "/Users/demo/cache-a"])])
        let (store, log) = await rig(box)
        let before = try #require(store.currentCleanupInputs())
        store.openCleanup()
        let first = try #require(store.cleanup)
        #expect(await waitUntil { first.phase == .ready && !first.measuringCache })

        box.files = [(userFile, ["HOMEBREW_CACHE": "/Users/demo/cache-b"])]
        let after = try #require(store.currentCleanupInputs())
        #expect(before.inventory == after.inventory && before.autoremoveRefusal == after.autoremoveRefusal)
        #expect(before != after, "the cache the preview was made for is an input")

        store.startCleanup()
        #expect(store.upgrade == nil, "the click made a new preview, not a Clean Up of another cache")
        #expect(log.count("cleanup") == 0)
        #expect(store.showCleanupSheet)
        let second = try #require(store.cleanup)
        #expect(second !== first)
        #expect(await waitUntil { second.phase == .ready && !second.measuringCache })

        // Unchanged since the new preview: it runs.
        store.startCleanup()
        let session = try #require(store.upgrade)
        #expect(session.action == .cleanup)
        #expect(await waitUntil { session.isFinished })
        #expect(log.count("cleanup") == 1)
    }

    /// Astra's round-1 finding: the age a download must reach is as much a
    /// part of the preview as the folder.
    @Test func editingTheCleanupAgeWithTheSheetOpenMakesANewPreview() async throws {
        let userFile = "/Users/demo/.homebrew/brew.env"
        let box = V0916BrewEnvBox([(userFile, ["HOMEBREW_CLEANUP_MAX_AGE_DAYS": "120"])])
        let (store, log) = await rig(box)
        store.openCleanup()
        let first = try #require(store.cleanup)
        #expect(await waitUntil { first.phase == .ready && !first.measuringCache })
        box.files = [(userFile, ["HOMEBREW_CLEANUP_MAX_AGE_DAYS": "1"])]
        store.startCleanup()
        #expect(store.upgrade == nil && log.count("cleanup") == 0, "a new preview first")
        #expect(try #require(store.cleanup) !== first)
    }

    @Test func anUnrelatedBrewEnvLineDoesNotMakeANewPreview() async throws {
        let userFile = "/Users/demo/.homebrew/brew.env"
        let box = V0916BrewEnvBox([(userFile, ["HOMEBREW_CACHE": "/Users/demo/cache-a"])])
        let (store, _) = await rig(box)
        store.openCleanup()
        let first = try #require(store.cleanup)
        #expect(await waitUntil { first.phase == .ready && !first.measuringCache })
        box.files = [(userFile, ["HOMEBREW_CACHE": "/Users/demo/cache-a", "HOMEBREW_NO_ANALYTICS": "1"])]
        #expect(store.rebuildCleanupIfInventoryChanged() == false)
        #expect(store.cleanup === first)
    }
}
