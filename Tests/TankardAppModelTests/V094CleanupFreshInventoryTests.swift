import Foundation
import Testing
@testable import TankardCore
@testable import TankardAppModel

// 0.9.4 (QA hold, R6): Clean Up must not delete a version its preview
// never showed, and its keep list must read the brew.env the command runs
// with. Against fake Homebrew.

/// When brew's folders last changed, as the fake probe reports it.
final class V094FreshChanged: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: Date?
    var value: Date? {
        get { lock.withLock { _value } }
        set { lock.withLock { _value = newValue } }
    }
}

/// Whether the status reads show the second (older) version of the formula.
final class V094FreshFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var _on = false
    var on: Bool {
        get { lock.withLock { _on } }
        set { lock.withLock { _on = newValue } }
    }
}

// MARK: MUST-1: an upgrade outside Tankard after the preview

// The preview's keep list is worked out from the list on screen. An upgrade
// that finished outside Tankard after it (Terminal, with
// HOMEBREW_NO_INSTALL_CLEANUP=1) left a previous version on disk that the
// list doesn't have: Clean Up compared the list with itself, found no
// change, and ran `brew cleanup` with no keep list.
@MainActor
struct V094CleanupFreshInventoryTests {
    nonisolated static let formula = "xz"

    /// "Keep the previous version" on, and one installed version of `xz`
    /// until `second.on` (then every read shows an older one too).
    func rig() async throws -> (AppStore, V094FreshChanged, V094FreshFlag, CallLog) {
        var deps = Demo.dependencies(.intelbrew, pace: 0, pinned: ["ruby"])
        let log = CallLog()
        deps.streamRunner = FakeStreamRunner(log: log) { _, _ in 0 }
        deps.brewEnvFiles = { _ in [] }
        let changed = V094FreshChanged(), second = V094FreshFlag()
        deps.homebrewChangedAt = { _ in changed.value }
        let reads = try v094WrapStatus(&deps)
        reads.transform = { data in
            second.on ? V094R5InheritedKeepListTests.addOldVersion(of: Self.formula, to: data) : data
        }
        let store = AppStore(deps: deps, settings: testSettings())
        await store.start()
        store.restorePoints.settings.keepPreviousVersion = true
        try #require(store.packages.first { $0.name == Self.formula }?.installedVersions.count == 1)
        return (store, changed, second, log)
    }

    /// The preview on screen, finished.
    func preview(_ store: AppStore) async throws -> CleanupStore {
        store.openCleanup()
        let c = try #require(store.cleanup)
        #expect(await waitUntil { c.phase == .ready })
        return c
    }

    /// brew upgraded `xz` after the preview and left the previous version:
    /// Clean Up starts nothing, reads again, and the preview made from the
    /// new list keeps that version; the next Clean Up runs with it.
    @Test func anUpgradeAfterThePreviewIsReadBeforeCleanUpRuns() async throws {
        let (store, changed, second, _) = try await rig()
        let old = try await preview(store)
        #expect(old.kept.isEmpty)
        #expect(old.extraEnvironment[CleanupKeep.key] == nil)
        // The upgrade outside Tankard finishes now.
        second.on = true
        changed.value = Date.distantFuture
        let readsBefore = store.refreshesStarted
        await store.startCleanup()
        #expect(store.upgrade == nil, "no brew cleanup with the keep list of the old list")
        #expect(store.showCleanupSheet, "the sheet stays for the preview made again")
        // The read it started saw the change.
        changed.value = nil
        #expect(await waitUntil { store.refreshesStarted > readsBefore && !store.isRefreshing && !store.cleanupWaitsForRead })
        try #require(store.packages.first { $0.name == Self.formula }?.installedVersions.count == 2)
        let fresh = try #require(store.cleanup)
        #expect(fresh !== old, "the preview was worked out again from the new list")
        #expect(await waitUntil { fresh.phase == .ready })
        #expect(fresh.kept == [Self.formula], "and shows the version the upgrade left as kept")
        await store.startCleanup()
        let s = try #require(store.upgrade)
        #expect(s.action == .cleanup)
        let keep = s.items.first?.command.environment[CleanupKeep.key] ?? ""
        #expect(keep.split(separator: ",").map(String.init).contains(Self.formula))
    }

    /// The same with no preview (a direct start): it waits for the read too.
    @Test func aDirectStartAfterAnOutsideUpgradeWaitsForTheRead() async throws {
        let (store, changed, second, _) = try await rig()
        second.on = true
        changed.value = Date.distantFuture
        let readsBefore = store.refreshesStarted
        try #require(store.cleanup == nil)
        await store.startCleanup()
        #expect(store.upgrade == nil)
        changed.value = nil
        #expect(await waitUntil { store.refreshesStarted > readsBefore && !store.isRefreshing && !store.cleanupWaitsForRead })
        await store.startCleanup()
        let s = try #require(store.upgrade)
        let keep = s.items.first?.command.environment[CleanupKeep.key] ?? ""
        #expect(keep.split(separator: ",").map(String.init).contains(Self.formula))
    }

