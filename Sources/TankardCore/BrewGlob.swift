import Darwin
import Foundation

/// `Pathname.glob` as Homebrew uses it for `uninstall` and `zap` paths: `*`
/// and `?`, one folder level each. A hidden name needs its dot
/// written out. Checked against Homebrew's own Ruby. Anything else Ruby would
/// expand (`**`, `{a,b}`, `[…]`, whose case rules are odd, a backslash) throws, so it can't be left out of a
/// list by mistake.
public enum BrewGlob {
    /// The existing paths a pattern names (absolute; `~` already replaced),
    /// and whether a folder on the way couldn't be read.
    public static func expand(_ pattern: String) throws -> (matches: [String], unreadable: Bool) {
        try expandLiteral("", pattern)
    }

    /// The same for a pattern under a folder whose own name is plain text.
    static func expandLiteral(_ folder: String, _ pattern: String) throws -> (matches: [String], unreadable: Bool) {
        let parts = pattern.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        let compiled = try parts.map { part -> [Token]? in
            guard let t = tokens(part) else { throw ZapUnavailable.unsupportedPattern(pattern) }
            return t.contains { if case .literal = $0 { false } else { true } } ? t : nil
        }
        var unreadable = false
        var found = [folder]
        for (i, part) in parts.enumerated() {
            guard let token = compiled[i] else {
                // Looked up at the next wildcard, or at the end.
                found = found.map { $0 + "/" + (Self.nameOnDisk($0 + "/" + part) ?? part) }
                continue
            }
            found = found.flatMap { folder -> [String] in
                let folds = pathconf(folder.isEmpty ? "/" : folder, _PC_CASE_SENSITIVE) == 0
                switch names(in: folder.isEmpty ? "/" : folder) {
                case .names(let all): return all.filter { matches(token, $0, foldingCase: folds) }.map { folder + "/" + $0 }
                case .missing: return []
                case .unreadable: unreadable = true; return []
                }
            }
        }
        // "X/" names a folder only.
        let foldersOnly = pattern.hasSuffix("/")
        func wanted(_ path: String) -> Bool {
            var st = stat()
            return !foldersOnly || (stat(path, &st) == 0 && st.st_mode & S_IFMT == S_IFDIR)
        }
        if parts.isEmpty { return ([folder.isEmpty ? "/" : folder], false) }
        // What the last wildcard found exists; plain names after it (or no wildcard) may not.
        if compiled.last! != nil { return (found.filter(wanted), unreadable) }
        found = found.filter {
            var st = stat()
            if lstat($0, &st) == 0 { return wanted($0) }
            if errno != ENOENT, errno != ENOTDIR { unreadable = true }
            return false
        }
        return (found, unreadable)
    }

    enum Token: Equatable {
        case literal(Unicode.Scalar)
        case any
        case one
    }

    /// nil: a wildcard this doesn't expand exactly as Ruby.
    static func tokens(_ part: String) -> [Token]? {
        let s = Array(part.unicodeScalars)
        // `.*` may or may not include "." and "..": that depends on Ruby's version.
        if s.count > 1, s[0] == ".", ["*", "?", "["].contains(s[1]) { return nil }
        var out: [Token] = []
        for c in s {
            switch c {
            case "{", "[", "\\": return nil
            case "*":
                if out.last == .any { return nil }
                out.append(.any)
            case "?": out.append(.one)
            default: out.append(.literal(c))
            }
        }
        return out
    }

    /// `foldingCase`: as Ruby does on a disk that ignores case (ASCII letters only).
    static func matches(_ pattern: [Token], _ name: String, foldingCase: Bool) -> Bool {
        func other(_ c: Unicode.Scalar) -> Unicode.Scalar {
            guard foldingCase, c.isASCII, c.properties.isAlphabetic else { return c }
            return Unicode.Scalar(c.value ^ 0x20) ?? c
        }
        let s = Array(name.unicodeScalars)
        if s.first == ".", pattern.first != .literal(".") { return false }
        var p = 0, i = 0
        var star: (p: Int, i: Int)?
        while i < s.count {
            if p < pattern.count {
                let hit: Bool
                switch pattern[p] {
                case .any:
                    star = (p, i)
                    p += 1
                    continue
                case .one: hit = true
                case .literal(let c): hit = c == s[i] || c == other(s[i])
                }
                if hit { p += 1; i += 1; continue }
            }
            guard let back = star else { return false }
            star = (back.p, back.i + 1)
            p = back.p + 1
            i = back.i + 1
        }
        return pattern[p...].allSatisfy { $0 == .any }
    }

    /// A path's last name as the disk has it (its case); nil when it can't be asked.
    private static func nameOnDisk(_ path: String) -> String? {
        var want = attrlist()
        want.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        want.commonattr = attrgroup_t(ATTR_CMN_NAME)
        var buffer = [UInt8](repeating: 0, count: 2048)
        guard getattrlist(path, &want, &buffer, buffer.count, UInt32(FSOPT_NOFOLLOW)) == 0 else { return nil }
        return buffer.withUnsafeBytes { raw in
            // The length, then a reference to the name: its offset (from the reference) and size.
            let offset = Int(raw.loadUnaligned(fromByteOffset: 4, as: Int32.self)), size = Int(raw.loadUnaligned(fromByteOffset: 8, as: UInt32.self))
            guard size > 1, offset >= 0, 4 + offset + size <= raw.count else { return nil }
            return String(decoding: raw[(4 + offset)..<(4 + offset + size - 1)], as: UTF8.self)
        }
    }

    private enum Listing { case names([String]), missing, unreadable }

    private static func names(in folder: String) -> Listing {
        guard let d = opendir(folder) else { return errno == ENOENT || errno == ENOTDIR ? .missing : .unreadable }
        defer { closedir(d) }
        var out: [String] = []
        while true {
            errno = 0
            guard let e = readdir(d) else { return errno == 0 ? .names(out) : .unreadable }
            let name = withUnsafePointer(to: &e.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(NAME_MAX) + 1) { String(cString: $0) }
            }
            if name != ".", name != ".." { out.append(name) }
        }
    }
}
