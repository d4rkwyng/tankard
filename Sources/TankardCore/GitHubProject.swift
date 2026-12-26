import Foundation

/// The GitHub project a formula or cask downloads from, for "What's
/// Changed". Read from the download URL (`urls.stable`, a cask's `url`),
/// which any tap can write, so only names GitHub itself allows get through:
/// they end up in a request to api.github.com.
public struct GitHubProject: Codable, Sendable, Equatable, Hashable {
    public let owner: String
    public let name: String
    /// The tag the download names ("jq-1.8.1"). nil when it names none (a
    /// commit, "latest").
    public let tag: String?

    public init?(owner: String, name: String, tag: String? = nil) {
        guard Self.isName(owner, extra: "-_", limit: 100), Self.isName(name, extra: "-_.", limit: 100), name != ".", name != ".." else { return nil }
        self.owner = owner
        self.name = name
        self.tag = tag.flatMap(Self.usableTag)
    }

    /// From a download URL, and the `tag` brew gives with a git URL.
    public init?(download url: String?, tag gitTag: String? = nil) {
        guard let url, let c = URLComponents(string: url), c.scheme?.lowercased() == "https",
              let host = c.host?.lowercased(), host == "github.com" || host == "www.github.com",
              c.user == nil, c.password == nil, c.port == nil else { return nil }
        let parts = c.percentEncodedPath.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard parts.count >= 2 else { return nil }
        // Not decoded: GitHub's own names never need escaping.
        let repo = parts[1].hasSuffix(".git") ? String(parts[1].dropLast(4)) : parts[1]
        self.init(owner: parts[0], name: repo, tag: gitTag ?? Self.tag(inPath: Array(parts.dropFirst(2))))
    }

    /// `releases/download/<tag>/<file>`, `archive/refs/tags/<tag>.tar.gz`
    /// or `archive/<tag>.tar.gz`.
    static func tag(inPath rest: [String]) -> String? {
        if rest.count == 4, rest[0] == "releases", rest[1] == "download" { return rest[2].removingPercentEncoding }
        guard rest.count >= 2, rest[0] == "archive" else { return nil }
        let named = rest.count > 3 && rest[1] == "refs" && rest[2] == "tags"
        let file = rest.dropFirst(named ? 3 : 1).joined(separator: "/")
        guard let ext = [".tar.gz", ".tar.xz", ".tar.bz2", ".tgz", ".zip"].first(where: file.hasSuffix) else { return nil }
        let tag = String(file.dropLast(ext.count))
        // A commit, not a tag.
        if !named, tag.count == 40, tag.allSatisfy(\.isHexDigit) { return nil }
        return tag.removingPercentEncoding
    }

    static func usableTag(_ t: String) -> String? {
        guard !t.isEmpty, t.utf8.count <= 200, !t.split(separator: "/", omittingEmptySubsequences: false).contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }),
              t.unicodeScalars.allSatisfy({ $0.isASCII && $0.value > 0x20 && $0.value != 0x7F && !"\\?*[~^:".unicodeScalars.contains($0) }) else { return nil }
        return t
    }

    private static func isName(_ s: String, extra: String, limit: Int) -> Bool {
        !s.isEmpty && s.utf8.count <= limit
            && s.unicodeScalars.allSatisfy { ("a"..."z").contains($0) || ("A"..."Z").contains($0) || ("0"..."9").contains($0) || extra.unicodeScalars.contains($0) }
    }

    enum CodingKeys: String, CodingKey { case owner, name, tag }

    /// A saved list is only a file: checked like a URL.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard let p = GitHubProject(owner: try c.decode(String.self, forKey: .owner), name: try c.decode(String.self, forKey: .name),
                                    tag: try c.decodeIfPresent(String.self, forKey: .tag)) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "not a GitHub project"))
        }
        self = p
    }

    // MARK: addresses

    /// The project's releases, newest first.
    public var releasesPage: URL { URL(string: "https://github.com/\(owner)/\(name)/releases")! }

    /// One release's page.
    public func releasePage(_ tag: String) -> URL {
        Self.escaped(tag).flatMap { URL(string: releasesPage.absoluteString + "/tag/" + $0) } ?? releasesPage
    }

    /// GitHub's list of releases, newest first.
    public func releasesRequest(count: Int) -> URL {
        URL(string: "https://api.github.com/repos/\(owner)/\(name)/releases?per_page=\(count)")!
    }

    /// GitHub's answer for one tag.
    public func releaseRequest(tag: String) -> URL? {
        guard let t = Self.usableTag(tag).flatMap(Self.escaped) else { return nil }
        return URL(string: "https://api.github.com/repos/\(owner)/\(name)/releases/tags/" + t)
    }

    private static func escaped(_ tag: String) -> String? {
        var ok = CharacterSet(charactersIn: "a"..."z")
        ok.formUnion(CharacterSet(charactersIn: "A"..."Z"))
        ok.formUnion(CharacterSet(charactersIn: "0"..."9"))
        ok.formUnion(CharacterSet(charactersIn: "-._"))
        return tag.addingPercentEncoding(withAllowedCharacters: ok)
    }
}
