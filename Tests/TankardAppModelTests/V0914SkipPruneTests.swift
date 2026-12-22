import Foundation
import Testing
@testable import TankardCore
@testable import TankardAppModel

// "Skip this version" is pruned only on a complete, fresh read (all installed
// packages read now, --greedy asked and answered when the setting is on).
// A decoration (setting off, failed --greedy read, cache load) or a tap-trust
// change used to erase the skips of casks it couldn't see as outdated, and
// Pin / Unpin joined a running read that held the pre-pin state.

/// Fails `brew outdated --greedy` while `fail` is set, or answers it with
/// no casks (a complete answer that lists nothing) while `empty` is set.
final class V0914GreedyRunner: CommandRunning, @unchecked Sendable {
    var inner: CommandRunning
    private let lock = NSLock()
    private var _fail = false
    private var _empty = false
    private var _exitsNonZero = false
    private var _failsWithOtherVersion = false
    init(_ inner: CommandRunning) { self.inner = inner }
    var fail: Bool {
        get { lock.withLock { _fail } }
        set { lock.withLock { _fail = newValue } }
    }
    /// Answers with its real list, every cask offered at another version, and a failing exit status.
    var failsWithOtherVersion: Bool {
        get { lock.withLock { _failsWithOtherVersion } }
        set { lock.withLock { _failsWithOtherVersion = newValue } }
    }
    /// Answers with valid, empty JSON but a failing exit status.
    var exitsNonZero: Bool {
        get { lock.withLock { _exitsNonZero } }
        set { lock.withLock { _exitsNonZero = newValue } }
    }
    var empty: Bool {
        get { lock.withLock { _empty } }
        set { lock.withLock { _empty = newValue } }
    }

    private var _greedyReads = 0
    /// tank-prune-09: how many `brew outdated --greedy` reads have been
    /// ANSWERED (the result returned to the caller), so a test can await the
    /// follow-up read itself instead of a state that may precede it.
    var greedyReads: Int { lock.withLock { _greedyReads } }

    func run(_ executable: String, _ arguments: [String], environment: [String: String]) async throws -> ProcessResult {
        let r = try await answer(executable, arguments, environment: environment)
        if arguments == BrewClient.greedyOutdatedArguments { lock.withLock { _greedyReads += 1 } }
        return r
    }

