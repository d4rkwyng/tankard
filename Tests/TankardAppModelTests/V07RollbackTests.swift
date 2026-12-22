import Foundation
import Observation
import Testing
import TankardCore
@testable import TankardAppModel

/// A formula/cask at `version`, with every kept keg in `kegs`.
private func at(_ name: String, _ version: String, kegs: [String]? = nil, kind: PackageKind = .formula,
                pinned: Bool = false, kegOnly: Bool? = nil, deps: [String] = []) -> Package {
    var p = pkg(name, kind: kind, outdated: false, pinned: pinned, deps: deps)
    p.installedVersion = version
    p.installedVersions = kegs ?? [version]
    p.kegOnly = kegOnly
    return p
}

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

@MainActor
struct RestorePointStorageTests {
    func tempDir() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("tankard-rp-\(UUID().uuidString)", isDirectory: true)
    }

    @Test func savesLoadsAndCapsAtTwenty() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = RestorePointStore(directory: dir, settings: RollbackSettings(defaults: freshDefaults()))
        for i in 0..<(RestorePointStore.maxPoints + 5) {
            store.save(RestorePoint.capture([at("xz", "5.8.\(i)")], at: t0.addingTimeInterval(Double(i)), reason: .upgrade))
        }
        // The cap itself is pinned, not just derived from the constant.
        #expect(RestorePointStore.maxPoints == 20)
        #expect(store.points.count == RestorePointStore.maxPoints)
        #expect(store.points.first?.createdAt == t0.addingTimeInterval(Double(RestorePointStore.maxPoints + 4)))
        let files = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".json") }
        #expect(files.count == RestorePointStore.maxPoints)
        let again = RestorePointStore(directory: dir, settings: RollbackSettings(defaults: freshDefaults()))
        #expect(again.points == store.points)
        // Oldest dropped: the first five versions are gone.
        #expect(!again.points.contains { $0.packages.first?.version == "5.8.0" })
        again.delete(again.points[0].id)
        #expect(RestorePointStore(directory: dir, settings: RollbackSettings(defaults: freshDefaults())).points.count == RestorePointStore.maxPoints - 1)
    }

    /// Deleting is checked by which point survives, in memory and on disk.
    @Test func deleteRemovesTheChosenPointAndKeepsTheOthers() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = RestorePointStore(directory: dir, settings: RollbackSettings(defaults: freshDefaults()))
        let saved = (0..<5).map { i in
            store.save(RestorePoint.capture([at("xz", "5.8.\(i)")], at: t0.addingTimeInterval(Double(i)), reason: .upgrade))
        }
        let victim = saved[2]
        store.delete(victim.id)
        let expected = [saved[4], saved[3], saved[1], saved[0]].map(\.id)
        #expect(store.points.map(\.id) == expected)
        #expect(!FileManager.default.fileExists(atPath: RestorePointStore.fileURL(victim, in: dir).path))
        for p in saved where p.id != victim.id {
            #expect(FileManager.default.fileExists(atPath: RestorePointStore.fileURL(p, in: dir).path), "\(p.packages.first?.version ?? "?")")
        }
        let again = RestorePointStore(directory: dir, settings: RollbackSettings(defaults: freshDefaults()))
        #expect(again.points.map(\.id) == expected)
    }

    /// A failed write must not delete the points it was making room for.
    @Test func failedWriteKeepsTheEvictedPointOnDisk() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = RestorePointStore(directory: dir, settings: RollbackSettings(defaults: freshDefaults()))
        let saved = (0..<RestorePointStore.maxPoints).map { i in
            store.save(RestorePoint.capture([at("xz", "5.8.\(i)")], at: t0.addingTimeInterval(Double(i)), reason: .upgrade))
        }
        let oldest = saved[0]
        // The next point's file name is taken by a directory, so its atomic write fails.
        let newest = RestorePoint.capture([at("xz", "6.0")], at: t0.addingTimeInterval(1000), reason: .upgrade)
        try FileManager.default.createDirectory(at: RestorePointStore.fileURL(newest, in: dir), withIntermediateDirectories: true)
        store.save(newest)
        #expect(FileManager.default.fileExists(atPath: RestorePointStore.fileURL(oldest, in: dir).path),
                "the oldest point's file survives a failed write")
        for p in saved {
            #expect(FileManager.default.fileExists(atPath: RestorePointStore.fileURL(p, in: dir).path))
        }
        // A relaunch still loads every point that was saved before the failed write.
        let again = RestorePointStore(directory: dir, settings: RollbackSettings(defaults: freshDefaults()))
        #expect(again.points.map(\.id) == saved.reversed().map(\.id))
    }

    private func fixedID(_ n: Int) -> UUID {
        UUID(uuidString: "00000000-0000-0000-0000-" + String(format: "%012d", n))!
    }

    private func fileName(_ id: UUID) -> String { "restore-point-\(id.uuidString).json" }

    /// Every entry in `dir` by name (a blocking directory or a stray file included), sorted.
    private func diskNames(_ dir: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()
    }

    private func names(_ ids: [UUID], extra: [String] = []) -> [String] {
        (ids.map(fileName) + extra).sorted()
    }

    private func blockWrite(of p: RestorePoint, in dir: URL) throws {
        try FileManager.default.createDirectory(at: RestorePointStore.fileURL(p, in: dir), withIntermediateDirectories: true)
    }

    /// Rework 1: a failed save leaves memory as it was, so the next save evicts the right file.
    @Test func failedSaveThenSuccessfulSaveEvictsTheOldestPersistedPoint() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = RestorePointStore(directory: dir, settings: RollbackSettings(defaults: freshDefaults()))
        let a = (1...RestorePointStore.maxPoints).map { i in
            store.save(RestorePoint(id: fixedID(i), createdAt: t0.addingTimeInterval(Double(i)), reason: .upgrade,
                                    packages: [], taps: []))
        }
        let b = RestorePoint(id: fixedID(100), createdAt: t0.addingTimeInterval(1000), reason: .upgrade, packages: [], taps: [])
        try blockWrite(of: b, in: dir)
        store.save(b)
        #expect(store.points.map(\.id) == a.reversed().map(\.id), "a failed save leaves memory unchanged")
        let c = RestorePoint(id: fixedID(101), createdAt: t0.addingTimeInterval(2000), reason: .upgrade, packages: [], taps: [])
        store.save(c)
        // A1 (the oldest on disk) goes; A2...A20 and C stay; B never reached disk.
        let expected = [c.id] + a.dropFirst().reversed().map(\.id)
        #expect(store.points.map(\.id) == expected)
        #expect(try diskNames(dir) == names(expected, extra: [fileName(b.id)]))  // B's blocking directory stays
        #expect(RestorePointStore(directory: dir, settings: RollbackSettings(defaults: freshDefaults())).points.map(\.id) == expected)
    }

    /// Rework 1: equal timestamps order by id, so which point is evicted never depends on arrival or directory order.
    @Test func equalTimestampsEvictByIdNotByArrival() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = RestorePointStore(directory: dir, settings: RollbackSettings(defaults: freshDefaults()))
        // Arrive in descending id order; the 21st arrival has the smallest id.
        for n in stride(from: RestorePointStore.maxPoints + 1, through: 1, by: -1) {
            store.save(RestorePoint(id: fixedID(n), createdAt: t0, reason: .upgrade, packages: [], taps: []))
        }
        let expected = (1...RestorePointStore.maxPoints).map(fixedID)
        #expect(store.points.map(\.id) == expected)
        #expect(try diskNames(dir) == names(expected))
        // Two loads agree (the enumeration order of the directory cannot be forced from a test).
        let l1 = RestorePointStore(directory: dir, settings: RollbackSettings(defaults: freshDefaults())).points.map(\.id)
        let l2 = RestorePointStore(directory: dir, settings: RollbackSettings(defaults: freshDefaults())).points.map(\.id)
        #expect(l1 == expected)
        #expect(l1 == l2)
    }

    /// Rework 1 GUARD: after any mix of good and failing saves the survivors are the newest N by
    /// (createdAt desc, id), in memory and on disk, and nothing newer than the oldest survivor was ever deleted.
    @Test func survivorsAreAlwaysTheNewestPersistedPoints() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = RestorePointStore(directory: dir, settings: RollbackSettings(defaults: freshDefaults()))
        func before(_ x: RestorePoint, _ y: RestorePoint) -> Bool {
            x.createdAt != y.createdAt ? x.createdAt > y.createdAt : x.id.uuidString < y.id.uuidString
        }
        var model: [RestorePoint] = []
        var everSaved: [RestorePoint] = []
        var blocked: [String] = []
        var seed: UInt64 = 12345
        for step in 1...80 {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            // Few distinct timestamps: ties and out-of-order arrivals both happen.
            let p = RestorePoint(id: fixedID(step), createdAt: t0.addingTimeInterval(Double((seed >> 33) % 30)),
                                 reason: .upgrade, packages: [], taps: [])
            let fails = (seed >> 20) % 3 == 0
            if fails { try blockWrite(of: p, in: dir); blocked.append(fileName(p.id)) }
            store.save(p)
            if !fails {
                everSaved.append(p)
                model = Array((model + [p]).sorted(by: before).prefix(RestorePointStore.maxPoints))
            }
            #expect(store.points.map(\.id) == model.map(\.id), "memory, step \(step)")
            #expect(try diskNames(dir) == names(model.map(\.id), extra: blocked), "disk, step \(step)")
        }
        let oldest = try #require(model.last)
        for gone in everSaved where !model.contains(where: { $0.id == gone.id }) {
            #expect(before(oldest, gone), "a deleted point is older than every survivor")
        }
    }

    // Rework 2: eviction deletes exactly the regular, canonically named file it read.

    private func mk(_ n: Int, _ t: Double) -> RestorePoint {
        RestorePoint(id: fixedID(n), createdAt: t0.addingTimeInterval(t), reason: .upgrade, packages: [], taps: [])
    }
    private func put(_ p: RestorePoint, as name: String, in dir: URL) throws {
        try StatusReport.jsonEncoder().encode(p).write(to: dir.appendingPathComponent(name))
    }
    private func filled(_ count: Int, in dir: URL) -> (RestorePointStore, [RestorePoint]) {
        let store = RestorePointStore(directory: dir, settings: RollbackSettings(defaults: freshDefaults()))
        return (store, (1...count).map { store.save(mk($0, Double($0))) })
    }

    @Test func aRenamedFileIsNeverTheEvictionTarget() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (store, a) = filled(RestorePointStore.maxPoints, in: dir)
        // The old point Z sits in x.json; a newer point N sits in Z's canonical file name.
        let z = mk(200, 0.5), n = mk(201, 500)
        try put(z, as: "x.json", in: dir)
        try put(n, as: fileName(z.id), in: dir)
        let p = mk(300, 1000)
        store.save(p)
        let expected = [p.id] + a.dropFirst().reversed().map(\.id)
        #expect(try diskNames(dir) == names(expected, extra: ["x.json", fileName(z.id)]))
        #expect(store.points.map(\.id) == expected)
        let kept = try StatusReport.jsonDecoder().decode(RestorePoint.self, from: Data(contentsOf: dir.appendingPathComponent(fileName(z.id))))
        #expect(kept.id == n.id, "Z's file name still holds the newer point")
    }

    @Test func aDuplicateIdKeepsTheCanonicalFile() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (store, a) = filled(RestorePointStore.maxPoints - 1, in: dir)
        let x = mk(200, 500)
        store.save(x)
        try put(mk(200, 0.5), as: "copy.json", in: dir)  // a stale copy of X's id, older
        let p = mk(300, 1000)
        store.save(p)
        let expected = [p.id, x.id] + a.dropFirst().reversed().map(\.id)
        #expect(try diskNames(dir) == names(expected, extra: ["copy.json"]))
        #expect(store.points.map(\.id) == expected)
        #expect(store.points.first { $0.id == x.id }?.createdAt == x.createdAt)
    }

    @Test func aDirectoryNamedLikeAPointSurvivesWithItsContents() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (store, a) = filled(RestorePointStore.maxPoints, in: dir)
        let z = mk(200, 0.5)
        try put(z, as: "z.json", in: dir)
        let trap = dir.appendingPathComponent(fileName(z.id), isDirectory: true)
        try FileManager.default.createDirectory(at: trap, withIntermediateDirectories: true)
        try Data("keep".utf8).write(to: trap.appendingPathComponent("inside.txt"))
        let p = mk(300, 1000)
        store.save(p)
        #expect(try diskNames(dir) == names([p.id] + a.dropFirst().map(\.id), extra: ["z.json", fileName(z.id)]))
        #expect(FileManager.default.fileExists(atPath: trap.appendingPathComponent("inside.txt").path))
    }

    @Test func aSymlinkEntryIsNeitherCountedNorRemoved() throws {
        let dir = tempDir(), outside = tempDir()
        defer { try? FileManager.default.removeItem(at: dir); try? FileManager.default.removeItem(at: outside) }
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        let (store, a) = filled(RestorePointStore.maxPoints - 1, in: dir)
        let s = mk(200, 0.5)
        let target = outside.appendingPathComponent("target.json")
        try StatusReport.jsonEncoder().encode(s).write(to: target)
        try FileManager.default.createSymbolicLink(at: dir.appendingPathComponent(fileName(s.id)), withDestinationURL: target)
        let p = mk(300, 1000)
        store.save(p)
        // 19 + P = 20: nothing is evicted, the link stays, its target is untouched.
        #expect(try diskNames(dir) == names([p.id] + a.reversed().map(\.id), extra: [fileName(s.id)]))
        #expect(FileManager.default.fileExists(atPath: target.path))
        #expect(store.points.map(\.id) == [p.id] + a.reversed().map(\.id))
    }

    @Test func aSymlinkedRestorePointsDirectoryIsNotPruned() throws {
        let real = tempDir(), link = tempDir()
        defer { try? FileManager.default.removeItem(at: real); try? FileManager.default.removeItem(at: link) }
        let (_, a) = filled(RestorePointStore.maxPoints, in: real)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        let store = RestorePointStore(directory: link, settings: RollbackSettings(defaults: freshDefaults()))
        let p = mk(300, 1000)
        store.save(p)
        #expect(try diskNames(real) == names([p.id] + a.map(\.id)), "21 files stay: nothing was deleted")
        #expect(store.points.map(\.id) == [p.id] + a.reversed().dropLast().map(\.id), "the store still sees its points through the link")
    }

    @Test func aRetargetedParentSymlinkNeverMovesDeleteOrSave() throws {
        let real = tempDir(), other = tempDir(), link = tempDir()
        defer { for u in [real, other, link] { try? FileManager.default.removeItem(at: u) } }
        for u in [real, other] { try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true) }
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        let store = RestorePointStore(directory: link.appendingPathComponent("rp"), settings: RollbackSettings(defaults: freshDefaults()))
        let a = (1...3).map { store.save(mk($0, Double($0))) }
        // The parent link now points elsewhere, where files with the same names wait.
        let decoys = other.appendingPathComponent("rp")
        try FileManager.default.createDirectory(at: decoys, withIntermediateDirectories: true)
        for p in a { try Data("decoy".utf8).write(to: decoys.appendingPathComponent(fileName(p.id))) }
        try FileManager.default.removeItem(at: link)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: other)
        store.delete(a[0].id)
        let p = mk(300, 1000)
        store.save(p)
        #expect(try diskNames(decoys) == names(a.map(\.id)), "the new target saw no delete and no save")
        #expect(try diskNames(real.appendingPathComponent("rp")) == names([a[1].id, a[2].id, p.id]))
    }

    #if DEBUG
    @Test func aFileSwappedInBetweenScanAndUnlinkSurvives() throws {
        let dir = tempDir()
        defer { RestorePointTestHook.beforeUnlink = nil; try? FileManager.default.removeItem(at: dir) }
        let (store, a) = filled(RestorePointStore.maxPoints, in: dir)
        let victim = dir.appendingPathComponent(fileName(a[0].id))
        let swap = dir.appendingPathComponent("swap.tmp")
        try Data("swapped".utf8).write(to: swap)
        let unique = dir.lastPathComponent
        RestorePointTestHook.beforeUnlink = { url in
            // Only this test's directory; other tests' removes pass through.
            if url.path.contains(unique), url.lastPathComponent == victim.lastPathComponent { _ = rename(swap.path, url.path) }
        }
        let p = mk(300, 1000)
        store.save(p)
        #expect(try String(contentsOf: victim, encoding: .utf8) == "swapped", "the swapped-in file is not the one that was read")
        #expect(try diskNames(dir) == names([p.id] + a.map(\.id)))
    }
    #endif

    @Test func aSymlinkCreatedAfterInitIsNotPrunedThrough() throws {
        let real = tempDir(), parent = tempDir()
        defer { try? FileManager.default.removeItem(at: real); try? FileManager.default.removeItem(at: parent) }
        for u in [real, parent] { try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true) }
        let path = parent.appendingPathComponent("rp", isDirectory: true)
        // Missing at init, so nothing was a symlink then.
        let store = RestorePointStore(directory: path, settings: RollbackSettings(defaults: freshDefaults()))
        // 22 canonical points sit in the target; the path then becomes a symlink to it.
        for n in 100..<122 { try put(mk(n, Double(n)), as: fileName(fixedID(n)), in: real) }
        try FileManager.default.createSymbolicLink(at: path, withDestinationURL: real)
        let before = try diskNames(real)
        store.save(mk(300, 5000))
        #expect(try diskNames(real) == (before + [fileName(fixedID(300))]).sorted(), "nothing in the target was deleted")
        // Listing through a symlink happens to return nothing here, so the disk check alone is not what
        // separates old from new; the decision is: the path was refused for pruning and logged once.
        #expect(RestorePointSkipLog.shared.emitCount(path) == 1, "the symlinked path was refused for pruning")
    }

    @Test func skippedFilesAreLoggedOncePerLaunchNotPerSave() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (store, _) = filled(3, in: dir)
        try put(mk(200, 0.5), as: "stray.json", in: dir)
        for i in 0..<3 { store.save(mk(300 + i, Double(100 + i))) }
        #expect(RestorePointSkipLog.shared.emitCount(dir.resolvingSymlinksInPath().appendingPathComponent("stray.json")) == 1)
    }

    /// Save Now through the app store (the real path) leaves a point a relaunch finds.
    @Test func saveNowSurvivesARelaunch() async throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        var deps = Demo.dependencies(.intelbrew, pace: 0)
        deps.restorePointsURL = dir
        let store = AppStore(deps: deps, settings: testSettings())
        await store.start()
        let saved = try #require(store.saveRestorePoint(.manual))
        let relaunched = AppStore(deps: deps, settings: testSettings())
        #expect(relaunched.restorePoints.points.map(\.id) == [saved.id])
    }

    /// The shipping dependencies keep restore points in a real directory.
    @Test func liveDependenciesStoreRestorePointsOnDisk() {
        let live = AppStore.Dependencies.live(environment: [:])
        #expect(live.restorePointsURL == RestorePointStore.defaultDirectory)
        #expect(live.restorePointsURL?.lastPathComponent == "restore-points")
    }

    @Test func captureRecordsVersionsTapsPinsAndBrewfile() {
        var tapped = at("tool", "2.0")
        tapped.id = "formula:user/tools/tool"
        tapped.tap = "user/tools"
        let p = RestorePoint.capture([at("xz", "5.8.3", pinned: true), at("iterm2", "3.6", kind: .cask), tapped,
                                      Package.command("brew cleanup")], at: t0, reason: .autoUpdate, note: "xz")
        #expect(p.packages.count == 3)
        #expect(p.packages.first { $0.name == "xz" }?.version == "5.8.3")
        #expect(p.pins == ["xz"])
        #expect(p.taps == ["homebrew/cask", "homebrew/core", "user/tools"])
        #expect(p.brewfile.contains("tap \"user/tools\""))
        #expect(!p.brewfile.contains("tap \"homebrew/core\""))
        #expect(p.brewfile.contains("brew \"user/tools/tool\""))
        #expect(p.brewfile.contains("cask \"homebrew/cask/iterm2\""))
    }
}

