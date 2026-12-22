import Foundation

/// Device and inode of a directory, so two paths can be told apart even
/// when one of them is reached through a symlink.
public struct FileIdentity: Hashable, Sendable {
    public var device: UInt64
    public var inode: UInt64
    public init(device: UInt64, inode: UInt64) {
        self.device = device
        self.inode = inode
    }
}

/// Identity checks for Cellar kegs and the `opt` links that point at them.
public enum KegFiles {
    /// The identity of a real keg folder: `lstat` (the path itself, not a
    /// symlink) must be a directory, and the folder must not be empty.
    /// nil when the path is gone, a symlink, a file, or an empty folder.
    public static func kegIdentity(_ path: String) -> FileIdentity? {
        var st = stat()
        guard lstat(path, &st) == 0, st.st_mode & S_IFMT == S_IFDIR else { return nil }
        guard let contents = try? FileManager.default.contentsOfDirectory(atPath: path), !contents.isEmpty else {
            return nil
        }
        return FileIdentity(device: UInt64(truncatingIfNeeded: st.st_dev),
                            inode: UInt64(truncatingIfNeeded: st.st_ino))
    }

    /// The identity of the directory `path` resolves to (`stat` follows
    /// symlinks). nil when the path is gone or does not resolve to a directory.
    public static func followedIdentity(_ path: String) -> FileIdentity? {
        var st = stat()
        guard stat(path, &st) == 0, st.st_mode & S_IFMT == S_IFDIR else { return nil }
        return FileIdentity(device: UInt64(truncatingIfNeeded: st.st_dev),
                            inode: UInt64(truncatingIfNeeded: st.st_ino))
    }

    /// Version folder names of real kegs in `<cellar>/<name>`. An empty
    /// list means the rack is missing. nil means the rack exists but
    /// cannot be read (fail closed: the caller must not guess).
    public static func kegVersions(cellar: String, name: String) -> [String]? {
        let rack = cellar + "/" + name
        var st = stat()
        if lstat(rack, &st) != 0 { return [] }
        guard st.st_mode & S_IFMT == S_IFDIR else { return nil }
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: rack) else { return nil }
        return names.filter { !$0.hasPrefix(".") && kegIdentity(rack + "/" + $0) != nil }
            .sorted { PkgVersion(parsing: $0) < PkgVersion(parsing: $1) }
    }
}
