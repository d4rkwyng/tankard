import Foundation
import Testing
import os
@testable import TankardCore
@testable import TankardAppModel

// An app that crashes in the day after its upgrade.
struct CrashWatchNameTests {
    let zone = TimeZone(identifier: "UTC")!
    func time(_ file: String, _ exe: String) -> Date? { CrashWatch.crashTime(file, executable: exe, timeZone: zone) }

    @Test func reportNames() {
        #expect(time("Slack-2026-11-16-131804.ips", "Slack") == at(13, 18).addingTimeInterval(4))
        #expect(time("Slack-2026-11-16-131804.000.ips", "Slack") == at(13, 18).addingTimeInterval(4))
        #expect(time("Slack-2026-11-16-131804.0002.ips", "Slack") != nil)
        #expect(time("Google Chrome-2026-11-16-131804.ips", "Google Chrome") != nil)
        #expect(time("a-b-2026-11-16-131804.crash", "a-b") != nil)
    }

    @Test func otherProgramsAndFiles() {
        for f in ["Slack Helper-2026-11-16-131804.ips", "Slack-Beta-2026-11-16-131804.ips", "ExcUserFault_Slack-2026-11-16-131804.ips",
                  "Slack-2026-11-16-131804.diag", "Slack.ips", "Slack-", ".Slack-2026-11-16-131804.ips", "Retired"] {
            #expect(time(f, "Slack") == nil, "\(f)")
        }
        #expect(!CrashWatch.canWatch(executable: "Electron") && !CrashWatch.canWatch(executable: "") && CrashWatch.canWatch(executable: "Code"))
    }

    /// macOS 15 and 26 move a report into Retired once it was sent to Apple,
    /// minutes after the crash (seen in VMs, 2026-12-29).
    @Test func aReportMacOSHasSentIsStillFound() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("reports-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(CrashWatch.liveReports(in: folder.path) == nil)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data().write(to: folder.appendingPathComponent("New-2026-11-16-130000.ips"))
        #expect(CrashWatch.liveReports(in: folder.path) == ["New-2026-11-16-130000.ips"], "no Retired folder yet")
        let retired = folder.appendingPathComponent("Retired")
        try FileManager.default.createDirectory(at: retired, withIntermediateDirectories: true)
        try Data().write(to: retired.appendingPathComponent("X-2026-11-16-130000.ips"))
        let names = try #require(CrashWatch.liveReports(in: folder.path))
        #expect(names.contains("New-2026-11-16-130000.ips"))
        #expect(after(names, now: at(14)).first?.crashedAt == at(13))
    }

    let app = UpgradedApp(id: "cask:x", name: "X", executable: "X", version: "2", upgradedAt: at(12))
    func after(_ reports: [String], now: Date) -> [UpgradedApp] { CrashWatch.update([app], reports: reports, now: now, timeZone: zone) }

    @Test func onlyTheFirstCrashInTheDayAfter() {
        #expect(after(["X-2026-11-16-110000.ips"], now: at(13)).first?.crashedAt == nil, "before the upgrade")
        #expect(after(["X-2026-11-16-150000.ips", "X-2026-11-16-130000.ips"], now: at(16)).first?.crashedAt == at(13))
        #expect(after(["X-2026-11-17-130000.ips"], now: at(13, 5, days: 1)).isEmpty, "a day later: not the upgrade")
        // Tankard was closed meanwhile: the crash inside the day still counts.
        #expect(after(["X-2026-11-16-130000.ips"], now: at(12, days: 3)).first?.crashedAt == at(13))
        #expect(after([], now: at(12, days: 1).addingTimeInterval(1)).isEmpty)
        #expect(after(["X-2026-11-16-130000.ips"], now: at(14, days: 7)).isEmpty, "not shown forever")
    }
}

@MainActor
struct CrashNoticeTests {
    final class Reports: Sendable {
        private let s = OSAllocatedUnfairLock<(list: [String]?, reads: Int)>(initialState: ([], 0))
        func set(_ l: [String]?) { s.withLock { $0.list = l } }
        func read() -> [String]? { s.withLock { $0.reads += 1; return $0.list } }
        var reads: Int { s.withLock { $0.reads } }
    }
    let chrome = "cask:homebrew/cask/google-chrome"

