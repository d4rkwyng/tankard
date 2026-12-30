import Foundation
import os
import Testing
@testable import TankardCore
@testable import TankardAppModel

// 0.9.17: the third batch of low-rated bugs.

/// tank-astra-100: an install left running by Quit Anyway is in History.
extension V097QuitWhileHeldTests {
    @Test func theNextLaunchRecordsTheLeftRunningInstallInHistory() async throws {
        let (store, _, task, p) = try await launch(table: ToggleTable())
        await task.value
        let e = try #require(store.history.entries.first { $0.arguments.contains(p.name) || $0.arguments.contains(p.qualifiedName) })
        #expect(e.arguments.first == "upgrade")
        // The demo still lists the old version: brew ended with nothing changed.
        #expect(e.outcome == .cancelled)
        #expect(e.startedAt == Date(timeIntervalSince1970: 1_790_000_000))
        #expect(store.history.entries.count == 1)
    }

    @Test(arguments: [(StopOutcome.finished(version: "2"), HistoryEntry.Outcome.succeeded),
                      (.partlyInstalled(version: "1", receipt: .missing), .failed),
                      (.unknown(version: "1"), .unknown)])
    func whatTheCheckFoundIsTheHistoryResult(found: StopOutcome, shown: HistoryEntry.Outcome) {
        let e = HeldInstallMarker.Entry(id: "cask:foo", name: "foo", isCask: true, before: "", receiptIDs: [], startedAt: Date())
        let entry = e.historyEntry(found, line: "line")
        #expect(entry.outcome == shown)
        #expect(entry.arguments.first == "install", "it wasn't installed before")
        #expect(entry.arguments.contains("--cask"))
    }
}

/// Queue row U5: the plan says a step will be held.
extension V0912InputHookQuitStoreTests {
    @Test func thePlanSaysAnAppFoundOnlyByItsSignalIDsIsHeld() async throws {
        let menu = RunningApp(path: "/Applications/Karabiner-Elements.app/Contents/Library/Karabiner-Menu.app",
                              bundleID: "org.pqrs.Karabiner-Menu")
        let (r, p) = try await k1Rig("karabiner-elements", running: [menu])
        var plan = UpgradePlan(packages: [p], classifier: r.store.deps.classifier)
        plan.runningApps = r.store.runningCaskApps([p])
        #expect(plan.runningApps.map(\.held) == [true])
        #expect(plan.inputHookNote == nil, "Tankard doesn't quit it")
        #expect(plan.inputHookHeldNote?.contains("is open, so its upgrade will be held") == true)
    }

    /// GUARD: nothing of it runs, so nothing is said.
    @Test func thePlanSaysNothingWhenTheAppIsClosed() async throws {
        let (r, p) = try await k1Rig("karabiner-elements", running: [])
        var plan = UpgradePlan(packages: [p], classifier: r.store.deps.classifier)
        plan.runningApps = r.store.runningCaskApps([p])
        #expect(plan.runningApps.isEmpty && plan.inputHookHeldNote == nil)
    }
}

/// tank-astra-29: a copy cut short is not called a safety copy.
@MainActor
struct V0917InterruptedCopyTests {
    struct Crash: Error {}

    @Test func aCopyCutShortIsSaidToBeIncomplete() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("tankard-cut-short-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let app = root.appendingPathComponent("Applications/Foo.app")
        try FakeBundle.make(app, version: "1.0")
        let backups = root.appendingPathComponent("backups"), kept = root.appendingPathComponent("kept")
        // A crash mid-copy: what is on disk then, copied out before the
        // failure path cleans up.
        let live = AppReplaceSafety.live(root: backups, legacyRoots: [], copy: { _, dest, _ in
            try FileManager.default.createDirectory(atPath: dest + "/Contents", withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: backups, to: kept)
            throw Crash()
        })
        #expect(throws: Crash.self) { _ = try live.backup(app.path) }
        #expect(live.leftovers().isEmpty, "a failed copy is removed")

        let store = try await store(AppReplaceSafety.live(root: kept, legacyRoots: []))
        let message = try #require(store.replaceLeftoverNotice?.message)
        #expect(message.contains("isn't complete"))
        #expect(!message.contains("kept a safety copy"))
        #expect(store.replaceLeftoverNotice?.paths.count == 1, "still shown in Finder, nothing deleted")
    }

    @Test func aWholeCopyIsStillASafetyCopy() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("tankard-whole-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let app = root.appendingPathComponent("Applications/Foo.app")
        try FakeBundle.make(app, version: "1.0")
        let live = AppReplaceSafety.live(root: root.appendingPathComponent("backups"), legacyRoots: [])
        _ = try live.backup(app.path)
        let store = try await store(live)
        #expect(store.replaceLeftoverNotice?.message.contains("kept a safety copy of Foo") == true)
    }

    private func store(_ safety: AppReplaceSafety) async throws -> AppStore {
        var deps = Demo.dependencies(.arm64, pace: 0)
        deps.appReplaceSafety = safety
        let store = AppStore(deps: deps, settings: testSettings())
        await store.noteReplaceLeftovers()
        return store
    }
}

/// tank-astra-66: Restart keeps the file a service was run from.
@MainActor
struct V0917ServiceFileTests {
    nonisolated static let formulaFile = "/opt/homebrew/opt/php/homebrew.mxcl.php.plist"

    func restart(loaded: String?) async throws -> [String] {
        let row = #"[{"name":"php","status":"started","user":"test","file":"\#(Self.formulaFile)","exit_code":0"#
        let detail = Data((row + (loaded.map { #","loaded_file":"\#($0)""# } ?? "") + "}]").utf8)
        let log = CallLog()
        var client = makeClient(FakeServicesRunner(log: log, info: demoIntelInfo(), list: Data((row + "}]").utf8), detail: detail))
        client.fileExists = { [was = client.fileExists] in $0 == loaded || was($0) }
        let made = client
        let store = AppStore(deps: AppStore.Dependencies(makeClient: { made }, streamRunner: FakeStreamRunner(log: log) { _, _ in 0 },
                                                         cache: nil, logURL: nil), settings: testSettings())
        await store.start()
        let services = try #require(store.openServices())
        await services.load()
        let php = try #require(services.services.first)
        await services.perform(.restart, on: php, store: store)
        return try #require(log.calls.first { $0.starts(with: ["services", "restart"]) })
    }

    @Test func aCustomFileIsPassedOn() async throws {
        #expect(try await restart(loaded: "/Users/me/php.plist") == ["services", "restart", "--file=/Users/me/php.plist", "--", "php"])
    }

    /// GUARD: the formula's own file, whichever way launchd names it.
    @Test(arguments: [nil, V0917ServiceFileTests.formulaFile, "/opt/homebrew/Cellar/php/8.4.1/homebrew.mxcl.php.plist",
                      "/Users/me/Library/LaunchAgents/homebrew.mxcl.php.plist"])
    func theFormulasOwnFileIsNot(loaded: String?) async throws {
        #expect(try await restart(loaded: loaded) == ["services", "restart", "--", "php"])
    }

    @Test func theCommandShownNamesTheFile() {
        #expect(BrewServices.displayArguments(.restart, "php", file: "/a.plist") == ["services", "restart", "--file=/a.plist", "php"])
        #expect(BrewServices.arguments(.stop, "php", file: "/a.plist") == ["services", "stop", "--", "php"], "brew stop takes no file")
    }
}
