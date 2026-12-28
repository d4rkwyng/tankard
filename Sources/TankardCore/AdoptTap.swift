import Foundation

// Adopt Apps from the homebrew/cask tap on this Mac (Intelbrew mode, or any
// brew told not to use Homebrew's API). There is no cask.json there, and
// `brew info` for every cask would take minutes. So the cask files are read
// as text, no Ruby run, for the ones that mention an app that is on this
// Mac; only those go to `brew info`, whose answer decides the match. The
// text check only has to miss nothing: a cask too many costs a name on a
// command line, a missed one lists its app under "No cask".

public struct CaskTapCandidates: Sendable, Equatable {
    /// Casks in the tap.
    public var total: Int
    /// Tokens of the casks that may match one of the apps, sorted.
    public var tokens: [String]
}

public enum CaskTapReader {
    public static let tap = "homebrew/cask"

    /// The tap's Casks folder, or nil when homebrew/cask isn't tapped.
    public static func casksDirectory(repository: String) -> URL? {
        guard let tapped = TapIndexer(repository: repository).taps().first(where: { $0.0.lowercased() == tap }) else { return nil }
        let dir = tapped.1.appendingPathComponent("Casks", isDirectory: true)
        return FileManager.default.fileExists(atPath: dir.path) ? dir : nil
    }

    public static func candidates(in directory: URL, apps: [InstalledApp]) -> CaskTapCandidates {
        let wanted = Wanted(apps: apps)
        var total = 0
        var tokens: Set<String> = []
        for file in TapIndexer.rubyFiles(in: directory) {
            total += 1
            guard let data = try? Data(contentsOf: file), wanted.mentioned(in: data) else { continue }
            tokens.insert(file.deletingPathExtension().lastPathComponent)
        }
        return CaskTapCandidates(total: total, tokens: tokens.sorted())
    }

    /// What `AdoptIndex` looks casks up by: app file names, suite folders
    /// and bundle ids, all lower-cased.
    struct Wanted {
        var names: Set<String> = []
        var ids: Set<String> = []

        init(apps: [InstalledApp]) {
            // The same apps the matcher skips before it looks at a cask.
            for a in apps where !a.hasMASReceipt && a.bundleID?.lowercased().hasPrefix("com.apple.") != true {
                names.insert(a.fileName.lowercased())
                let parts = a.relativePath.split(separator: "/")
                if parts.count > 1 { names.insert(parts[0].lowercased()) }
                if let id = a.bundleID?.lowercased(), !id.isEmpty { ids.insert(id) }
            }
        }

        func mentioned(in source: Data) -> Bool {
            CaskTapReader.strings(in: source).contains(where: matches)
        }

        func matches(_ literal: String) -> Bool {
            let s = literal.lowercased()
            for part in s.split(separator: "/") {
                if part.contains(CaskTapReader.interpolated) {
                    if matchesPattern(part) { return true }
                } else if names.contains(String(part)) || ids.contains(Self.idPart(part)) {
                    return true
                }
            }
            return false
        }

        /// "Preferences/org.foo.plist*" names org.foo.
        static func idPart(_ part: Substring) -> String {
            var p = String(part)
            while p.hasSuffix("*") { p.removeLast() }
            for suffix in AdoptIndex.fileSuffixes where p.hasSuffix(suffix) { return String(p.dropLast(suffix.count)) }
            return p
        }

        /// "Foo #{version.major}.app": anything may stand for the `#{…}`.
        /// Without a letter of its own it says nothing, unless it is an app.
        func matchesPattern(_ part: Substring) -> Bool {
            let pieces = part.split(separator: CaskTapReader.interpolated, omittingEmptySubsequences: false).map(String.init)
            guard part.hasSuffix(".app") || pieces.contains(where: { $0.contains(where: \.isLetter) }) else { return false }
            return names.contains { Self.fits($0, pieces) } || ids.contains { Self.fits($0, pieces) }
        }

        static func fits(_ text: String, _ pieces: [String]) -> Bool {
            guard let first = pieces.first, let last = pieces.last, pieces.count > 1 else { return text == pieces.first }
            guard text.count >= first.count + last.count, text.hasPrefix(first), text.hasSuffix(last) else { return false }
            var rest = text.dropFirst(first.count).dropLast(last.count)
            for piece in pieces.dropFirst().dropLast() where !piece.isEmpty {
                guard let r = rest.range(of: piece) else { return false }
                rest = rest[r.upperBound...]
            }
            return true
        }
    }

    /// Stands for one `#{…}` in `strings(in:)`.
    static let interpolated: Character = "\u{1}"

    /// The quoted strings of a cask file, line by line, comments left out.
    /// `#{…}` in a double-quoted string becomes `interpolated`, whatever is
    /// inside it (quotes too: `#{version.split(",").first}`).
    static func strings(in source: Data) -> [String] {
        let quote = UInt8(ascii: "\""), single = UInt8(ascii: "'"), escape = UInt8(ascii: "\\")
        let hash = UInt8(ascii: "#"), open = UInt8(ascii: "{"), close = UInt8(ascii: "}")
        var out: [String] = []
        for line in source.split(separator: UInt8(ascii: "\n")) {
            let b = Array(line)
            var i = 0
            while i < b.count {
                if b[i] == hash { break } // a comment
                guard b[i] == quote || b[i] == single else { i += 1; continue }
                let q = b[i]
                var text: [UInt8] = []
                i += 1
                while i < b.count, b[i] != q {
                    if b[i] == escape, i + 1 < b.count {
                        text.append(b[i + 1])
                        i += 2
                    } else if q == quote, b[i] == hash, i + 1 < b.count, b[i + 1] == open {
                        var depth = 1
                        i += 2
                        while i < b.count, depth > 0 {
                            if b[i] == open { depth += 1 } else if b[i] == close { depth -= 1 }
                            i += 1
                        }
                        text.append(1)
                    } else {
                        text.append(b[i])
                        i += 1
                    }
                }
                i += 1
                out.append(String(decoding: text, as: UTF8.self))
            }
        }
        return out
    }
}
