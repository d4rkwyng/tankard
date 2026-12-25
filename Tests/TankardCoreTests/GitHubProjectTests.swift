import Foundation
import Testing
@testable import TankardCore

/// Which downloads name a GitHub project, and that nothing else gets
/// through: a tap writes these URLs.
struct GitHubProjectTests {
    @Test(arguments: [
        ("https://github.com/jqlang/jq/releases/download/jq-1.8.1/jq-1.8.1.tar.gz", "jqlang", "jq", "jq-1.8.1"),
        ("https://github.com/BurntSushi/ripgrep/archive/refs/tags/15.1.0.tar.gz", "BurntSushi", "ripgrep", "15.1.0"),
        ("https://github.com/cli/cli/archive/v2.83.0.zip", "cli", "cli", "v2.83.0"),
        ("https://github.com/o/r/archive/refs/tags/sub/tool-v1.2.tar.xz", "o", "r", "sub/tool-v1.2"),
        ("https://github.com/o/r/releases/download/tool%2Fv1.2/x.dmg", "o", "r", "tool/v1.2"),
        ("https://github.com/o/r/releases/download/v1.2%2B5/x.dmg", "o", "r", "v1.2+5"),
        ("https://www.github.com/p0deje/Maccy/releases/download/2.6.1/Maccy.app.zip", "p0deje", "Maccy", "2.6.1"),
        ("https://github.com/o_corp/my.repo-x/releases/download/v1/a.zip", "o_corp", "my.repo-x", "v1"),
    ])
    func aDownloadNamesItsProjectAndTag(_ url: String, _ owner: String, _ name: String, _ tag: String) throws {
        let p = try #require(GitHubProject(download: url))
        #expect(p.owner == owner)
        #expect(p.name == name)
        #expect(p.tag == tag)
    }

    @Test(arguments: [
        "https://github.com/o/r/archive/0123456789abcdef0123456789abcdef01234567.tar.gz",
        "https://github.com/o/r/releases/latest/download/App.dmg",
        "https://github.com/o/r/raw/main/x.tar.gz",
        "https://github.com/o/r.git",
        "https://github.com/o/r/releases/download/a%2F..%2Fb/x.zip",
        "https://github.com/o/r/releases/download/a%0Ab/x.zip",
    ])
    func aProjectWithoutAUsableTag(_ url: String) throws {
        let p = try #require(GitHubProject(download: url))
        #expect(p.owner == "o" && p.name == "r")
        #expect(p.tag == nil)
    }

    @Test func aGitURLTakesBrewsTag() {
        #expect(GitHubProject(download: "https://github.com/o/r.git", tag: "v1.2")?.tag == "v1.2")
    }

    @Test(arguments: [
        "http://github.com/o/r/archive/v1.tar.gz",
        "https://github.com.evil.example/o/r/archive/v1.tar.gz",
        "https://evil.example/github.com/o/r/archive/v1.tar.gz",
        "https://github.com@evil.example/o/r/archive/v1.tar.gz",
        "https://user:secret@github.com/o/r/archive/v1.tar.gz",
        "https://github.com:8443/o/r/archive/v1.tar.gz",
        "https://raw.githubusercontent.com/o/r/v1/x",
        "https://gist.github.com/o/r/archive/v1.tar.gz",
        "https://github.com/o/../archive/v1.tar.gz",
        "https://github.com/o/%2e%2e/archive/v1.tar.gz",
        "https://github.com/o%2Fx/r/archive/v1.tar.gz",
        "https://github.com/o/r%3Fa=b/archive/v1.tar.gz",
        "https://github.com/ö/r/archive/v1.tar.gz",
        "https://github.com/o",
        "https://github.com/",
        "ftp://github.com/o/r", "not a url", "",
    ])
    func anythingElseIsRefused(_ url: String) {
        #expect(GitHubProject(download: url) == nil)
    }

    /// The saved list is a file: what it holds is checked again.
    @Test func aSavedProjectIsCheckedAgain() throws {
        let good = try #require(GitHubProject(owner: "jqlang", name: "jq", tag: "jq-1.8.1"))
        #expect(try JSONDecoder().decode(GitHubProject.self, from: JSONEncoder().encode(good)) == good)
        for bad in [#"{"owner":"a/b","name":"c"}"#, #"{"owner":"a","name":".."}"#, #"{"owner":"a","name":"b?x"}"#] {
            #expect(throws: (any Error).self) { try JSONDecoder().decode(GitHubProject.self, from: Data(bad.utf8)) }
        }
    }

    @Test func formulaeAndCasksCarryIt() throws {
        let json = #"""
        {"formulae":[{"name":"jq","versions":{"stable":"1.8.1"},"installed":[{"version":"1.7.1"}],"outdated":true,
          "urls":{"stable":{"url":"https://github.com/jqlang/jq/releases/download/jq-1.8.1/jq-1.8.1.tar.gz","tag":null}}},
         {"name":"g","versions":{"stable":"2.0"},"installed":[{"version":"1.0"}],
          "urls":{"stable":{"url":"https://github.com/o/g.git","tag":"v2.0","revision":"abc"}}}],
         "casks":[{"token":"maccy","full_token":"maccy","version":"2.6.1","installed":"2.6.0","outdated":true,
          "url":"https://github.com/p0deje/Maccy/releases/download/2.6.1/Maccy.app.zip"},
          {"token":"x","full_token":"x","version":"1","installed":"1","outdated":false,"url":"https://example.com/x.zip"}]}
        """#
        let info = try JSONDecoder().decode(BrewInfoJSON.self, from: Data(json.utf8))
        #expect(info.formulae.map { GitHubProject(download: $0.stableURL, tag: $0.urls?.stable?.tag)?.tag } == ["jq-1.8.1", "v2.0"])
        let c = StatusClassifier(platform: .armGoldenGate, intelbrewMode: false)
        #expect(c.classify(formula: info.formulae[1], outdated: true).github?.tag == "v2.0")
        #expect(info.casks.map { c.classify(cask: $0, outdated: $0.outdated).github?.name } == ["Maccy", nil])
    }

    @Test func onlyGitHubsOwnAddressesAreBuilt() throws {
        let p = try #require(GitHubProject(owner: "o", name: "r"))
        #expect(p.releasesRequest(count: 30).absoluteString == "https://api.github.com/repos/o/r/releases?per_page=30")
        #expect(p.releaseRequest(tag: "tool/v1.2+5")?.absoluteString == "https://api.github.com/repos/o/r/releases/tags/tool%2Fv1.2%2B5")
        #expect(p.releaseRequest(tag: "../../../user") == nil)
        #expect(p.releasePage("v1.2#x").absoluteString == "https://github.com/o/r/releases/tag/v1.2%23x")
        #expect(p.releasesPage.absoluteString == "https://github.com/o/r/releases")
    }
}
