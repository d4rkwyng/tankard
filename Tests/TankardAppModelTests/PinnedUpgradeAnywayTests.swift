import Foundation
import Testing
import TankardCore
@testable import TankardAppModel

// One-shot Upgrade Anyway: unpin a pinned formula or cask, run the normal
// upgrade, pin it again. Upgrade All still leaves pinned packages out.
// Fake runners and demo mode only: nothing here runs brew.

@MainActor
struct PinnedUpgradeAnywayTests {
    func intelStore(pinned: Set<String> = ["sqlite"], failing: Set<String> = [],
                    pace: Double = 0) async -> AppStore {
        let store = AppStore(deps: Demo.dependencies(.intelbrew, pace: pace, pinned: pinned, failing: failing),
                             settings: testSettings())
        await store.start()
        return store
    }

    func armStore(pinned: Set<String> = ["google-chrome"], failing: Set<String> = [],
                  pace: Double = 0) async -> AppStore {
        let store = AppStore(deps: Demo.dependencies(.arm64, pace: pace, pinned: pinned, failing: failing),
                             settings: testSettings())
        await store.start()
        return store
    }

    func package(_ store: AppStore, _ name: String) throws -> Package {
        try #require(store.packages.first { $0.name == name })
    }

    func confirmAnyway(_ store: AppStore, _ p: Package) {
        store.requestPinnedUpgradeAnyway(p)
        #expect(store.pinnedUpgradeConfirmation?.id == p.id)
        store.confirmPinnedUpgradeAnyway()
        #expect(store.pinnedUpgradeConfirmation == nil)
    }

