import Foundation
import os
import Testing
import TankardCore
@testable import TankardAppModel

/// The Storage view: what it measures, the size history, removing a kept
/// copy, and what the sheet does. Only temporary folders.

private let foo = "cask:homebrew/cask/foo"

private final class Folder: @unchecked Sendable {
    let url: URL
    init() throws {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("tankard-storage-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
    deinit {
        chmod(url.appendingPathComponent("locked").path, 0o755)
        try? FileManager.default.removeItem(at: url)
    }
    @discardableResult
    func file(_ path: String, _ bytes: Int) throws -> String {
        let u = url.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(count: bytes).write(to: u)
        return u.path
    }
    var path: String { url.path }
}

private func diskFull() -> NSError { NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC)) }

struct FolderSizeTests {
    @Test func countsFilesOnceAndDoesNotFollowLinks() throws {
        let f = try Folder(), other = try Folder()
        try other.file("big", 5_000_000)
        let a = try f.file("a/one", 1_000_000)
        try FileManager.default.linkItem(atPath: a, toPath: f.path + "/a/same")
        try FileManager.default.createSymbolicLink(atPath: f.path + "/out", withDestinationPath: other.path)
        let s = try #require(try FolderSize.measure(f.path))
        #expect(s.bytes >= 1_000_000 && s.bytes < 1_100_000 && s.unreadable == 0, "\(s)")
        #expect(try FolderSize.measure(a)?.bytes == 1_000_000, "a file by itself")
    }

    @Test func nothingThereIsNotZero() throws {
        #expect(try FolderSize.measure("/nonexistent-\(UUID().uuidString)") == nil)
        let f = try Folder()
        #expect(try FolderSize.measure(f.path) != nil, "an empty folder is there")
    }

    @Test func aFolderThatCannotBeReadIsCountedAsUnreadable() throws {
        let f = try Folder()
        try f.file("ok", 2_000)
        try f.file("locked/secret", 9_000)
        chmod(f.path + "/locked", 0)
        let s = try #require(try FolderSize.measure(f.path))
        #expect(s.unreadable == 1 && s.bytes >= 2_000 && s.bytes < 9_000, "\(s)")
    }

    /// ~/Library/Caches/Homebrew moved to another disk and linked back.
    @Test func aLinkedFolderGivesTheRealFoldersSize() throws {
        let f = try Folder(), real = try Folder(), other = try Folder()
        try real.file("downloads/x", 3_000_000)
        try other.file("big", 5_000_000)
        try FileManager.default.createSymbolicLink(atPath: real.path + "/out", withDestinationPath: other.path)
        let link = f.path + "/Homebrew"
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: real.path)
        let direct = try #require(try FolderSize.measure(real.path))
        #expect(try FolderSize.measure(link) == direct)
        #expect(direct.bytes >= 3_000_000 && direct.bytes < 3_100_000, "a link inside is only a link: \(direct)")
    }

    @Test func aLinkThatLeadsNowhereIsUnreadable() throws {
        let f = try Folder()
        try FileManager.default.createSymbolicLink(atPath: f.path + "/gone", withDestinationPath: f.path + "/unplugged")
        #expect(try FolderSize.measure(f.path + "/gone") == FolderSize(bytes: 0, unreadable: 1))
        try f.file("locked/x", 9_000)
        try FileManager.default.createSymbolicLink(atPath: f.path + "/shut", withDestinationPath: f.path + "/locked")
        chmod(f.path + "/locked", 0)
        #expect(try FolderSize.measure(f.path + "/shut") == FolderSize(bytes: 0, unreadable: 1))
    }

    @Test func cancellingStopsIt() async throws {
        let f = try Folder()
        try f.file("a", 1)
        let t = Task.detached { () -> FolderSize? in
            while !Task.isCancelled { await Task.yield() }
            return try FolderSize.measure(f.path)
        }
        t.cancel()
        await #expect(throws: CancellationError.self) { try await t.value }
    }
}

