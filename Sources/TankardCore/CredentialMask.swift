import Foundation

/// 0.9.12 (tank-astra-09/10/12/81/87/88): the one place that decides what a
/// credential looks like in text Tankard keeps: History (command, arguments,
/// output tail), upgrade.log (the in-app writer and Quit Anyway's reader),
/// status.json and `tankard status`, the Auto-update log, the saved refresh
/// failure and notifications. Applied where the text is written, never to
/// what is run: a command's real arguments and a git remote used for
/// `ls-remote` keep their credentials.
///
/// Each rule is a POSIX extended regular expression that ICU
/// (NSRegularExpression) reads the same way, so the same table drives
/// `text(_:)` in process and `sedArguments` for the Quit Anyway reader
/// (`/usr/bin/sed -E`, which keeps writing upgrade.log after Tankard quits).
/// Rules, in order:
/// 1. A URL's userinfo: `https://user:token@host` -> `https://•••@host`
///    (any scheme; a user name alone too, as 0.8.4's proxy masking did).
/// 2. Token query or fragment parameters: `?access_token=…`, `&token=…`,
///    `sig`, `signature`, `X-Amz-Signature`, `X-Amz-Credential`, `api_key`,
///    `key`, `secret`, `password`, … -> `?access_token=•••`. The value
///    ends at `&`, `;`, `#` or a space (`;` starts a parameter, so it ends
///    one too: `?token=abc;foo=1` -> `?token=•••;foo=1`).
/// 3. Credential headers: `Authorization: Bearer …`, `Proxy-Authorization:`,
///    `Private-Token:`, `X-API-Key:` … -> `Authorization: Bearer •••`.
/// 4. curl's `-u user:pass`, `--user`, `--proxy-user`, `-U` (with a colon)
///    -> `-u •••`.
/// 5. GitHub and GitLab tokens on their own (`ghp_…`, `github_pat_…`,
///    `glpat-…`).
/// 6. An assignment to a secret-looking variable
///    (`HOMEBREW_GITHUB_API_TOKEN=…`, `*_PASSWORD=…`, `*_SECRET=…`).
public enum CredentialMask {
    public static let marker = "•••"

    public struct Rule: Sendable, Equatable {
        /// POSIX ERE (also valid ICU): no `\s`, `\b`, `(?:`, lookaround.
        public var pattern: String
        /// Replacement with `$1`-style group references (ICU form).
        public var template: String
        public var caseInsensitive: Bool
    }

    static let tokenParams = "access_token|auth_token|id_token|refresh_token|private_token|token|api_key|apikey|key"
        + "|secret|client_secret|password|passwd|pwd|sig|signature|x-amz-signature|x-amz-credential"
        + "|x-amz-security-token|x-goog-signature|x-goog-credential"

    static let headerNames = "authorization|proxy-authorization|private-token|job-token|x-api-key|x-auth-token|x-github-token"

    public static let rules: [Rule] = [
        Rule(pattern: "([A-Za-z][A-Za-z0-9+.-]*://)[^/[:space:]@]*(@[^/[:space:]@]*)*@",
             template: "$1" + marker + "@", caseInsensitive: false),
        Rule(pattern: "([?&;#](\(tokenParams))=)[^&;#[:space:]]+",
             template: "$1" + marker, caseInsensitive: true),
        Rule(pattern: "((\(headerNames))[[:space:]]*:[[:space:]]*((bearer|basic|token|digest)[[:space:]]+)?)[^[:space:],'\"]+",
             template: "$1" + marker, caseInsensitive: true),
        Rule(pattern: "((^|[[:space:]])(-u|-U|--user|--proxy-user)([[:space:]]+|=)['\"]?)[^[:space:]'\":]*:[^[:space:]'\"]+",
             template: "$1" + marker, caseInsensitive: false),
        Rule(pattern: "(^|[^A-Za-z0-9_])(gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,}|glpat-[A-Za-z0-9_-]{20,})",
             template: "$1" + marker, caseInsensitive: false),
        Rule(pattern: "((^|[^A-Za-z0-9_])[A-Z0-9_]*(TOKEN|PASSWORD|PASSWD|SECRET|API_KEY|APIKEY|ACCESS_KEY)[A-Z0-9_]*=)[^[:space:]]+",
             template: "$1" + marker, caseInsensitive: false),
    ]