    private func answer(_ executable: String, _ arguments: [String], environment: [String: String]) async throws -> ProcessResult {
        if fail, arguments == BrewClient.greedyOutdatedArguments {
            return ProcessResult(exitCode: 1, stdout: Data(), stderr: Data("Error: simulated greedy failure\n".utf8))
        }
        if failsWithOtherVersion, arguments == BrewClient.greedyOutdatedArguments {
            let r = try await inner.run(executable, arguments, environment: environment)
            var root = (try? JSONSerialization.jsonObject(with: r.stdout) as? [String: Any]) ?? [:]
            var casks = root["casks"] as? [[String: Any]] ?? []
            for i in casks.indices { casks[i]["current_version"] = "9.9.9" }
            root["casks"] = casks
            let data = (try? JSONSerialization.data(withJSONObject: root)) ?? r.stdout
            return ProcessResult(exitCode: 1, stdout: data, stderr: Data("Error: partial\n".utf8))
        }
        if exitsNonZero, arguments == BrewClient.greedyOutdatedArguments {
            return ProcessResult(exitCode: 1, stdout: Data(#"{"formulae":[],"casks":[]}"#.utf8), stderr: Data("Error: partial\n".utf8))
        }
        if empty, arguments == BrewClient.greedyOutdatedArguments {
            return ProcessResult(exitCode: 0, stdout: Data(#"{"formulae":[],"casks":[]}"#.utf8), stderr: Data())
        }
        return try await inner.run(executable, arguments, environment: environment)
    }
}

@MainActor
struct V0914SkipPruneTests {
    /// The arm64 demo with "Include self-updating apps" on. With `greedyOnly`
    /// the app bundle's version is dropped from brew's answer, so tailscale-app
    /// is an upgrade only `brew outdated --greedy` lists (with it, Tankard
    /// also recovers it from the bundle version, with no --greedy answer).
    func rig(greedyOn: Bool = true, greedyOnly: Bool = true) async throws -> (AppStore, V0914GreedyRunner, V094StatusRunner) {
        let settings = testSettings()
        settings.appManagementExplained = true
        InsightSettings(defaults: settings.defaults).includeSelfUpdatingApps = greedyOn
        var deps = Demo.dependencies(.arm64, pace: 0)
        var greedy: V0914GreedyRunner?
        let reads = try v094WrapStatus(&deps) { client in
            let g = V0914GreedyRunner(client.runner)
            greedy = g
            client.runner = g
        }
        if greedyOnly {
            reads.transform = { data in
                guard var root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      var casks = root["casks"] as? [[String: Any]] else { return data }
                for i in casks.indices where casks[i]["token"] as? String == "tailscale-app" {
                    casks[i].removeValue(forKey: "bundle_short_version")
                    casks[i].removeValue(forKey: "bundle_version")
                }
                root["casks"] = casks
                return (try? JSONSerialization.data(withJSONObject: root)) ?? data
            }
        }
        let store = AppStore(deps: deps, settings: settings)
        await store.start()
        return (store, try #require(greedy), reads)
    }

    func skipTailscale(_ store: AppStore) throws -> Package {
        let ts = try #require(store.packages.first { $0.name == "tailscale-app" })
        try #require(ts.upgradeAvailable && ts.selfUpdatingUpgrade == true)
        store.setVersionSkipped(ts, true)
        try #require(store.upgradeRules.skippedVersions[ts.id] == ts.currentVersion)
        return ts
    }

    /// Upgrade All and Auto-update both leave the skipped cask out.
    func expectLeftOut(_ ts: Package, _ store: AppStore) {
        #expect(!store.upgradable.contains { $0.id == ts.id }, "not an Upgrade All target")
        let plan = AutoUpdateSafeMode.plan(store.packages, classifier: store.deps.classifier, running: [], dontQuitApps: false,
                                           rules: store.upgradeRules.snapshot)
        #expect(!plan.run.contains { $0.id == ts.id }, "not in the Auto-update run")
        #expect(plan.skipped.first { $0.package.id == ts.id }?.reason == .versionSkipped(ts.currentVersion ?? ""))
    }

    // (a) The setting off, then on again.
    @Test func settingOffThenOnKeepsTheSkip() async throws {
        let (store, greedy, _) = try await rig()
        let ts = try skipTailscale(store)
        let skips = store.upgradeRules.skippedVersions
        store.insights.settings.includeSelfUpdatingApps = false
        #expect(store.upgradeRules.skippedVersions == skips, "off: the skip stays")
        let before = greedy.greedyReads
        store.insights.settings.includeSelfUpdatingApps = true
        // tank-prune-09: the follow-up greedy read itself, answered.
        #expect(await waitUntil { greedy.greedyReads > before }, "the greedy read after turning the setting on was answered")
        #expect(await waitUntil { store.packages.first { $0.id == ts.id }?.upgradeAvailable == true && !store.isRefreshing })
        #expect(store.upgradeRules.skippedVersions == skips, "on again: the skip stays")
        expectLeftOut(ts, store)
    }

    // (a2) A complete read with the setting off (the cask is left to its app).
    @Test func aReadWithTheSettingOffKeepsTheSkip() async throws {
        let (store, greedy, _) = try await rig()
        let ts = try skipTailscale(store)
        let skips = store.upgradeRules.skippedVersions
        store.insights.settings.includeSelfUpdatingApps = false
        await store.refresh(manual: false)
        #expect(store.upgradeRules.skippedVersions == skips)
        let before = greedy.greedyReads
        store.insights.settings.includeSelfUpdatingApps = true
        #expect(await waitUntil { greedy.greedyReads > before }, "the greedy read after turning the setting on was answered")
        #expect(await waitUntil { store.packages.first { $0.id == ts.id }?.upgradeAvailable == true && !store.isRefreshing })
        expectLeftOut(ts, store)
    }

    // (b) A failed `brew outdated --greedy`.
    @Test func failedGreedyReadKeepsTheSkip() async throws {
        let (store, greedy, _) = try await rig()
        let ts = try skipTailscale(store)
        let skips = store.upgradeRules.skippedVersions
        greedy.fail = true
        await store.refresh(manual: false)
        #expect(store.report?.warnings.contains { $0.hasPrefix("Self-updating apps not checked") } == true, "the greedy read failed")
        #expect(store.upgradeRules.skippedVersions == skips)
        greedy.fail = false
        await store.refresh(manual: false)
        #expect(store.packages.first { $0.id == ts.id }?.upgradeAvailable == true)
        #expect(store.upgradeRules.skippedVersions == skips)
        expectLeftOut(ts, store)
    }

    // (c) Tap trust lost: brew can't read the tap's package (an unreadable row).
    @Test func tapTrustLossKeepsTheSkip() async throws {
        let trust = V094TrustFreshReadTests.Trust()
        let tap = V094TrustFreshReadTests.tap
        var deps = Demo.dependencies(.arm64, pace: 0)
        let reads = try v094WrapStatus(&deps) { client in
            client.unreadableScan = { info in
                info.formulae.contains { $0.name == "mull" } ? []
                    : [UnreadableKegs.row(kind: .formula, name: "mull", tap: tap, versions: ["1.0"], requested: true, poured: true, time: nil)]
            }
        }
        reads.transform = { Self.info($0, trusted: trust.on) }
        let demo = deps.streamRunner
        deps.streamRunner = FakeStreamRunner(log: CallLog()) { args, out in
            if args.first == "trust" || args.first == "untrust", args.last == tap { trust.on = args.first == "trust" }
            return try await demo.stream("/opt/homebrew/bin/brew", args, environment: [:], output: out)
        }
        let store = AppStore(deps: deps, settings: testSettings())
        await store.start()
        store.openTaps()
        #expect(await waitUntil { store.taps.phase == .ready })

        func setTrust(_ trusted: Bool) async throws {
            let row = try #require(store.taps.taps.first { $0.name == tap })
            try #require((row.trusted ?? false) != trusted)
            let done = store.refreshesCompleted
            store.taps.requestTrust(row)
            store.confirmTrustTap()
            #expect(await waitUntil { store.refreshesCompleted > done && !store.isRefreshing })
        }
        try await setTrust(true)
        let mull = try #require(store.packages.first { $0.name == "mull" })
        try #require(mull.unreadable == nil && mull.upgradeAvailable)
        store.setVersionSkipped(mull, true)
        let skips = store.upgradeRules.skippedVersions
        try #require(skips[mull.id] == mull.currentVersion)

        try await setTrust(false)
        try #require(store.packages.first { $0.name == "mull" }?.unreadable != nil, "untrusted: can't be read")
        #expect(store.upgradeRules.skippedVersions == skips, "trust lost: the skip stays")
        try await setTrust(true)
        #expect(store.upgradeRules.skippedVersions == skips)
        let back = try #require(store.packages.first { $0.name == "mull" })
        #expect(back.versionSkipped == true)
        #expect(!store.upgradable.contains { $0.id == mull.id })
        reads.releaseAll()
    }

    /// Homebrew can still list an untrusted tap's cask from the installed
    /// cask file: the row stays readable, reports the installed version as
    /// current, and is not outdated. The skip must survive that read, and
    /// come back with the offer when the tap is trusted again.
    @Test func tapTrustLossKeepsACaskSkipListedFromItsInstalledSnapshot() async throws {
        let trust = V094TrustFreshReadTests.Trust()
        trust.on = true
        let tap = "steipete/tap"
        var deps = Demo.dependencies(.arm64, pace: 0)
        let reads = try v094WrapStatus(&deps)
        reads.transform = { Self.caskInfo($0, trusted: trust.on) }
        let demo = deps.streamRunner
        deps.streamRunner = FakeStreamRunner(log: CallLog()) { args, out in
            if args.first == "trust" || args.first == "untrust", args.last == tap { trust.on = args.first == "trust" }
            return try await demo.stream("/opt/homebrew/bin/brew", args, environment: [:], output: out)
        }
        let store = AppStore(deps: deps, settings: testSettings())
        await store.start()
        store.openTaps()
        #expect(await waitUntil { store.taps.phase == .ready })

        func setTrust(_ trusted: Bool) async throws {
            let row = try #require(store.taps.taps.first { $0.name == tap })
            try #require((row.trusted ?? false) != trusted)
            let done = store.refreshesCompleted
            store.taps.requestTrust(row)
            store.confirmTrustTap()
            #expect(await waitUntil { store.refreshesCompleted > done && !store.isRefreshing })
        }

        let offered = try #require(store.packages.first { $0.name == "codexbar" })
        try #require(offered.unreadable == nil && offered.upgradeAvailable)
        store.setVersionSkipped(offered, true)
        let skips = store.upgradeRules.skippedVersions
        try #require(skips[offered.id] == offered.currentVersion)

        try await setTrust(false)
        let snapshot = try #require(store.packages.first { $0.name == "codexbar" })
        #expect(snapshot.unreadable == nil, "brew listed the installed cask file")
        #expect(snapshot.upgradeAvailable == false)
        #expect(snapshot.currentVersion == snapshot.installedVersion)
        #expect(store.upgradeRules.skippedVersions == skips, "trust lost: the skip stays")

        store.setVersionSkipped(snapshot, false)
        #expect(store.upgradeRules.skippedVersions[offered.id] == nil, "Don't Skip still clears")
        store.upgradeRules.skippedVersions = skips

        try await setTrust(true)
        #expect(store.upgradeRules.skippedVersions == skips)
        let back = try #require(store.packages.first { $0.name == "codexbar" })
        #expect(back.versionSkipped == true)
        #expect(!store.upgradable.contains { $0.id == offered.id })
        reads.releaseAll()
    }

    /// brew's answer with a third-party cask outdated while the tap is
    /// trusted, or listed from the installed snapshot (current == installed,
    /// not outdated) when the tap is untrusted.
    nonisolated static func caskInfo(_ base: Data, trusted: Bool) -> Data {
        guard var root = try? JSONSerialization.jsonObject(with: base) as? [String: Any],
              var casks = root["casks"] as? [[String: Any]], var sample = casks.first else { return base }
        sample["token"] = "codexbar"
        sample["full_token"] = "codexbar"
        sample["name"] = ["CodexBar"]
        sample["tap"] = "steipete/tap"
        sample["installed"] = "1.0"
        sample["auto_updates"] = false
        sample["outdated"] = trusted
        sample["version"] = trusted ? "2.0" : "1.0"
        casks.append(sample)
        root["casks"] = casks
        return (try? JSONSerialization.data(withJSONObject: root)) ?? base
    }

    /// brew's answer with mull readable (trusted) and outdated, or left out.
    nonisolated static func info(_ base: Data, trusted: Bool) -> Data {
        guard trusted, var root = try? JSONSerialization.jsonObject(with: base) as? [String: Any],
              var formulae = root["formulae"] as? [[String: Any]], var mull = formulae.first else { return base }
        mull["name"] = "mull"
        mull["full_name"] = "\(V094TrustFreshReadTests.tap)/mull"
        mull["tap"] = V094TrustFreshReadTests.tap
        mull["outdated"] = true
        formulae.append(mull)
        root["formulae"] = formulae
        return (try? JSONSerialization.data(withJSONObject: root)) ?? base
    }

    // A skip for another version than the one on offer clears on a complete
    // read, and only then (the write itself, which redecorates, leaves it).
    @Test func aNewerOfferedVersionClearsTheSkipOnACompleteRead() async throws {
        let (store, _, _) = try await rig()
        let ts = try skipTailscale(store)
        // A different version than the skipped one is now on offer.
        store.upgradeRules.skippedVersions[ts.id] = "0.0.1-older"
        #expect(store.upgradeRules.skippedVersions[ts.id] == "0.0.1-older", "a decoration doesn't prune")
        await store.refresh(manual: false)
        #expect(store.upgradeRules.skippedVersions[ts.id] == nil, "a complete read clears a skip for another version")
        #expect(store.packages.first { $0.id == ts.id }?.versionSkipped != true)
    }

    // GUARD: upgraded by hand (a complete read no longer lists it): cleared.
    @Test func aPackageUpgradedByHandClearsItsSkip() async throws {
        let store = AppStore(deps: Demo.dependencies(.intelbrew, pace: 0), settings: testSettings())
        await store.start()
        let p = try #require(store.upgradable.first)
        store.setVersionSkipped(p, true)
        try #require(store.upgradeRules.skippedVersions[p.id] != nil, "the skip was stored")
        await store.startUpgrade([p])
        let session = try #require(store.upgrade)
        #expect(await waitUntil { session.isFinished })
        #expect(await waitUntil { !store.isRefreshing && store.upgradeRules.skippedVersions.isEmpty })
    }

    // GUARD (tank-prune-11): the same, for a CASK, at the store level (the
    // test above uses a formula, and the cask path was covered only by the
    // pure prune unit test).
    @Test func aCaskUpgradedByHandClearsItsSkip() async throws {
        let settings = testSettings()
        settings.appManagementExplained = true
        let store = AppStore(deps: Demo.dependencies(.arm64, pace: 0), settings: settings)
        await store.start()
        let cask = try #require(store.packages.first { $0.kind == .cask && $0.upgradeAvailable && $0.name != "tankard" },
                                "an outdated cask in the demo")
        store.setVersionSkipped(cask, true)
        try #require(store.upgradeRules.skippedVersions[cask.id] != nil, "the skip was stored")
        // Upgraded "by hand": the run goes through the queue as the sheet's does.
        await store.startSession(.upgrade, packages: [cask])
        let session = try #require(store.upgrade)
        #expect(await waitUntil { session.isFinished })
        #expect(await waitUntil { !store.isRefreshing && store.upgradeRules.skippedVersions[cask.id] == nil },
                "a complete read that no longer lists the cask clears its skip")
    }

    // GUARD: a complete --greedy answer that lists nothing, for a cask the app
    // bundle proves outdated: Tankard recovers it, so its skip must stay.
    @Test func aRecoveredCaskKeepsItsSkipOnACompleteRead() async throws {
        let (store, greedy, _) = try await rig(greedyOnly: false)
        let ts = try skipTailscale(store)
        let skips = store.upgradeRules.skippedVersions
        greedy.empty = true
        await store.refresh(manual: false)
        #expect(store.packages.first { $0.id == ts.id }?.upgradeAvailable == true, "recovered from the bundle version")
        #expect(store.upgradeRules.skippedVersions == skips)
        expectLeftOut(ts, store)
    }

    // A read that began before a change (a stale one) prunes nothing: its
    // answer may omit what the change has since brought back.
    @Test func aStaleReadDoesNotPrune() async throws {
        let (store, _, reads) = try await rig()
        defer { reads.releaseAll() }
        let ts = try skipTailscale(store)
        let skips = store.upgradeRules.skippedVersions
        // The held read's answer has no tailscale-app at all.
        reads.transform = { data in
            guard var root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  var casks = root["casks"] as? [[String: Any]] else { return data }
            casks.removeAll { $0["token"] as? String == "tailscale-app" }
            root["casks"] = casks
            return (try? JSONSerialization.data(withJSONObject: root)) ?? data
        }
        let hold = reads.arm()
        let reading = Task { await store.refresh(manual: false) }
        try #require(await waitUntil { hold.sampled.isOpen })
        reads.transform = nil
        store.markStatusStale()   // a change after the read began
        hold.gate.release()
        await reading.value
        #expect(store.upgradeRules.skippedVersions == skips, "the stale read kept the skip")
        #expect(await store.refreshAfterChange())
        #expect(store.upgradeRules.skippedVersions == skips)
        expectLeftOut(ts, store)
    }

    // `brew outdated --greedy` printed valid JSON but exited non-zero: its
    // list is used as before, but it is no proof the cask is no longer outdated.
    @Test func greedyReadThatExitsNonZeroKeepsTheSkip() async throws {
        let (store, greedy, _) = try await rig()
        let ts = try skipTailscale(store)
        let skips = store.upgradeRules.skippedVersions
        greedy.exitsNonZero = true
        await store.refresh(manual: false)
        #expect(store.upgradeRules.skippedVersions == skips)
        greedy.exitsNonZero = false
        await store.refresh(manual: false)
        #expect(store.upgradeRules.skippedVersions == skips)
        expectLeftOut(ts, store)
    }

    // The failing `--greedy` answer lists the cask at another version: not a
    // newer offer to trust, so the skip stays.
    @Test func failingGreedyReadOfferingAnotherVersionKeepsTheSkip() async throws {
        let (store, greedy, _) = try await rig()
        let ts = try skipTailscale(store)
        let skips = store.upgradeRules.skippedVersions
        greedy.failsWithOtherVersion = true
        await store.refresh(manual: false)
        #expect(store.packages.first { $0.id == ts.id }?.currentVersion == "9.9.9", "its list is still used")
        #expect(store.upgradeRules.skippedVersions == skips)
        greedy.failsWithOtherVersion = false
        await store.refresh(manual: false)
        #expect(store.upgradeRules.skippedVersions == skips)
        expectLeftOut(ts, store)
    }

    // Pin during a read that omits the skipped cask: the pin itself makes
    // that read stale, so it prunes nothing (no hand-made invalidation).
    @Test func aPinDuringAReadThatOmitsTheCaskKeepsTheSkip() async throws {
        let (store, _, reads) = try await rig()
        defer { reads.releaseAll() }
        let ts = try skipTailscale(store)
        let skips = store.upgradeRules.skippedVersions
        let formula = try #require(store.packages.first { $0.kind == .formula && !$0.pinned })
        reads.transform = { data in
            guard var root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  var casks = root["casks"] as? [[String: Any]] else { return data }
            casks.removeAll { $0["token"] as? String == "tailscale-app" }
            root["casks"] = casks
            return (try? JSONSerialization.data(withJSONObject: root)) ?? data
        }
        let hold = reads.arm()
        let reading = Task { await store.refresh(manual: false) }
        try #require(await waitUntil { hold.sampled.isOpen })
        reads.transform = nil
        store.setPinned(formula, true)
        try #require(await waitUntil(timeout: .seconds(10)) { store.quickAction == nil && store.refreshWaiters >= 1 })
        hold.gate.release()
        await reading.value
        #expect(await waitUntil(timeout: .seconds(10)) { !store.isRefreshing && !store.statusStale })
        #expect(store.upgradeRules.skippedVersions == skips)
        expectLeftOut(ts, store)
    }

    // `--greedy` answered `{}` with exit 0 although the plain read lists an
    // outdated cask: --greedy is a superset of it, so the answer is cut short
    // and proves nothing.
    @Test func greedyListShorterThanThePlainReadKeepsTheSkip() async throws {
        let (store, greedy, reads) = try await rig()
        let ts = try skipTailscale(store)
        let skips = store.upgradeRules.skippedVersions
        // The plain read now offers tailscale-app (outdated) at another version.
        reads.transform = { data in
            guard var root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  var casks = root["casks"] as? [[String: Any]] else { return data }
            for i in casks.indices where casks[i]["token"] as? String == "tailscale-app" {
                casks[i]["outdated"] = true
                casks[i]["version"] = "9.9.9"
            }
            root["casks"] = casks
            return (try? JSONSerialization.data(withJSONObject: root)) ?? data
        }
        greedy.empty = true   // exit 0, no casks
        await store.refresh(manual: false)
        #expect(store.packages.first { $0.id == ts.id }?.currentVersion == "9.9.9", "the plain read's offer is on screen")
        #expect(store.upgradeRules.skippedVersions == skips, "the short --greedy list proves nothing")
    }

    /// A held status read that omits the skipped cask, then a trust change:
    /// the read finishes after the command, so it must count as stale.
    func trustChangeDuringAReadKeepsTheSkip(_ change: (AppStore, TapInfo) -> Void) async throws {
        let (store, _, reads) = try await rig()
        defer { reads.releaseAll() }
        let ts = try skipTailscale(store)
        let skips = store.upgradeRules.skippedVersions
        store.openTaps()
        try #require(await waitUntil { store.taps.phase == .ready })
        let tap = try #require(store.taps.taps.first { $0.name == V094TrustFreshReadTests.tap })
        reads.transform = { data in
            guard var root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  var casks = root["casks"] as? [[String: Any]] else { return data }
            casks.removeAll { $0["token"] as? String == "tailscale-app" }
            root["casks"] = casks
            return (try? JSONSerialization.data(withJSONObject: root)) ?? data
        }
        let hold = reads.arm()
        let reading = Task { await store.refresh(manual: false) }
        try #require(await waitUntil { hold.sampled.isOpen })
        reads.transform = nil
        change(store, tap)
        // The change ran and its re-read waits on the old read.
        try #require(await waitUntil(timeout: .seconds(10)) { store.refreshWaiters >= 1 })
        hold.gate.release()
        await reading.value
        #expect(await waitUntil(timeout: .seconds(10)) { !store.isRefreshing && !store.statusStale })
        #expect(store.upgradeRules.skippedVersions == skips, "the read begun before the trust change pruned nothing")
        expectLeftOut(ts, store)
    }

    @Test func confirmedTrustChangeDuringAReadKeepsTheSkip() async throws {
        try await trustChangeDuringAReadKeepsTheSkip { store, tap in
            store.taps.requestTrust(tap)
            store.confirmTrustTap()
        }
    }

    @Test func trustTapDuringAReadKeepsTheSkip() async throws {
        try await trustChangeDuringAReadKeepsTheSkip { store, tap in store.trustTap(named: tap.name) }
    }

    // The installed-package scan couldn't see everything (a folder that
    // wouldn't list): a package missing from the read isn't known to be gone.
    @Test func incompleteScanKeepsTheSkipOfAPackageMissingFromTheRead() async throws {
        let flags = ScanFlags()
        var deps = Demo.dependencies(.arm64, pace: 0)
        let reads = try v094WrapStatus(&deps) { client in
            client.unreadableScan = { _ in
                if flags.scanFails { InventoryHealth.markIncomplete() }
                return []
            }
        }
        reads.transform = { data in
            guard flags.omit, var root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  var casks = root["casks"] as? [[String: Any]] else { return data }
            casks.removeAll { $0["token"] as? String == "tailscale-app" }
            root["casks"] = casks
            return (try? JSONSerialization.data(withJSONObject: root)) ?? data
        }
        let settings = testSettings()
        InsightSettings(defaults: settings.defaults).includeSelfUpdatingApps = true
        let store = AppStore(deps: deps, settings: settings)
        await store.start()
        let ts = try skipTailscale(store)
        let skips = store.upgradeRules.skippedVersions
        flags.omit = true
        flags.scanFails = true
        await store.refresh(manual: false)
        #expect(store.packages.first { $0.id == ts.id } == nil, "missing from the read")
        #expect(store.upgradeRules.skippedVersions == skips, "the scan failed: not known to be gone")
        // The same read with a scan that saw everything: it is gone.
        flags.scanFails = false
        await store.refresh(manual: false)
        #expect(store.upgradeRules.skippedVersions.isEmpty, "a complete scan clears it")
    }

    final class ScanFlags: @unchecked Sendable {
        private let lock = NSLock()
        private var _omit = false, _scanFails = false
        var omit: Bool { get { lock.withLock { _omit } } set { lock.withLock { _omit = newValue } } }
        var scanFails: Bool { get { lock.withLock { _scanFails } } set { lock.withLock { _scanFails = newValue } } }
    }

    // (e) Pin during a status read in flight: the final report has the pin.
    @Test func pinDuringAReadEndsInAReadAfterThePin() async throws {
        var deps = Demo.dependencies(.intelbrew, pace: 0)
        let reads = try v094WrapStatus(&deps)
        let store = AppStore(deps: deps, settings: testSettings())
        await store.start()
        defer { reads.releaseAll() }
        let xz = try #require(store.packages.first { $0.name == "xz" })
        try #require(!xz.pinned)
        let hold = reads.arm()
        let reading = Task { await store.refresh(manual: false) }
        try #require(await waitUntil { hold.sampled.isOpen }, "the read has its (unpinned) answer")
        let done = store.refreshesCompleted
        store.setPinned(xz, true)
        try #require(await waitUntil(timeout: .seconds(10)) { store.quickAction == nil && store.refreshWaiters >= 1 })
        hold.gate.release()
        await reading.value
        #expect(await waitUntil(timeout: .seconds(10)) { store.refreshesCompleted >= done + 2 && !store.isRefreshing },
                "a second read began after the pin")
        #expect(store.packages.first { $0.name == "xz" }?.pinned == true, "the final report has xz pinned")
    }
}
