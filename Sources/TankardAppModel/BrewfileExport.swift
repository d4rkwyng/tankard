import Foundation

// 0.9.14: exporting a Brewfile never lets brew write to the
// user's own path. brew bundle dump writes a temp file in the same folder
// (same volume, so the last step is an atomic rename(2)); an existing
// Brewfile is copied aside first and the copy is kept.
//
// Decisions, each pinned by a test (V0914BrewfileExportTests):
// - A symlinked Brewfile is written THROUGH: the link's final target is
//   replaced and the link stays a link (a dotfiles repo keeps working); the
//   backup sits beside the real file. A dangling link is refused.
// - The backup is taken right before the rename, so an edit made while brew
//   was dumping is in the backup. If the Brewfile changes between the copy and
//   the rename (inode, size or modification time), nothing is replaced.
// - The new file gets the old file's permission bits. A file owned by another
//   user is refused (rename would change its owner). Extended attributes and
//   ACLs of the old file are not carried over, and other hard links to the old
//   file keep the old content (the rename replaces the name, not the inode).

/// What can go wrong, in words for the user. `backup` is the saved copy's
/// path when one was made before the failure.
public struct BrewfileExportFailure: Error, CustomStringConvertible, Equatable {
    public var message: String
    public var backup: String?

    public var description: String {
        guard let backup else { return message }
        return message + "\n" + String(localized: "Your previous Brewfile is saved as \(backup).")
    }
}

/// The file steps of an export, replaceable in tests.
public struct BrewfileExportFiles: Sendable {
    /// The path the new file is really written to: the path itself, or a
    /// symlink's final target.
    public var resolve: @Sendable (String) throws -> String
    /// A not-yet-existing unique name beside the target.
    public var tempPath: @Sendable (String) throws -> String
    /// Backs up an existing target, then renames `temp` over it (or into
    /// place when there is none). `replace`: the user agreed to replace an
    /// existing file. Returns the backup's path.
    public var commit: @Sendable (_ temp: String, _ target: String, _ replace: Bool) throws -> String?
    /// Removes the temp (it may already be gone).
    public var discard: @Sendable (String) -> Void
    /// Removes temps an earlier export left beside the target.
    public var sweep: @Sendable (String) -> Void = { _ in }

    public static let live = BrewfileExportFiles(
        resolve: { try BrewfileExport.resolve($0) },
        tempPath: { try BrewfileExport.tempPath(beside: $0) },
        commit: { try BrewfileExport.commit(temp: $0, target: $1, replace: $2) },
        discard: { unlink($0) },
        sweep: { BrewfileExport.sweepTemps(beside: $0) })
}

public enum BrewfileExport {
    static func failure(_ message: String, backup: String? = nil) -> BrewfileExportFailure {
        BrewfileExportFailure(message: message, backup: backup)
    }

    static func errnoText(_ path: String) -> String { "\(path): \(String(cString: strerror(errno)))" }

    public static func resolve(_ path: String) throws -> String {
        var st = stat()
        guard lstat(path, &st) == 0 else {
            if errno == ENOENT { return path }
            throw failure(String(localized: "Tankard couldn't replace the Brewfile. The old one is unchanged.") + "\n" + errnoText(path))
        }
        guard (st.st_mode & S_IFMT) == S_IFLNK else { return path }
        guard let real = realpath(path, nil) else {
            throw failure(String(localized: "This Brewfile is a link to a file that doesn't exist, so Tankard didn't export to it."))
        }
        defer { free(real) }
        return String(cString: real)
    }

    public static func tempPath(beside target: String) throws -> String {
        let dir = (target as NSString).deletingLastPathComponent
        let name = (target as NSString).lastPathComponent
        for _ in 0..<20 {
            let candidate = (dir.isEmpty ? "." : dir) + "/." + name + ".tankard-tmp-" + UUID().uuidString.prefix(8)
            var st = stat()
            if lstat(candidate, &st) != 0 && errno == ENOENT { return candidate }
        }
        throw failure(String(localized: "Tankard couldn't replace the Brewfile. The old one is unchanged.") + "\n" + dir)
    }

    /// Temps no export is still writing are at least this old.
    static let staleTempAge: TimeInterval = 3600

    /// Quitting Tankard while brew writes the temp leaves it behind. The next
    /// export of the same Brewfile removes it: only a regular file of this
    /// user, with exactly the name `tempPath` gives, untouched for an hour.
    static func sweepTemps(beside target: String, now: Date = Date()) {
        let dir = (target as NSString).deletingLastPathComponent
        let prefix = "." + (target as NSString).lastPathComponent + ".tankard-tmp-"
        let folder = dir.isEmpty ? "." : dir
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [] where name.hasPrefix(prefix) {
            let tail = name.dropFirst(prefix.count)
            guard tail.count == 8, tail.allSatisfy({ ("0"..."9").contains($0) || ("A"..."F").contains($0) }) else { continue }
            let path = folder + "/" + name
            var st = stat()
            guard lstat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_uid == geteuid(), st.st_nlink == 1,
                  now.timeIntervalSince1970 - TimeInterval(st.st_mtimespec.tv_sec) >= staleTempAge else { continue }
            unlink(path)
        }
    }

