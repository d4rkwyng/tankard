import AskpassSupport
import Foundation
import Testing
import TankardCore
@testable import TankardAppModel

/// tank-astra-59b (2): a link in the cache's path that points somewhere else
/// after the preview, with the same path in brew.env.
@MainActor
struct V0917CleanupCacheFolderTests {
    final class Link: @unchecked Sendable {
        private let lock = NSLock()
        private var folder = "/Volumes/A/cache"
        var target: String {
            get { lock.withLock { folder } }
            set { lock.withLock { folder = newValue } }
        }
    }

    private func dependencies(_ link: Link, log: CallLog, onCleanup: @escaping @Sendable () -> Void = {}) -> AppStore.Dependencies {
        var deps = Demo.dependencies(.intelbrew, pace: 0)
        deps.brewEnvFiles = { _ in [("/Users/demo/.homebrew/brew.env", ["HOMEBREW_CACHE": "/Users/demo/cache"])] }
        deps.resolveBrewDirectory = { $0 == "/Users/demo/cache" ? link.target : $0 }
        deps.streamRunner = FakeStreamRunner(log: log) { args, out in
            guard args == ["cleanup"], log.count("cleanup") == 1 else { return 0 }
            onCleanup()
            guard link.target != "/Volumes/A/cache" else { return 0 }
            out(Data(V094CleanupAutoremoveR2Tests.lockedLine.utf8))
            return 1
        }
        deps.lockWait = BrewLockWait(interval: .milliseconds(5), limit: .seconds(3600), maxAttempts: 5, holders: { _ in [] })
        return deps
    }

    @Test(.timeLimit(.minutes(1))) func aLinkChangedWithTheSheetOpenMakesANewPreview() async throws {
        let link = Link(), log = CallLog()
        let store = AppStore(deps: dependencies(link, log: log), settings: testSettings())
        await store.start()
        store.openCleanup()
        let first = try #require(store.cleanup)
        #expect(await waitUntil { first.phase == .ready && !first.measuringCache })
        link.target = "/Volumes/B/cache"
        await store.startCleanup()
        #expect(store.upgrade == nil)
        #expect(log.count("cleanup") == 0)
        let second = try #require(store.cleanup)
        #expect(second !== first)
    }

    @Test(.timeLimit(.minutes(1))) func aLinkChangedDuringTheLockWaitStopsTheRetry() async throws {
        let link = Link(), log = CallLog()
        let store = AppStore(deps: dependencies(link, log: log) { link.target = "/Volumes/B/cache" }, settings: testSettings())
        await store.start()
        await store.startCleanup()
        let session = try #require(store.upgrade)
        #expect(await waitUntil { session.isFinished })
        #expect(log.count("cleanup") == 1)
        #expect(session.failedItems.count == 1)
        let said = session.log.lines.contains { $0.contains("download cache moved to another folder") }
        #expect(said)
    }

    /// GUARD: brew makes a missing cache folder on its first run.
    @Test func aFolderBrewMadeIsNoChange() {
        #expect(AppStore.cleanupCacheFolderChange(from: nil, now: "/a") == nil)
        #expect(AppStore.cleanupCacheFolderChange(from: "/a", now: "/a") == nil)
        #expect(AppStore.cleanupCacheFolderChange(from: "/a", now: "/b") != nil)
        #expect(AppStore.cleanupCacheFolderChange(from: "/a", now: nil) != nil)
    }

    @Test func theFolderIsTheOneBrewUses() {
        let same: (String) -> String? = { $0 }
        #expect(AppStore.cleanupCacheFolder([("brew.env", ["HOMEBREW_CACHE": "/a"])], environment: ["HOMEBREW_CACHE": "/b", "HOME": "/h"], resolve: same) == "/a")
        #expect(AppStore.cleanupCacheFolder([], environment: ["HOMEBREW_CACHE": "/b", "HOME": "/h"], resolve: same) == "/b")
        #expect(AppStore.cleanupCacheFolder([], environment: ["HOME": "/h"], resolve: same) == "/h/Library/Caches/Homebrew")
        #expect(AppStore.cleanupCacheFolder([], environment: ["HOME": "/h"], resolve: { _ in nil }) == nil)
    }
}

/// tank-astra-35: the password dialog outlived a force-quit Tankard.
struct V0917AskpassTankardGoneTests {
    @Test func theDialogEndsWhenItsTankardHasGone() throws {
        let child = try SleepChild()
        #expect(!AskpassGate.tankardGone(child.ticket))
        child.end()
        #expect(AskpassGate.tankardGone(child.ticket))
    }

    @Test func aReusedPidIsAnotherProcess() {
        let t = AskpassTicket.Ticket(pid: 42, start: .init(sec: 1, usec: 2))
        #expect(!AskpassGate.tankardGone(t, start: { _ in .init(sec: 1, usec: 2) }))
        #expect(AskpassGate.tankardGone(t, start: { _ in .init(sec: 9, usec: 0) }))
        // Unknown when the dialog opened: it stays.
        #expect(!AskpassGate.tankardGone(nil, start: { _ in nil }))
    }

    /// The helper can't show a dialog in a test: its watchdog must ask this.
    @Test func theHelpersWatchdogAsks() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let main = try String(contentsOf: root.appendingPathComponent("Sources/tankard-askpass/main.swift"), encoding: .utf8)
        let watchdog = try #require(main.components(separatedBy: "let watchdog = Timer").last?.components(separatedBy: "RunLoop.main.add(watchdog").first)
        #expect(watchdog.contains("AskpassGate.tankardGone(tankardProcess)"))
    }
}
