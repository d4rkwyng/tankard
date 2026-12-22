import Foundation
import Testing
import TankardCore
@testable import TankardAppModel

// Quitting during an automatic run's download/prefetch phase used to skip
// the quit guard: `quitPrompt` was set only for an upgrade step, so Cmd-Q
// terminated at once. The download is active work: quitting asks first,
// and Quit Now cancels `brew fetch`.

@MainActor
struct AutoUpdateDownloadQuitTests {
    func rig(holdFetch: Latch? = nil, cancelFetch: Bool = false, logURL: URL? = nil)
        async -> (AppStore, CallLog) {
        var deps = Demo.dependencies(.intelbrew, pace: 0, pinned: ["ruby"])
        deps.logURL = logURL
        let calls = CallLog()
        let demo = deps.streamRunner
        deps.streamRunner = FakeStreamRunner(log: calls) { args, out in
            if args.first == "fetch" {
                if cancelFetch { try await sleepUntilCancelled() }
                if let holdFetch { await holdFetch.wait() }
            }
            return try await demo.stream("/usr/local/bin/brew", args, environment: [:], output: out)
        }
        let store = AppStore(deps: deps, settings: testSettings())
        await store.start()
        store.autoUpdate.calendar = utc
        store.autoUpdate.settings.enabled = true
        return (store, calls)
    }

    func upgrades(_ calls: CallLog) -> [[String]] {
        calls.calls.filter { $0.first == "upgrade" }
    }

    /// Cmd-Q / applicationShouldTerminate consult `quitPrompt` and
    /// `quitStep`. During download those must ask, not close sheets and quit.
    @Test func quittingDuringDownloadIsIntercepted() async throws {
        let gate = Latch()
        let (store, _) = await rig(holdFetch: gate)
        let updater = store.autoUpdate
        let task = Task { await updater.run(store: store, notifier: nil) }
        #expect(await waitUntil { updater.isDownloading && updater.activity?.hasPrefix("Auto-update: downloading") == true })
        #expect(store.quitPrompt != nil)
        guard case .ask(let prompt) = store.quitStep else {
            Issue.record("expected the quit guard's question, got \(store.quitStep)")
            gate.release()
            _ = await task.value
            return
        }
        #expect(prompt.isAutomatic)
        #expect(prompt.isAutomaticDownload)
        #expect(prompt.total == updater.downloadCount)
        #expect(prompt.message.contains("downloading"))
        #expect(prompt.detail.contains("cancels a download at once"))
        #expect(QuitDecision.decide(.menu, step: store.quitStep, sheetOpen: false) == .ask(prompt, bringForward: false))
        #expect(QuitDecision.decide(.appleEvent(.user), step: store.quitStep, sheetOpen: false) == .ask(prompt, bringForward: true))
        gate.release()
        _ = await task.value
        #expect(store.quitPrompt == nil)
        #expect(store.quitStep == .closeSheetsAndQuit)
    }

    /// Quit Now during download cancels `brew fetch`, starts no upgrade,
    /// and records the interrupted run the same way as a quit mid-upgrade.
    @Test(.timeLimit(.minutes(1))) func quitNowDuringDownloadCancelsTheFetch() async throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let logURL = dir.appendingPathComponent("upgrade.log")
        let (store, calls) = await rig(cancelFetch: true, logURL: logURL)
        let updater = store.autoUpdate
        let before = Date(timeIntervalSince1970: 1_000_000)
        updater.settings.lastRun = before
        let task = Task { await updater.run(store: store, notifier: nil) }
        #expect(await waitUntil { updater.isDownloading && calls.calls.contains { $0.first == "fetch" } })
        #expect(store.quitPrompt?.isAutomaticDownload == true)
        var quit = false
        store.prepareToQuit(.now) { quit = true }
        #expect(store.quitPrompt == nil, "asked once")
        let run = try #require(await task.value)
        #expect(await waitUntil { quit })
        #expect(upgrades(calls).isEmpty, "Quit Now during download must not start any upgrade")
        #expect(run.upgraded.isEmpty)
        #expect(run.failed.isEmpty)
        #expect(run.note == "Tankard quit during the run")
        #expect(!run.skipped.filter { $0.detail == "Tankard quit; the next automatic run upgrades it" }.isEmpty)
        #expect(updater.settings.lastRun == before, "the interrupted slot opens again")
        #expect(!updater.isRunning)
        #expect(!updater.isDownloading)
        #expect(store.settings.defaults.data(forKey: RunJournal.key) == nil)
        let text = try String(contentsOf: logURL, encoding: .utf8)
        #expect(text.contains("tankard: brew fetch stopped"))
        #expect(text.contains("tankard: Tankard quit during the run"))
    }

    /// Stop After Current lets the download finish, then quits without
    /// starting upgrades.
    @Test func stopAfterCurrentDuringDownloadLetsTheFetchFinish() async throws {
        let gate = Latch()
        let (store, calls) = await rig(holdFetch: gate)
        let updater = store.autoUpdate
        let task = Task { await updater.run(store: store, notifier: nil) }
        #expect(await waitUntil { updater.isDownloading })
        var quit = false
        store.prepareToQuit(.afterCurrent) { quit = true }
        try await Task.sleep(for: .milliseconds(50))
        #expect(!quit, "waits for the download")
        #expect(updater.isDownloading)
        gate.release()
        let run = try #require(await task.value)
        #expect(await waitUntil { quit })
        #expect(upgrades(calls).isEmpty, "after the download, quitting starts no upgrade")
        #expect(run.upgraded.isEmpty)
        #expect(run.note == "Tankard quit during the run")
        #expect(updater.settings.lastRun == nil, "the slot runs again")
        #expect(!updater.isRunning)
    }

    /// `brew update` still changes no package: quitting then does not ask.
    @Test func brewUpdateStillDoesNotAsk() async throws {
        let gate = Latch()
        var deps = Demo.dependencies(.intelbrew, pace: 0, pinned: ["ruby"])
        let demo = deps.streamRunner
        deps.streamRunner = FakeStreamRunner(log: CallLog()) { args, out in
            if args.first == "update" { await gate.wait() }
            return try await demo.stream("/usr/local/bin/brew", args, environment: [:], output: out)
        }
        let store = AppStore(deps: deps, settings: testSettings())
        await store.start()
        store.autoUpdate.settings.enabled = true
        let updater = store.autoUpdate
        let task = Task { await updater.run(store: store, notifier: nil) }
        #expect(await waitUntil { updater.activity == "Auto-update: brew update" })
        #expect(updater.isRunning)
        #expect(!updater.isDownloading)
        #expect(store.quitPrompt == nil)
        #expect(store.quitStep == .closeSheetsAndQuit)
        gate.release()
        _ = await task.value
    }
}
