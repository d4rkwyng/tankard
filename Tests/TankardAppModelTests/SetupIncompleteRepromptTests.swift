import Foundation
import Testing
import TankardCore
@testable import TankardAppModel

// First-time setup is complete only after the welcome sheet is closed
// (Done, Adopt Apps, or Relaunch). A cached relaunch inside the status
// cache's hour reads no brew status, so homebrewState stays .checking.
// Setup that never finished must still come back on that normal launch.

@MainActor
struct SetupIncompleteRepromptTests {
    struct Rig {
        var store: AppStore
        var cache: StatusCache
        var dir: URL
        var settings: AppSettings
        var info: FakeInfoRunner
    }

    func rig(settings: AppSettings, now: Date, cache: StatusCache? = nil, dir: URL? = nil,
             failInfo: Bool = false, brewMissing: Bool = false) throws -> Rig {
        let dir = try dir ?? tempDir()
        let log = CallLog()
        let info = FakeInfoRunner(log: log, info: demoIntelInfo())
        info.failInfo = failInfo
        let cache = cache ?? StatusCache(url: dir.appendingPathComponent("status.json"))
        let client = makeClient(info)
        let deps = AppStore.Dependencies(
            makeClient: {
                if brewMissing { throw BrewClientError.brewNotFound(searched: ["/nope"]) }
                return client
            },
            streamRunner: FakeStreamRunner(log: log) { _, _ in 0 },
            cache: cache, logURL: nil, ttl: 3600, now: { now })
        return Rig(store: AppStore(deps: deps, settings: settings), cache: cache, dir: dir,
                   settings: settings, info: info)
    }

    /// First launch reads brew, writes the cache, and shows the welcome.
    /// Quitting without Done leaves setup unfinished.
    @Test func interruptedSetupIsShownAgainOnACachedRelaunch() async throws {
        let now = Date()
        let settings = testSettings()
        let first = try rig(settings: settings, now: now)
        defer { try? FileManager.default.removeItem(at: first.dir) }

        await first.store.start()
        first.store.showOnboardingIfFirstLaunch(allowed: true)
        #expect(first.store.toolSheet == .welcome)
        #expect(!settings.onboardingDone)
        #expect(first.cache.load() != nil)

        // Same settings and cache, still inside the TTL: a normal relaunch.
        let next = try rig(settings: settings, now: now, cache: first.cache, dir: first.dir)
        await next.store.start()
        #expect(next.store.reportFromCache)
        #expect(next.store.homebrewState == .checking)
        next.store.showOnboardingIfFirstLaunch(allowed: true)
        #expect(next.store.toolSheet == .welcome)
        #expect(!settings.onboardingDone)
    }

    /// A first launch whose brew read failed never finished setup. The next
    /// normal launch, once brew answers, still offers the welcome.
    @Test func failedFirstLaunchSetupIsShownOnTheNextNormalLaunch() async throws {
        let now = Date()
        let settings = testSettings()
        let first = try rig(settings: settings, now: now, failInfo: true)
        defer { try? FileManager.default.removeItem(at: first.dir) }

        await first.store.start()
        first.store.showOnboardingIfFirstLaunch(allowed: true)
        #expect(first.store.toolSheet == nil)
        #expect(!settings.onboardingDone)

        let next = try rig(settings: settings, now: now, cache: first.cache, dir: first.dir)
        await next.store.start()
        next.store.showOnboardingIfFirstLaunch(allowed: true)
        #expect(next.store.homebrewState == .ready)
        #expect(next.store.toolSheet == .welcome)
        #expect(!settings.onboardingDone)
    }

