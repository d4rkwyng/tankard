import Foundation
import Testing
@testable import TankardCore
@testable import TankardAppModel

// brew's "Not upgrading brave-browser, no newer app version was detected"
// exits 0: Tankard said "Upgrade complete · 1 upgraded", and the cask stayed
// in Upgrades on its stale receipt.
@MainActor
struct AppSelfUpdatedTests {
    nonisolated static let notNewer = "Warning: Not upgrading brave-browser, no newer app version was detected\n"

    /// The brave-like `brew info` fixture, with these app bundle versions.
    func info(short: String = "1.100.59.0", build: String = "200.59") throws -> Data {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../TankardCoreTests/Fixtures/brave-self-updated-info.json")
        let text = try String(contentsOf: url, encoding: .utf8)
            .replacingOccurrences(of: #""bundle_short_version": "1.100.59.0""#, with: #""bundle_short_version": "\#(short)""#)
            .replacingOccurrences(of: #""bundle_version": "200.59""#, with: #""bundle_version": "\#(build)""#)
        return Data(text.utf8)
    }

    func brave(short: String = "1.100.59.0", build: String = "200.59") throws -> Package {
        let decoded = try JSONDecoder().decode(BrewInfoJSON.self, from: info(short: short, build: build))
        let packages = StatusClassifier(platform: intelPlatform, intelbrewMode: false).classify(info: decoded)
        return try #require(packages.first)
    }

    func session(_ packages: [Package], output: @escaping @Sendable ([String]) -> String) -> UpgradeSession {
        UpgradeSession(packages: packages, intelbrewMode: false, action: .upgrade,
                       queue: CommandQueue(runner: FakeStreamRunner(log: CallLog()) { args, out in
                           out(Data(output(args).utf8)); return 0
                       }),
                       makeCommand: { p in QueuedCommand(executable: "/x/brew", arguments: ["upgrade", "--cask", p.name], environment: [:], display: "brew upgrade --cask \(p.name)") },
                       logURL: nil, onFinish: { _ in })
    }

    @Test func installedShowsTheAppAndHomebrewsRecord() throws {
        #expect(try brave().installedVersionDisplay == "1.100.59.0 (Homebrew record: 1.99.56.0)")
        #expect(try brave(short: "1.99.56.0", build: "199.56").installedVersionDisplay == "1.99.56.0")
        var p = try brave()
        p.bundleShortVersion = nil
        p.bundleVersion = nil
        #expect(p.installedVersionDisplay == "1.99.56.0")
    }

    /// Same short version, newer build: the receipt "4.2,420" contains
    /// "4.2", but the app is not the recorded one.
    @Test func installedShowsTheAppWhenOnlyTheBuildMovedOn() throws {
        var p = try brave(short: "4.2", build: "421")
        p.installedVersion = "4.2,420"
        #expect(p.installedVersionDisplay == "4.2,421 (Homebrew record: 4.2,420)")
        p.bundleVersion = "420"
        #expect(p.installedVersionDisplay == "4.2,420")
    }

    @Test func aRunWhereTheAppHadUpdatedItselfIsNotAnUpgrade() async throws {
        let s = session([try brave()]) { _ in Self.notNewer }
        #expect(await waitUntil { s.isFinished })
        #expect(s.items[0].state == .done)
        #expect(s.appUpdatedItself == [s.items[0].id])
        #expect(s.doneElsewhere.isEmpty)
        #expect(s.succeededCount == 0)
        #expect(s.title == "Already up to date (app updated itself)")
        #expect(s.subtitle == "1 already up to date")
        #expect(s.statusLine == "0 upgraded, 1 already up to date")
        #expect(s.log.lines.contains { $0.contains("because the app already updated itself") })
        #expect(s.doneNotification == nil)
    }

    @Test func aMixedRunCountsOnlyTheUpgrade() async throws {
        var other = try brave()
        other.id = "cask:homebrew/cask/other-app"
        other.name = "other-app"
        let s = session([try brave(), other]) { args in
            args.last == "brave-browser" ? Self.notNewer : "==> Upgrading other-app\n==> Moving App 'Other.app' to '/Applications/Other.app'\n"
        }
        #expect(await waitUntil { s.isFinished })
        #expect(s.succeededCount == 1)
        #expect(s.title == "Upgrade complete")
        #expect(s.statusLine == "1 upgraded, 1 already up to date")
        #expect(s.doneNotification?.body == "other-app")
    }

    @Test func historySaysNoChange() async {
        let recorder = HistoryRecorder()
        let got = Box<[HistoryEntry]>([])
        recorder.setSink { got.value.append($0) }
        let cmd = QueuedCommand(executable: "/x/brew", arguments: ["upgrade", "--cask", "brave-browser"], environment: [:], display: "brew upgrade --cask brave-browser")
        let id = UUID()
        recorder.observe(id, cmd, .started)
        recorder.observe(id, cmd, .output(Data(Self.notNewer.utf8)))
        recorder.observe(id, cmd, .finished(exitCode: 0))
        #expect(await waitUntil { got.value.count == 1 })
        #expect(got.value[0].outcome == .noChange)
        #expect(got.value[0].resultText == "no change (already up to date)")
    }

    /// The app updated itself after the list was read: the per-row Upgrade
    /// does nothing, and the read after it drops the cask from Upgrades
    /// although the receipt is still the old one.
    @Test func afterTheNoOpTheCaskLeavesUpgrades() async throws {
        let log = CallLog()
        let runner = FakeInfoRunner(log: log, info: try info(short: "1.99.56.0", build: "199.56"))
        let current = try info()
        let client = makeClient(runner, intelbrew: false)
        let deps = AppStore.Dependencies(makeClient: { client }, streamRunner: FakeStreamRunner(log: log) { _, out in
            runner.info = current
            out(Data(Self.notNewer.utf8))
            return 0
        }, cache: nil, logURL: nil)
        let store = AppStore(deps: deps, settings: testSettings())
        await store.start()
        let before = try #require(store.packages.first { $0.name == "brave-browser" })
        #expect(before.upgradeAvailable && before.selfUpdatingUpgrade == true)
        #expect(before.selfUpdateHeld == true && !before.isUpgradeTarget && before.isManualUpgradeTarget)
        #expect(PackageFilter.upgrades.includes(before))

        await store.startUpgrade([before])
        let session = try #require(store.upgrade)
        #expect(await waitUntil {
            session.isFinished && !store.isRefreshing
                && store.packages.first { $0.name == "brave-browser" }?.upgradeAvailable == false
        })
        let after = try #require(store.packages.first { $0.name == "brave-browser" })
        #expect(after.installedVersion == "1.99.56.0")
        #expect(!PackageFilter.upgrades.includes(after))
        #expect(session.succeededCount == 0)
        #expect(await waitUntil { store.history.entries.contains { $0.arguments.first == "upgrade" } })
        #expect(store.history.entries.first { $0.arguments.first == "upgrade" }?.outcome == .noChange)
    }
}