struct StorageMeterTests {
    private func package(_ name: String, _ kind: PackageKind = .formula, bytes: Int64?, versions: [String] = ["1.0"]) throws -> Package {
        var p = Package.command(name)
        p.id = "\(kind == .cask ? "cask" : "formula"):\(name)"
        p.name = name
        p.fullName = name
        p.kind = kind
        p.installedVersions = versions
        p.installedVersion = versions.last ?? ""
        p.diskBytes = bytes
        return p
    }
    private func meter(_ packages: [Package], cellar: String = "/none", cache: String? = "/none", kept: KeptApps? = nil, safety: [URL] = [],
                       measure: @escaping StorageMeter.Measure = { try FolderSize.measure($0) }) -> StorageMeter {
        StorageMeter(packages: packages, cellar: cellar, cachePath: { cache }, kept: kept, safetyRoots: safety, measure: measure)
    }

    @Test func packagesAreBiggestFirstAndAMissingSizeIsSaid() async throws {
        let m = meter([try package("small", .cask, bytes: 10), try package("big", .cask, bytes: 500), try package("odd", .cask, bytes: nil),
                       try package("cli", bytes: 7)])
        let g = try await m.group(.apps)
        #expect(g.items.map(\.name) == ["big", "small", "odd"])
        #expect(g.bytes == 510 && g.isPartial)
        #expect(g.items.map(\.packageID) == ["cask:big", "cask:small", "cask:odd"])
        let cli = try await m.group(.packages)
        #expect(cli.bytes == 7 && !cli.isPartial)
    }

    /// brew's size of a formula is that of all its installed versions.
    @Test func oldVersionsAreTakenOutOfTheirPackageAndListedApart() async throws {
        let f = try Folder()
        try f.file("xz/5.0/lib", 400_000)
        let m = meter([try package("xz", bytes: 1_000_000, versions: ["5.0", "5.8"])], cellar: f.path)
        let g = try await m.group(.packages)
        let old = try #require(g.oldVersions.first)
        #expect(old.name == "xz" && old.detail == "5.0" && old.packageID == "formula:xz")
        #expect(g.oldBytes >= 400_000 && g.oldBytes < 410_000)
        #expect(g.items.first?.bytes == 1_000_000 - g.oldBytes)
        #expect(g.bytes == 1_000_000 && !g.isPartial, "nothing is counted twice")
    }

    @Test func anOldVersionThatCannotBeReadIsSaid() async throws {
        let f = try Folder()
        try f.file("locked/5.0/lib", 400_000)
        chmod(f.path + "/locked/5.0", 0)
        defer { chmod(f.path + "/locked/5.0", 0o755) }
        let g = try await meter([try package("locked", bytes: 1_000_000, versions: ["5.0", "5.8"])], cellar: f.path).group(.packages)
        #expect(g.isPartial && g.oldVersions.first?.partial == true && g.bytes == 1_000_000)
    }

