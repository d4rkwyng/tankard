import Foundation

/// A proxy URL split into the parts curl and git read: optional scheme,
/// optional userinfo, host (IPv6 without brackets), optional port, optional
/// path. Missing scheme is allowed (`proxy.corp:8080`), as curl accepts it.
public struct ProxyURL: Sendable, Equatable {
    public var scheme: String?
    public var user: String?
    public var password: String?
    /// Host as a client would connect to it: IPv6 addresses without brackets.
    public var host: String
    public var port: Int?
    public var ipv6: Bool
    public var path: String?

    public var hasCredentials: Bool { user != nil || password != nil }
}

/// 0.8.4: proxy variables. bin/brew keeps http_proxy, https_proxy, ftp_proxy,
/// no_proxy, all_proxy, HTTPS_PROXY, FTP_PROXY and ALL_PROXY when it filters
/// its environment (bin/brew ENV_VAR_NAMES, brew 7.0.14), and curl and git
/// use them. It drops HTTP_PROXY (curl ignores it too, httpoxy) and NO_PROXY.
/// A brew.env file can set only the lower-case ones.
///
/// Tankard reads them from the app's environment and the shell profiles,
/// the app's environment first, and passes the ones bin/brew keeps.
/// Tankard's own URLSession requests (Discover's catalog, install counts,
/// the update check, What's Changed) don't use them: URLSession follows the system proxy
/// settings (System Settings ▸ Network ▸ Proxies, PAC files included), which
/// is how other Mac apps behave, and a proxy the user sets only in a shell
/// profile is for command-line tools.
///
/// Names stay case-sensitive, matching brew and curl: `https_proxy` and
/// `HTTPS_PROXY` are distinct, and `HTTP_PROXY` / `NO_PROXY` are never
/// rewritten to the lower-case forms.
public enum ProxySettings {
    public static let passedByBrew: Set<String> = [
        "http_proxy", "https_proxy", "ftp_proxy", "all_proxy", "no_proxy",
        "HTTPS_PROXY", "FTP_PROXY", "ALL_PROXY",
    ]
    public static let droppedByBrew: Set<String> = ["HTTP_PROXY", "NO_PROXY"]
    public static let names: Set<String> = passedByBrew.union(droppedByBrew)
    /// What bin/brew accepts from brew.env.
    public static let brewEnvNames: Set<String> = ["http_proxy", "https_proxy", "ftp_proxy", "all_proxy", "no_proxy"]
    /// URL-valued names (`no_proxy` is a host list, not a URL).
    public static let urlNames: Set<String> = names.subtracting(["no_proxy", "NO_PROXY"])

    public static let masked = "•••"

