import Foundation
import Testing
import TankardCore
@testable import TankardAppModel

// 0.9.4 (QA hold A1): `brew cleanup` with no arguments also autoremoves
// unneeded formulae (Homebrew/cleanup.rb:466, `Cleanup.autoremove(dry_run:
// dry_run?) unless Homebrew::EnvConfig.no_autoremove?`), the dry run and
// the real run alike. The Clean Up sheet lists files, not formulae, so Clean
// Up could uninstall software its preview never showed (a dependency left
// behind by Tankard's own Uninstall, say). Clean Up now carries
// HOMEBREW_NO_AUTOREMOVE=1 on the preview, on the real run and in the
// command the run shows, and its sheet offers no command to copy.
@MainActor
struct V094CleanupAutoremoveEnvTests {
    static let key = "HOMEBREW_NO_AUTOREMOVE"
    static let download = "Would remove: /Users/test/Library/Caches/Homebrew/x--1.tar.gz (1MB)\n"

    /// A store whose report has one formula with an old version on disk.
    func storeWithAnOldVersion(keepPrevious: Bool) async throws -> (AppStore, String) {
        var deps = Demo.dependencies(.intelbrew, pace: 0)
        deps.streamRunner = FakeStreamRunner(log: CallLog()) { _, _ in 0 }
        let store = AppStore(deps: deps, settings: testSettings())
        await store.start()
        store.restorePoints.settings.keepPreviousVersion = keepPrevious
        var report = try #require(store.report)
        for j in report.packages.indices { report.packages[j].installedVersions = [report.packages[j].installedVersion] }
        let i = try #require(report.packages.firstIndex { $0.kind == .formula })
        report.packages[i].installedVersions = ["0.0.1", report.packages[i].installedVersion]
        store.report = report
        return (store, report.packages[i].name)
    }

    // MARK: the preview (dry run)

    @Test func theDryRunCarriesNoAutoremove() async throws {
        let runner = EnvRecordingCleanupRunner(output: Self.download)
        let c = CleanupStore(client: makeClient(runner), env: ["PATH": "/usr/bin"])
        await c.load()
        #expect(runner.cleanupEnv?[Self.key] == "1", "the preview must not autoremove either, so it is what runs")
        #expect(runner.cleanupEnv?["PATH"] == "/usr/bin")
    }

    /// An "off" value inherited from the app's or a shell profile's
    /// environment does not win over Clean Up's own.
    @Test(arguments: ["0", "", "false"])
    func anInheritedOffValueIsReplacedOnTheDryRun(_ off: String) async throws {
        let runner = EnvRecordingCleanupRunner(output: Self.download)
        let c = CleanupStore(client: makeClient(runner), env: ["PATH": "/usr/bin", Self.key: off])
        await c.load()
        #expect(runner.cleanupEnv?[Self.key] == "1")
    }

    /// The keep list is what it was, next to the new variable.
    @Test func theKeepListIsUnchangedNextToIt() async throws {
        let runner = EnvRecordingCleanupRunner(output: Self.download)
        let c = CleanupStore(client: makeClient(runner), env: ["PATH": "/usr/bin", CleanupKeep.key: "foo, bar"],
                             kept: ["bh-b", "foo"], keepPrevious: true)
        await c.load()
        #expect(runner.cleanupEnv?[CleanupKeep.key] == "foo,bar,bh-b")
        #expect(c.extraEnvironment[CleanupKeep.key] == "foo,bar,bh-b")
        #expect(c.kept == ["bh-b", "foo"])
        #expect(runner.cleanupEnv?[Self.key] == "1")
    }

    /// brew.env's own keep list still decides what is kept (Tankard adds no
    /// list then); the autoremove variable is there all the same.
    @Test func brewEnvsKeepListStillGetsNoAutoremove() async throws {
        let runner = EnvRecordingCleanupRunner(output: Self.download)
        let c = CleanupStore(client: makeClient(runner), env: [:], kept: ["bh-b"], keepPrevious: true, brewEnvSetsKeep: true)
        await c.load()
        #expect(c.kept.isEmpty && c.brewEnvDecides)
        #expect(runner.cleanupEnv?[CleanupKeep.key] == nil)
        #expect(runner.cleanupEnv?[Self.key] == "1")
    }

