import Foundation
import Testing
import TankardCore
@testable import TankardAppModel

/// history.json with more than one writer: a second running copy of
/// Tankard (tank-astra-27), or a newer version before this one (tank-astra-99).
@MainActor
struct V0917HistoryFileTests {
    private func withFile(_ body: (URL) throws -> Void) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tankard-hist-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try body(dir.appendingPathComponent("history.json"))
    }

    private func entry(_ name: String, at seconds: TimeInterval) -> HistoryEntry {
        HistoryEntry(startedAt: Date(timeIntervalSince1970: 1_790_000_000 + seconds), duration: 1, command: "brew pin \(name)",
                     arguments: ["pin", name], outcome: .succeeded)
    }

    private func raw(_ url: URL) throws -> [[String: Any]] {
        try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [[String: Any]])
    }

    @Test func twoRunningCopiesKeepEachOthersEntries() throws {
        try withFile { url in
            let one = HistoryLog(url: url), two = HistoryLog(url: url)
            one.record(entry("a", at: 1))
            two.record(entry("b", at: 2))
            #expect(HistoryLog(url: url).entries.map(\.command) == ["brew pin b", "brew pin a"])
            one.record(entry("c", at: 3))
            #expect(one.entries.map(\.command) == ["brew pin c", "brew pin b", "brew pin a"])
            #expect(HistoryLog(url: url).entries.count == 3)
        }
    }

    /// GUARD: what this copy took out doesn't come back from the file.
    @Test func replacedAndClearedEntriesStayAway() throws {
        try withFile { url in
            let log = HistoryLog(url: url), other = HistoryLog(url: url)
            let first = entry("a", at: 1)
            log.record(first)
            log.replace(removing: [first.id], with: entry("b", at: 2))
            #expect(HistoryLog(url: url).entries.map(\.command) == ["brew pin b"])
            other.record(entry("c", at: 3))
            log.clear()
            let cleared = try raw(url)
            #expect(cleared.isEmpty)
            log.record(entry("d", at: 4))
            #expect(HistoryLog(url: url).entries.map(\.command) == ["brew pin d"])
        }
    }

    @Test func whatANewerTankardWroteIsWrittenBack() throws {
        try withFile { url in
            let id = UUID().uuidString
            let json = """
            [{"id":"\(id)","startedAt":"2026-11-18T10:00:00Z","duration":1.5,"command":"brew tap https://me:hunter2@example.com/t",
              "arguments":["tap","https://me:hunter2@example.com/t"],"outcome":"skipped","origin":"shortcut","outputTail":[],
              "quietReason":"marsQuake","origin2":{"by":7}}]
            """
            try Data(json.utf8).write(to: url)
            let log = HistoryLog(url: url)
            log.record(entry("a", at: 1))
            let saved = try raw(url)
            let old = try #require(saved.first { $0["id"] as? String == id })
            #expect(old["outcome"] as? String == "skipped")
            #expect(old["origin"] as? String == "shortcut")
            #expect(old["quietReason"] as? String == "marsQuake")
            let unknown = old["origin2"] as? [String: Int]
            #expect(unknown == ["by": 7])
            #expect(old["startedAt"] as? String == "2026-11-18T10:00:00Z")
            // The credential is still masked on the first save.
            let text = try String(contentsOf: url, encoding: .utf8)
            #expect(!text.contains("hunter2"))
            #expect(HistoryLog(url: url).entries.count == 2)
        }
    }

    /// What a newer version wrote also lasts past the first save.
    @Test func whatANewerTankardWroteLastsForEverySave() throws {
        try withFile { url in
            let id = UUID().uuidString
            try Data("""
            [{"id":"\(id)","startedAt":"2026-11-18T10:00:00Z","duration":1.5,"command":"brew update",
              "arguments":["update"],"outcome":"succeeded","outputTail":[],"origin2":{"by":7}}]
            """.utf8).write(to: url)
            let log = HistoryLog(url: url)
            for i in 1...3 { log.record(entry("a\(i)", at: Double(i))) }
            let saved = try raw(url)
            #expect(saved.count == 4)
            let old = try #require(saved.first { $0["id"] as? String == id })
            let unknown = old["origin2"] as? [String: Int]
            #expect(unknown == ["by": 7])
        }
    }

    /// Decoding the whole file for every save froze the main actor for half
    /// a minute on GitHub's runners (505 saves in one test).
    @Test func aFileOnlyThisCopyWroteIsNotDecodedAgain() throws {
        try withFile { url in
            let earlier = HistoryLog(url: url)
            earlier.record(entry("old", at: 0))
            let log = HistoryLog(url: url)
            for i in 1...20 { log.record(entry("a\(i)", at: Double(i))) }
            #expect(log.filesDecoded == 1)
            // Another copy's save is still noticed.
            earlier.record(entry("b", at: 30))
            log.record(entry("c", at: 31))
            #expect(log.filesDecoded == 2)
            #expect(HistoryLog(url: url).entries.count == 23)
        }
    }

    /// GUARD: a file that turned unreadable meanwhile costs nothing here.
    @Test func aFileThatIsNoListIsWrittenAnew() throws {
        try withFile { url in
            let log = HistoryLog(url: url)
            log.record(entry("a", at: 1))
            try Data("{oops".utf8).write(to: url)
            log.record(entry("b", at: 2))
            #expect(HistoryLog(url: url).entries.count == 2)
        }
    }

    /// GUARD: a save that fails leaves the file as it was.
    @Test func aFailedSaveLeavesTheFile() throws {
        try withFile { url in
            let log = HistoryLog(url: url)
            log.record(entry("a", at: 1))
            let before = try Data(contentsOf: url)
            let dir = url.deletingLastPathComponent().path
            #expect(chmod(dir, 0o500) == 0)
            log.record(entry("b", at: 2))
            #expect(chmod(dir, 0o700) == 0)
            let after = try Data(contentsOf: url)
            #expect(after == before)
            log.record(entry("c", at: 3))
            #expect(HistoryLog(url: url).entries.count == 3)
        }
    }
}

