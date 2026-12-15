import Foundation
import Testing
import TankardCore
@testable import TankardAppModel

// tank-astra-84: a read error (not a decode error) on history.json made the
// log start empty, and the first command recorded after it replaced the
// valid file with a one-entry list: the old entries were gone, with no
// copy set aside.
@MainActor
struct TankAstra84HistoryReadFailureTests {
    @Test func aTemporaryReadFailureDoesNotEraseTheStoredHistory() throws {
        let dir = try tempDir()
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: dir.appendingPathComponent("history.json").path)
            try? FileManager.default.removeItem(at: dir)
        }
        let url = dir.appendingPathComponent("history.json")
        let ids = (0..<3).map { _ in UUID().uuidString }
        let list = ids.enumerated().map { i, id in
            """
            {"id":"\(id)","startedAt":"2027-01-15T08:00:0\(i)Z","duration":1,"command":"brew pin p\(i)","arguments":["pin","p\(i)"],\
            "outcome":"succeeded","origin":"user","outputTail":[]}
            """
        }
        try Data("[\(list.joined(separator: ","))]".utf8).write(to: url)
        // The file exists but cannot be read right now.
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: url.path)
        let log = HistoryLog(url: url)
        log.record(HistoryEntry(startedAt: Date(timeIntervalSince1970: 1_900_000_000), duration: 1, command: "brew update",
                                arguments: ["update"], outcome: .succeeded))
        // Whatever the fix does (no save, or a copy set aside), every stored entry must still be on disk somewhere.
        try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        let all = files.compactMap { try? String(contentsOf: $0, encoding: .utf8) }.joined(separator: "\n")
        for id in ids { #expect(all.contains(id), "stored entry \(id) is gone from \(files.map(\.lastPathComponent))") }
    }
}
