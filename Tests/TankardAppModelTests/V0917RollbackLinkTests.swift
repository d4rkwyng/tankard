import Foundation
import Testing
import TankardCore
@testable import TankardAppModel

// A rollback uninstalls the newer version, then links the older one. When it
// is stopped, fails or is quit between the two, the package is installed but
// not linked: the sheet says so, and after a quit the next launch does.

@MainActor
struct RollbackLinkTests {
    let line = "aaa 1.0 is installed but not linked, so its commands may not work in Terminal. To link it, run: brew link aaa"

    struct Rig {
        let store: AppStore
        let kegs: KegSet
        let log: CallLog
    }

    /// aaa 2.0 in use with 1.0 kept; `runner` plays brew.
    func rig(settings: AppSettings? = nil,
             _ behaviour: @escaping @Sendable (KegSet, [String]) async throws -> Int32) async -> Rig {
        let kegs = KegSet()
        kegs.insert("/usr/local/Cellar/aaa/1.0")
        kegs.insert("/usr/local/Cellar/aaa/2.0")
        let log = CallLog()
        var client = makeClient(FakeInfoRunner(log: log, info: demoIntelInfo()))
        client.fileExists = { kegs.contains($0) }
        wireRollbackIdentities(&client, exists: { kegs.contains($0) }, linkedVersion: { _ in
            kegs.contains("/usr/local/Cellar/aaa/2.0") ? "2.0" : nil
        }, versions: { _ in
            ["1.0", "2.0"].filter { kegs.contains("/usr/local/Cellar/aaa/" + $0) }
        })
        let ready = client
        let runner = FakeStreamRunner(log: log) { args, _ in try await behaviour(kegs, args) }
        let store = AppStore(deps: AppStore.Dependencies(makeClient: { ready }, streamRunner: runner, cache: nil, logURL: nil),
                             settings: settings ?? testSettings())
        await store.start()
        return Rig(store: store, kegs: kegs, log: log)
    }

    func start(_ rig: Rig) throws -> UpgradeSession {
        let id = "formula:homebrew/core/aaa"
        rig.store.restorePoints.pendingPlan = RestorePlan(steps: [
            RestoreStep(kind: .rollbackUninstall, package: id, arguments: ["uninstall", "--formula", "homebrew/core/aaa"],
                        environment: ["HOMEBREW_NO_AUTOREMOVE": "1"],
                        keg: RestoreStep.Keg(name: "aaa", version: "1.0"), removing: "2.0"),
            RestoreStep(kind: .rollbackLink, package: id, arguments: ["link", "--formula", "homebrew/core/aaa"], environment: [:]),
            RestoreStep(kind: .pin, package: id, arguments: ["pin", "--formula", "homebrew/core/aaa"], environment: [:]),
        ])
        rig.store.confirmRestore()
        return try #require(rig.store.upgrade)
    }

    @Test func aFailedLinkSaysThePackageIsNotLinked() async throws {
        let r = await rig { kegs, args in
            if args.first == "uninstall" { kegs.remove("/usr/local/Cellar/aaa/2.0") }
            return args.first == "link" ? 1 : 0
        }
        let session = try start(r)
        #expect(await waitUntil { session.isFinished })
        #expect(session.items.map(\.state) == [.done, .failed(1), .cancelled])
        #expect(session.unlinkedLines == [line])
    }

    @Test func stopNowAfterTheVersionIsGoneSaysItIsNotLinked() async throws {
        let removed = Latch()
        let r = await rig { kegs, args in
            guard args.first == "uninstall" else { return 0 }
            kegs.remove("/usr/local/Cellar/aaa/2.0")
            removed.release()
            try await sleepUntilCancelled()
            return 0
        }
        let session = try start(r)
        #expect(await waitUntil { removed.isOpen })
        session.stopNow()
        #expect(await waitUntil { session.isFinished })
        #expect(session.items[1].state == .cancelled)
        #expect(session.unlinkedLines == [line])
        #expect(session.hasProblems)
    }

    @Test func stopNowBeforeTheVersionIsGoneSaysNothing() async throws {
        let started = Latch()
        let r = await rig { _, args in
            guard args.first == "uninstall" else { return 0 }
            started.release()
            try await sleepUntilCancelled()
            return 0
        }
        let session = try start(r)
        #expect(await waitUntil { started.isOpen })
        session.stopNow()
        #expect(await waitUntil { session.isFinished })
        #expect(session.unlinkedLines.isEmpty)
        #expect(r.store.settings.defaults.data(forKey: UnlinkedRollback.key) == nil)
    }

    @Test func aFinishedRollbackSaysNothingAndLeavesNoRecord() async throws {
        let r = await rig { kegs, args in
            if args.first == "uninstall" { kegs.remove("/usr/local/Cellar/aaa/2.0") }
            return 0
        }
        let session = try start(r)
        #expect(await waitUntil { session.isFinished })
        #expect(session.items.map(\.state) == [.done, .done, .done])
        #expect(session.unlinkedLines.isEmpty)
        #expect(r.store.settings.defaults.data(forKey: UnlinkedRollback.key) == nil)
    }

