import Foundation
import Testing
import TankardCore
@testable import TankardAppModel

// tank-astra-84, beyond the History case (TankAstra84HistoryReadFailureTests):
// the Auto-update log has the same loader, and a file that could not be read
// at launch but reads later must not be replaced by the entries recorded
// meanwhile: they are merged into what is stored.
@MainActor
struct TankAstra84ReadFailureMoreTests {
    private func unreadable(_ url: URL) throws {
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: url.path)
    }

    private func readable(_ url: URL) {
        try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
    }

    @Test func anAutoUpdateLogThatCouldNotBeReadIsNotReplaced() throws {
        let dir = try tempDir()
        let url = dir.appendingPathComponent("auto-update-log.json")
        defer { readable(url); try? FileManager.default.removeItem(at: dir) }
        let stored = [AutoUpdateRun(startedAt: Date(timeIntervalSince1970: 1_800_000_000)),
                      AutoUpdateRun(startedAt: Date(timeIntervalSince1970: 1_800_000_100))]
        try StatusReport.jsonEncoder().encode(stored).write(to: url)
        let before = try Data(contentsOf: url)
        try unreadable(url)
        let log = AutoUpdateLog(url: url)
        log.record(AutoUpdateRun(startedAt: Date(timeIntervalSince1970: 1_900_000_000)))
        readable(url)
        #expect(try Data(contentsOf: url) == before, "the stored log was written over after a read failure")
        let files = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(files == ["auto-update-log.json"], "unexpected files: \(files)")
    }

    @Test func entriesRecordedWhileTheFileWasUnreadableAreMergedWhenItReadsAgain() throws {
        let dir = try tempDir()
        let url = dir.appendingPathComponent("history.json")
        defer { readable(url); try? FileManager.default.removeItem(at: dir) }
        let oldID = UUID()
        let old = """
        [{"id":"\(oldID.uuidString)","startedAt":"2027-01-15T08:00:00Z","duration":1,"command":"brew pin p","arguments":["pin","p"],\
        "outcome":"succeeded","origin":"user","outputTail":[]}]
        """
        try Data(old.utf8).write(to: url)
        try unreadable(url)
        let log = HistoryLog(url: url)
        let first = HistoryEntry(startedAt: Date(timeIntervalSince1970: 1_900_000_000), duration: 1, command: "brew update",
                                 arguments: ["update"], outcome: .succeeded)
        log.record(first)
        readable(url)
        let second = HistoryEntry(startedAt: Date(timeIntervalSince1970: 1_900_000_100), duration: 1, command: "brew pin q",
                                  arguments: ["pin", "q"], outcome: .succeeded)
        log.record(second)
        let onDisk = HistoryLog(url: url)
        #expect(Set(onDisk.entries.map(\.id)) == [oldID, first.id, second.id], "got \(onDisk.entries.map(\.command))")
    }
}