    // MARK: the real run and the command it shows

    @Test func theRealCleanupCarriesNoAutoremove() async throws {
        let (store, name) = try await storeWithAnOldVersion(keepPrevious: true)
        store.openCleanup()
        let c = try #require(store.cleanup)
        #expect(await waitUntil { c.phase == .ready && !c.measuringCache })
        await store.startCleanup()
        let session = try #require(store.upgrade)
        let cmd = try #require(session.items.first?.command)
        #expect(cmd.arguments == ["cleanup"])
        #expect(cmd.environment[Self.key] == "1", "Clean Up must not uninstall formulae its preview never listed")
        #expect(cmd.environment[CleanupKeep.key] == name, "the keep list is unchanged")
        #expect(cmd.display == "HOMEBREW_NO_AUTOREMOVE=1 HOMEBREW_NO_CLEANUP_FORMULAE=\(name) brew cleanup",
                "the run's log shows what runs")
        #expect(await waitUntil { session.isFinished })
    }

    @Test func theRealCleanupCarriesItWithNothingToKeep() async throws {
        let (store, _) = try await storeWithAnOldVersion(keepPrevious: false)
        store.openCleanup()
        let c = try #require(store.cleanup)
        #expect(await waitUntil { c.phase == .ready && !c.measuringCache })
        await store.startCleanup()
        let session = try #require(store.upgrade)
        let cmd = try #require(session.items.first?.command)
        #expect(cmd.environment[Self.key] == "1")
        #expect(cmd.environment[CleanupKeep.key] == nil)
        #expect(cmd.display == "HOMEBREW_NO_AUTOREMOVE=1 brew cleanup")
        #expect(await waitUntil { session.isFinished })
    }

    /// A start with no preview (no sheet) carries it too.
    @Test func aDirectStartCarriesNoAutoremove() async throws {
        let (store, name) = try await storeWithAnOldVersion(keepPrevious: true)
        try #require(store.cleanup == nil)
        await store.startCleanup()
        let session = try #require(store.upgrade, "the direct start still runs")
        let cmd = try #require(session.items.first?.command)
        #expect(cmd.arguments == ["cleanup"])
        #expect(cmd.environment[Self.key] == "1")
        #expect(cmd.environment[CleanupKeep.key] == name)
        #expect(cmd.display == "HOMEBREW_NO_AUTOREMOVE=1 HOMEBREW_NO_CLEANUP_FORMULAE=\(name) brew cleanup")
        #expect(await waitUntil { session.isFinished })
    }

    /// The same through startSession itself (a Retry goes this way).
    @Test func startSessionCarriesNoAutoremove() async throws {
        let (store, _) = try await storeWithAnOldVersion(keepPrevious: false)
        await store.startSession(.cleanup, packages: [Package.command("brew cleanup")], isRetry: true, skipGate: true,
                           fromActivity: true)
        let session = try #require(store.upgrade)
        let cmd = try #require(session.items.first?.command)
        #expect(cmd.environment[Self.key] == "1")
        #expect(cmd.display == "HOMEBREW_NO_AUTOREMOVE=1 brew cleanup")
        #expect(await waitUntil { session.isFinished })
    }

    // MARK: the sheet offers no command to run elsewhere

    /// A copied `brew cleanup` pasted into Terminal runs under the user's
    /// own environment and brew.env, where autoremove may be on: the sheet
    /// has no command box and no Copy control, and the model no command.
    @Test func theSheetHasNoCommandToCopy() throws {
        let activity = try v094Source("TankardApp/ActivitySheets.swift")
        let start = try #require(activity.range(of: "struct CleanupSheet: View {"))
        let end = try #require(activity.range(of: "// MARK: install that compiles", range: start.upperBound..<activity.endIndex))
        let sheet = String(activity[start.lowerBound..<end.lowerBound])
        #expect(!sheet.contains("CommandBox"))
        #expect(!sheet.contains("CommandDetails"))
        #expect(!sheet.contains("cleanup.command"))
        #expect(!sheet.contains("copyToPasteboard"))
        #expect(!sheet.contains("Text(\"Command\")"))
        #expect(!sheet.contains("textSelection") || !sheet.contains("brew cleanup"))
        // The Clean Up button is still there (both forms).
        #expect(sheet.components(separatedBy: "await store.startCleanup()").count - 1 == 2)
    }

    @Test func theModelHasNoCommandToCopy() throws {
        let model = try v094Source("TankardAppModel/CleanupStore.swift")
        let start = try #require(model.range(of: "public final class CleanupStore {"))
        let end = try #require(model.range(of: "public struct RunningCaskApp", range: start.upperBound..<model.endIndex))
        let cleanupStore = String(model[start.lowerBound..<end.lowerBound])
        #expect(!cleanupStore.contains("var command:"))
        #expect(!cleanupStore.contains("cleanupArguments"))
    }

    // MARK: controls

    /// Uninstall's environment is what it was.
    @Test func uninstallIsUnchanged() {
        #expect(AppStore.uninstallEnvironment(.uninstall) == [Self.key: "1"])
        for a in [SessionAction.install, .upgrade, .cleanup, .autoremove, .tap, .untap, .restore, .replaceBottle] {
            #expect(AppStore.uninstallEnvironment(a).isEmpty, "\(a)")
        }
    }

    @Test func anUninstallRunIsUnchanged() async throws {
        var deps = Demo.dependencies(.intelbrew, pace: 0)
        deps.streamRunner = FakeStreamRunner(log: CallLog()) { _, _ in 0 }
        let store = AppStore(deps: deps, settings: testSettings())
        await store.start()
        let p = try #require(store.packages.first { $0.kind == .formula && !$0.pinned })
        await store.startSession(.uninstall, packages: [p], skipGate: true)
        #expect(await waitUntil { store.upgrade != nil })
        let session = try #require(store.upgrade)
        let cmd = try #require(session.items.first?.command)
        #expect(cmd.environment[Self.key] == "1")
        #expect(cmd.display == "HOMEBREW_NO_AUTOREMOVE=1 " + BrewCommands.display(BrewCommands.arguments(.uninstall, for: p)))
        #expect(await waitUntil { session.isFinished })
    }

    /// Install and upgrade get no new variable.
    @Test(arguments: [SessionAction.install, .upgrade])
    func otherActionsGetNoNewVariable(_ action: SessionAction) async throws {
        var deps = Demo.dependencies(.intelbrew, pace: 0)
        deps.streamRunner = FakeStreamRunner(log: CallLog()) { _, _ in 0 }
        let store = AppStore(deps: deps, settings: testSettings())
        await store.start()
        let p = try #require(store.upgradable.first { $0.kind == .formula && !$0.pinned })
        await store.startSession(action, packages: [p], skipGate: true)
        let session = try #require(store.upgrade)
        #expect(session.action == action)
        let cmd = try #require(session.items.first?.command)
        #expect(cmd.environment[Self.key] == nil, "\(action)")
        #expect(cmd.environment[CleanupKeep.key] == nil, "\(action)")
        #expect(!cmd.display.contains(Self.key), "\(action)")
        #expect(await waitUntil { session.isFinished })
    }

    /// Remove Unused Dependencies is the place for autoremove: its command
    /// is not told to skip it.
    @Test func removeUnusedIsNotToldToSkipAutoremove() async throws {
        let store = AppStore(deps: Demo.dependencies(.intelbrew, pace: 0), settings: testSettings())
        await store.start()
        store.openAutoremove()
        let a = try #require(store.autoremove)
        #expect(await waitUntil { a.phase == .ready })
        await store.startAutoremove()
        let session = try #require(store.upgrade)
        #expect(session.action == .autoremove)
        for item in session.items {
            #expect(item.command.environment[Self.key] == nil)
            #expect(!item.command.display.contains(Self.key))
        }
        #expect(await waitUntil { session.isFinished })
    }
}