    @Test func theCacheIsMeasuredAndAnUnknownOneIsNotZero() async throws {
        let f = try Folder()
        try f.file("downloads/x", 30_000)
        let g = try await meter([], cache: f.path).group(.cache)
        #expect(try #require(g.bytes) >= 30_000 && !g.isPartial && g.items.first?.path == f.path)
        let none = try await meter([], cache: "/nonexistent-\(UUID().uuidString)").group(.cache)
        #expect(none.bytes == 0 && !none.isPartial, "no downloads yet")
        let link = f.path + "/link"
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: f.path + "/unplugged")
        let gone = try await meter([], cache: link).group(.cache)
        #expect(gone.bytes == nil && gone.isPartial, "linked to a disk that isn't there")
        let unknown = try await meter([], cache: nil).group(.cache)
        #expect(unknown.bytes == nil && unknown.isPartial, "brew didn't say where it is")
    }

    @Test func keptCopiesAreListedWithWhyTheyCannotGo() async throws {
        let r = try KeptRig(), k = r.kept()
        try r.upgrade(k, from: "1.0", to: "2.0")
        let g = try await meter([], kept: k).group(.kept)
        let i = try #require(g.items.first)
        #expect(i.name == "Foo" && i.detail == "1.0" && i.keptID == k.list().first?.id && i.refusal == nil && !i.appMissing)
        #expect(try #require(i.bytes) > 0)
        _ = try k.prepare(r.request("2.0"))
        #expect(try await meter([], kept: k).group(.kept).items.first { $0.detail == "2.0" }?.refusal == .inUse)
        try FileManager.default.removeItem(atPath: r.app)
        #expect(try await meter([], kept: k).group(.kept).items.first?.appMissing == true)
    }

    @Test func aKeptFolderThatCannotBeReadIsSaid() async throws {
        let r = try KeptRig(), k = r.kept()
        try r.upgrade(k, from: "1.0", to: "2.0")
        chmod(r.root.path, 0)
        defer { chmod(r.root.path, 0o755) }
        let g = try await meter([], kept: k).group(.kept)
        #expect(g.folderUnreadable && g.bytes == nil && g.isPartial)
    }

    /// Each folder counts, with a readable app in it or not.
    @Test func safetyCopiesCanOnlyBeLookedAt() async throws {
        let f = try Folder()
        let id = UUID().uuidString
        try f.file("\(id)/Bar.app/Contents/x", 20_000)
        try f.file("\(UUID().uuidString)/.copying", 0)
        let g = try await meter([], safety: [f.url, URL(fileURLWithPath: "/nonexistent-\(UUID().uuidString)")]).group(.safety)
        #expect(g.items.count == 2 && !g.isPartial)
        let bar = try #require(g.items.first)
        #expect(bar.name == "Bar" && bar.path == f.path + "/\(id)/Bar.app" && bar.keptID == nil && bar.packageID == nil)
    }

    @Test func theTotalSaysWhenSomethingIsMissing() {
        let a = StorageGroup(kind: .apps, items: [StorageItem(id: "a", name: "a", bytes: 5)])
        let b = StorageGroup(kind: .cache, items: [StorageItem(id: "b", name: "b", bytes: nil)])
        #expect(StorageMeter.total([a]) == (5, false))
        #expect(StorageMeter.total([a, b]) == (5, true))
    }

    @Test func cancellingStopsTheMeasuring() async throws {
        let started = Latch()
        let m = meter([], cache: "/x", measure: { _ in
            started.release()
            while !Task.isCancelled { usleep(1000) }
            throw CancellationError()
        })
        let t = Task { try await m.group(.cache) }
        #expect(await waitUntil(timeout: .seconds(5)) { started.isOpen })
        t.cancel()
        await #expect(throws: CancellationError.self) { try await t.value }
    }
}