    /// While the read after the change fails, Clean Up keeps waiting.
    @Test func aFailedReadAfterTheChangeKeepsCleanUpWaiting() async throws {
        var deps = Demo.dependencies(.intelbrew, pace: 0, pinned: ["ruby"])
        let log = CallLog()
        deps.streamRunner = FakeStreamRunner(log: log) { _, _ in 0 }
        deps.brewEnvFiles = { _ in [] }
        let changed = V094FreshChanged()
        deps.homebrewChangedAt = { _ in changed.value }
        let reads = try v094WrapStatus(&deps)
        let store = AppStore(deps: deps, settings: testSettings())
        await store.start()
        store.restorePoints.settings.keepPreviousVersion = true
        _ = try await preview(store)
        changed.value = Date.distantFuture
        reads.fail = true
        let readsBefore = store.refreshesCompleted
        await store.startCleanup()
        #expect(store.upgrade == nil)
        #expect(await waitUntil { store.refreshesCompleted > readsBefore && !store.isRefreshing })
        await store.startCleanup()
        #expect(store.upgrade == nil, "the list is still the one before the change")
    }

    // Controls (pass before and after).

    /// Nothing changed since the read: Clean Up runs with the preview's
    /// keep list, without another read.
    @Test func withNoChangeCleanUpRunsThePreview() async throws {
        let (store, changed, second, _) = try await rig()
        second.on = true
        await store.refresh(manual: false)
        try #require(store.packages.first { $0.name == Self.formula }?.installedVersions.count == 2)
        // brew's folders last changed before the list on screen was read.
        changed.value = try #require(store.lastUpdated).addingTimeInterval(-60)
        let c = try await preview(store)
        #expect(c.kept == [Self.formula])
        let readsBefore = store.refreshesStarted
        await store.startCleanup()
        let s = try #require(store.upgrade)
        #expect(s.action == .cleanup)
        #expect(s.items.first?.command.environment[CleanupKeep.key] == c.extraEnvironment[CleanupKeep.key])
        #expect(c.extraEnvironment[CleanupKeep.key]?.split(separator: ",").map(String.init).contains(Self.formula) == true)
        #expect(store.refreshesStarted == readsBefore)
        #expect(!store.statusStale)
    }

    /// No probe (tests, demo): as before.
    @Test func withNoProbeCleanUpRuns() async throws {
        var deps = Demo.dependencies(.intelbrew, pace: 0, pinned: ["ruby"])
        deps.streamRunner = FakeStreamRunner(log: CallLog()) { _, _ in 0 }
        deps.homebrewChangedAt = nil
        let store = AppStore(deps: deps, settings: testSettings())
        await store.start()
        _ = try await preview(store)
        await store.startCleanup()
        #expect(store.upgrade?.action == .cleanup)
    }
}

// MARK: MUST-2: the keep list reads the brew.env brew will read

// The live brew.env lookup read the shell profiles from disk again and
// followed their XDG_CONFIG_HOME, while every command runs with the
// settings the client read at launch (or the last Refresh). A profile
// edited in between pointed the lookup at another brew.env than brew's: a
// HOMEBREW_NO_CLEANUP_FORMULAE there turned Tankard's keep list off, and
// brew, reading the old file, got no keep list at all.
@MainActor
struct V094CleanupKeepReadsBrewsEnvTests {
    /// A home whose profile on disk now names config home `b`; the client
    /// read it when it named `a`. `keepIn` gets a brew.env with a keep list.
    func rig(keepIn: String) throws -> (BrewClient, AppStore.Dependencies, home: URL) {
        let home = try tempDir()
        let fm = FileManager.default
        for name in ["a", "b"] {
            try fm.createDirectory(at: home.appendingPathComponent("\(name)/homebrew"), withIntermediateDirectories: true)
        }
        try fm.createDirectory(at: home.appendingPathComponent("prefix"), withIntermediateDirectories: true)
        let a = home.appendingPathComponent("a").path, b = home.appendingPathComponent("b").path
        try Data("HOMEBREW_NO_CLEANUP_FORMULAE=tankard-r6-other\n".utf8)
            .write(to: home.appendingPathComponent("\(keepIn)/homebrew/brew.env"))
        try Data("export XDG_CONFIG_HOME=\"\(b)\"\n".utf8).write(to: home.appendingPathComponent(".zprofile"))
        var deps = Demo.dependencies(.intelbrew, pace: 0, pinned: ["ruby"])
        deps.streamRunner = FakeStreamRunner(log: CallLog()) { _, _ in 0 }
        deps.brewEnvFiles = AppStore.Dependencies.live(environment: [:]).brewEnvFiles
        let reads = try v094WrapStatus(&deps) { c in
            // No brew.env of this Mac's prefix is read.
            c.installation.prefix = home.appendingPathComponent("prefix").path
            // What the client read at launch: the profile named `a` then.
            c.sources = EnvironmentSources(process: ["HOME": home.path, "SHELL": "/bin/zsh"],
                                           shellProfiles: [("~/.zprofile", ["XDG_CONFIG_HOME": a])])
        }
        reads.transform = { data in V094R5InheritedKeepListTests.addOldVersion(of: "xz", to: data) }
        return (try deps.makeClient(), deps, home)
    }

