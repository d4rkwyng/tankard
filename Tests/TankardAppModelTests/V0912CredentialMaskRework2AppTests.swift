import Foundation
import Testing
import TankardCore
@testable import TankardAppModel

// 0.9.12 cred-mask rework 2 (second-family review): reading a file Tankard
// keeps never writes it. A load-time rewrite could replace a newer file
// another process wrote in between, and its failure went unseen (`try?`).
// Each store masks what it read in memory; the file gets clean bytes at
// its next ordinary save (tested in V0912CredentialMaskAppTests and
// V0912CredentialMaskRework1AppTests).
@MainActor
struct V0912CredentialMaskRework2AppTests {
    nonisolated static let secret = "S3CRET-MARKER-0912R2"
    nonisolated static let credURL = "https://alice:\(secret)@github.com/me/brew-private.git"

    struct FileState: Equatable {
        var bytes: Data
        var modified: Date?
        var inode: Int?
    }

    func state(_ url: URL) throws -> FileState {
        let a = try FileManager.default.attributesOfItem(atPath: url.path)
        return FileState(bytes: try Data(contentsOf: url), modified: a[.modificationDate] as? Date,
                         inode: (a[.systemFileNumber] as? NSNumber)?.intValue)
    }

    @Test func statusCacheLoadLeavesTheFileAlone() async throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let cache = StatusCache(url: dir.appendingPathComponent("status.json"))
        let client = makeClient(FakeInfoRunner(log: CallLog(), info: demoIntelInfo()))
        try cache.save(try await client.status())
        var obj = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: cache.url)) as? [String: Any])
        obj["warnings"] = ["git: fetch from \(Self.credURL) failed"]
        try JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]).write(to: cache.url)
        let before = try state(cache.url)
        #expect(String(decoding: before.bytes, as: UTF8.self).contains(Self.secret))
        let loaded = try #require(cache.load())
        #expect(loaded.warnings == ["git: fetch from https://•••@github.com/me/brew-private.git failed"], "masked in memory")
        #expect(try state(cache.url) == before, "load wrote nothing")
    }

    @Test func insightsCacheLoadLeavesTheFileAlone() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let json = try BrewVulnsJSON.decode(stdout: Data(#"{"findings":[],"checked":1,"complete":false}"#.utf8))
        var scan = VulnerabilityScan(json: json, scannedAt: Date())
        scan.warnings = ["Warning: can't fetch \(Self.credURL)"]
        let cache = InsightsCache(url: dir.appendingPathComponent("insights.json"))
        try StatusReport.jsonEncoder().encode(InsightsCache.Contents(vulnerabilityScan: scan)).write(to: cache.url)
        let before = try state(cache.url)
        let loaded = try #require(cache.load()?.vulnerabilityScan)
        #expect(loaded.warnings == ["Warning: can't fetch https://•••@github.com/me/brew-private.git"], "masked in memory")
        #expect(try state(cache.url) == before, "load wrote nothing")
    }

    @Test func historyLoadLeavesTheFileAlone() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("history.json")
        let old = [HistoryEntry(startedAt: Date(), duration: 1, command: "brew tap me/tools \(Self.credURL)",
                                arguments: ["tap", "me/tools", Self.credURL], outcome: .succeeded)]
        try StatusReport.jsonEncoder().encode(old).write(to: url)
        let before = try state(url)
        let log = HistoryLog(url: url)
        #expect(log.entries.first?.arguments == ["tap", "me/tools", "https://•••@github.com/me/brew-private.git"], "masked in memory")
        #expect(try state(url) == before, "load wrote nothing")
    }

    @Test func autoUpdateLogLoadLeavesTheFileAlone() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("auto-update-log.json")
        let old = [AutoUpdateRun(startedAt: Date(), finishedAt: Date(), note: "brew update failed: \(Self.credURL)")]
        try StatusReport.jsonEncoder().encode(old).write(to: url)
        let before = try state(url)
        let log = AutoUpdateLog(url: url)
        #expect(log.latest?.note == "brew update failed: https://•••@github.com/me/brew-private.git", "masked in memory")
        #expect(try state(url) == before, "load wrote nothing")
        // The next save writes clean bytes.
        log.record(AutoUpdateRun(startedAt: Date().addingTimeInterval(60), finishedAt: Date().addingTimeInterval(61), note: "Nothing to upgrade"))
        let after = String(decoding: try Data(contentsOf: url), as: UTF8.self)
        #expect(after.contains("brew-private"), "the old run is kept")
        #expect(!after.contains(Self.secret), "on disk after the first save")
    }

    @Test func updateFailureLoadLeavesTheSavedRecordAlone() throws {
        let settings = testSettings()
        let old = UpdateFailureRecord(error: StoreError(title: "brew update failed", detail: "fatal: \(Self.credURL)"), at: Date())
        let data = try JSONEncoder().encode(old)
        settings.lastUpdateFailure = data
        let loaded = try #require(UpdateFailureRecord.load(settings))
        #expect(loaded.detail == "fatal: https://•••@github.com/me/brew-private.git", "masked in memory")
        #expect(settings.defaults.data(forKey: "lastUpdateFailure") == data, "load wrote nothing")
    }
}
