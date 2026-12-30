import Foundation
import Testing
import os
@testable import TankardCore
@testable import TankardAppModel

// Smaller problems found in 0.9.21 by reading the code. Each test failed before its fix.

extension V0917ServiceFileTests {
    /// brew stops the service first and only then finds the file missing.
    @Test func aServiceWhoseFileIsGoneIsNotStopped() async throws {
        let row = #"[{"name":"php","status":"started","user":"test","file":"\#(Self.formulaFile)","exit_code":0"#
        let log = CallLog()
        let client = makeClient(FakeServicesRunner(log: log, info: demoIntelInfo(), list: Data((row + "}]").utf8),
                                                   detail: Data((row + #","loaded_file":"/Users/me/gone.plist"}]"#).utf8)))
        let store = AppStore(deps: AppStore.Dependencies(makeClient: { client }, streamRunner: FakeStreamRunner(log: log) { _, _ in 0 },
                                                         cache: nil, logURL: nil), settings: testSettings())
        await store.start()
        let services = try #require(store.openServices())
        await services.load()
        await services.perform(.restart, on: try #require(services.services.first), store: store)
        #expect(!log.calls.contains { $0.starts(with: ["services", "restart"]) })
        #expect(services.actionError?.detail.contains("/Users/me/gone.plist") == true)
    }
}

extension PinnedUninstallTests {
    enum SecondRead: CaseIterable { case fails, stillPinned }

    @Test(arguments: SecondRead.allCases) func unpinAndUninstallSaysWhyItStopped(second: SecondRead) async throws {
        let log = CallLog()
        let info = FakeInfoRunner(log: log, info: demoIntelInfo())
        let client = makeClient(info)
        let name = OSAllocatedUnfairLock(initialState: "")
        let store = AppStore(deps: AppStore.Dependencies(makeClient: { client }, streamRunner: FakeStreamRunner(log: log) { args, _ in
            guard args.first == "unpin" else { return 0 }
            switch second {
            case .fails: info.failInfo = true
            case .stillPinned:
                var json = try JSONSerialization.jsonObject(with: info.info) as? [String: Any] ?? [:]
                json["formulae"] = (json["formulae"] as? [[String: Any]])?.map { f in
                    f["name"] as? String == name.withLock { $0 } ? f.merging(["pinned": true]) { $1 } : f
                }
                info.info = try JSONSerialization.data(withJSONObject: json)
            }
            return 0
        }, cache: nil, logURL: nil), settings: testSettings())
        await store.start()
        var p = try leaf(store)
        name.withLock { [n = p.name] in $0 = n }
        p.pinned = true
        store.unpinAndUninstall(p)
        #expect(await waitUntil { log.count("unpin") == 1 && store.quickAction == nil && store.refreshTask == nil && store.error != nil })
        #expect(store.error?.title.contains(p.name) == true && store.error?.title.contains("uninstalled") == true, "\(String(describing: store.error))")
        #expect(log.count("uninstall") == 0 && store.upgrade == nil)
    }
}

extension V097QuitWhileHeldTests {
    /// Quit Anyway while a package is uninstalled, then the next launch:
    /// `gone` false is brew having kept it.
    @Test(arguments: [true, false]) func anUninstallLeftRunningIsRecordedAsOne(gone: Bool) async throws {
        let gate = Latch()
        defer { gate.release() }
        let settings = testSettings()
        var deps = Demo.dependencies(.intelbrew, pace: 0)
        deps.handOffHeldRun = { _, _ in true }
        let me = getpid(), start = SystemProcessTable().info(me)?.start
        deps.streamRunner = FakeStreamRunner(log: CallLog()) { args, _ in
            guard args.first == "uninstall" else { return 0 }
            StopContext.current?.report(.spawned(pid: me, start: start))
            while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(10)) }
            StopContext.current?.report(.brewProcess(pid: me, start: start))
            StopContext.current?.report(.holding(.installing))
            await gate.wait()
            StopContext.current?.report(.ended(exitCode: 0, signalled: false))
            throw ProcessRunnerError.cancelled
        }
        let store = AppStore(deps: deps, settings: settings)
        await store.start()
        let p = try PinnedUninstallTests().leaf(store)
        await store.startSession(.uninstall, packages: [p], skipGate: true, autoremoveVetted: [])
        let s = try #require(store.upgrade)
        #expect(await waitUntil { s.current != nil })
        s.stopNow()
        #expect(await waitUntil { s.finishingBeforeStop })
        store.prepareToQuit(.anyway) {}
        var marker = try #require(settings.defaults.data(forKey: HeldInstallMarker.key).flatMap(HeldInstallMarker.decode))
        // The demo of the next launch still has the package under its own name.
        if gone { marker.packages[0].id = "formula:homebrew/core/gone" }
        settings.defaults.set(marker.encoded(), forKey: HeldInstallMarker.key)

        var next = Demo.dependencies(.intelbrew, pace: 0)
        next.processTable = ToggleTable()
        next.lastSessionPoll = .milliseconds(20)
        let later = AppStore(deps: next, settings: settings)
        await later.start()
        let e = try #require(later.history.entries.first)
        #expect(e.arguments.first == "uninstall", "\(e.command)")
        #expect(e.outcome == (gone ? .succeeded : .cancelled))
        guard case .report(let lines) = later.lastSessionInstall else { Issue.record("no report"); return }
        #expect(lines.first?.contains(gone ? "\(p.name) is uninstalled" : "\(p.name) is still \(p.installedVersion)") == true, "\(lines)")
    }
}

@MainActor
struct V0923AdoptFolderTests {
    func store(_ options: String?) async throws -> (AppStore, AdoptPlanItem) {
        var deps = Demo.dependencies(.arm64, pace: 0)
        deps.appManagementGate = false
        deps.brewEnvFiles = { _ in options.map { [("~/.homebrew/brew.env", [CaskOptions.key: $0])] } ?? [] }
        let store = AppStore(deps: deps, settings: testSettings())
        await store.start()
        return (store, AdoptPlanItem(token: "hiddenbar", qualifiedName: "homebrew/cask/hiddenbar", appPath: "/Applications/Hidden Bar.app",
                                     appVersion: "1.9", caskVersion: "1.9", autoUpdates: false, policy: .automatic))
    }

    @Test func anotherAppFolderStopsTheAdopt() async throws {
        let (store, item) = try await store("--appdir=/Volumes/Apps")
        #expect(await !store.startAdopt([item]))
        #expect(store.upgrade == nil)
        #expect(store.busyNotice?.contains("/Volumes/Apps") == true)
    }

    /// The sheet's button: the reason isn't replaced by "Homebrew is busy".
    @Test func theConfirmedAdoptKeepsTheReason() async throws {
        let (store, _) = try await store("--appdir=/Volumes/Apps")
        store.openAdopt()
        #expect(await waitUntil { store.adopt.phase == .ready })
        store.adopt.requestAdopt()
        try #require(store.adopt.pendingConfirm != nil, "control: nothing to adopt")
        store.confirmAdopt()
        #expect(await waitUntil { store.busyNotice != nil || store.upgrade != nil })
        #expect(store.busyNotice?.contains("/Volumes/Apps") == true && store.upgrade == nil)
    }

    /// GUARD
    @Test(arguments: [nil, "--appdir=/Applications", "--require-sha"]) func theUsualFolderAdopts(options: String?) async throws {
        let (store, item) = try await store(options)
        #expect(await store.startAdopt([item]))
    }
}

struct V0923ManualRollbackTests {
    func commands(_ id: String, tap: String?, then: String) -> [String] {
        var p = Package.command((id as NSString).lastPathComponent)
        p.kind = .formula
        p.id = "formula:" + id
        p.tap = tap
        p.installedVersion = "9"
        var t = RestorePointPackage(p)
        t.version = then
        return RollbackPolicy.manualCommands(RestoreDiff.Change(then: t, now: p), block: .cleanedUp)
    }

    @Test func aFormulaFromATapKeepsItsTap() {
        #expect(commands("acme/tools/foo", tap: "acme/tools", then: "1.2_1") == ["brew version-install acme/tools/foo 1.2"])
    }

    /// brew version-install takes "3" as openssl@3's version and stops.
    @Test func aNameWithAnAtSignGoesStepByStep() {
        #expect(commands("homebrew/core/openssl@3", tap: "homebrew/core", then: "3.4.0") == [
            "brew tap --force homebrew/core", "brew tap-new --no-git $USER/versions",
            "brew extract --version=3.4.0 openssl@3 $USER/versions", "brew install $USER/versions/openssl@3.4.0"])
        #expect(commands("acme/tools/foo@2", tap: "acme/tools", then: "2.1b").suffix(2) == [
            "brew extract --version=2.1b acme/tools/foo@2 $USER/versions", "brew install $USER/versions/foo@2.1"])
    }

    /// GUARD
    @Test func aCoreFormulaAsBefore() {
        #expect(commands("homebrew/core/xz", tap: "homebrew/core", then: "5.8.2_1") == ["brew tap --force homebrew/core", "brew version-install xz 5.8.2"])
    }
}
