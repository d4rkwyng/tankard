import Foundation
import Testing
@testable import TankardCore

// v0.5: the cask artifacts auto-update reads to tell whether an app is
// running. Shapes as `brew info --json=v2 --installed` prints them (brew
// 7.0.14 on the arm64 Mac, read-only): `{"app": ["Cursor.app"], "target":
// "/Applications/Cursor.app"}`, `{"uninstall": [{"quit": "<bundle id>"}]}`.

struct CaskArtifactTests {
    func decode(_ casks: String) throws -> [BrewInfoJSON.Cask] {
        try JSONDecoder().decode(BrewInfoJSON.self, from: Data(#"{"formulae":[],"casks":[\#(casks)]}"#.utf8)).casks
    }

    func cask(_ token: String, artifacts: String?) -> String {
        let a = artifacts.map { #","artifacts":\#($0)"# } ?? ""
        return #"{"token":"\#(token)","full_token":"\#(token)","tap":"homebrew/cask","version":"2.0","installed":"1.0","outdated":true\#(a)}"#
    }

    @Test func appTargetAndQuit() throws {
        let c = try decode(cask("geekbench", artifacts: #"[{"uninstall":[{"quit":"com.primatelabs.parkdale"}]},{"app":["Geekbench 7.app"],"target":"/Applications/Geekbench 7.app"},{"zap":[{"trash":["~/Library/x"]}]}]"#))
        #expect(c[0].appPaths == ["/Applications/Geekbench 7.app"])
        #expect(c[0].quitBundleIDs == ["com.primatelabs.parkdale"])
        let p = StatusClassifier(platform: .armGoldenGate, intelbrewMode: false).classify(cask: c[0], outdated: true)
        #expect(p.appPaths == ["/Applications/Geekbench 7.app"])
        #expect(p.quitBundleIDs == ["com.primatelabs.parkdale"])
    }

    @Test func displayNameComesFromTheCasksNameList() throws {
        func named(_ token: String, _ name: String?) -> String {
            let n = name.map { #","name":\#($0)"# } ?? ""
            return #"{"token":"\#(token)","full_token":"\#(token)","tap":"homebrew/cask","version":"2.0","installed":"1.0","outdated":true\#(n),"artifacts":[{"app":["Tailscale.app"]}]}"#
        }
        let c = try decode([
            named("tailscale-app", #"["Tailscale","Tailscale (legacy)"]"#),
            named("no-name", nil),
            named("empty-list", "[]"),
            named("blank", #"["  "]"#),
        ].joined(separator: ","))
        let classifier = StatusClassifier(platform: .armGoldenGate, intelbrewMode: false)
        let names = c.map { classifier.classify(cask: $0, outdated: true).displayName }
        #expect(names == ["Tailscale", nil, nil, nil])
    }

    // A status cache written by 0.9.9 has no displayName key; it must still decode.
    @Test func aCachedPackageWithoutDisplayNameStillDecodes() throws {
        let c = try decode(#"{"token":"tailscale-app","full_token":"tailscale-app","tap":"homebrew/cask","version":"2.0","installed":"1.0","outdated":true,"name":["Tailscale"],"artifacts":[{"app":["Tailscale.app"]}]}"#)
        let pkg = StatusClassifier(platform: .armGoldenGate, intelbrewMode: false).classify(cask: c[0], outdated: true)
        var dict = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(pkg)) as? [String: Any])
        #expect(dict.removeValue(forKey: "displayName") != nil)
        let old = try JSONDecoder().decode(Package.self, from: JSONSerialization.data(withJSONObject: dict))
        #expect(old.displayName == nil && old.name == pkg.name)
    }

    @Test func otherShapes() throws {
        let c = try decode([
            // No top-level target: the app name under /Applications; a renamed item's own target.
            cask("a", artifacts: #"[{"app":["A.app"]}]"#),
            cask("b", artifacts: #"[{"app":["Original.app",{"target":"Renamed.app"}]}]"#),
            // CLI-only cask: artifacts, but no app.
            cask("swiftformat", artifacts: #"[{"binary":["swiftformat"],"target":"/opt/homebrew/bin/swiftformat"}]"#),
            // quit as a list; an odd stanza shape is ignored, not fatal.
            cask("d", artifacts: #"[{"uninstall":[{"quit":["x.one","x.two"]},"weird"]},42]"#),
            cask("e", artifacts: nil),
        ].joined(separator: ","))
        #expect(c.count == 5)
        #expect(c[0].appPaths == ["/Applications/A.app"])
        #expect(c[1].appPaths == ["/Applications/Renamed.app"])
        #expect(c[2].appPaths == [])
        #expect(c[2].quitBundleIDs == [])
        #expect(c[3].appPaths == [])
        #expect(c[4].appPaths == nil)
        #expect(c[4].quitBundleIDs == nil)
    }

    @Test func oldCachedReportsStillDecode() throws {
        // A 0.4 status.json package has no appPaths: it decodes as nil.
        var p = Package.command("x")
        p.appPaths = nil
        let data = try JSONEncoder().encode(p)
        let back = try JSONDecoder().decode(Package.self, from: data)
        #expect(back.appPaths == nil)
        #expect(back == p)
    }
}