@MainActor
struct RestoreDiffTests {
    @Test func diffsUpgradedAddedRemovedTapsPins() {
        var gone = at("wget", "1.25.0")
        gone.tap = "user/old"
        gone.id = "formula:user/old/wget"
        let point = RestorePoint.capture([at("xz", "5.8.2"), at("git", "2.50.0_1"), at("jq", "1.8"), gone,
                                          at("node", "24.1")], at: t0, reason: .upgrade)
        var nodeNow = at("node", "24.0")
        nodeNow.pinned = true
        let now = [at("xz", "5.8.3"), at("git", "2.50.0_2"), at("jq", "1.8"), at("ripgrep", "15.0"), nodeNow]
        let d = RestoreDiff.between(point, now)
        #expect(d.upgraded.map(\.now.name).sorted() == ["git", "xz"])
        #expect(d.upgraded.first { $0.now.name == "git" }?.then.version == "2.50.0_1")
        #expect(d.downgraded.map(\.now.name) == ["node"])
        #expect(d.added.map(\.name) == ["ripgrep"])
        #expect(d.removed.map(\.name) == ["wget"])
        #expect(d.tapsRemoved == ["user/old"])
        #expect(d.tapsAdded.isEmpty)
        #expect(d.pinsChanged == ["node"])
        #expect(!d.isEmpty)
        #expect(RestoreDiff.between(RestorePoint.capture(now, at: t0, reason: .manual), now).isEmpty)
    }
}