    func waitUpgradePathStarted(_ store: AppStore) async throws {
        #expect(await waitUntil(timeout: .seconds(15)) {
            store.upgrade != nil || store.upgradePlan != nil || store.appManagementPrompt != nil
                || store.error != nil
        }, "Upgrade Anyway started the upgrade path")
    }

    func confirmPlanIfNeeded(_ store: AppStore) async {
        if await waitUntil(timeout: .seconds(8), { store.upgradePlan != nil }) {
            await store.confirmUpgradePlan()
        }
    }

    func continueAppManagementIfNeeded(_ store: AppStore) async {
        if await waitUntil(timeout: .seconds(8), { store.appManagementPrompt != nil }) {
            await store.appManagementDone()
            if store.appManagementPrompt != nil { await store.appManagementContinue() }
        }
    }

    func waitPinnedAgain(_ store: AppStore, _ name: String) async throws {
        try await waitUpgradePathStarted(store)
        await confirmPlanIfNeeded(store)
        await continueAppManagementIfNeeded(store)
        #expect(await waitUntil(timeout: .seconds(25)) {
            (store.upgrade == nil || store.upgrade?.isFinished == true)
                && store.upgradePlan == nil
                && store.packages.first { $0.name == name }?.pinned == true
                && store.quickAction == nil
                && !store.isRefreshing
                && store.pendingPinRestoreID == nil
        }, "\(name) is pinned again after Upgrade Anyway")
    }

    @Test func offeredOnlyForAPinnedUpgradeThisMacCanInstall() async throws {
        let store = await intelStore()
        let sqlite = try package(store, "sqlite")
        #expect(sqlite.pinned && sqlite.upgradeAvailable)
        #expect(PinnedUpgradeAnyway.offered(for: sqlite))
        #expect(PinnedUpgradeAnyway.visible(for: sqlite, store: store))
        var unpinned = sqlite
        unpinned.pinned = false
        #expect(!PinnedUpgradeAnyway.offered(for: unpinned))
        var current = sqlite
        current.upgradeAvailable = false
        #expect(!PinnedUpgradeAnyway.offered(for: current))
        var linux = sqlite
        linux.upgradeNeedsOS = "Linux"
        #expect(linux.upgradeUnsupportedHere)
        #expect(!PinnedUpgradeAnyway.offered(for: linux))
    }

    @Test func contextMenuAndDetailVisibility() async throws {
        let store = await intelStore()
        let sqlite = try package(store, "sqlite")
        let menu = ContextMenus.installed(sqlite, dependents: [], dependencies: [], compileWarning: nil,
                                          busy: false, kegPath: nil)
        let item = try #require(menu.compactMap(\.item).first { $0.id == "upgrade-anyway" })
        #expect(item.title == "Upgrade Anyway…")
        #expect(item.action == .upgradeAnyway)
        #expect(item.isEnabled)
        #expect(PinnedUpgradeAnyway.visible(for: sqlite, store: store))

        let xz = try package(store, "xz")
        #expect(!xz.pinned)
        #expect(!PinnedUpgradeAnyway.visible(for: xz, store: store))
        let xzMenu = ContextMenus.installed(xz, dependents: [], dependencies: [], compileWarning: nil,
                                            busy: false, kegPath: nil)
        #expect(xzMenu.compactMap(\.item).first { $0.id == "upgrade-anyway" } == nil)

        let busy = ContextMenus.installed(sqlite, dependents: [], dependencies: [], compileWarning: nil,
                                          busy: true, kegPath: nil)
        #expect(busy.compactMap(\.item).first { $0.id == "upgrade-anyway" }?.isEnabled == false)

        let blocked = ContextMenus.installed(sqlite, dependents: [], dependencies: [], compileWarning: nil,
                                             busy: false, kegPath: nil, upgradeAnywayAllowed: false)
        #expect(blocked.compactMap(\.item).first { $0.id == "upgrade-anyway" }?.isEnabled == false)
    }

    @Test func upgradeAllStillLeavesPinnedPackagesOut() async throws {
        let store = await intelStore()
        #expect(store.pinnedUpgrades.map(\.name) == ["sqlite"])
        #expect(!store.upgradable.contains { $0.name == "sqlite" })
        let sqlite = try package(store, "sqlite")
        await store.requestUpgrade([sqlite])
        #expect(store.upgrade == nil && store.upgradePlan == nil)
        await store.requestUpgrade()
        #expect(store.upgradePlan != nil || store.upgrade != nil)
        if let plan = store.upgradePlan {
            #expect(!plan.rows.contains { $0.package.name == "sqlite" })
            store.cancelUpgradePlan()
        }
        if let session = store.upgrade {
            #expect(!session.items.contains { $0.package.name == "sqlite" })
        }
    }

    @Test func formulaUpgradeAnywayUnpinsUpgradesAndRepins() async throws {
        let store = await intelStore()
        let sqlite = try package(store, "sqlite")
        let before = sqlite.installedVersion
        confirmAnyway(store, sqlite)
        try await waitPinnedAgain(store, "sqlite")
        let after = try package(store, "sqlite")
        #expect(after.pinned)
        #expect(after.installedVersion != before)
        #expect(!after.upgradeAvailable)
        #expect(store.error == nil)
        let cmds = store.history.entries.map(\.command)
        #expect(cmds.contains { $0.hasPrefix("brew unpin --formula") && $0.hasSuffix("/sqlite") })
        #expect(cmds.contains { $0.contains("brew upgrade") && $0.hasSuffix("/sqlite") })
        #expect(cmds.contains { $0.hasPrefix("brew pin --formula") && $0.hasSuffix("/sqlite") })
        #expect(!store.upgradable.contains { $0.name == "sqlite" })
    }

    @Test func formulaUpgradeFailureStillRepins() async throws {
        let store = await intelStore(failing: ["sqlite"])
        let sqlite = try package(store, "sqlite")
        let before = sqlite.installedVersion
        confirmAnyway(store, sqlite)
        try await waitPinnedAgain(store, "sqlite")
        let after = try package(store, "sqlite")
        #expect(after.pinned)
        #expect(after.installedVersion == before)
        #expect(after.upgradeAvailable)
        #expect(store.upgrade?.failedItems.contains { $0.package.name == "sqlite" } == true)
        #expect(!store.upgradable.contains { $0.name == "sqlite" })
    }

    @Test func formulaStopStillRepins() async throws {
        let store = await intelStore(pace: 0.4)
        let sqlite = try package(store, "sqlite")
        confirmAnyway(store, sqlite)
        try await waitUpgradePathStarted(store)
        #expect(await waitUntil(timeout: .seconds(15)) { store.upgrade?.isFinished == false })
        store.upgrade?.stopNow()
        #expect(await waitUntil(timeout: .seconds(25)) {
            store.upgrade?.isFinished == true
                && store.packages.first { $0.name == "sqlite" }?.pinned == true
                && store.pendingPinRestoreID == nil
        })
        #expect(try package(store, "sqlite").pinned)
    }

    @Test func cancellingTheConfirmationRunsNothing() async throws {
        let store = await intelStore()
        let sqlite = try package(store, "sqlite")
        store.requestPinnedUpgradeAnyway(sqlite)
        #expect(store.pinnedUpgradeConfirmation?.id == sqlite.id)
        store.cancelPinnedUpgradeAnyway()
        #expect(store.pinnedUpgradeConfirmation == nil)
        try await Task.sleep(for: .milliseconds(150))
        #expect(store.upgrade == nil)
        #expect(try package(store, "sqlite").pinned)
        #expect(store.history.entries.contains { $0.command.contains("unpin") } == false)
    }

    @Test func cancellingTheCompilePlanRepins() async throws {
        let store = await intelStore(pinned: ["ruby"])
        let ruby = try package(store, "ruby")
        #expect(ruby.pinned && ruby.upgradeAvailable)
        confirmAnyway(store, ruby)
        #expect(await waitUntil(timeout: .seconds(15)) { store.upgradePlan != nil || store.upgrade != nil })
        if store.upgradePlan != nil {
            store.cancelUpgradePlan()
        } else {
            store.upgrade?.stopNow()
        }
        #expect(await waitUntil(timeout: .seconds(20)) {
            store.packages.first { $0.name == "ruby" }?.pinned == true
                && store.pendingPinRestoreID == nil
                && store.quickAction == nil
        })
        #expect(try package(store, "ruby").pinned)
        #expect(try package(store, "ruby").upgradeAvailable)
    }

    @Test func caskUpgradeAnywayUnpinsUpgradesAndRepins() async throws {
        let store = await armStore()
        store.insights.settings.includeSelfUpdatingApps = true
        await store.refresh(manual: false)
        let chrome = try package(store, "google-chrome")
        try #require(chrome.kind == .cask && chrome.pinned && chrome.upgradeAvailable,
                     "the arm64 demo's google-chrome starts pinned with an upgrade")
        #expect(PinnedUpgradeAnyway.offered(for: chrome))
        let menu = ContextMenus.installed(chrome, dependents: [], dependencies: [], compileWarning: nil,
                                          busy: false, kegPath: nil)
        #expect(menu.compactMap(\.item).first { $0.id == "upgrade-anyway" }?.action == .upgradeAnyway)
        #expect(PinnedUpgradeAnyway.visible(for: chrome, store: store))
        let before = chrome.installedVersion
        confirmAnyway(store, chrome)
        try await waitPinnedAgain(store, "google-chrome")
        let after = try package(store, "google-chrome")
        #expect(after.pinned)
        #expect(after.installedVersion != before)
        let cmds = store.history.entries.map(\.command)
        #expect(cmds.contains { $0.hasPrefix("brew unpin --cask") && $0.hasSuffix("/google-chrome") })
        #expect(cmds.contains { $0.contains("brew upgrade") && $0.contains("google-chrome") })
        #expect(cmds.contains { $0.hasPrefix("brew pin --cask") && $0.hasSuffix("/google-chrome") })
    }

    @Test func caskUpgradeFailureStillRepins() async throws {
        let store = await armStore(failing: ["google-chrome"])
        store.insights.settings.includeSelfUpdatingApps = true
        await store.refresh(manual: false)
        let chrome = try package(store, "google-chrome")
        try #require(chrome.pinned && chrome.upgradeAvailable)
        let before = chrome.installedVersion
        confirmAnyway(store, chrome)
        try await waitPinnedAgain(store, "google-chrome")
        let after = try package(store, "google-chrome")
        #expect(after.pinned)
        #expect(after.installedVersion == before)
    }

    @Test func caskStopStillRepins() async throws {
        let store = await armStore(pace: 0.4)
        store.insights.settings.includeSelfUpdatingApps = true
        await store.refresh(manual: false)
        let chrome = try package(store, "google-chrome")
        try #require(chrome.pinned && chrome.upgradeAvailable)
        confirmAnyway(store, chrome)
        try await waitUpgradePathStarted(store)
        await confirmPlanIfNeeded(store)
        await continueAppManagementIfNeeded(store)
        #expect(await waitUntil(timeout: .seconds(15)) { store.upgrade?.isFinished == false })
        store.upgrade?.stopNow()
        #expect(await waitUntil(timeout: .seconds(25)) {
            store.upgrade?.isFinished == true
                && store.packages.first { $0.name == "google-chrome" }?.pinned == true
                && store.pendingPinRestoreID == nil
        })
        #expect(try package(store, "google-chrome").pinned)
    }

    @Test func unpinFailureDoesNotUpgrade() async throws {
        let log = CallLog()
        let info = FakeInfoRunner(log: log, info: try pinnedSqliteInfo(pinned: true, installed: "3.54.0", outdated: true))
        let runner = FakeStreamRunner(log: log) { args, out in
            if args.first == "unpin" {
                out(Data("Error: No such keg\n".utf8))
                return 1
            }
            return 0
        }
        let store = AppStore(deps: AppStore.Dependencies(makeClient: { makeClient(info) }, streamRunner: runner,
                                                        cache: nil, logURL: nil),
                             settings: testSettings())
        await store.start()
        let sqlite = try package(store, "sqlite")
        try #require(sqlite.pinned && sqlite.upgradeAvailable)
        confirmAnyway(store, sqlite)
        #expect(await waitUntil(timeout: .seconds(10)) { store.error != nil && store.quickAction == nil && !store.isRefreshing })
        #expect(store.error?.title.contains("Unpin") == true)
        #expect(log.count("upgrade") == 0)
        #expect(store.upgrade == nil)
        #expect(try package(store, "sqlite").pinned)
    }

    @Test func repinFailureSurfacesAWarning() async throws {
        let log = CallLog()
        let start = try pinnedSqliteInfo(pinned: true, installed: "3.54.0", outdated: true)
        let unpinned = try pinnedSqliteInfo(pinned: false, installed: "3.54.0", outdated: true)
        let upgraded = try pinnedSqliteInfo(pinned: false, installed: "3.54.1", outdated: false)
        let info = FakeInfoRunner(log: log, info: start)
        let runner = FakeStreamRunner(log: log) { args, out in
            if args.first == "unpin" {
                info.info = unpinned
                return 0
            }
            if args.first == "upgrade" {
                info.info = upgraded
                out(Data("==> Upgrading sqlite\n".utf8))
                return 0
            }
            if args.first == "pin" {
                out(Data("Error: No such keg\n".utf8))
                return 1
            }
            return 0
        }
        let store = AppStore(deps: AppStore.Dependencies(makeClient: { makeClient(info) }, streamRunner: runner,
                                                        cache: nil, logURL: nil),
                             settings: testSettings())
        await store.start()
        let sqlite = try package(store, "sqlite")
        try #require(sqlite.pinned && sqlite.upgradeAvailable)
        confirmAnyway(store, sqlite)
        #expect(await waitUntil(timeout: .seconds(20)) {
            store.upgrade?.isFinished == true && store.error != nil && store.quickAction == nil
        })
        #expect(store.error?.title.contains("sqlite") == true || store.error?.title.contains("Pin") == true)
        #expect(store.upgrade?.sessionNotes.contains { $0.text.contains("Couldn't pin sqlite again") } == true
                || store.error?.title.localizedCaseInsensitiveContains("pin") == true)
        #expect(store.history.entries.contains { $0.command.hasPrefix("brew pin") && $0.outcome == .failed })
    }

    @Test func readOnlyAccountDoesNotOfferUpgradeAnyway() async throws {
        let canned = AccountRunability.classify(
            user: .standard,
            tree: HomebrewTreeAccess(prefix: .notWritable, cellar: .writable, caskroom: .writable, repository: .writable),
            prefix: "/usr/local")
        let log = CallLog()
        let info = FakeInfoRunner(log: log, info: demoIntelInfo())
        var deps = AppStore.Dependencies(makeClient: { makeClient(info) },
                                         streamRunner: FakeStreamRunner(log: log) { _, _ in 0 },
                                         cache: nil, logURL: nil)
        deps.accountRunability = AccountRunabilityProbe(
            userKind: { canned.user },
            pathAccess: { path in
                if path == canned.prefix { return canned.tree.prefix }
                if path.hasSuffix("/Cellar") { return canned.tree.cellar }
                if path.hasSuffix("/Caskroom") { return canned.tree.caskroom }
                if path.hasSuffix("/Homebrew") { return canned.tree.repository }
                return canned.tree.prefix
            },
            fileExists: { _ in false })
        let store = AppStore(deps: deps, settings: testSettings())
        await store.start()
        var sqlite = try package(store, "sqlite")
        sqlite.pinned = true
        sqlite.upgradeAvailable = true
        #expect(store.homebrewMutationsBlocked)
        #expect(!PinnedUpgradeAnyway.visible(for: sqlite, store: store))
        store.requestPinnedUpgradeAnyway(sqlite)
        #expect(store.pinnedUpgradeConfirmation == nil)
    }
}

/// Intel demo `brew info` with sqlite's pin and version set.
func pinnedSqliteInfo(pinned: Bool, installed: String, outdated: Bool) throws -> Data {
    var root = try #require(try JSONSerialization.jsonObject(with: demoIntelInfo()) as? [String: Any])
    var formulae = try #require(root["formulae"] as? [[String: Any]])
    guard let i = formulae.firstIndex(where: { $0["name"] as? String == "sqlite" }) else {
        throw TestFailure.missingSqlite
    }
    formulae[i]["pinned"] = pinned
    formulae[i]["outdated"] = outdated
    if var kegs = formulae[i]["installed"] as? [[String: Any]], !kegs.isEmpty {
        kegs[0]["version"] = installed
        formulae[i]["installed"] = kegs
    }
    root["formulae"] = formulae
    return try JSONSerialization.data(withJSONObject: root)
}

enum TestFailure: Error { case missingSqlite }