/// tank-astra-33: Quit Anyway while one brew upgrades a password group.
@MainActor
struct V0917GroupHandoffTests {
    @Test func theMarkerNamesEveryAppOfTheGroup() async throws {
        var deps = Demo.dependencies(.arm64, pace: 0)
        deps.appManagementGate = false
        deps.askpassHelper = V0912GroupPreconditionTests.own
        deps.brewEnvFiles = { _ in [] }
        deps.selfBundleReplaced = { .same }
        deps.handOffHeldRun = { _, _ in true }
        let gate = Latch()
        defer { gate.release() }
        let me = getpid()
        let start = SystemProcessTable().info(me)?.start
        deps.streamRunner = FakeStreamRunner(log: CallLog()) { args, _ in
            guard args.first == "upgrade", args.contains("--cask") else { return 0 }
            StopContext.current?.report(.spawned(pid: me, start: start))
            while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(10)) }
            StopContext.current?.report(.brewProcess(pid: me, start: start))
            StopContext.current?.report(.holding(.rootWorker))
            await gate.wait()
            StopContext.current?.report(.ended(exitCode: 0, signalled: false))
            throw ProcessRunnerError.cancelled
        }
        let settings = testSettings()
        settings.appManagementExplained = true
        let store = AppStore(deps: deps, settings: settings)
        await store.start()
        let s = try await V0912GroupPreconditionTests().groupRun(store)
        #expect(await waitUntil { s.group?.brewRan == true })
        s.stopNow()
        #expect(await waitUntil { s.finishingBeforeStop })
        store.prepareToQuit(.anyway) {}
        let data = try #require(settings.defaults.data(forKey: HeldInstallMarker.key))
        let marker = try #require(HeldInstallMarker.decode(data))
        let members = s.items.filter { $0.package.kind == .cask }
        #expect(members.count == 2)
        #expect(marker.packages.map(\.id) == members.map(\.package.id))
        #expect(marker.packages.allSatisfy { $0.needsPassword == true })
    }
}

/// A failure over a pinned dependency was only a red mark.
struct V0917PinnedDependencyFailureTests {
    @Test func brewsRefusalIsExplained() {
        // Homebrew's formula_installer.rb, check_pinned_dependencies.
        let lines = ["==> Upgrading gnutls", "Error: You must `brew unpin nettle` as installing gnutls requires the latest version of pinned dependencies."]
        #expect(BrewFailure.classify(lines) == .pinnedDependency)
        #expect(UpgradeSession.nextStep(.pinnedDependency)?.contains("Unpin") == true)
    }
}