@MainActor
struct RollbackEligibilityTests {
    func change(_ then: String, _ now: Package) -> RestoreDiff.Change {
        var t = RestorePointPackage(now)
        t.version = then
        return RestoreDiff.Change(then: t, now: now)
    }

    @Test func automaticOnlyWhenTheOldKegIsWhatLinkWouldPick() {
        let xz = at("xz", "5.8.3", kegs: ["5.8.2", "5.8.3"])
        #expect(RollbackPolicy.eligibility(change("5.8.2", xz), installed: [xz]) == .automatic)
    }

    @Test func blockedWithReasons() {
        func check(_ then: String, _ p: Package, among extra: [Package] = [], _ block: RollbackBlock) {
            #expect(RollbackPolicy.eligibility(change(then, p), installed: [p] + extra) == .manual(block), "\(p.name)")
        }
        check("5.8.2", at("xz", "5.8.3"), .cleanedUp)
        check("3.5", at("iterm2", "3.6", kegs: ["3.5", "3.6"], kind: .cask), .cask)
        check("3.4", at("openssl@3", "3.5", kegs: ["3.4", "3.5"], kegOnly: true), .kegOnly)
        check("1.7", at("jq", "1.8", kegs: ["1.7", "1.8"], pinned: true), .pinned)
        check("5.8.2", at("xz", "5.8.3", kegs: ["5.8.2", "5.8.3"]), among: [at("git", "2.5", deps: ["xz"])], .hasDependents)
        // Three kegs: link would pick 5.8.2, not the recorded 5.8.1.
        check("5.8.1", at("xz", "5.8.3", kegs: ["5.8.1", "5.8.2", "5.8.3"]), .otherKegWouldLink)
        check("HEAD-abc", at("tool", "HEAD-def", kegs: ["HEAD-abc", "HEAD-def"]), .headVersion)
    }