    /// Fault injection: Tankard is gone while brew uninstalls. The record
    /// is on disk from the moment the uninstall starts.
    @Test func theRecordIsSavedBeforeTheUninstallEnds() async throws {
        let hold = Latch()
        let r = await rig { kegs, args in
            guard args.first == "uninstall" else { return 0 }
            await hold.wait()
            kegs.remove("/usr/local/Cellar/aaa/2.0")
            return 0
        }
        let session = try start(r)
        #expect(await waitUntil { session.items.first?.state == .running })
        #expect(r.store.settings.defaults.data(forKey: UnlinkedRollback.key) != nil)
        hold.release()
        #expect(await waitUntil { session.isFinished })
        #expect(r.store.settings.defaults.data(forKey: UnlinkedRollback.key) == nil)
    }

    @Test func quitNowMidRollbackKeepsTheRecord() async throws {
        let removed = Latch(), quit = Latch()
        let r = await rig { kegs, args in
            guard args.first == "uninstall" else { return 0 }
            kegs.remove("/usr/local/Cellar/aaa/2.0")
            removed.release()
            try await sleepUntilCancelled()
            return 0
        }
        let session = try start(r)
        #expect(await waitUntil { removed.isOpen })
        r.store.prepareToQuit(.now) { quit.release() }
        #expect(await waitUntil { quit.isOpen })
        #expect(session.isFinished)
        let data = try #require(r.store.settings.defaults.data(forKey: UnlinkedRollback.key))
        let saved = try JSONDecoder().decode([UnlinkedRollback].self, from: data)
        #expect(saved.map(\.name) == ["aaa"])
    }

    @Test func quitAfterCurrentFinishesTheRollbackAndKeepsNoRecord() async throws {
        let hold = Latch(), quit = Latch()
        let r = await rig { kegs, args in
            guard args.first == "uninstall" else { return 0 }
            await hold.wait()
            kegs.remove("/usr/local/Cellar/aaa/2.0")
            return 0
        }
        let session = try start(r)
        #expect(await waitUntil { session.items.first?.state == .running })
        r.store.prepareToQuit(.afterCurrent) { quit.release() }
        hold.release()
        #expect(await waitUntil { quit.isOpen })
        #expect(session.items.map(\.state) == [.done, .done, .done])
        #expect(r.store.settings.defaults.data(forKey: UnlinkedRollback.key) == nil)
    }

    // MARK: the next launch

    /// Launches with a record for the demo's `name`, whose keg is linked or not.
    func launch(linked: Bool, record: Data? = nil) async throws -> (AppStore, Package) {
        let probe = try await makeClient(FakeInfoRunner(log: CallLog(), info: demoIntelInfo())).status()
        let p = try #require(probe.packages.first { $0.kind == .formula && $0.kegOnly != true && $0.linked == true })
        let info = linked ? demoIntelInfo() : try Self.unlinking(p.name, demoIntelInfo())
        let settings = testSettings()
        let saved = [UnlinkedRollback(packageID: p.id, name: p.name, version: p.installedVersion, removed: "999")]
        settings.defaults.set(try record ?? JSONEncoder().encode(saved), forKey: UnlinkedRollback.key)
        let client = makeClient(FakeInfoRunner(log: CallLog(), info: info))
        let store = AppStore(deps: AppStore.Dependencies(makeClient: { client }, streamRunner: FakeStreamRunner(log: CallLog()) { _, _ in 0 },
                                                         cache: nil, logURL: nil), settings: settings)
        await store.start()
        return (store, p)
    }

    static func unlinking(_ name: String, _ info: Data) throws -> Data {
        var root = try #require(try JSONSerialization.jsonObject(with: info) as? [String: Any])
        var formulae = try #require(root["formulae"] as? [[String: Any]])
        let i = try #require(formulae.firstIndex { $0["name"] as? String == name })
        formulae[i]["linked_keg"] = NSNull()
        root["formulae"] = formulae
        return try JSONSerialization.data(withJSONObject: root)
    }

    @Test func theNextLaunchSaysWhatWasLeftUnlinked() async throws {
        let (store, p) = try await launch(linked: false)
        let want = "\(p.name) \(p.installedVersion) is installed but not linked, so its commands may not work in Terminal. To link it, run: brew link \(p.name)"
        #expect(store.unlinkedRollbackLines == [want])
        #expect(store.settings.defaults.data(forKey: UnlinkedRollback.key) == nil)
    }

    @Test func theNextLaunchSaysNothingWhenItIsLinkedNow() async throws {
        let (store, _) = try await launch(linked: true)
        #expect(store.unlinkedRollbackLines.isEmpty)
        #expect(store.settings.defaults.data(forKey: UnlinkedRollback.key) == nil)
    }

    @Test func aDamagedRecordIsDropped() async throws {
        let (store, _) = try await launch(linked: false, record: Data("{".utf8))
        #expect(store.unlinkedRollbackLines.isEmpty)
        #expect(store.settings.defaults.data(forKey: UnlinkedRollback.key) == nil)
    }
}
