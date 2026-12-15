import Foundation
import Testing
import TankardCore
@testable import TankardAppModel

// tank-astra-92 (0.9.14): Brewfile export over an existing file. Temp dirs only; no real brew, no real HOME.

final class DumpLog: @unchecked Sendable {
    private let lock = NSLock()
    private var calls: [[String]] = []
    func add(_ a: [String]) { lock.lock(); calls.append(a); lock.unlock() }
    var all: [[String]] { lock.lock(); defer { lock.unlock() }; return calls }
    var dumps: Int { all.filter { $0.starts(with: ["bundle", "dump"]) }.count }
}

@MainActor struct BrewfileExportBackupTests {
    nonisolated static func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tankard-0914-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// A fake brew whose dump truncates and rewrites the file, as the real one does.
    static func store(file: URL, writes: [String], log: DumpLog, onDump: (@Sendable () -> Void)? = nil) -> BrewfileStore {
        let s = BrewfileStore()
        let next = DumpLog()   // counts dumps to pick the content
        s.run = { args in
            log.add(args)
            if args.starts(with: ["bundle", "dump"]) {
                onDump?()
                let i = next.all.count
                next.add(args)
                try Data(writes[min(i, writes.count - 1)].utf8).write(to: file)
            }
            return ProcessResult(exitCode: 0, stdout: Data(), stderr: Data())
        }
        return s
    }

    nonisolated static func backups(in dir: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("Brewfile.tankard-backup-") }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    @Test func existingBrewfileIsBackedUpBeforeTheDump() async throws {
        let dir = try Self.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("Brewfile")
        try Data("brew \"mine\"\n".utf8).write(to: file)
        let log = DumpLog()
        let seen = DumpLog()
        let s = Self.store(file: file, writes: ["brew \"new\"\n"], log: log, onDump: {
            // At the moment brew would truncate the file, a backup must exist.
            let b = (try? Self.backups(in: dir)) ?? []
            seen.add(b.compactMap { try? String(contentsOf: $0, encoding: .utf8) })
        })
        s.export(to: file.path, force: true)
        await s.waitForIdle()
        #expect(seen.all == [["brew \"mine\"\n"]])
        let b = try Self.backups(in: dir)
        #expect(b.count == 1)
        #expect(try String(contentsOf: file, encoding: .utf8) == "brew \"new\"\n")
    }

    /// Two exports in the same second: the second backup must not replace the first.
    @Test func aSecondExportKeepsTheFirstBackup() async throws {
        let dir = try Self.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("Brewfile")
        try Data("v1\n".utf8).write(to: file)
        let s = Self.store(file: file, writes: ["v2\n", "v3\n"], log: DumpLog())
        s.export(to: file.path, force: true)
        await s.waitForIdle()
        s.export(to: file.path, force: true)
        await s.waitForIdle()
        let texts = try Self.backups(in: dir).map { try String(contentsOf: $0, encoding: .utf8) }
        #expect(Set(texts) == ["v1\n", "v2\n"])
        #expect(texts.count == 2)
    }

    @Test func aFailedBackupRefusesTheExport() async throws {
        let dir = try Self.tempDir()
        defer {
            _ = chmod(dir.path, 0o700)
            try? FileManager.default.removeItem(at: dir)
        }
        let file = dir.appendingPathComponent("Brewfile")
        try Data("mine\n".utf8).write(to: file)
        #expect(chmod(dir.path, 0o500) == 0)   // no new files next to the Brewfile
        let log = DumpLog()
        let s = Self.store(file: file, writes: ["new\n"], log: log)
        s.export(to: file.path, force: true)
        await s.waitForIdle()
        guard case .failed(let m) = s.page else { Issue.record("not failed: \(s.page)"); return }
        #expect(m.contains("back up"))
        #expect(log.dumps == 0)
        #expect(try String(contentsOf: file, encoding: .utf8) == "mine\n")
    }

    /// Guard: with no file there is nothing to copy and the dump runs as before.
    @Test func noBackupWithoutAnExistingFile() async throws {
        let dir = try Self.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("Brewfile")
        let log = DumpLog()
        let s = Self.store(file: file, writes: ["new\n"], log: log)
        s.export(to: file.path, force: true)   // nothing there yet
        await s.waitForIdle()
        #expect(log.dumps == 1)
        #expect(try Self.backups(in: dir).isEmpty)
    }

    /// A file that appeared after the save panel looked (force false) is
    /// copied too: brew's own check is made long before it truncates.
    @Test func aFileThatAppearedAfterThePanelIsCopiedToo() async throws {
        let dir = try Self.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("Brewfile")
        try Data("mine\n".utf8).write(to: file)
        let s = Self.store(file: file, writes: ["new\n"], log: DumpLog())
        s.export(to: file.path, force: false)
        await s.waitForIdle()
        let texts = try Self.backups(in: dir).map { try String(contentsOf: $0, encoding: .utf8) }
        #expect(texts == ["mine\n"])
    }

    /// A failed dump names the saved copy.
    @Test func aFailedDumpSaysWhereTheCopyIs() async throws {
        let dir = try Self.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("Brewfile")
        try Data("mine\n".utf8).write(to: file)
        let s = BrewfileStore()
        s.run = { _ in ProcessResult(exitCode: 1, stdout: Data(), stderr: Data("Error: disk full\n".utf8)) }
        s.export(to: file.path, force: true)
        await s.waitForIdle()
        guard case .failed(let m) = s.page else { Issue.record("not failed: \(s.page)"); return }
        let backup = try #require(try Self.backups(in: dir).first)
        #expect(m.contains(backup.lastPathComponent), "\(m)")
    }

    /// A FIFO at the path is refused without blocking, and nothing is dumped.
    @Test func aFifoAtThePathIsRefusedWithoutBlocking() async throws {
        let dir = try Self.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fifo = dir.appendingPathComponent("Brewfile")
        #expect(mkfifo(fifo.path, 0o600) == 0)
        let log = DumpLog()
        let s = BrewfileStore()
        s.run = { args in log.add(args); return ProcessResult(exitCode: 0, stdout: Data(), stderr: Data()) }
        s.readBytes = { _ in Data() }   // the real reader would refuse the FIFO too; this test is about the backup
        s.export(to: fifo.path, force: true)
        await s.waitForIdle()
        guard case .failed = s.page else { Issue.record("not failed: \(s.page)"); return }
        #expect(log.dumps == 0)
    }
}