    @Test func revisionsCompare() {
        // 2.50.0_1 kept, 2.50.0_2 in use: link picks _1 once _2 is gone.
        let git = at("git", "2.50.0_2", kegs: ["2.50.0_1", "2.50.0_2"])
        #expect(RollbackPolicy.eligibility(change("2.50.0_1", git), installed: [git]) == .automatic)
        #expect(RollbackPolicy.isOlder("2.50.0_1", than: "2.50.0_2"))
        #expect(RollbackPolicy.isOlder("5.8.10", than: "5.9"))
    }

    @Test func manualCommandsAreShownNotRun() {
        let xz = at("xz", "5.8.3")
        #expect(RollbackPolicy.manualCommands(change("5.8.2_1", xz), block: .cleanedUp)
                == ["brew tap --force homebrew/core", "brew version-install xz 5.8.2"])
        #expect(RollbackPolicy.manualCommands(change("3.5", at("iterm2", "3.6", kind: .cask)), block: .cask).isEmpty)
        for b in RollbackBlock.allCases {
            #expect(!b.title.isEmpty && !b.explanation.isEmpty)
        }
    }
}

@MainActor
struct RestorePlanTests {
    @Test func planArgv() {
        let xz = at("xz", "5.8.3", kegs: ["5.8.2", "5.8.3"])
        let jq = at("jq", "1.8")            // cleaned up
        let point = RestorePoint.capture([at("xz", "5.8.2"), at("jq", "1.7"), at("wget", "1.25.0"),
                                          at("iterm2", "3.5", kind: .cask)], at: t0, reason: .upgrade)
        let now = [xz, jq]
        let plan = RestorePlan.make(RestoreDiff.between(point, now), installed: now, pinAfter: true)
        #expect(plan.steps.map(\.arguments) == [
            ["install", "--cask", "homebrew/cask/iterm2"],
            ["install", "--formula", "homebrew/core/wget"],
            ["uninstall", "--formula", "homebrew/core/xz"],
            ["link", "--formula", "homebrew/core/xz"],
            ["pin", "--formula", "homebrew/core/xz"],
        ])
        let uninstall = plan.steps[2]
        #expect(plan.steps.map(\.kind) == [.reinstall, .reinstall, .rollbackUninstall, .rollbackLink, .pin])
        #expect(uninstall.environment == ["HOMEBREW_NO_AUTOREMOVE": "1"])
        #expect(uninstall.display == "HOMEBREW_NO_AUTOREMOVE=1 brew uninstall --formula homebrew/core/xz")
        #expect(plan.manual.map(\.change.now.name) == ["jq"])
        #expect(plan.manual.map(\.block) == [.cleanedUp])
        // The uninstall knows the keg it brings back; nothing else needs one.
        #expect(uninstall.keg == RestoreStep.Keg(name: "xz", version: "5.8.2"))
        #expect(uninstall.removing == "5.8.3")
        #expect(plan.steps.filter { $0.keg != nil }.count == 1)
        #expect(plan.removalLines == ["xz 5.8.3 will be uninstalled; 5.8.2 stays."])
        // brew install's periodic cleanup must not remove that keg first.
        #expect(plan.steps.filter { $0.kind == .reinstall }.allSatisfy { $0.environment == ["HOMEBREW_NO_INSTALL_CLEANUP": "1"] })
        // Never --force, never --ignore-dependencies, never the dependents-check bypass.
        for s in plan.steps {
            #expect(!s.arguments.contains("--force") && !s.arguments.contains("--ignore-dependencies") && !s.arguments.contains("--overwrite"))
            #expect(s.environment["HOMEBREW_NO_INSTALLED_DEPENDENTS_CHECK"] == nil)
        }
        let noPin = RestorePlan.make(RestoreDiff.between(point, now), installed: now, pinAfter: false)
        #expect(!noPin.steps.contains { $0.kind == .pin })
        // Added packages are never uninstalled.
        let added = RestorePlan.make(RestoreDiff.between(RestorePoint.capture([], at: t0, reason: .manual), now),
                                     installed: now, pinAfter: true)
        #expect(added.steps.isEmpty)
        // Only reinstalls, setting off: no variable. Setting on: always.
        let onlyRemoved = RestorePoint.capture([at("xz", "5.8.3"), at("wget", "1.25.0")], at: t0, reason: .upgrade)
        let reinstallOnly = RestorePlan.make(RestoreDiff.between(onlyRemoved, [at("xz", "5.8.3")]),
                                             installed: [at("xz", "5.8.3")], pinAfter: true)
        #expect(reinstallOnly.steps.map(\.environment) == [[:]])
        let kept = RestorePlan.make(RestoreDiff.between(onlyRemoved, [at("xz", "5.8.3")]),
                                    installed: [at("xz", "5.8.3")], pinAfter: true, keepPrevious: true)
        #expect(kept.steps.map(\.environment) == [["HOMEBREW_NO_INSTALL_CLEANUP": "1"]])
    }

    @Test func recheckDropsARollbackWhoseKegWasCleanedUp() {
        let xz = at("xz", "5.8.3", kegs: ["5.8.2", "5.8.3"])
        let git = at("git", "2.50.0_2", kegs: ["2.50.0_1", "2.50.0_2"])
        let point = RestorePoint.capture([at("xz", "5.8.2"), at("git", "2.50.0_1"), at("wget", "1.25.0")],
                                         at: t0, reason: .upgrade)
        var plan = RestorePlan.make(RestoreDiff.between(point, [xz, git]), installed: [xz, git], pinAfter: true)
        plan.source = RestorePlan.Source(point: point, pinAfter: true, keepPrevious: false)
        #expect(plan.steps.filter { $0.kind == .rollbackUninstall }.count == 2)

        // Nothing changed on disk: the same plan, no notice.
        let same = plan.rechecked(installed: [xz, git]) { _ in true }
        #expect(same.steps == plan.steps)
        #expect(same.notice == nil)

        // brew cleanup removed xz 5.8.2 after the plan was shown.
        let again = plan.rechecked(installed: [xz, git]) { $0 != RestoreStep.Keg(name: "xz", version: "5.8.2") }
        #expect(!again.steps.contains { $0.package == "formula:homebrew/core/xz" })
        #expect(again.steps.map(\.arguments) == [
            ["install", "--formula", "homebrew/core/wget"],
            ["uninstall", "--formula", "homebrew/core/git"],
            ["link", "--formula", "homebrew/core/git"],
            ["pin", "--formula", "homebrew/core/git"],
        ])
        #expect(again.manual.map(\.change.now.name) == ["xz"])
        #expect(again.manual.map(\.block) == [.cleanedUp])
        #expect(again.notice?.contains("xz 5.8.2") == true)

        // A plan without a source (or a stale one) is still checked keg by keg.
        var bare = plan
        bare.source = nil
        let checked = bare.rechecked(installed: []) { $0.name != "git" }
        #expect(!checked.steps.contains { $0.package == "formula:homebrew/core/git" })
        #expect(checked.steps.contains { $0.package == "formula:homebrew/core/xz" })
        #expect(checked.notice?.contains("git 2.50.0_1") == true)
    }

    @Test func queuedCommandCarriesNoAutoUpdate() {
        let step = RestoreStep(kind: .rollbackUninstall, package: "formula:homebrew/core/xz",
                               arguments: ["uninstall", "--formula", "homebrew/core/xz"],
                               environment: ["HOMEBREW_NO_AUTOREMOVE": "1"])
        let cmd = AppStore.restoreCommand(step, brew: "/usr/local/bin/brew", base: ["HOME": "/Users/test"])
        #expect(cmd.executable == "/usr/local/bin/brew")
        #expect(cmd.arguments == step.arguments)
        #expect(cmd.environment["HOMEBREW_NO_AUTO_UPDATE"] == "1")
        #expect(cmd.environment["HOMEBREW_NO_AUTOREMOVE"] == "1")
        #expect(cmd.environment["HOME"] == "/Users/test")
    }
}

