import Darwin
import Foundation
import Testing
import TankardCore
@testable import TankardAppModel

// tank-astra-92 (0.9.14): Brewfile export never lets brew write to the user's
// own path (temp beside it, backup, rename). tank-brewfile-count-cancel-1:
// counting runs before that rename, so Cancel during `brew bundle list`
// leaves the destination as it was. Temp dirs only; no real brew, no real
// HOME. The fake brew writes where `--file=` says, as the real one does.

final class DumpLog: @unchecked Sendable {
    private let lock = NSLock()
    private var calls: [[String]] = []
    func add(_ a: [String]) { lock.lock(); calls.append(a); lock.unlock() }
    var all: [[String]] { lock.lock(); defer { lock.unlock() }; return calls }
    var dumps: Int { all.filter { $0.starts(with: ["bundle", "dump"]) }.count }
}

@MainActor struct BrewfileExportTests {
    nonisolated static func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tankard-0914-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    nonisolated static func fileArg(_ args: [String]) -> String? {
        args.first { $0.hasPrefix("--file=") }.map { String($0.dropFirst("--file=".count)) }
    }

    nonisolated static func ok() -> ProcessResult { ProcessResult(exitCode: 0, stdout: Data(), stderr: Data()) }

    /// A fake brew: a dump writes `text` to its `--file=` path (the real one
    /// truncates and writes there), after running `during`; then `then`.
    static func store(text: String = "brew \"new\"\n", log: DumpLog = DumpLog(), during: (@Sendable (String) -> Void)? = nil,
                      then: @escaping @Sendable () async throws -> ProcessResult = { ok() }) -> BrewfileStore {
        let s = BrewfileStore()
        s.run = { args in
            log.add(args)
            if args.starts(with: ["bundle", "dump"]), let path = fileArg(args) {
                try Data(text.utf8).write(to: URL(fileURLWithPath: path))
                during?(path)
                return try await then()
            }
            return ok()
        }
        return s
    }

    /// Everything beside the Brewfile, by name.
    nonisolated static func names(_ dir: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()
    }

    nonisolated static func backups(in dir: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("Brewfile.tankard-backup-") }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    static let original = "brew \"mine\"\n"

    static func setUp() throws -> (URL, URL) {
        let dir = try tempDir()
        let file = dir.appendingPathComponent("Brewfile")
        try Data(original.utf8).write(to: file)
        return (dir, file)
    }

    @Test func successReplacesTheContentAndKeepsABackup() async throws {
        let (dir, file) = try Self.setUp()
        defer { try? FileManager.default.removeItem(at: dir) }
        let log = DumpLog()
        let s = Self.store(log: log)
        s.export(to: file.path, force: true)
        await s.waitForIdle()
        guard case .exported = s.page else { Issue.record("not exported: \(s.page)"); return }
        #expect(try String(contentsOf: file, encoding: .utf8) == "brew \"new\"\n")
        let b = try Self.backups(in: dir)
        #expect(b.count == 1)
        let first = try #require(b.first)
        #expect(try String(contentsOf: first, encoding: .utf8) == Self.original)
        #expect(try Self.names(dir).count == 2)          // Brewfile and its backup: no temp left
        // brew never saw the user's path, and never got --force.
        let dump = try #require(log.all.first)
        #expect(Self.fileArg(dump) != file.path)
        #expect(!dump.contains("--force"))
    }

    @Test func aTimeoutMidDumpLeavesTheBrewfileByteIdentical() async throws {
        let (dir, file) = try Self.setUp()
        defer { try? FileManager.default.removeItem(at: dir) }
        let s = Self.store(text: "brew \"partial", then: { try await Task.sleep(for: .seconds(30)); return Self.ok() })
        s.timeout = .milliseconds(200)
        s.export(to: file.path, force: true)
        await s.waitForIdle()
        guard case .failed = s.page else { Issue.record("not failed: \(s.page)"); return }
        #expect(try String(contentsOf: file, encoding: .utf8) == Self.original)
        #expect(try Self.names(dir) == ["Brewfile"])
    }