struct KeptAppRemovalTests {
    private func upgraded() throws -> (KeptRig, KeptApps, KeptApp) {
        let r = try KeptRig(), k = r.kept()
        try r.upgrade(k, from: "1.0", to: "2.0")
        return (r, k, try #require(k.list().first))
    }

    @Test func removingDeletesTheCopyAndNothingElse() throws {
        let (r, k, c) = try upgraded()
        #expect(k.remove(c.id, recorded: "2.0") == .removed)
        #expect(r.folders.isEmpty && k.list().isEmpty && r.version() == "2.0")
        #expect(k.remove(c.id, recorded: "2.0") == .refused(.gone))
    }

    @Test func aCopyInUseIsNeverRemoved() async throws {
        let (r, k, c) = try upgraded()
        // An upgrade that reuses the copy, then one whose result isn't known.
        try r.install("1.0")
        _ = try k.prepare(r.request("1.0"))
        #expect(k.remove(c.id, recorded: "1.0") == .refused(.inUse))
        let (r2, k2, _) = try upgraded()
        guard case .copied(let pending) = try k2.prepare(r2.request("2.0")) else { Issue.record("no copy"); return }
        try r2.orphanCopies()
        #expect(r2.kept().remove(pending.id, recorded: "2.0") == .refused(.inUse), "not settled")
        #expect(r2.kept().list().count == 2)
    }

    /// Asked for in the middle of a put-back, at the last look before the swap.
    @Test func aPutBackKeepsItsCopy() async throws {
        let (r, k, c) = try upgraded()
        let seen = OSAllocatedUnfairLock(initialState: [KeptApps.RemovalOutcome]())
        let out = await k.putBack(c, recorded: "2.0") {
            let o = k.remove(c.id, recorded: "2.0")
            seen.withLock { $0.append(o) }
            return false
        }
        #expect(out == .done(newerLeftAt: nil) && r.version() == "1.0")
        #expect(seen.withLock { $0 } == Array(repeating: .refused(.inUse), count: 3))
        #expect(k.remove(c.id, recorded: "2.0") == .refused(.putBack), "it says which version is really there")
        #expect(k.remove(c.id, recorded: nil) == .refused(.putBack), "nor when Homebrew's record isn't known (another Homebrew's)")
        #expect(k.list().count == 1)
    }

    /// And the other way round: a put-back that starts while it is removed.
    @Test func aPutBackDoesNotStartOnACopyBeingRemoved() async throws {
        let (r, k, c) = try upgraded()
        _ = k.remove(c.id, recorded: "2.0")
        #expect(await k.putBack(c, recorded: "2.0") { false } == .unchanged(.copyDamaged))
        #expect(r.version() == "2.0" && r.apps == ["Foo.app"])
    }

    @Test func aCutOffPutBackKeepsItsCopyUntilItIsSortedOut() async throws {
        let (r, k, c) = try upgraded()
        r.fail(.swap)
        r.fail(.remove)
        _ = await k.putBack(c, recorded: "2.0") { false }
        r.heal()
        try r.orphanJournals()
        let next = r.kept()
        #expect(next.remove(c.id, recorded: "2.0") == .refused(.unfinishedPutBack))
        let other = try #require(r.apps.first { $0 != "Foo.app" })
        try FileManager.default.removeItem(atPath: (r.app as NSString).deletingLastPathComponent + "/" + other)
        #expect(next.remove(c.id, recorded: "2.0") == .removed, "without a relaunch")
    }

    @Test(arguments: KeptRig.Fault.allCases)
    func whenItCannotBeSetAsideNothingChanges(_ fault: KeptRig.Fault) throws {
        let (r, k, c) = try upgraded()
        let before = r.folders
        r.fail(.move, fault)
        guard case .failed = k.remove(c.id, recorded: "2.0") else { Issue.record("not failed"); return }
        #expect(r.folders == before && k.list().map(\.id) == [c.id])
        r.heal()
        #expect(k.remove(c.id, recorded: "2.0") == .removed, "it can be tried again")
    }

    /// Half deleted: never offered again, by this Tankard or the next; the
    /// rest goes at the next settle.
    @Test(arguments: KeptRig.Fault.allCases)
    func aHalfDeletedCopyIsNoLongerKept(_ fault: KeptRig.Fault) throws {
        let (r, k, c) = try upgraded()
        r.fail(.remove, fault, partial: true)
        guard case .partly(let left, _) = k.remove(c.id, recorded: "2.0") else { Issue.record("not partly"); return }
        #expect(FileManager.default.fileExists(atPath: left))
        #expect(k.list().isEmpty && r.kept().list().isEmpty)
        #expect(try k.stored(recorded: [:]).map(\.isRemnant) == [true], "it still uses space")
        r.heal()
        _ = r.settle(k, "2.0")
        #expect(r.folders.isEmpty && r.version() == "2.0")
    }

    /// Removing needs no room: a full disk is when people do it.
    @Test func aFullDiskDoesNotStopIt() throws {
        let (r, k, c) = try upgraded()
        r.fail(.write, .diskFull)
        r.fail(.copy, .diskFull)
        #expect(k.remove(c.id, recorded: "2.0") == .removed && r.folders.isEmpty)
    }
}

@MainActor
struct StorageHistoryTests {
    private func record(_ n: Int) -> StorageRecord {
        StorageRecord(date: Date(timeIntervalSince1970: Double(n) * 1000), bytes: Int64(n), automatic: n % 2 == 0)
    }