@MainActor
struct RollbackSettingsTests {
    @Test func equalWritesDropped() {
        let d = freshDefaults()
        let s = RollbackSettings(defaults: d)
        let notified = Flag()
        withObservationTracking { _ = s.keepPreviousVersion } onChange: { notified.set() }
        s.keepPreviousVersion = false
        #expect(!notified.value)
        #expect(d.object(forKey: "keepPreviousVersionAfterUpgrade") == nil)
        s.keepPreviousVersion = true
        #expect(notified.value)
        #expect(RollbackSettings(defaults: d).keepPreviousVersion)
    }

    @Test func environmentForEveryUpgradeInstallAndReinstallWhenOn() {
        // Any of them can run brew's periodic cleanup, which removes every
        // formula's old kegs, so casks and installs get it too.
        let f = at("xz", "5.8.3"), c = at("iterm2", "3.6", kind: .cask)
        let on = ["HOMEBREW_NO_INSTALL_CLEANUP": "1"]
        for action in [SessionAction.upgrade, .install, .replaceBottle] {
            #expect(RollbackSettings.extraEnvironment(action, f, keep: true) == on, "\(action)")
            #expect(RollbackSettings.extraEnvironment(action, c, keep: true) == on, "\(action)")
            #expect(RollbackSettings.extraEnvironment(action, f, keep: false).isEmpty, "\(action)")
            #expect(RollbackSettings.extraEnvironment(action, c, keep: false).isEmpty, "\(action)")
        }
        for action in [SessionAction.uninstall, .cleanup, .autoremove, .tap, .untap, .restore] {
            #expect(RollbackSettings.extraEnvironment(action, f, keep: true).isEmpty, "\(action)")
        }
    }
}

