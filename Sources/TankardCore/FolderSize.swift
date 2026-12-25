import Darwin
import Foundation

/// The size of a folder (or a file), counted as brew counts packages: every
/// entry's own length, links not followed, a file with several names once.
public struct FolderSize: Sendable, Equatable {
    public var bytes: Int64
    /// Entries that couldn't be read. Their size is missing from `bytes`.
    public var unreadable: Int

    public init(bytes: Int64, unreadable: Int = 0) {
        self.bytes = bytes
        self.unreadable = unreadable
    }

    /// nil: nothing is there. Throws `CancellationError` when the task it
    /// runs in is cancelled. Off the main thread: a big folder takes seconds.
    public static func measure(_ path: String) throws -> FolderSize? {
        try Task.checkCancellation()
        guard let start = strdup(path) else { return nil }
        defer { free(start) }
        var paths: [UnsafeMutablePointer<CChar>?] = [start, nil]
        guard let walk = fts_open(&paths, FTS_PHYSICAL | FTS_NOCHDIR, nil) else { return FolderSize(bytes: 0, unreadable: 1) }
        defer { fts_close(walk) }
        struct File: Hashable { var device: dev_t; var inode: ino_t }
        var size = FolderSize(bytes: 0), named: Set<File> = [], seen = 0
        while let entry = fts_read(walk) {
            seen += 1
            if seen % 256 == 0 { try Task.checkCancellation() }
            switch Int32(entry.pointee.fts_info) {
            case FTS_DP:
                break // The folder again, after what is in it.
            case FTS_DNR, FTS_ERR, FTS_NS:
                // Gone since its folder was listed: nothing to count.
                if entry.pointee.fts_errno == ENOENT {
                    if entry.pointee.fts_level == 0 { return nil }
                } else {
                    size.unreadable += 1
                }
            default:
                guard let st = entry.pointee.fts_statp?.pointee else { size.unreadable += 1; continue }
                if st.st_mode & S_IFMT != S_IFDIR, st.st_nlink > 1,
                   !named.insert(File(device: st.st_dev, inode: st.st_ino)).inserted { continue }
                size.bytes += Int64(st.st_size)
            }
        }
        return size
    }
}