    /// No Homebrew on the first launch: the welcome screen, not the sheet.
    /// After brew appears, a later normal launch still offers first-time setup.
    @Test func setupAfterHomebrewAppearsIsShownOnTheNextNormalLaunch() async throws {
        let now = Date()
        let settings = testSettings()
        let first = try rig(settings: settings, now: now, brewMissing: true)
        defer { try? FileManager.default.removeItem(at: first.dir) }

        await first.store.start()
        first.store.showOnboardingIfFirstLaunch(allowed: true)
        #expect(first.store.homebrewState.needsWelcome)
        #expect(first.store.toolSheet == nil)
        #expect(!settings.onboardingDone)

        let next = try rig(settings: settings, now: now, cache: first.cache, dir: first.dir)
        await next.store.start()
        next.store.showOnboardingIfFirstLaunch(allowed: true)
        #expect(next.store.toolSheet == .welcome)
    }

    /// Done finished setup. A cached relaunch must not bring the sheet back.
    @Test func completedSetupIsNotShownAgainOnACachedRelaunch() async throws {
        let now = Date()
        let settings = testSettings()
        let first = try rig(settings: settings, now: now)
        defer { try? FileManager.default.removeItem(at: first.dir) }

        await first.store.start()
        first.store.showOnboardingIfFirstLaunch(allowed: true)
        #expect(first.store.toolSheet == .welcome)
        first.store.finishOnboarding()
        #expect(settings.onboardingDone)

        let next = try rig(settings: settings, now: now, cache: first.cache, dir: first.dir)
        await next.store.start()
        #expect(next.store.reportFromCache)
        next.store.showOnboardingIfFirstLaunch(allowed: true)
        #expect(next.store.toolSheet == nil)
        #expect(settings.onboardingDone)
    }

    /// Homebrew missing at launch, then Check Again after it appears: the
    /// same real session still offers unfinished setup, without a relaunch.
    @Test func checkAgainAfterHomebrewAppearsOffersUnfinishedSetup() async throws {
        let now = Date()
        let settings = testSettings()
        let missing = MissingBrew()
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let log = CallLog()
        let info = FakeInfoRunner(log: log, info: demoIntelInfo())
        let cache = StatusCache(url: dir.appendingPathComponent("status.json"))
        let client = makeClient(info)
        let deps = AppStore.Dependencies(
            makeClient: {
                if missing.value { throw BrewClientError.brewNotFound(searched: ["/nope"]) }
                return client
            },
            streamRunner: FakeStreamRunner(log: log) { _, _ in 0 },
            cache: cache, logURL: nil, ttl: 3600, now: { now })
        let store = AppStore(deps: deps, settings: settings)
        await store.start()
        store.showOnboardingIfFirstLaunch(allowed: true)
        #expect(store.homebrewState.needsWelcome)
        #expect(store.toolSheet == nil)

        missing.found()
        await store.checkAgain()
        #expect(store.homebrewState == .ready)
        #expect(store.toolSheet == .welcome)
        #expect(!settings.onboardingDone)
    }

    /// Demo, script, e2e and snapshot runs still skip the sheet, even when
    /// a cached relaunch would otherwise offer unfinished setup.
    @Test func unfinishedSetupStaysHiddenWhenTheLaunchIsNotReal() async throws {
        let now = Date()
        let settings = testSettings()
        let first = try rig(settings: settings, now: now)
        defer { try? FileManager.default.removeItem(at: first.dir) }

        await first.store.start()
        first.store.showOnboardingIfFirstLaunch(allowed: true)
        #expect(first.store.toolSheet == .welcome)

        let next = try rig(settings: settings, now: now, cache: first.cache, dir: first.dir)
        await next.store.start()
        #expect(next.store.reportFromCache)
        next.store.showOnboardingIfFirstLaunch(allowed: false)
        #expect(next.store.toolSheet == nil)
        #expect(!settings.onboardingDone)
    }
}

/// Homebrew absent until the test says it is installed.
private final class MissingBrew: @unchecked Sendable {
    private let lock = NSLock()
    private var missing = true
    var value: Bool { lock.withLock { missing } }
    func found() { lock.withLock { missing = false } }
}