    /// The lookup's user brew.env is the one in the config home brew gets.
    @Test func theLookupReadsTheConfigHomeTheCommandGets() throws {
        let (client, deps, home) = try rig(keepIn: "b")
        defer { try? FileManager.default.removeItem(at: home) }
        let detection = IntelbrewDetector.detect(coreOrigin: nil, sources: client.sources)
        #expect(client.environment(for: detection, readOnly: false)["XDG_CONFIG_HOME"] == home.appendingPathComponent("a").path)
        let found = EnvironmentSources.brewEnvSetting(CleanupKeep.key, files: deps.brewEnvFiles(client))
        #expect(found == nil, "brew runs with config home a; b's brew.env is not its")
    }

    /// Clean Up's command carries Tankard's keep list: the brew.env that
    /// sets its own is not the one brew reads.
    @Test func cleanUpKeepsItsListWhenAnotherConfigHomesBrewEnvSetsOne() async throws {
        let (_, deps, home) = try rig(keepIn: "b")
        defer { try? FileManager.default.removeItem(at: home) }
        let store = AppStore(deps: deps, settings: testSettings())
        await store.start()
        store.restorePoints.settings.keepPreviousVersion = true
        try #require(store.packages.first { $0.name == "xz" }?.installedVersions.count == 2)
        store.openCleanup()
        let c = try #require(store.cleanup)
        #expect(await waitUntil { c.phase == .ready })
        #expect(c.kept == ["xz"])
        await store.startCleanup()
        let s = try #require(store.upgrade)
        #expect(s.action == .cleanup)
        #expect(s.items.first?.command.environment["XDG_CONFIG_HOME"] == home.appendingPathComponent("a").path)
        let keep = s.items.first?.command.environment[CleanupKeep.key] ?? ""
        #expect(keep.split(separator: ",").map(String.init).contains("xz"),
                "brew reads a's brew.env, which keeps nothing: Tankard's list must be on the command")
    }

    /// The other direction: a keep list in the brew.env brew does read
    /// decides (the file is read from disk now, at the config home the
    /// command gets), and Tankard says so instead of showing its own list.
    @Test func aKeepListInBrewsOwnBrewEnvStillDecides() async throws {
        let (client, deps, home) = try rig(keepIn: "a")
        defer { try? FileManager.default.removeItem(at: home) }
        let found = EnvironmentSources.brewEnvSetting(CleanupKeep.key, files: deps.brewEnvFiles(client))
        #expect(found?.value == "tankard-r6-other")
        let store = AppStore(deps: deps, settings: testSettings())
        await store.start()
        store.restorePoints.settings.keepPreviousVersion = true
        store.openCleanup()
        let c = try #require(store.cleanup)
        #expect(await waitUntil { c.phase == .ready })
        #expect(c.brewEnvDecides)
        await store.startCleanup()
        let s = try #require(store.upgrade)
        #expect(s.items.first?.command.environment[CleanupKeep.key] == nil)
    }
}

// MARK: R6 round 2: an upgrade that lands while a read is under way

// The report's time was stamped when the whole read ended, after
// `brew info --installed` had already captured the inventory. An upgrade
// outside Tankard that finished in between left the old list on screen with
// a time newer than the upgrade, so "brew changed since the read" said no
// and Clean Up ran with a keep list that lacked the upgraded formula.
@MainActor
struct V094CleanupUpgradeDuringReadTests {
    nonisolated static let formula = V094CleanupFreshInventoryTests.formula