@MainActor
struct RestoreStoreTests {
    @Test func upgradeSavesAPointAndKeepAddsTheVariable() async throws {
        let log = CallLog()
        let client = makeClient(FakeInfoRunner(log: log, info: demoIntelInfo()))
        let runner = FakeStreamRunner(log: log, behaviour: { _, _ in 0 })
        let store = AppStore(deps: AppStore.Dependencies(makeClient: { client }, streamRunner: runner, cache: nil, logURL: nil))
        await store.start()
        store.restorePoints.settings.keepPreviousVersion = true
        let xz = try #require(store.packages.first { $0.name == "xz" && $0.upgradeAvailable })
        #expect(store.restorePoints.points.isEmpty)
        await store.startUpgrade([xz])
        #expect(store.restorePoints.points.count == 1)
        #expect(store.restorePoints.points[0].reason == .upgrade)
        #expect(store.restorePoints.points[0].packages.first { $0.name == "xz" }?.version == xz.installedVersion)
        let cmd = try #require(store.upgrade?.items.first?.command)
        #expect(cmd.environment["HOMEBREW_NO_INSTALL_CLEANUP"] == "1")
        #expect(cmd.display.hasPrefix("HOMEBREW_NO_INSTALL_CLEANUP=1 brew upgrade"))
        #expect(await waitUntil { store.upgrade?.isFinished == true })
        // A cask install in the same session gets it too (brew install can
        // run the periodic cleanup that removes the formula's old keg).
        store.closeUpgrade()
        await store.startSession(.install, packages: [Package.placeholder(kind: .cask, name: "iterm2")])
        let install = try #require(store.upgrade?.items.first?.command)
        #expect(install.arguments.first == "install")
        #expect(install.environment["HOMEBREW_NO_INSTALL_CLEANUP"] == "1")
        #expect(install.display.hasPrefix("HOMEBREW_NO_INSTALL_CLEANUP=1 brew install --cask"))
        #expect(await waitUntil { store.upgrade?.isFinished == true })
    }