    @Test func aCancelMidDumpLeavesTheBrewfileByteIdentical() async throws {
        let (dir, file) = try Self.setUp()
        defer { try? FileManager.default.removeItem(at: dir) }
        let started = DumpLog()
        let s = Self.store(text: "brew \"partial", during: { _ in started.add(["written"]) },
                           then: { try await Task.sleep(for: .seconds(30)); return Self.ok() })
        s.export(to: file.path, force: true)
        for _ in 0..<200 where started.all.isEmpty { try await Task.sleep(for: .milliseconds(25)) }
        #expect(!started.all.isEmpty)
        s.dismiss()
        await s.waitForIdle()
        for _ in 0..<100 {
            if try Self.names(dir) == ["Brewfile"] { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(try String(contentsOf: file, encoding: .utf8) == Self.original)
        #expect(try Self.names(dir) == ["Brewfile"])
    }

    @Test func aFailedDumpLeavesNoTempAndTheOriginal() async throws {
        let (dir, file) = try Self.setUp()
        defer { try? FileManager.default.removeItem(at: dir) }
        let s = Self.store(text: "brew \"partial", then: { ProcessResult(exitCode: 1, stdout: Data(), stderr: Data("Error: disk full\n".utf8)) })
        s.export(to: file.path, force: true)
        await s.waitForIdle()
        guard case .failed(let m) = s.page else { Issue.record("not failed: \(s.page)"); return }
        #expect(m.contains("disk full"))
        #expect(try String(contentsOf: file, encoding: .utf8) == Self.original)
        #expect(try Self.names(dir) == ["Brewfile"])
    }

    /// An edit made while brew was dumping is in the backup (it is taken after the dump).
    @Test func anEditDuringTheDumpSurvivesInTheBackup() async throws {
        let (dir, file) = try Self.setUp()
        defer { try? FileManager.default.removeItem(at: dir) }
        let s = Self.store(during: { _ in try? Data("brew \"edited meanwhile\"\n".utf8).write(to: file) })
        s.export(to: file.path, force: true)
        await s.waitForIdle()
        guard case .exported = s.page else { Issue.record("not exported: \(s.page)"); return }
        let b = try Self.backups(in: dir)
        #expect(try b.map { try String(contentsOf: $0, encoding: .utf8) } == ["brew \"edited meanwhile\"\n"])
        #expect(try String(contentsOf: file, encoding: .utf8) == "brew \"new\"\n")
    }

    /// Two exports in the same second: the second backup does not replace the first.
    @Test func aSecondExportKeepsTheFirstBackup() async throws {
        let (dir, file) = try Self.setUp()
        defer { try? FileManager.default.removeItem(at: dir) }
        let s = Self.store(text: "v2\n")
        s.export(to: file.path, force: true)
        await s.waitForIdle()
        let s2 = Self.store(text: "v3\n")
        s2.export(to: file.path, force: true)
        await s2.waitForIdle()
        let texts = try Self.backups(in: dir).map { try String(contentsOf: $0, encoding: .utf8) }
        #expect(Set(texts) == [Self.original, "v2\n"])
        #expect(texts.count == 2)
    }

    @Test func aBackupThatCantBeMadeRefusesAndLeavesNoTemp() async throws {
        let (dir, file) = try Self.setUp()
        defer {
            _ = chmod(file.path, 0o600)
            try? FileManager.default.removeItem(at: dir)
        }
        #expect(chmod(file.path, 0o200) == 0)   // write-only: brew could replace it, but it can't be copied
        let s = Self.store()
        s.export(to: file.path, force: true)
        await s.waitForIdle()
        guard case .failed = s.page else { Issue.record("not failed: \(s.page)"); return }
        #expect(chmod(file.path, 0o600) == 0)
        #expect(try String(contentsOf: file, encoding: .utf8) == Self.original)
        #expect(try Self.names(dir) == ["Brewfile"])
    }

    /// Without the save panel's Replace an existing file is not replaced.
    @Test func anExistingFileWithoutReplaceIsLeftAlone() async throws {
        let (dir, file) = try Self.setUp()
        defer { try? FileManager.default.removeItem(at: dir) }
        let s = Self.store()
        s.export(to: file.path, force: false)
        await s.waitForIdle()
        guard case .failed = s.page else { Issue.record("not failed: \(s.page)"); return }
        #expect(try String(contentsOf: file, encoding: .utf8) == Self.original)
        #expect(try Self.names(dir) == ["Brewfile"])
    }

    /// A symlinked Brewfile is written through: the link stays a link, the
    /// real file gets the new content, its backup sits beside it.
    @Test func aSymlinkedBrewfileIsWrittenThrough() async throws {
        let dir = try Self.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let real = dir.appendingPathComponent("dotfiles")
        let home = dir.appendingPathComponent("home")
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try Data(Self.original.utf8).write(to: real.appendingPathComponent("Brewfile"))
        let link = home.appendingPathComponent("Brewfile")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: real.appendingPathComponent("Brewfile").path)
        let s = Self.store()
        s.export(to: link.path, force: true)
        await s.waitForIdle()
        guard case .exported = s.page else { Issue.record("not exported: \(s.page)"); return }
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == real.appendingPathComponent("Brewfile").path)
        #expect(try String(contentsOf: real.appendingPathComponent("Brewfile"), encoding: .utf8) == "brew \"new\"\n")
        #expect(try Self.names(home) == ["Brewfile"])
        let b = try Self.backups(in: real)
        #expect(try b.map { try String(contentsOf: $0, encoding: .utf8) } == [Self.original])
        #expect(try Self.names(real).count == 2)
    }

