import Foundation
import Testing
@testable import TankardCore

// A package scan that missed something must not count as complete: "Skip this
// version", the wait before upgrading and kept app copies all act on a package
// that is gone from a complete one.
struct ScanCompletenessTests {
    /// A Homebrew on disk with the kegs and casks of a small `brew info`.
    final class Prefix {
        let root: URL
        var path: String { root.path }
        init() throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("tankard-scan-\(UUID().uuidString)")
            try dir("Cellar/xz/5.8.3")
            try dir("Caskroom/iterm2/3.6.6")
        }
        deinit {
            for p in ["Cellar", "Cellar/xz", "Caskroom"] { mode(p, 0o755) }
            try? FileManager.default.removeItem(at: root)
        }
        func dir(_ p: String) throws {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(p), withIntermediateDirectories: true)
        }
        func remove(_ p: String) throws { try FileManager.default.removeItem(at: root.appendingPathComponent(p)) }
        func mode(_ p: String, _ m: Int) {
            try? FileManager.default.setAttributes([.posixPermissions: m], ofItemAtPath: root.appendingPathComponent(p).path)
        }
    }

    /// xz and a cask named iterm2; `dropped`: brew lists them with nothing installed.
    func json(dropped: Bool = false) throws -> Data {
        var root = try #require(JSONSerialization.jsonObject(with: Fixture.data("sonoma-intelbrew-info")) as? [String: Any])
        var f = try #require((root["formulae"] as? [[String: Any]])?.first { $0["name"] as? String == "xz" })
        // The Intelbrew list has no casks.
        let casks = try #require(JSONSerialization.jsonObject(with: Fixture.data("copilot-money-info")) as? [String: Any])
        var c = try #require((casks["casks"] as? [[String: Any]])?.first)
        c["token"] = "iterm2"
        c["full_token"] = "iterm2"
        c["installed"] = "3.6.6"
        if dropped {
            f["installed"] = [[String: Any]]()
            c["installed"] = NSNull()
        }
        root["formulae"] = [f]
        root["casks"] = [c]
        return try JSONSerialization.data(withJSONObject: root)
    }

    func report(_ p: Prefix, _ data: Data, repository: String? = nil) async throws -> StatusReport {
        let runner = FakeRunner { exe, args in
            guard exe.hasSuffix("brew") else { return failed }
            if args == ["info", "--json=v2", "--installed"] { return ok(data) }
            return ok("{}") // brew can read whatever it is asked about
        }
        let install = BrewInstallation(brewPath: p.path + "/bin/brew", prefix: p.path, repository: repository ?? p.path)
        let c = BrewClient(installation: install, runner: runner, sources: EnvironmentSources(process: ["HOME": "/Users/x"]))
        return try await c.status()
    }

    @Test func aScanThatSeesEverythingIsComplete() async throws {
        let r = try await report(Prefix(), json())
        #expect(r.inventoryComplete)
        #expect(r.packages.map(\.name) == ["xz", "iterm2"])
    }

    /// The folder lists its entries, but nothing inside can be looked at.
    @Test(arguments: ["Cellar", "Cellar/xz", "Caskroom"]) func anEntryThatCannotBeLookedAtIsIncomplete(folder: String) async throws {
        let p = try Prefix()
        p.mode(folder, 0o444)
        #expect(try await report(p, json()).inventoryComplete == false)
    }

    @Test func aLinkToNowhereIsNotAPackage() async throws {
        let p = try Prefix()
        try FileManager.default.createSymbolicLink(atPath: p.path + "/Cellar/gone", withDestinationPath: p.path + "/nowhere")
        #expect(try await report(p, json()).inventoryComplete)
    }

    /// brew lists the package with no installed version, so it gets no row;
    /// its folder says it is there.
    @Test func aPackageBrewListsWithoutAVersionIsIncomplete() async throws {
        let r = try await report(Prefix(), json(dropped: true))
        #expect(r.packages.isEmpty)
        #expect(!r.inventoryComplete)
    }

    @Test func aPackageBrewListsWithoutAVersionOrAFolderIsNotInstalled() async throws {
        let p = try Prefix()
        try p.remove("Cellar/xz")
        try p.remove("Caskroom/iterm2")
        #expect(try await report(p, json(dropped: true)).inventoryComplete)
    }

    /// brew has packages, but the folder they should be in isn't there:
    /// Tankard looked in the wrong place.
    @Test(arguments: ["Cellar", "Caskroom"]) func aMissingFolderWithPackagesInItIsIncomplete(folder: String) async throws {
        let p = try Prefix()
        try p.remove(folder)
        #expect(try await report(p, json()).inventoryComplete == false)
    }

    /// brew uses `<repository>/Cellar` when it exists; the scan looked in
    /// `<prefix>/Cellar` and missed what brew leaves out.
    @Test func theScanLooksInTheCellarBrewUses() async throws {
        let p = try Prefix()
        try p.dir("Homebrew/Cellar/xz/5.8.3")
        try p.dir("Homebrew/Cellar/obsidian-cli/0.2.3")
        let r = try await report(p, json(), repository: p.path + "/Homebrew")
        #expect(!r.inventoryComplete, "obsidian-cli is on disk and brew's list leaves it out")
        let c = BrewClient(installation: BrewInstallation(brewPath: p.path + "/bin/brew", prefix: p.path, repository: p.path + "/Homebrew"))
        #expect(HomebrewChanges.paths(client: c).first == p.path + "/Homebrew/Cellar")
    }
}