    @Test func anUpgradeAfterBrewInfoAnsweredStillWaitsForTheNextRead() async throws {
        var deps = Demo.dependencies(.intelbrew, pace: 0, pinned: ["ruby"])
        deps.streamRunner = FakeStreamRunner(log: CallLog()) { _, _ in 0 }
        deps.brewEnvFiles = { _ in [] }
        let changed = V094FreshChanged(), second = V094FreshFlag()
        deps.homebrewChangedAt = { _ in changed.value }
        let reads = try v094WrapStatus(&deps)
        defer { reads.releaseAll() }
        reads.transform = { data in
            second.on ? V094R5InheritedKeepListTests.addOldVersion(of: Self.formula, to: data) : data
        }
        let store = AppStore(deps: deps, settings: testSettings())
        await store.start()
        store.restorePoints.settings.keepPreviousVersion = true
        try #require(store.packages.first { $0.name == Self.formula }?.installedVersions.count == 1)
        store.openCleanup()
        let old = try #require(store.cleanup)
        #expect(await waitUntil { old.phase == .ready })
        #expect(old.kept.isEmpty)

        // A read starts; `brew info --installed` answers with one version.
        let hold = reads.arm()
        let read = Task { await store.refresh(manual: false) }
        #expect(await waitUntil { hold.sampled.isOpen })
        // Then the upgrade outside Tankard finishes (the previous version
        // stays on disk), and only then does the read end.
        try await Task.sleep(for: .milliseconds(5))
        second.on = true
        changed.value = Date()
        try await Task.sleep(for: .milliseconds(5))
        hold.gate.release()
        await read.value
        #expect(await waitUntil { !store.isRefreshing })
        try #require(store.packages.first { $0.name == Self.formula }?.installedVersions.count == 1,
                     "the list on screen is the one brew info gave before the upgrade")

        #expect(store.homebrewChangedSinceRead, "the change came after brew info read the list")
        let readsBefore = store.refreshesStarted
        await store.startCleanup()
        #expect(store.upgrade == nil, "no brew cleanup with a keep list that lacks the upgraded formula")

        // The next read sees the second version and Clean Up keeps it.
        #expect(await waitUntil { store.refreshesStarted > readsBefore && !store.isRefreshing && !store.cleanupWaitsForRead })
        try #require(store.packages.first { $0.name == Self.formula }?.installedVersions.count == 2)
        let fresh = try #require(store.cleanup)
        #expect(await waitUntil { fresh.phase == .ready })
        #expect(fresh.kept == [Self.formula])
        await store.startCleanup()
        let s = try #require(store.upgrade)
        #expect(s.action == .cleanup)
        let keep = s.items.first?.command.environment[CleanupKeep.key] ?? ""
        #expect(keep.split(separator: ",").map(String.init).contains(Self.formula))
    }
}

// MARK: R6 round 2 (review note): the open preview's config home

// A scheduled check or Refresh reads the shell profiles again. When only
// the config home changed (same inventory, same keep values), the open
// preview stayed: its dry run had read another config home's brew.env than
// the Clean Up command then ran with.
@MainActor
struct V094CleanupPreviewConfigHomeTests {
    @Test func aNewConfigHomeMakesThePreviewAgain() async throws {
        var deps = Demo.dependencies(.intelbrew, pace: 0, pinned: ["ruby"])
        deps.streamRunner = FakeStreamRunner(log: CallLog()) { _, _ in 0 }
        deps.brewEnvFiles = { _ in [] }
        let a = "/tmp/tankard-r6r2-config-a", b = "/tmp/tankard-r6r2-config-b"
        _ = try v094WrapStatus(&deps) { c in c.sources.process[EnvFileParser.xdgConfigHomeKey] = a }
        deps.reloadSources = { c in
            var s = c.sources
            s.process[EnvFileParser.xdgConfigHomeKey] = b
            return s
        }
        let store = AppStore(deps: deps, settings: testSettings())
        await store.start()
        store.openCleanup()
        let old = try #require(store.cleanup)
        #expect(await waitUntil { old.phase == .ready })
        try #require(old.env[EnvFileParser.xdgConfigHomeKey] == a)
        await store.refresh(manual: true)
        #expect(await waitUntil { !store.isRefreshing })
        try #require(store.brewSources?.process[EnvFileParser.xdgConfigHomeKey] == b)

        await store.startCleanup()
        #expect(store.upgrade == nil, "the preview's dry run read config home a; brew now runs with b")
        let fresh = try #require(store.cleanup)
        #expect(fresh !== old)
        #expect(fresh.env[EnvFileParser.xdgConfigHomeKey] == b)
        #expect(await waitUntil { fresh.phase == .ready })
        await store.startCleanup()
        let s = try #require(store.upgrade)
        #expect(s.action == .cleanup)
        #expect(s.items.first?.command.environment[EnvFileParser.xdgConfigHomeKey] == b)
    }
}