    @Test func aDanglingLinkIsRefusedWithoutADump() async throws {
        let dir = try Self.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let link = dir.appendingPathComponent("Brewfile")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: dir.appendingPathComponent("nowhere").path)
        let log = DumpLog()
        let s = Self.store(log: log)
        s.export(to: link.path, force: true)
        await s.waitForIdle()
        guard case .failed = s.page else { Issue.record("not failed: \(s.page)"); return }
        #expect(log.dumps == 0)
        #expect(try Self.names(dir) == ["Brewfile"])
    }

    /// Guard: the new file has the old file's permission bits.
    @Test func theModeOfTheOldFileIsKept() async throws {
        let (dir, file) = try Self.setUp()
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(chmod(file.path, 0o600) == 0)
        let s = Self.store()
        s.export(to: file.path, force: true)
        await s.waitForIdle()
        var st = stat()
        #expect(stat(file.path, &st) == 0)
        #expect(st.st_mode & 0o7777 == 0o600)
    }

    /// Guard: no file yet means no backup, and the file appears.
    @Test func noFileYetNoBackup() async throws {
        let dir = try Self.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("Brewfile")
        let s = Self.store()
        s.export(to: file.path, force: false)
        await s.waitForIdle()
        guard case .exported = s.page else { Issue.record("not exported: \(s.page)"); return }
        #expect(try String(contentsOf: file, encoding: .utf8) == "brew \"new\"\n")
        #expect(try Self.names(dir) == ["Brewfile"])
    }

    /// A FIFO at the path is refused without blocking, and the dump's temp is removed.
    @Test func aFifoAtThePathIsRefusedWithoutBlocking() async throws {
        let dir = try Self.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fifo = dir.appendingPathComponent("Brewfile")
        #expect(mkfifo(fifo.path, 0o600) == 0)
        let s = BrewfileStore()
        let fifoPath = fifo.path
        s.run = { args in   // never open the FIFO for writing: that would block
            if args.starts(with: ["bundle", "dump"]), let p = Self.fileArg(args), p != fifoPath { try Data("new\n".utf8).write(to: URL(fileURLWithPath: p)) }
            return Self.ok()
        }
        s.export(to: fifo.path, force: true)
        await s.waitForIdle()
        guard case .failed = s.page else { Issue.record("not failed: \(s.page)"); return }
        #expect(try Self.names(dir) == ["Brewfile"])
    }

    /// A cancel that arrives just as the dump exits 0 must not run the replace.
    @Test func aCancelRightAfterTheDumpFinishesReplacesNothing() async throws {
        let (dir, file) = try Self.setUp()
        defer { try? FileManager.default.removeItem(at: dir) }
        let s = BrewfileStore()
        let dismissed = DumpLog()
        s.run = { args in
            if args.starts(with: ["bundle", "dump"]), let p = Self.fileArg(args) {
                try Data("brew \"new\"\n".utf8).write(to: URL(fileURLWithPath: p))
                await MainActor.run { s.dismiss() }   // the user cancels; brew had already finished
                dismissed.add(["dismissed"])
            }
            return Self.ok()
        }
        s.export(to: file.path, force: true)
        // dismiss() drops the task handle, so there is nothing to await: wait until the
        // cancel happened, then for the temp to go (up to 10 s each, loaded CI).
        for _ in 0..<400 where dismissed.all.isEmpty { try await Task.sleep(for: .milliseconds(25)) }
        #expect(!dismissed.all.isEmpty)
        for _ in 0..<400 {
            if try Self.names(dir) == ["Brewfile"] { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        try await Task.sleep(for: .milliseconds(300))   // and a moment for a wrongly run replace to show up
        #expect(try String(contentsOf: file, encoding: .utf8) == Self.original)
        #expect(try Self.names(dir) == ["Brewfile"])
    }

    #if DEBUG
    /// A cancel that lands after counting, while the export is held on
    /// `beforeCommit` (debug builds only), must not replace the Brewfile.
    /// The hold races a release against a 10 s sleep, so a missed release
    /// cannot hang the run.
    @Test func aCancelDuringThePauseBeforeCommitReplacesNothing() async throws {
        let (dir, file) = try Self.setUp()
        defer { try? FileManager.default.removeItem(at: dir) }
        let s = BrewfileStore()
        let paused = DumpLog()
        let release = Latch()
        s.beforeCommit = {
            paused.add(["paused"])
            // Detached so the export's own cancel does not cut the hold short.
            await Task.detached {
                await withTaskGroup(of: Void.self) { group in
                    group.addTask {
                        await withTaskCancellationHandler {
                            await release.wait()
                        } onCancel: {
                            release.release()
                        }
                    }
                    group.addTask { try? await Task.sleep(for: .seconds(10)) }
                    _ = await group.next()
                    group.cancelAll()
                }
            }.value
        }
        s.run = { args in
            if args.starts(with: ["bundle", "dump"]), let path = Self.fileArg(args) {
                try Data("brew \"new\"\n".utf8).write(to: URL(fileURLWithPath: path))
            }
            return Self.ok()
        }
        s.export(to: file.path, force: true)
        for _ in 0..<400 where paused.all.isEmpty { try await Task.sleep(for: .milliseconds(25)) }
        #expect(!paused.all.isEmpty)
        s.dismiss() // the export is held here, before the rename
        release.release()
        // dismiss() drops the task handle. Poll until the temp is gone (up to
        // 10 s): the defer after a cancel, or the rename if that cancel was ignored.
        for _ in 0..<400 {
            let names = try Self.names(dir)
            if !names.contains(where: { $0.contains("tankard-tmp") }) { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        let text = try String(contentsOf: file, encoding: .utf8)
        let names = try Self.names(dir)
        #expect(text == Self.original)
        #expect(names == ["Brewfile"])
    }
    #endif

    /// tank-brewfile-count-cancel-1: Cancel while `brew bundle list` is
    /// counting must not hide an already-replaced Brewfile. The sheet still
    /// says "Writing Brewfile…" and offers Cancel during that count, so a
    /// cancel then has to leave the destination as it was.
    @Test func aCancelDuringTheCountLeavesTheBrewfileUnchanged() async throws {
        let (dir, file) = try Self.setUp()
        defer { try? FileManager.default.removeItem(at: dir) }
        let listing = DumpLog()
        let s = BrewfileStore()
        s.run = { args in
            if args.starts(with: ["bundle", "dump"]), let path = Self.fileArg(args) {
                try Data("brew \"new\"\n".utf8).write(to: URL(fileURLWithPath: path))
                return Self.ok()
            }
            if args.starts(with: ["bundle", "list"]) {
                listing.add(args)
                try await Task.sleep(for: .seconds(30))
            }
            return Self.ok()
        }
        s.export(to: file.path, force: true)
        for _ in 0..<400 where listing.all.isEmpty { try await Task.sleep(for: .milliseconds(25)) }
        #expect(!listing.all.isEmpty)
        s.dismiss()
        // dismiss() drops the task handle. Poll until the temp is gone (up to
        // 10 s): a cancel before the rename deletes it; a cancel after the
        // rename leaves the new Brewfile in place.
        for _ in 0..<400 {
            let names = try Self.names(dir)
            if !names.contains(where: { $0.contains("tankard-tmp") }) { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        try await Task.sleep(for: .milliseconds(300))
        let text = try String(contentsOf: file, encoding: .utf8)
        let names = try Self.names(dir)
        #expect(text == Self.original)
        #expect(names == ["Brewfile"])
        #expect(s.page == .idle)
    }

    /// A read of the dump that fails while counting leaves the original
    /// Brewfile: counting runs before the rename.
    @Test func aReadFailureDuringTheCountLeavesTheOriginal() async throws {
        let (dir, file) = try Self.setUp()
        defer { try? FileManager.default.removeItem(at: dir) }
        struct Unreadable: Error {}
        let s = Self.store()
        s.readBytes = { _ in throw Unreadable() }
        s.export(to: file.path, force: true)
        await s.waitForIdle()
        guard case .failed = s.page else { Issue.record("not failed: \(s.page)"); return }
        #expect(try String(contentsOf: file, encoding: .utf8) == Self.original)
        #expect(try Self.names(dir) == ["Brewfile"])
    }

    /// A `brew bundle list` that fails while counting leaves the original
    /// Brewfile and deletes the dump's temp.
    @Test func aFailedCountLeavesTheBrewfileUnchanged() async throws {
        let (dir, file) = try Self.setUp()
        defer { try? FileManager.default.removeItem(at: dir) }
        let s = BrewfileStore()
        s.run = { args in
            if args.starts(with: ["bundle", "dump"]), let path = Self.fileArg(args) {
                try Data("brew \"new\"\n".utf8).write(to: URL(fileURLWithPath: path))
                return Self.ok()
            }
            if args.starts(with: ["bundle", "list"]) {
                throw BrewfileError.failed("list failed")
            }
            return Self.ok()
        }
        s.export(to: file.path, force: true)
        await s.waitForIdle()
        guard case .failed(let m) = s.page else { Issue.record("not failed: \(s.page)"); return }
        #expect(m.contains("list failed"))
        #expect(try String(contentsOf: file, encoding: .utf8) == Self.original)
        #expect(try Self.names(dir) == ["Brewfile"])
    }

    /// A timeout while counting leaves the original Brewfile and deletes the temp.
    @Test func aTimeoutDuringTheCountLeavesTheBrewfileUnchanged() async throws {
        let (dir, file) = try Self.setUp()
        defer { try? FileManager.default.removeItem(at: dir) }
        let s = BrewfileStore()
        s.timeout = .milliseconds(200)
        s.run = { args in
            if args.starts(with: ["bundle", "dump"]), let path = Self.fileArg(args) {
                try Data("brew \"new\"\n".utf8).write(to: URL(fileURLWithPath: path))
                return Self.ok()
            }
            if args.starts(with: ["bundle", "list"]) {
                try await Task.sleep(for: .seconds(30))
            }
            return Self.ok()
        }
        s.export(to: file.path, force: true)
        await s.waitForIdle()
        guard case .failed = s.page else { Issue.record("not failed: \(s.page)"); return }
        #expect(try String(contentsOf: file, encoding: .utf8) == Self.original)
        #expect(try Self.names(dir) == ["Brewfile"])
    }

    /// Guard: a commit that fails after counting still leaves the original
    /// Brewfile and deletes the temp.
    @Test func aCommitFailureAfterTheCountLeavesTheOriginal() async throws {
        let (dir, file) = try Self.setUp()
        defer { try? FileManager.default.removeItem(at: dir) }
        let s = Self.store()
        s.files = BrewfileExportFiles(
            resolve: { try BrewfileExport.resolve($0) },
            tempPath: { try BrewfileExport.tempPath(beside: $0) },
            commit: { _, _, _ in throw BrewfileExport.failure("commit failed") },
            discard: { unlink($0) })
        s.export(to: file.path, force: true)
        await s.waitForIdle()
        guard case .failed(let m) = s.page else { Issue.record("not failed: \(s.page)"); return }
        #expect(m.contains("commit failed"))
        #expect(try String(contentsOf: file, encoding: .utf8) == Self.original)
        #expect(try Self.names(dir) == ["Brewfile"])
    }

    /// Guard: the identity check that refuses a replace after an edit sees a size change.
    @Test func theIdentityCheckSeesAChange() throws {
        let (dir, file) = try Self.setUp()
        defer { try? FileManager.default.removeItem(at: dir) }
        var before = stat()
        #expect(stat(file.path, &before) == 0)
        let copied = BrewfileExport.Copied(path: "", inode: UInt64(before.st_ino), size: Int64(before.st_size), mtime: before.st_mtimespec)
        #expect(BrewfileExport.sameFile(before, copied))
        let h = try FileHandle(forWritingTo: file)
        try h.seekToEnd(); try h.write(contentsOf: Data("x".utf8)); try h.close()
        var after = stat()
        #expect(stat(file.path, &after) == 0)
        #expect(!BrewfileExport.sameFile(after, copied))
    }
}