    @Test func keepsTheLastFiftyOldestFirst() throws {
        let f = try Folder(), url = f.url.appendingPathComponent("storage.json")
        let h = StorageHistory(url: url)
        for n in 1...53 { h.record(record(n)) }
        #expect(h.records.map(\.bytes) == (4...53).map(Int64.init))
        #expect(StorageHistory(url: url).records == h.records)
    }

    @Test func aFullDiskLosesNothingAndTheNextSaveCatchesUp() throws {
        let f = try Folder(), url = f.url.appendingPathComponent("storage.json")
        StorageHistory(url: url).record(record(1))
        let before = try Data(contentsOf: url)
        let full = OSAllocatedUnfairLock(initialState: true)
        let h = StorageHistory(url: url) { d, u in
            if full.withLock({ $0 }) { throw diskFull() }
            try d.write(to: u, options: .atomic)
        }
        h.record(record(2))
        #expect(try Data(contentsOf: url) == before, "the file is as it was")
        #expect(h.records.map(\.bytes) == [1, 2])
        full.withLock { $0 = false }
        h.record(record(3))
        #expect(StorageHistory(url: url).records.map(\.bytes) == [1, 2, 3])
    }

    @Test func aDamagedFileIsSetAsideNotOverwritten() throws {
        let f = try Folder(), url = f.url.appendingPathComponent("storage.json")
        let damaged = Data("[{\"bytes\": 12".utf8)
        try damaged.write(to: url)
        let h = StorageHistory(url: url)
        #expect(h.records.isEmpty)
        h.record(record(1))
        #expect(StorageHistory(url: url).records.map(\.bytes) == [1])
        let names = try FileManager.default.contentsOfDirectory(atPath: f.path)
        let aside = try #require(names.first { $0.contains("unreadable") })
        #expect(try Data(contentsOf: f.url.appendingPathComponent(aside)) == damaged)
    }

    @Test func oneDamagedRecordCostsOnlyItself() throws {
        let f = try Folder(), url = f.url.appendingPathComponent("storage.json")
        let h = StorageHistory(url: url)
        h.record(record(1))
        h.record(record(2))
        var list = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [[String: Any]])
        list[0]["bytes"] = "lots"
        try JSONSerialization.data(withJSONObject: list).write(to: url)
        #expect(StorageHistory(url: url).records.map(\.bytes) == [2])
    }

    @Test func aFileThatCannotBeReadIsNotReplaced() throws {
        let f = try Folder(), url = f.url.appendingPathComponent("storage.json")
        StorageHistory(url: url).record(record(1))
        chmod(url.path, 0)
        let h = StorageHistory(url: url)
        h.record(record(2))
        chmod(url.path, 0o644)
        #expect(StorageHistory(url: url).records.map(\.bytes) == [1])
        h.record(record(3))
        #expect(StorageHistory(url: url).records.map(\.bytes) == [1, 2, 3])
    }

    /// Two running Tankards: neither drops the other's.
    @Test func anotherTankardsRecordsStay() throws {
        let f = try Folder(), url = f.url.appendingPathComponent("storage.json")
        let a = StorageHistory(url: url), b = StorageHistory(url: url)
        a.record(record(1))
        b.record(record(2))
        #expect(StorageHistory(url: url).records.map(\.bytes) == [1, 2])
    }
}

@MainActor
struct StorageStoreTests {
    private struct Setup { let store: AppStore; let rig: KeptRig; let kept: KeptApps }

    private func setup(measure: (@Sendable (String) throws -> FolderSize?)? = { _ in FolderSize(bytes: 1000) }, pace: Double = 0) async throws -> Setup {
        let rig = try KeptRig(), kept = rig.kept()
        try rig.upgrade(kept, from: "1.0", to: "2.0")
        var deps = Demo.dependencies(.arm64, pace: pace)
        deps.appManagementGate = false
        deps.keptApps = kept
        deps.measureFolder = measure
        let store = AppStore(deps: deps, settings: testSettings())
        store.autoUpdate.conditions = QuitFakeConditions(apps: [])
        await store.start()
        #expect(await waitUntil { store.refreshTask == nil && store.insights.sizesState == .idle && store.insights.sizes != nil })
        await store.keptAppsTask?.value
        return Setup(store: store, rig: rig, kept: kept)
    }

