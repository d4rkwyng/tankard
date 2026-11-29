import Foundation

/// 0.9.4 (QA hold A1): one brew.env file as it is on disk now, for the
/// check that Clean Up cannot autoremove (CleanupAutoremoveProof).
public enum BrewEnvFileRead: Sendable, Equatable {
    /// No such file: bin/brew skips it (`[[ -r file ]] || return 0`).
    case missing
    /// Something is there that Tankard cannot read as text: not a regular
    /// file, no permission, a link to nothing, not UTF-8.
    case unreadable
    /// The file's text, byte for byte (a byte order mark stays in it).
    case text(String)

    /// Reads `path` from the disk.
    public static func fromDisk(_ path: String) -> BrewEnvFileRead {
        var info = stat()
        if lstat(path, &info) != 0 {
            return errno == ENOENT || errno == ENOTDIR ? .missing : .unreadable
        }
        // Through a link, and only a regular file (never a pipe or a folder).
        guard stat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              let data = FileManager.default.contents(atPath: path) else { return .unreadable }
        // Exactly the bytes: String(data:encoding:) drops a byte order mark,
        // which bin/brew does not.
        let text = String(decoding: data, as: UTF8.self)
        guard text.utf8.elementsEqual(data) else { return .unreadable }
        return .text(text)
    }
}