    /// `text` with every credential the rules know replaced by •••.
    /// Idempotent: masking masked text changes nothing.
    public static func text(_ text: String) -> String {
        guard !text.isEmpty else { return text }
        var s = text
        for r in rules {
            var options: String.CompareOptions = [.regularExpression]
            if r.caseInsensitive { options.insert(.caseInsensitive) }
            s = s.replacingOccurrences(of: r.pattern, with: r.template, options: options)
        }
        return s
    }

    public static func lines(_ lines: [String]) -> [String] { lines.map { text($0) } }

    /// The `sed` expression delimiter: a character no rule contains.
    static let sedDelimiter: Character = "%"

    /// `/usr/bin/sed` arguments (BSD sed, `-E` extended, `-l` line
    /// buffered) that apply `rules` to each line of stdin: the Quit Anyway
    /// reader. Never an in-place flag.
    public static var sedArguments: [String] {
        ["-l", "-E"] + rules.flatMap { r -> [String] in
            precondition(!r.pattern.contains(sedDelimiter) && !r.template.contains(sedDelimiter))
            let d = String(sedDelimiter)
            let replacement = r.template.replacingOccurrences(of: #"\$([0-9])"#, with: #"\\$1"#, options: .regularExpression)
            return ["-e", "s" + d + r.pattern + d + replacement + d + "g" + (r.caseInsensitive ? "I" : "")]
        }
    }
}

extension StatusReport {
    /// 0.9.12 rework 1: the report with every value Tankard fills from the
    /// user's settings, a git remote or brew's error text masked: the fork
    /// remotes, the Intelbrew values, warnings and an unreadable row's
    /// reason (the fields the writers mask, BrewClient.forkStatus,
    /// IntelbrewDetection.encode, UnreadableKegs.reason). StatusCache
    /// applies it when it saves and when it reads back a status.json an
    /// older Tankard wrote. Package metadata (names, versions, homepages,
    /// bottle URLs) is brew's formula and cask data and is kept as it is.
    public func masked() -> StatusReport {
        var r = self
        r.intelbrew = intelbrew.masked()
        r.fork.coreOrigin = fork.coreOrigin.map { CredentialMask.text($0) }
        r.fork.brewOrigin = fork.brewOrigin.map { CredentialMask.text($0) }
        r.warnings = CredentialMask.lines(warnings)
        r.packages = packages.map { p in
            guard let why = p.unreadable else { return p }
            var p = p
            p.unreadable = CredentialMask.text(why)
            return p
        }
        return r
    }

    /// The values `masked()` masks, in a fixed order: equal before and
    /// after means there was nothing to mask.
    public var maskableValues: [String] {
        intelbrew.reasons
            + intelbrew.found.keys.sorted().compactMap { intelbrew.found[$0]?.value }
            + intelbrew.env.keys.sorted().compactMap { intelbrew.env[$0] }
            + [fork.coreOrigin ?? "", fork.brewOrigin ?? ""]
            + warnings
            + packages.map { $0.unreadable ?? "" }
    }
}

extension VulnerabilityScan {
    /// 0.9.12 rework 1: brew's stderr warnings and its per-formula reasons
    /// with no credential (insights.json: when the scan is made, saved and
    /// read back).
    public func masked() -> VulnerabilityScan {
        var s = self
        s.warnings = CredentialMask.lines(warnings)
        s.unscanned = unscanned.mapValues { CredentialMask.text($0) }
        return s
    }
}