    private func opened(_ s: Setup) async -> StorageStore {
        s.store.openStorage()
        #expect(await waitUntil { !s.store.storage.isMeasuring })
        return s.store.storage
    }

    @Test func openingMeasuresEveryGroupBiggestFirst() async throws {
        let s = try await setup(), g = await opened(s)
        #expect(g.isShowing && s.store.isSheetPresented)
        #expect(Set(g.groups.map(\.kind)) == Set(StorageGroup.Kind.allCases))
        let sizes = g.groups.map { $0.bytes ?? -1 }
        #expect(sizes == sizes.sorted(by: >) && sizes.first ?? 0 > 0, "\(sizes)")
        #expect(g.cleanUp != .measuring && g.cleanUp != .unknown)
        s.store.dismissPresentations()
        #expect(!g.isShowing && !s.store.isSheetPresented)
    }

    /// With "Keep the previous version" on, Clean Up leaves old versions, so
    /// the line under Download cache mustn't count them in.
    @Test func theCleanUpLineSaysWhetherOldVersionsGo() async throws {
        let s = try await setup()
        for keep in [false, true] {
            s.store.restorePoints.settings.keepPreviousVersion = keep
            let g = await opened(s)
            guard case .frees(_, let oldStay) = g.cleanUp else { Issue.record("\(g.cleanUp)"); return }
            #expect(oldStay == keep)
            s.store.closeStorage()
        }
    }

    @Test func closingStopsTheMeasuring() async throws {
        let started = Latch(), stopped = Latch()
        let s = try await setup(measure: { _ in
            started.release()
            while !Task.isCancelled { usleep(1000) }
            stopped.release()
            throw CancellationError()
        })
        s.store.openStorage()
        #expect(await waitUntil(timeout: .seconds(5)) { started.isOpen })
        s.store.closeStorage()
        #expect(await waitUntil(timeout: .seconds(5)) { stopped.isOpen })
        #expect(await waitUntil { !s.store.storage.isMeasuring })
        #expect(!s.store.storage.isShowing)
    }

    @Test func aPackageIsSelectedInInstalled() async throws {
        let s = try await setup(), g = await opened(s)
        s.store.search = "nothing matches this"
        let i = try #require(g.groups.first { $0.kind == .apps }?.items.first)
        s.store.showFromStorage(i)
        #expect(!g.isShowing && s.store.tab == .installed && s.store.selection == i.packageID && s.store.search.isEmpty)
    }

    @Test func cleanUpOpensItsSheetOnceThisOneHasClosed() async throws {
        let s = try await setup(), g = await opened(s)
        s.store.cleanUpFromStorage()
        #expect(!g.isShowing && !s.store.showCleanupSheet)
        s.store.storageSheetClosed()
        #expect(s.store.showCleanupSheet)
        s.store.showCleanupSheet = false
        s.store.storageSheetClosed()
        #expect(!s.store.showCleanupSheet, "once")
    }

    @Test func aCopyIsRemovedOnlyAfterAYesAndRestorePointsForgetsIt() async throws {
        let s = try await setup(), g = await opened(s)
        let item = try #require(g.groups.first { $0.kind == .kept }?.items.first)
        #expect(s.store.keptApps.copies.count == 1)
        s.store.requestKeptRemoval(item)
        s.store.cancelKeptRemoval()
        await s.store.confirmKeptRemoval()
        #expect(s.kept.list().count == 1, "cancelled")
        s.store.requestKeptRemoval(item)
        #expect(g.pendingRemoval == item && s.kept.list().count == 1)
        await s.store.confirmKeptRemoval()
        #expect(s.kept.list().isEmpty && s.store.keptApps.copies.isEmpty, "no Put Back is offered")
        #expect(g.groups.first { $0.kind == .kept }?.items.isEmpty == true && g.problem == nil && !g.isRemoving)
        #expect(s.rig.version() == "2.0")
    }