    @Test func restoreRunsThroughTheQueueChainsAndRecordsHistory() async throws {
        let log = CallLog()
        var wired = makeClient(FakeInfoRunner(log: log, info: demoIntelInfo()))
        wired.fileExists = { path in path.contains("/Cellar/aaa/") || path.contains("/Cellar/bbb/") }
        // The first uninstall fails (as brew does when something needs it).
        let runner = FakeStreamRunner(log: log, behaviour: { args, out in
            if args.first == "uninstall", args.last == "homebrew/core/aaa" {
                out(Data("Error: Refusing to uninstall\n".utf8))
                return 1
            }
            return 0
        })
        wireRollbackIdentities(&wired, exists: { path in
            path.contains("/Cellar/aaa/") || path.contains("/Cellar/bbb/")
        }, linkedVersion: { name in
            name == "aaa" ? "2.0" : name == "bbb" ? "2.0" : nil
        }, versions: { name in
            name == "aaa" || name == "bbb" ? ["1.0", "2.0"] : []
        })
        let ready = wired
        let store = AppStore(deps: AppStore.Dependencies(makeClient: { ready }, streamRunner: runner, cache: nil, logURL: nil))
        await store.start()
        func step(_ k: RestoreStep.Kind, _ pkg: String, _ name: String, _ args: [String]) -> RestoreStep {
            RestoreStep(kind: k, package: pkg, arguments: args, environment: k == .rollbackUninstall ? ["HOMEBREW_NO_AUTOREMOVE": "1"] : [:],
                        keg: k == .rollbackUninstall ? RestoreStep.Keg(name: name, version: "1.0") : nil,
                        removing: k == .rollbackUninstall ? "2.0" : nil)
        }
        let plan = RestorePlan(steps: [
            step(.rollbackUninstall, "a", "aaa", ["uninstall", "--formula", "homebrew/core/aaa"]),
            step(.rollbackLink, "a", "aaa", ["link", "--formula", "homebrew/core/aaa"]),
            step(.rollbackUninstall, "b", "bbb", ["uninstall", "--formula", "homebrew/core/bbb"]),
            step(.rollbackLink, "b", "bbb", ["link", "--formula", "homebrew/core/bbb"]),
        ])
        store.restorePoints.pendingPlan = plan
        store.confirmRestore()
        #expect(store.upgrade?.action == .restore)
        #expect(await waitUntil { store.upgrade?.isFinished == true })
        let ran = log.calls.filter { ["uninstall", "link"].contains($0.first) }
        // aaa's link is skipped after its uninstall failed; bbb still runs.
        #expect(ran == [["uninstall", "--formula", "homebrew/core/aaa"],
                        ["uninstall", "--formula", "homebrew/core/bbb"],
                        ["link", "--formula", "homebrew/core/bbb"]])
        #expect(store.upgrade?.items[1].state == .cancelled)
        #expect(await waitUntil { store.history.entries.filter { ["uninstall", "link"].contains($0.arguments.first) }.count == 3 })
        #expect(store.history.entries.contains { $0.command == "HOMEBREW_NO_AUTOREMOVE=1 brew uninstall --formula homebrew/core/bbb" })
    }

    /// A store over the demo's Intel fixture whose Cellar is `kegs`, with
    /// two leaf formulae upgraded and their old kegs kept, and a restore
    /// point from before.
    func rollbackStore(_ kegs: KegSet, runner: FakeStreamRunner) async throws -> (AppStore, RestorePoint, [Package]) {
        let log = CallLog()
        var client = BrewClient(installation: intelInstall, platform: intelPlatform, runner: FakeInfoRunner(log: log, info: demoIntelInfo()),
                                sources: EnvironmentSources(process: ["HOME": "/Users/test", "USER": "test",
                                                                      "HOMEBREW_CORE_GIT_REMOTE": Intelbrew.coreRemote]),
                                fileExists: { kegs.contains($0) })
        let linked = LinkedVersions()
        wireRollbackIdentities(&client, exists: { kegs.contains($0) }, linkedVersion: { linked.version(of: $0) },
                               versions: { name in
                                   let listed = kegs.versions(of: name)
                                   return listed.isEmpty ? nil : listed
                               })
        let ready = client
        let store = AppStore(deps: AppStore.Dependencies(makeClient: { ready }, streamRunner: runner, cache: nil, logURL: nil))
        await store.start()
        var report = try #require(store.report)
        let pkgs = report.packages
        let leaves = Array(pkgs.filter { p in
            p.kind == .formula && !p.pinned && p.kegOnly != true && !p.installedVersion.hasPrefix("HEAD")
                && Dependents.of(p, among: pkgs).isEmpty
        }.prefix(2))
        try #require(leaves.count == 2)
        for l in leaves {
            let i = try #require(report.packages.firstIndex { $0.id == l.id })
            report.packages[i].installedVersions = [Demo.olderVersion(l.installedVersion), l.installedVersion]
            kegs.insert("/usr/local/Cellar/\(l.name)/\(Demo.olderVersion(l.installedVersion))")
            kegs.insert("/usr/local/Cellar/\(l.name)/\(l.installedVersion)")
            linked.set(l.name, l.installedVersion)
        }
        store.report = report
        var point = RestorePoint.capture(pkgs, at: t0, reason: .upgrade)
        for l in leaves {
            let i = try #require(point.packages.firstIndex { $0.id == l.id })
            point.packages[i].version = Demo.olderVersion(l.installedVersion)
        }
        return (store, point, leaves)
    }

    @Test func confirmRechecksTheCellarAndNeverUninstallsTheLastKeg() async throws {
        let kegs = KegSet()
        let log = CallLog()
        let runner = FakeStreamRunner(log: log, behaviour: { _, _ in 0 })
        let (store, point, leaves) = try await rollbackStore(kegs, runner: runner)
        store.restorePoints.seed([point])
        store.restorePoints.selection = point.id
        let (gone, kept) = (leaves[0], leaves[1])
        store.requestRestore(point, pinAfter: false)
        let shown = try #require(store.restorePoints.pendingPlan)
        #expect(shown.steps.filter { $0.kind == .rollbackUninstall }.count == 2)

        // `brew cleanup` in Terminal, after the plan was shown.
        kegs.remove("/usr/local/Cellar/\(gone.name)/\(Demo.olderVersion(gone.installedVersion))")
        store.confirmRestore()
        // Nothing ran; the confirmation now shows the smaller plan and why.
        #expect(store.upgrade == nil)
        let again = try #require(store.restorePoints.pendingPlan)
        #expect(again.notice?.contains(gone.name) == true)
        #expect(!again.steps.contains { $0.package == gone.id })
        #expect(again.steps.filter { $0.package == kept.id }.map(\.kind) == [.rollbackUninstall, .rollbackLink])
        #expect(again.manual.contains { $0.change.now.id == gone.id && $0.block == .cleanedUp })

        // Confirming that one runs only the other package's steps.
        store.confirmRestore()
        #expect(store.restorePoints.pendingPlan == nil)
        #expect(await waitUntil { store.upgrade?.isFinished == true })
        let ran = log.calls.filter { ["uninstall", "link"].contains($0.first) }
        #expect(ran == [["uninstall", "--formula", kept.qualifiedName], ["link", "--formula", kept.qualifiedName]])
        #expect(!log.calls.contains { $0.first == "uninstall" && $0.last == gone.qualifiedName })
    }

    @Test func kegGoneRightBeforeTheUninstallSkipsThatPackageOnly() async throws {
        let kegs = KegSet()
        let log = CallLog()
        let target = LockedBox<String>()
        // The first package's link: brew's periodic cleanup (as if run by
        // something else) removes the second package's old keg.
        let runner = FakeStreamRunner(log: log, behaviour: { args, _ in
            if args.first == "link", let path = target.value { kegs.remove(path) }
            return 0
        })
        let (store, point, leaves) = try await rollbackStore(kegs, runner: runner)
        store.restorePoints.seed([point])
        store.restorePoints.selection = point.id
        store.requestRestore(point, pinAfter: true)
        let plan = try #require(store.restorePoints.pendingPlan)
        let order = plan.steps.filter { $0.kind == .rollbackUninstall }.map(\.package)
        let first = try #require(leaves.first { $0.id == order.first })
        let second = try #require(leaves.first { $0.id == order.last })
        target.value = "/usr/local/Cellar/\(second.name)/\(Demo.olderVersion(second.installedVersion))"

        store.confirmRestore()
        #expect(store.upgrade?.action == .restore)
        #expect(await waitUntil { store.upgrade?.isFinished == true })
        let ran = log.calls.filter { ["uninstall", "link", "pin"].contains($0.first) }
        #expect(ran == [["uninstall", "--formula", first.qualifiedName], ["link", "--formula", first.qualifiedName],
                        ["pin", "--formula", first.qualifiedName]])
        let session = try #require(store.upgrade)
        let states = session.items.map(\.state)
        #expect(states == [.done, .done, .done, .failed(-1), .cancelled, .cancelled])
        let text = session.log.lines.joined(separator: "\n")
        #expect(text.contains("\(second.name) \(Demo.olderVersion(second.installedVersion)) is no longer in the Cellar"))
        #expect(text.contains("is gone or is not a keg folder"))
    }

    @Test func demoSeedsOneOfEachKind() async {
        let store = AppStore(deps: Demo.dependencies(.intelbrew, pace: 0))
        await store.start()
        Demo.seedRestorePoints(store, now: t0)
        let p = store.restorePoints.points[0]
        let d = store.restoreDiff(p)
        let kinds = d.upgraded.map { RollbackPolicy.eligibility($0, installed: store.packages) }
        #expect(kinds.contains(.automatic))
        #expect(kinds.contains(.manual(.cleanedUp)))
        // (The Intelbrew demo has no casks.)
        #expect(d.removed.map(\.name) == ["wget"])
        #expect(d.added.count == 1)
    }
}

