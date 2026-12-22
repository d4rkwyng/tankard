import Foundation
import Testing
import TankardCore
@testable import TankardAppModel

// History and the Auto-update log share one loader. A missing file starts
// empty and saves. A temporary read failure must leave the stored file
// alone. Corrupt JSON is kept aside before a new file is written.
@MainActor
struct LogStoreReadFailureTests {
    private func unreadable(_ url: URL) throws {
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: url.path)
    }

    private func readable(_ url: URL) {
        try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
    }

    private func asides(_ dir: URL, _ name: String) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix(name + ".unreadable-") }
    }

    private func historyJSON(id: UUID, command: String) -> String {
        """
        {"id":"\(id.uuidString)","startedAt":"2027-01-15T08:00:00Z","duration":1,"command":"\(command)",\
        "arguments":["pin","p"],"outcome":"succeeded","origin":"user","outputTail":[]}
        """
    }

    @Test func aMissingHistoryFileStartsEmptyAndSavesNewEntries() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("history.json")
        #expect(!FileManager.default.fileExists(atPath: url.path))
        let log = HistoryLog(url: url)
        #expect(log.entries.isEmpty)
        let entry = HistoryEntry(startedAt: Date(timeIntervalSince1970: 1_900_000_000), duration: 1,
                                 command: "brew update", arguments: ["update"], outcome: .succeeded)
        log.record(entry)
        #expect(FileManager.default.fileExists(atPath: url.path))
        let again = HistoryLog(url: url)
        #expect(again.entries.map(\.id) == [entry.id])
        #expect(again.entries.first?.command == "brew update")
    }

    @Test func aMissingAutoUpdateLogStartsEmptyAndSavesNewRuns() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("auto-update-log.json")
        #expect(!FileManager.default.fileExists(atPath: url.path))
        let log = AutoUpdateLog(url: url)
        #expect(log.runs.isEmpty)
        let run = AutoUpdateRun(startedAt: Date(timeIntervalSince1970: 1_900_000_000))
        log.record(run)
        #expect(FileManager.default.fileExists(atPath: url.path))
        let again = AutoUpdateLog(url: url)
        #expect(again.runs.map(\.id) == [run.id])
    }

    @Test func anUnreadableHistoryFileIsNotOverwritten() throws {
        let dir = try tempDir()
        let url = dir.appendingPathComponent("history.json")
        defer { readable(url); try? FileManager.default.removeItem(at: dir) }
        let id = UUID()
        let json = "[\(historyJSON(id: id, command: "brew pin p"))]"
        try Data(json.utf8).write(to: url)
        let before = try Data(contentsOf: url)
        try unreadable(url)
        let log = HistoryLog(url: url)
        #expect(log.entries.isEmpty)
        log.record(HistoryEntry(startedAt: Date(timeIntervalSince1970: 1_900_000_000), duration: 1,
                                command: "brew update", arguments: ["update"], outcome: .succeeded))
        readable(url)
        #expect(try Data(contentsOf: url) == before, "history.json was written over after a read failure")
        #expect(try String(contentsOf: url, encoding: .utf8).contains(id.uuidString))
        let files = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(files == ["history.json"], "unexpected files: \(files)")
    }

    @Test func anUnreadableAutoUpdateLogIsNotOverwritten() throws {
        let dir = try tempDir()
        let url = dir.appendingPathComponent("auto-update-log.json")
        defer { readable(url); try? FileManager.default.removeItem(at: dir) }
        let stored = [AutoUpdateRun(startedAt: Date(timeIntervalSince1970: 1_800_000_000))]
        try StatusReport.jsonEncoder().encode(stored).write(to: url)
        let before = try Data(contentsOf: url)
        try unreadable(url)
        let log = AutoUpdateLog(url: url)
        #expect(log.runs.isEmpty)
        log.record(AutoUpdateRun(startedAt: Date(timeIntervalSince1970: 1_900_000_000)))
        readable(url)
        #expect(try Data(contentsOf: url) == before, "auto-update-log.json was written over after a read failure")
        let files = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(files == ["auto-update-log.json"], "unexpected files: \(files)")
    }

    @Test func corruptHistoryJSONKeepsTheOriginalBytes() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("history.json")
        let junk = Data("{\"not\": \"a list\"".utf8)
        try junk.write(to: url)
        let log = HistoryLog(url: url)
        #expect(log.entries.isEmpty)
        let kept = try asides(dir, "history.json")
        #expect(kept.count == 1)
        #expect(try Data(contentsOf: kept[0]) == junk)
        log.record(HistoryEntry(startedAt: Date(timeIntervalSince1970: 1_900_000_000), duration: 1,
                                command: "brew update", arguments: ["update"], outcome: .succeeded))
        #expect(HistoryLog(url: url).entries.count == 1)
        #expect(try Data(contentsOf: kept[0]) == junk)
    }

    @Test func corruptAutoUpdateLogKeepsTheOriginalBytes() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("auto-update-log.json")
        let junk = Data("not json".utf8)
        try junk.write(to: url)
        let log = AutoUpdateLog(url: url)
        #expect(log.runs.isEmpty)
        let kept = try asides(dir, "auto-update-log.json")
        #expect(kept.count == 1)
        #expect(try Data(contentsOf: kept[0]) == junk)
        log.record(AutoUpdateRun(startedAt: Date(timeIntervalSince1970: 1_900_000_000)))
        #expect(AutoUpdateLog(url: url).runs.count == 1)
        #expect(try Data(contentsOf: kept[0]) == junk)
    }
}