    @Test func aRemovalThatFailsSaysSoAndAnInUseCopyIsRefused() async throws {
        let s = try await setup(), g = await opened(s)
        let item = try #require(g.groups.first { $0.kind == .kept }?.items.first)
        s.rig.fail(.move, .notPermitted)
        s.store.requestKeptRemoval(item)
        await s.store.confirmKeptRemoval()
        #expect(g.problem?.contains("Foo") == true && s.store.keptApps.copies.count == 1)
        s.rig.heal()
        s.rig.fail(.remove)
        s.store.requestKeptRemoval(item)
        await s.store.confirmKeptRemoval()
        #expect(g.problem != nil && s.store.keptApps.copies.isEmpty, "half gone is not offered")
        s.store.putBackRunning = true
        s.store.requestKeptRemoval(item)
        #expect(g.pendingRemoval == nil, "not while Homebrew is busy")
        s.store.putBackRunning = false
        var used = item
        used.refusal = .inUse
        s.store.requestKeptRemoval(used)
        #expect(g.pendingRemoval == nil)
    }

    @Test func anUpgradeRunRecordsTheTotal() async throws {
        let s = try await setup()
        #expect(s.store.storage.history.records.isEmpty, "a launch is no run")
        let p = try #require(s.store.packages.first { $0.isManualUpgradeTarget && $0.kind == .formula })
        await s.store.startSession(.upgrade, packages: [p], skipGate: true)
        #expect(await waitUntil { s.store.storage.history.records.count == 1 })
        let r = try #require(s.store.storage.history.records.first)
        #expect(r.bytes > 0 && !r.automatic && !r.partial)
        await s.store.refresh(manual: false)
        #expect(await waitUntil { s.store.refreshTask == nil && s.store.insights.sizesState == .idle })
        await s.store.storage.recording?.value
        #expect(s.store.storage.history.records.count == 1, "one per run")
        // The same total as the sheet's.
        let g = await opened(s)
        #expect(g.total.bytes == r.bytes)
    }

    @Test func aRealAutomaticRunRecordsTheTotal() async throws {
        let s = try await setup()
        let p = try #require(s.store.packages.first { $0.isManualUpgradeTarget && $0.kind == .formula })
        s.store.autoUpdate.settings.enabled = true
        s.store.autoUpdate.settings.defaults.set([p.name], forKey: "autoUpdateOnly")
        let run = try #require(await s.store.autoUpdate.run(store: s.store, notifier: nil))
        #expect(run.upgraded.map(\.name) == [p.name])
        #expect(await waitUntil(timeout: .seconds(10)) { s.store.storage.history.records.count == 1 })
        #expect(s.store.storage.history.records.first?.automatic == true)
    }

    @Test func anAutomaticRunIsMarkedAndSomethingUnreadableToo() async throws {
        let s = try await setup(measure: { _ in FolderSize(bytes: 10, unreadable: 1) })
        s.store.noteUpgradeRunForStorage(automatic: true)
        await s.store.refresh(manual: false)
        #expect(await waitUntil { s.store.storage.history.records.count == 1 })
        #expect(s.store.storage.history.records.first?.automatic == true && s.store.storage.history.records.first?.partial == true)
    }

    @Test func otherRunsAndTheDemoRecordNothing() async throws {
        let s = try await setup(measure: nil)
        s.store.noteUpgradeRunForStorage(automatic: false)
        await s.store.refresh(manual: false)
        #expect(await waitUntil { s.store.refreshTask == nil && s.store.insights.sizesState == .idle })
        await s.store.storage.recording?.value
        #expect(s.store.storage.history.records.isEmpty)
        #expect(AppStore.Dependencies.live().storageHistoryURL?.lastPathComponent == "storage-history.json")
        #expect(AppStore.Dependencies.live().measureFolder != nil)
    }
}