    /// What was copied: the source's identity, to notice a change before the rename.
    struct Copied {
        var path: String
        var inode: UInt64
        var size: Int64
        var mtime: timespec
    }

    static func sameFile(_ a: stat, _ b: Copied) -> Bool {
        UInt64(a.st_ino) == b.inode && Int64(a.st_size) == b.size
            && a.st_mtimespec.tv_sec == b.mtime.tv_sec && a.st_mtimespec.tv_nsec == b.mtime.tv_nsec
    }

    /// A timestamped copy of `path` beside it, created exclusively (`-2`,
    /// `-3`, ... when a name is taken: it never replaces a file).
    static func copyAside(_ path: String, date: Date = Date()) throws -> Copied {
        // O_NONBLOCK: a FIFO at the path must not hang the open (refused below).
        let src = open(path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_NOCTTY | O_CLOEXEC)
        guard src >= 0 else { throw failure(errnoText(path)) }
        defer { close(src) }
        var info = stat()
        guard fstat(src, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
            throw failure(String(localized: "Tankard can only replace a regular Brewfile that you own. Nothing was changed."))
        }
        let base = path + "." + HomebrewManagement.backupSuffix(date)
        for n in 1..<1000 {
            let candidate = n == 1 ? base : base + "-\(n)"
            let dst = open(candidate, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode_t(info.st_mode & 0o777))
            if dst < 0 {
                if errno == EEXIST { continue }
                throw failure(errnoText(candidate))
            }
            var ok = true
            var buf = [UInt8](repeating: 0, count: 64 * 1024)
            copy: while true {
                let got = read(src, &buf, buf.count)
                if got < 0 { ok = false; break }
                if got == 0 { break }
                var off = 0
                while off < got {
                    let w = buf.withUnsafeBytes { write(dst, $0.baseAddress! + off, got - off) }
                    if w <= 0 { ok = false; break copy }
                    off += w
                }
            }
            if ok, fsync(dst) != 0 { ok = false }
            let err = errno
            close(dst)
            if !ok {
                unlink(candidate)   // our own partial file, just created
                errno = err
                throw failure(errnoText(candidate))
            }
            return Copied(path: candidate, inode: UInt64(info.st_ino), size: Int64(info.st_size), mtime: info.st_mtimespec)
        }
        throw failure(String(localized: "Tankard couldn't back up the existing Brewfile, so it didn't replace it. Nothing was changed.") + "\n" + path)
    }

    public static func commit(temp: String, target: String, replace: Bool) throws -> String? {
        var tst = stat()
        guard lstat(temp, &tst) == 0, (tst.st_mode & S_IFMT) == S_IFREG else {
            throw failure(String(localized: "Tankard couldn't replace the Brewfile. The old one is unchanged.") + "\n" + temp)
        }
        // Make the new bytes durable before they can replace anything.
        let tfd = open(temp, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        if tfd >= 0 { _ = fsync(tfd); close(tfd) }
        var cur = stat()
        if lstat(target, &cur) != 0 {
            guard errno == ENOENT else { throw failure(errnoText(target)) }
            // Nothing there: rename only if still nothing there (never over a file that just appeared).
            if renamex_np(temp, target, UInt32(RENAME_EXCL)) == 0 { return nil }
            if errno == EEXIST { throw failure(String(localized: "A Brewfile is already there, so Tankard didn't replace it. Nothing was changed.")) }
            throw failure(String(localized: "Tankard couldn't replace the Brewfile. The old one is unchanged.") + "\n" + errnoText(target))
        }
        guard replace else { throw failure(String(localized: "A Brewfile is already there, so Tankard didn't replace it. Nothing was changed.")) }
        guard (cur.st_mode & S_IFMT) == S_IFREG, cur.st_uid == geteuid() else {
            throw failure(String(localized: "Tankard can only replace a regular Brewfile that you own. Nothing was changed."))
        }
        let copied = try copyAside(target)
        let backup = copied.path
        // Same permission bits as the file it replaces.
        guard chmod(temp, cur.st_mode & 0o7777) == 0 else {
            throw failure(String(localized: "Tankard couldn't replace the Brewfile. The old one is unchanged.") + "\n" + errnoText(temp), backup: backup)
        }
        // An edit between the copy and now is not in the copy: refuse.
        var again = stat()
        guard lstat(target, &again) == 0, sameFile(again, copied) else {
            throw failure(String(localized: "The Brewfile changed while Tankard was exporting, so Tankard didn't replace it."), backup: backup)
        }
        guard rename(temp, target) == 0 else {
            throw failure(String(localized: "Tankard couldn't replace the Brewfile. The old one is unchanged.") + "\n" + errnoText(target), backup: backup)
        }
        return backup
    }
}