    /// The value brew should get, or nil when it is empty, whitespace-only,
    /// or contains a control character. The original spelling is kept
    /// (including a missing scheme, IPv6 brackets, and credentials) so curl
    /// and git see what the user set. Invalid URLs are still passed: curl
    /// reports the error, and dropping them would send traffic direct.
    public static func passableValue(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) {
            return nil
        }
        return trimmed
    }

    /// Parse one proxy URL. nil when the value is empty, has a control
    /// character, an unclosed IPv6 bracket, an empty host, or a port that
    /// isn't 1...65535. Never traps.
    public static func parse(_ raw: String) -> ProxyURL? {
        guard let value = passableValue(raw) else { return nil }
        var rest = Substring(value)
        var scheme: String?
        if let sep = rest.range(of: "://") {
            let s = rest[..<sep.lowerBound]
            guard isScheme(s) else { return nil }
            scheme = String(s)
            rest = rest[sep.upperBound...]
        }

        let authority: Substring
        let path: String?
        if let end = authorityEnd(rest) {
            authority = rest[..<end]
            let tail = rest[end...]
            path = tail.isEmpty ? nil : String(tail)
        } else {
            authority = rest
            path = nil
        }
        guard !authority.isEmpty else { return nil }

        var user: String?
        var password: String?
        var hostPort = authority
        if let at = authority.lastIndex(of: "@") {
            let info = authority[..<at]
            hostPort = authority[authority.index(after: at)...]
            guard !hostPort.isEmpty else { return nil }
            if let colon = info.firstIndex(of: ":") {
                user = String(info[..<colon])
                password = String(info[info.index(after: colon)...])
            } else {
                user = String(info)
            }
        }

        guard let parsed = parseHostPort(hostPort) else { return nil }
        return ProxyURL(scheme: scheme, user: user, password: password,
                        host: parsed.host, port: parsed.port, ipv6: parsed.ipv6, path: path)
    }

    /// The value with each URL's user:password replaced by •••
    /// (`http://user:pass@proxy:8080` -> `http://•••@proxy:8080`, also
    /// without a scheme, with IPv6 brackets, and when the password holds
    /// `@`, `:`, or `/`). Comma-separated lists are masked item by item.
    /// A value that can't be parsed still has credentials hidden when `@`
    /// is present and the suffix looks like a host.
    public static func mask(_ value: String) -> String {
        value.split(separator: ",", omittingEmptySubsequences: false).map { maskOne(String($0)) }.joined(separator: ",")
    }

    /// Text (brew config, brew doctor) with every `scheme://user:pass@`
    /// masked: brew config prints proxy variables as they are. 0.9.12: the
    /// shared `CredentialMask` (also token parameters, credential headers,
    /// `-u user:pass`, bare tokens, scheme-less `user:pass@host`). Then a
    /// fail-closed pass for leftover `user:password@host` that the regex
    /// rules leave (a `/` in the password, for example).
    public static func maskText(_ text: String) -> String {
        maskLeftoverUserinfo(CredentialMask.text(text))
    }

    // MARK: - Masking

    static func maskOne(_ item: String) -> String {
        guard item.contains("@") else { return item }
        let lead = item.prefix { $0.isWhitespace }
        let trailCount = item.reversed().prefix { $0.isWhitespace }.count
        let coreStart = item.index(item.startIndex, offsetBy: lead.count)
        let coreEnd = item.index(item.endIndex, offsetBy: -trailCount)
        guard coreStart < coreEnd else { return item }
        let core = String(item[coreStart..<coreEnd])
        return String(lead) + maskCore(core) + String(item[coreEnd...])
    }

    static func maskCore(_ core: String) -> String {
        if parse(core)?.hasCredentials == true, let spliced = spliceMasked(core) {
            return spliced
        }
        return failClosedMask(core)
    }

    /// Replace userinfo in `core` with •••, keeping scheme, host, and path.
    static func spliceMasked(_ core: String) -> String? {
        let s = Substring(core)
        let start: Substring.Index
        if let sep = s.range(of: "://") {
            start = sep.upperBound
        } else {
            start = s.startIndex
        }
        let rest = s[start...]
        let end = authorityEnd(rest) ?? rest.endIndex
        let authority = rest[..<end]
        guard let at = authority.lastIndex(of: "@") else { return nil }
        return String(s[..<start]) + masked + String(s[at...])
    }

    /// Hide credentials the URL parser missed, without rewriting a host.
    /// `@` after a path is left alone when the part before `/` is a host.
    static func failClosedMask(_ core: String) -> String {
        guard core.contains("@") else { return core }
        if let spliced = spliceMasked(core) { return spliced }

        guard let at = core.lastIndex(of: "@") else { return core }
        let suffix = core[core.index(after: at)...]
        guard hostPortPrefix(suffix) != nil else { return core }

        if let slash = firstPathSlash(Substring(core)) {
            let beforeSlash = String(core[..<slash])
            if !beforeSlash.contains("@"), parse(beforeSlash) != nil {
                return core
            }
        }
        let prefix: String
        if let sep = core.range(of: "://") {
            prefix = String(core[..<sep.upperBound])
        } else {
            prefix = ""
        }
        return prefix + masked + String(core[at...])
    }

    /// Remaining `user:password@host` after CredentialMask, including a `/`
    /// in the password. Skips `git@github.com:…` (no `:` before `@`).
    static func maskLeftoverUserinfo(_ text: String) -> String {
        guard text.contains("@") else { return text }
        var ranges: [(userinfoStart: String.Index, at: String.Index)] = []
        var i = text.startIndex
        while i < text.endIndex {
            if text[i] == "@", let found = leftoverRange(in: text, atIndex: i) {
                ranges.append((found.userinfoStart, i))
            }
            i = text.index(after: i)
        }
        guard !ranges.isEmpty else { return text }
        var out = ""
        var cursor = text.startIndex
        for range in ranges {
            if range.userinfoStart < cursor { continue }
            out += text[cursor..<range.userinfoStart]
            out += masked
            cursor = range.at
        }
        out += text[cursor...]
        return out
    }

    /// If `@` at `at` ends userinfo (`user:password@host`), the userinfo start.
    static func leftoverRange(in text: String, atIndex: String.Index) -> (userinfoStart: String.Index, afterAt: String.Index)? {
        let afterAt = text.index(after: atIndex)
        guard afterAt < text.endIndex, hostPortPrefix(text[afterAt...]) != nil else { return nil }

        var start = atIndex
        while start > text.startIndex {
            let prev = text.index(before: start)
            let c = text[prev]
            if c.isWhitespace || "'\"<>()".contains(c) { break }
            start = prev
        }
        // Drop a scheme so the marker sits after `://`.
        var userinfoStart = start
        var hadScheme = false
        if let sep = text[start..<atIndex].range(of: "://") {
            let scheme = text[start..<sep.lowerBound]
            guard isScheme(scheme) else { return nil }
            userinfoStart = sep.upperBound
            hadScheme = true
        }
        let userinfo = text[userinfoStart..<atIndex]
        guard !userinfo.isEmpty, userinfo != masked else { return nil }
        // Scheme-less forms need a `:` so `git@github.com` stays.
        if !hadScheme, !userinfo.contains(":") { return nil }
        // `/` in userinfo is either a password or a URL path. A path's
        // host parses; a `user:pass` prefix with a non-numeric port does not.
        if let slash = userinfo.firstIndex(of: "/") {
            let before = userinfo[..<slash]
            if parseHostPort(before) != nil { return nil }
            if !hadScheme, !before.contains(":") { return nil }
        }
        return (userinfoStart, afterAt)
    }

    // MARK: - Parse helpers

    static func isScheme(_ s: Substring) -> Bool {
        guard let first = s.first, first.isLetter else { return false }
        return s.dropFirst().allSatisfy { $0.isLetter || $0.isNumber || $0 == "+" || $0 == "." || $0 == "-" }
    }

    /// First `/`, `?`, or `#` that isn't inside `[IPv6]`.
    static func authorityEnd(_ rest: Substring) -> Substring.Index? {
        var i = rest.startIndex
        var brackets = 0
        while i < rest.endIndex {
            let c = rest[i]
            if c == "[" { brackets += 1 }
            else if c == "]" { brackets = max(0, brackets - 1) }
            else if brackets == 0 && (c == "/" || c == "?" || c == "#") { return i }
            i = rest.index(after: i)
        }
        return nil
    }

    static func firstPathSlash(_ rest: Substring) -> Substring.Index? {
        var body = rest
        if let sep = rest.range(of: "://") {
            body = rest[sep.upperBound...]
        }
        guard let end = authorityEnd(body), body[end] == "/" else { return nil }
        return end
    }

    static func parseHostPort(_ s: Substring) -> (host: String, port: Int?, ipv6: Bool)? {
        guard !s.isEmpty else { return nil }
        if s.first == "[" {
            guard let close = s.firstIndex(of: "]") else { return nil }
            let inner = s[s.index(after: s.startIndex)..<close]
            guard isIPv6(inner) else { return nil }
            let after = s[s.index(after: close)...]
            if after.isEmpty { return (String(inner), nil, true) }
            guard after.first == ":" else { return nil }
            guard let port = parsePort(after.dropFirst()) else { return nil }
            return (String(inner), port, true)
        }
        let colons = s.filter { $0 == ":" }.count
        if colons > 1 {
            // Unbracketed IPv6: keep the address, no port (curl wants brackets).
            return isIPv6(s) ? (String(s), nil, true) : nil
        }
        if colons == 1 {
            guard let colon = s.firstIndex(of: ":") else { return nil }
            let host = s[..<colon]
            let portPart = s[s.index(after: colon)...]
            guard isHostname(host), let port = parsePort(portPart) else { return nil }
            return (String(host), port, false)
        }
        guard isHostname(s) else { return nil }
        return (String(s), nil, false)
    }

    /// Host and optional port at the start of `s`, ignoring a following path
    /// or trailing punctuation from surrounding text.
    static func hostPortPrefix(_ s: Substring) -> (host: String, port: Int?, ipv6: Bool)? {
        var end = s.startIndex
        var brackets = 0
        while end < s.endIndex {
            let c = s[end]
            if c == "[" { brackets += 1 }
            else if c == "]" { brackets = max(0, brackets - 1) }
            else if brackets == 0 {
                if c == "/" || c == "?" || c == "#" { break }
                if c.isWhitespace || "'\"<>),;".contains(c) { break }
            }
            end = s.index(after: end)
        }
        return parseHostPort(s[..<end])
    }

    static func parsePort(_ s: Substring) -> Int? {
        guard !s.isEmpty, s.allSatisfy(\.isNumber), let n = Int(s), (1...65535).contains(n) else { return nil }
        return n
    }

    static func isHostname(_ s: Substring) -> Bool {
        guard !s.isEmpty, s.count <= 253 else { return false }
        return s.allSatisfy { $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" || $0 == "_" }
    }

    static func isIPv6(_ s: Substring) -> Bool {
        guard !s.isEmpty else { return false }
        var body = s
        if let pct = s.firstIndex(of: "%") {
            let zone = s[s.index(after: pct)...]
            guard !zone.isEmpty, zone.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" || $0 == "_" }) else { return false }
            body = s[..<pct]
        }
        guard body.contains(":") else { return false }
        return body.allSatisfy { $0.isHexDigit || $0 == ":" || $0 == "." }
    }
}
