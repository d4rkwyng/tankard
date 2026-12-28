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
        /// Folders in /Applications that hold apps (suites).
        var folders: Set<String> = []
        var ids: Set<String> = []

        init(apps: [InstalledApp]) {
            // The same apps the matcher skips before it looks at a cask.
            for a in apps where !a.hasMASReceipt && a.bundleID?.lowercased().hasPrefix("com.apple.") != true {
                names.insert(a.fileName.lowercased())
                let parts = a.relativePath.split(separator: "/")
                if parts.count > 1 { folders.insert(parts[0].lowercased()) }
                if let id = a.bundleID?.lowercased(), !id.isEmpty { ids.insert(id) }
            }
        }

        func mentioned(in source: Data) -> Bool {
            CaskTapReader.strings(in: source).contains(where: matches)
        }

        func matches(_ literal: Literal) -> Bool {
            // A download address says where the app comes from, not what it is.
            guard !literal.text.contains("://") else { return false }
            for part in literal.text.lowercased().split(separator: "/") {
                if part.contains(CaskTapReader.interpolated) {
                    if matchesPattern(part, inSuite: literal.inSuite) { return true }
                } else if names.contains(String(part)) || folders.contains(String(part)) || ids.contains(Self.idPart(part)) {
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
        /// Only where the string is an app, a suite or an app ID: "v#{version}"
        /// in some other string would fit "Visual Studio Code.app".
        func matchesPattern(_ part: Substring, inSuite: Bool) -> Bool {
            let pieces = part.split(separator: CaskTapReader.interpolated, omittingEmptySubsequences: false).map(String.init)
            if part.hasSuffix(".app"), names.contains(where: { Self.fits($0, pieces) }) { return true }
            if inSuite, folders.contains(where: { Self.fits($0, pieces) }) { return true }
            let looksLikeID = [pieces.first, pieces.last].contains { $0.map { $0.contains(".") && $0.contains(where: \.isLetter) } ?? false }
            return looksLikeID && ids.contains { Self.fits($0, pieces) }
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

    struct Literal: Equatable {
        var text: String
        /// On a `suite "…"` line.
        var inSuite = false
    }

    /// The quoted strings of a cask file, line by line, comments left out.
    /// `#{…}` in a double-quoted string becomes `interpolated`, whatever is
    /// inside it (quotes too: `#{version.split(",").first}`), and "\314\201" the
    /// bytes it names (Mouseposé's accent).
    static func strings(in source: Data) -> [Literal] {
        let quote = UInt8(ascii: "\""), single = UInt8(ascii: "'"), escape = UInt8(ascii: "\\")
        let hash = UInt8(ascii: "#"), open = UInt8(ascii: "{"), close = UInt8(ascii: "}")
        var out: [Literal] = []
        let suite = Array("suite ".utf8)
        for line in source.split(separator: UInt8(ascii: "\n")) {
            let b = Array(line)
            let inSuite = b.drop { $0 == UInt8(ascii: " ") }.starts(with: suite)
            var i = 0
            while i < b.count {
                if b[i] == hash { break } // a comment
                guard b[i] == quote || b[i] == single else { i += 1; continue }
                let q = b[i]
                var text: [UInt8] = []
                i += 1
                while i < b.count, b[i] != q {
                    if q == quote, b[i] == escape, i + 3 < b.count,
                       let byte = UInt8(String(decoding: b[i + 1...i + 3], as: UTF8.self), radix: 8) {
                        text.append(byte)
                        i += 4
                    } else if b[i] == escape, i + 1 < b.count {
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
                out.append(Literal(text: String(decoding: text, as: UTF8.self), inSuite: inSuite))
            }
        }
        return out
    }
}