    func setup(_ reports: Reports, settings: AppSettings = testSettings()) async -> AppStore {
        var deps = Demo.dependencies(.arm64, pace: 0)
        deps.appManagementGate = false
        deps.crashReports = { reports.read() }
        deps.appExecutable = { _ in "Google Chrome" }
        let store = AppStore(deps: deps, settings: settings)
        await store.start()
        return store
    }

    static func name(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd-HHmmss"
        return "Google Chrome-\(f.string(from: d)).ips"
    }

    func upgradeChrome(_ store: AppStore) async throws {
        let p = try #require(store.packages.first { $0.name == "google-chrome" })
        await store.requestUpgrade([p])
        if store.upgradePlan != nil { await store.confirmUpgradePlan() }
        let session = try #require(store.upgrade)
        #expect(await waitUntil { session.isFinished && store.refreshTask == nil && !store.upgradedApps.isEmpty })
    }

    @Test func aCrashAfterTheUpgradeIsShownOnceAndCanBeClosed() async throws {
        let reports = Reports(), settings = testSettings()
        let store = await setup(reports, settings: settings)
        #expect(reports.reads == 0, "nothing upgraded: the folder is never read")
        reports.set([Self.name(Date().addingTimeInterval(-60))])
        try await upgradeChrome(store)
        await store.lookForCrashes()
        #expect(store.crashNotices.isEmpty, "a crash from before the upgrade")
        reports.set([Self.name(Date().addingTimeInterval(30))])
        await store.lookForCrashes()
        let version = try #require(store.packages.first { $0.name == "google-chrome" }?.installedVersion.split(separator: ",").first)
        #expect(store.crashNotices.map(\.text) == ["Google Chrome crashed after its upgrade to \(version)."])
        #expect(store.crashNotices.first?.copy == nil)
        // The next launch still knows, until it is closed.
        let saved = try #require(settings.defaults.data(forKey: AppStore.upgradedAppsKey))
        #expect(try JSONDecoder().decode([UpgradedApp].self, from: saved).first?.crashedAt != nil)
        store.dismissCrash(try #require(store.crashNotices.first))
        #expect(store.crashNotices.isEmpty && settings.defaults.data(forKey: AppStore.upgradedAppsKey) == nil)
    }

    @Test func aFolderThatCannotBeReadSaysNothing() async throws {
        let reports = Reports()
        reports.set(nil)
        let store = await setup(reports)
        try await upgradeChrome(store)
        await store.lookForCrashes()
        #expect(store.crashNotices.isEmpty && store.upgradedApps.count == 1)
    }

    /// Upgraded again or by hand since: that crash was another version's.
    @Test func anotherVersionByNowHidesIt() async throws {
        let reports = Reports()
        let store = await setup(reports)
        try await upgradeChrome(store)
        reports.set([Self.name(Date().addingTimeInterval(30))])
        await store.lookForCrashes()
        #expect(store.crashNotices.count == 1)
        let i = try #require(store.report?.packages.firstIndex { $0.name == "google-chrome" })
        store.report?.packages[i].installedVersion = "999"
        #expect(store.crashNotices.isEmpty)
    }

    /// The real reader opens only an app's Info.plist.
    @Test func theProgramNameComesFromTheApp() throws {
        let rig = try KeptRig()
        #expect(CrashWatch.executable(ofApp: rig.app) == "Foo")
        #expect(CrashWatch.executable(ofApp: rig.app + "x") == nil)
    }
}

extension KeptAppsStoreTests {
    /// With a kept copy, the notice offers Put Back; once put back, it's gone.
    @Test func aCrashOffersTheKeptVersion() async throws {
        let (s, copy) = try await upgradedSetup()
        await s.store.keptAppsTask?.value
        s.store.reloadKeptApps()
        await s.store.keptAppsTask?.value
        s.store.upgradedApps = [UpgradedApp(id: s.foo.id, name: "Foo", executable: "Foo", version: "2.0", upgradedAt: Date(), crashedAt: Date())]
        let notice = try #require(s.store.crashNotices.first)
        #expect(notice.copy?.id == copy.id && notice.hint == nil)
        s.store.putBackCrashed(notice)
        #expect(s.store.pendingPutBack?.copy.id == copy.id, "asks first, as in Restore Points")
        await s.store.confirmPutBack()
        #expect(s.rig.version() == "1.0")
        s.store.reloadKeptApps()
        await s.store.keptAppsTask?.value
        #expect(s.store.crashNotices.isEmpty)
    }
}