/// Fake keg identities for rollback tests: a path that `exists` is a keg,
/// and `opt/<name>` follows to `linkedVersion(name)`.
func fakeKegIdentity(_ path: String) -> FileIdentity {
    Demo.demoIdentity(path)
}

func wireRollbackIdentities(_ client: inout BrewClient, exists: @escaping @Sendable (String) -> Bool,
                            linkedVersion: @escaping @Sendable (String) -> String?,
                            versions: (@Sendable (String) -> [String]?)? = nil) {
    let cellar = client.platform.cellar
    let prefix = client.installation.prefix
    client.kegIdentity = { path in exists(path) ? fakeKegIdentity(path) : nil }
    client.followedIdentity = { path in
        let name = (path as NSString).lastPathComponent
        guard path == prefix + "/opt/" + name, let version = linkedVersion(name) else { return nil }
        let keg = cellar + "/" + name + "/" + version
        return exists(keg) ? fakeKegIdentity(keg) : nil
    }
    client.listKegs = { name in
        if let versions { return versions(name) }
        let found = ["1.0", "2.0", "5.8.2", "5.8.3"].filter { exists(cellar + "/" + name + "/" + $0) }
        return found.isEmpty ? nil : found
    }
}

/// Current linked version of each formula, for `opt` identity in tests.
final class LinkedVersions: @unchecked Sendable {
    private let lock = NSLock()
    private var versions: [String: String] = [:]
    func set(_ name: String, _ version: String) { lock.withLock { versions[name] = version } }
    func version(of name: String) -> String? { lock.withLock { versions[name] } }
}

/// The fake Cellar: paths that exist.
final class KegSet: @unchecked Sendable {
    private let lock = NSLock()
    private var paths: Set<String> = []
    func insert(_ p: String) { _ = lock.withLock { paths.insert(p) } }
    func remove(_ p: String) { _ = lock.withLock { paths.remove(p) } }
    func contains(_ p: String) -> Bool { lock.withLock { paths.contains(p) } }
    /// Version folder names under `<cellar>/<name>/`.
    func versions(of name: String, cellar: String = "/usr/local/Cellar") -> [String] {
        let prefix = cellar + "/" + name + "/"
        return lock.withLock {
            paths.compactMap { path in
                guard path.hasPrefix(prefix) else { return nil }
                let rest = String(path.dropFirst(prefix.count))
                return rest.contains("/") ? nil : rest
            }.sorted()
        }
    }
}

final class LockedBox<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: T?
    var value: T? {
        get { lock.withLock { _value } }
        set { lock.withLock { _value = newValue } }
    }
}

/// 0.8.5 (newbie review H4): the confirmation says what happens in words.
@MainActor
struct RestorePlanWordsTests {
    @Test func confirmationInPlainWords() {
        let xz = at("xz", "5.8.3", kegs: ["5.8.2", "5.8.3"])
        let point = RestorePoint.capture([at("xz", "5.8.2"), at("wget", "1.25.0")], at: t0, reason: .upgrade)
        let plan = RestorePlan.make(RestoreDiff.between(point, [xz]), installed: [xz], pinAfter: true)
        #expect(plan.summaryLines == ["Put wget back", "Return xz to 5.8.2 and pin it there"])
        #expect(plan.confirmTitle == "Restore 2 packages?")
        let noPin = RestorePlan.make(RestoreDiff.between(point, [xz]), installed: [xz], pinAfter: false)
        #expect(noPin.summaryLines.last == "Return xz to 5.8.2")
        // No line names a brew command or a HOMEBREW_ variable.
        #expect(!plan.summaryLines.joined().contains("brew"))
    }
}
