import Foundation

/// 0.8.3: a search that is really a pasted Terminal command ("brew install
/// wget", "brew install --cask firefox", "$ brew info jq"). Both search
/// fields search for the package part only. Tap-qualified names
/// ("user/tap/tool") are kept as they are.
///
/// A pasted command can also be run (`AppStore.runPastedCommand`). Uninstall
/// and its `rm` / `remove` aliases never start `brew uninstall` from that
/// path: they open the same confirmation as Uninstall….
public enum PastedCommand {
    /// The brew subcommands whose argument is a package name.
    static let verbs: Set<String> = [
        "install", "upgrade", "info", "reinstall", "uninstall", "home",
        "rm", "remove",
    ]

    /// Homebrew's uninstall aliases (`brew rm`, `brew remove`).
    public static let uninstallVerbs: Set<String> = ["uninstall", "rm", "remove"]

    /// The brew verb of a pasted command, lowercased, or nil.
    public static func commandVerb(_ query: String) -> String? {
        let words = words(of: query)
        guard words.count >= 2, words[0].lowercased() == "brew" || words[0].hasSuffix("/brew") else { return nil }
        return words[1].lowercased()
    }

    /// A pasted `brew <verb> …` Tankard understands.
    public struct Parsed: Equatable, Sendable {
        public enum Verb: String, Sendable {
            case install, upgrade, info, reinstall, uninstall, home
        }

        public var verb: Verb
        public var names: [String]
        /// `true` for `--cask`, `false` for `--formula`, nil when neither was given.
        public var cask: Bool?
        public var original: String

        public init(verb: Verb, names: [String], cask: Bool?, original: String) {
            self.verb = verb
            self.names = names
            self.cask = cask
            self.original = original
        }
    }

    /// Why a pasted command is not run.
    public enum ParseFailure: Error, Equatable, Sendable {
        /// Not a `brew <verb> <name>` command.
        case notACommand
        /// An option Tankard will not run from a paste (`--force`, …).
        case unsafeOption(String)
        /// `--cask` and `--formula` together, or a verb with no package name.
        case incomplete
    }

    /// The query to search for: `query` without a leading shell prompt
    /// ("$ ", "% "), `brew <verb>` and its options. Anything else is
    /// returned unchanged (trimmed). "brew" on its own, or "brew install"
    /// with nothing after it, is left alone, so typing one isn't fought.
    public static func searchTerm(_ query: String) -> String {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var words = trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
        if let first = words.first, first == "$" || first == "%" || first == "#" { words.removeFirst() }
        guard words.count >= 3, words[0].lowercased() == "brew" || words[0].hasSuffix("/brew"),
              verbs.contains(words[1].lowercased()) else { return trimmed }
        let rest = words.dropFirst(2).filter { !$0.hasPrefix("-") }
        return rest.isEmpty ? trimmed : rest.joined(separator: " ")
    }

    /// Words of a pasted command, without a leading `$` / `%` / `#`.
    static func words(of query: String) -> [String] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var words = trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
        if let first = words.first, first == "$" || first == "%" || first == "#" { words.removeFirst() }
        return words
    }

    /// Parses a pasted brew command. nil when `query` is not one.
    public static func parse(_ query: String) -> Parsed? {
        if case .success(let parsed) = parseResult(query) { return parsed }
        return nil
    }

    /// Parses a pasted brew command, or says why it will not be run.
    public static func parseResult(_ query: String) -> Result<Parsed, ParseFailure> {
        let words = words(of: query)
        guard words.count >= 2, words[0].lowercased() == "brew" || words[0].hasSuffix("/brew") else {
            return .failure(.notACommand)
        }
        let rawVerb = words[1].lowercased()
        guard verbs.contains(rawVerb) else { return .failure(.notACommand) }
        let verb: Parsed.Verb = uninstallVerbs.contains(rawVerb) ? .uninstall : Parsed.Verb(rawValue: rawVerb)!
        var names: [String] = []
        var cask: Bool?
        var sawOperand = false
        for word in words.dropFirst(2) {
            if word == "--" {
                sawOperand = true
                continue
            }
            if !sawOperand, word.hasPrefix("-") {
                let option = word.lowercased()
                if option == "--cask" {
                    if cask == false { return .failure(.incomplete) }
                    cask = true
                    continue
                }
                if option == "--formula" {
                    if cask == true { return .failure(.incomplete) }
                    cask = false
                    continue
                }
                // `-f` is `--formula` for some brew verbs and `--force` for
                // uninstall. A pasted uninstall never takes `--force`.
                if option == "-f", verb != .uninstall {
                    if cask == true { return .failure(.incomplete) }
                    cask = false
                    continue
                }
                return .failure(.unsafeOption(word))
            }
            names.append(word)
        }
        guard !names.isEmpty else { return .failure(.incomplete) }
        return .success(Parsed(verb: verb, names: names, cask: cask, original: query.trimmingCharacters(in: .whitespacesAndNewlines)))
    }
}
