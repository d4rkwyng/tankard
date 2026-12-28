import Foundation
import Testing
@testable import TankardCore

// Adopt Apps from the homebrew/cask tap: which cask files can match an app
// on this Mac. Missing one lists its app under "No cask".

struct V0919CaskTapReaderTests {
    static func app(_ relative: String, id: String? = nil, mas: Bool = false) -> InstalledApp {
        InstalledApp(path: "/Applications/\(relative)", root: "/Applications", relativePath: relative, bundleID: id,
                     shortVersion: "1.0", bundleVersion: "1", displayName: nil, hasMASReceipt: mas, isSymlink: false)
    }

    func mentioned(_ source: String, _ apps: InstalledApp...) -> Bool {
        CaskTapReader.Wanted(apps: apps).mentioned(in: Data(source.utf8))
    }

    @Test func findsACaskByAppTargetSuiteAndID() {
        #expect(mentioned("  app \"Firefox.app\"", Self.app("firefox.app")))
        #expect(mentioned("  app 'Firefox.app'", Self.app("Firefox.app")))
        #expect(mentioned("  app \"mac/Foo.app\"", Self.app("Foo.app")))
        #expect(mentioned("  app \"Foo.app\",\n      target: \"Bar.app\"", Self.app("Bar.app")))
        #expect(mentioned("  suite \"KiCad\"", Self.app("KiCad/pcbnew.app")))
        // A renamed app, by its ID.
        #expect(mentioned("  uninstall quit: \"com.google.Chrome\"", Self.app("My Browser.app", id: "com.google.chrome")))
        #expect(mentioned("  uninstall pkgutil: \"us.zoom.xos*\"", Self.app("Z.app", id: "us.zoom.xos")))
        #expect(!mentioned("  app \"Firefox.app\"", Self.app("Fire.app", id: "org.fire")))
        #expect(!mentioned("  # app \"Firefox.app\"", Self.app("Firefox.app")))
    }

    @Test func interpolationStandsForAnything() {
        #expect(mentioned("  app \"Foo #{version.major}.app\"", Self.app("Foo 12.app")))
        // Quotes inside the interpolation.
        #expect(mentioned("  app \"Foo #{version.split(\",\").first} Pro.app\"", Self.app("Foo 12 Pro.app")))
        #expect(mentioned("  app \"#{name}.app\"", Self.app("Foo.app")))
        #expect(!mentioned("  app \"Foo #{version.major}.app\"", Self.app("Bar 12.app")))
        #expect(!mentioned("  url \"https://example.com/#{version}/x.dmg\"", Self.app("Foo.app", id: "com.example.foo")))
    }

    @Test func aVersionElsewhereInTheCaskMatchesNothing() {
        // Found on the real tap: "v…" fit "Visual Studio Code.app", so 1,711
        // of 7,978 casks went to brew info.
        let code = Self.app("Visual Studio Code.app", id: "com.microsoft.VSCode")
        #expect(!mentioned("  url \"https://example.com/v#{version}/x-#{version}.zip\"", code))
        #expect(!mentioned("  binary \"v#{version}/tool\"", code))
        #expect(!mentioned("  zap trash: \"~/Library/v#{version}\"", code))
        #expect(mentioned("  suite \"SketchUp #{version.major}\"", Self.app("SketchUp 2026/LayOut.app")))
        #expect(mentioned("  uninstall quit: \"com.gifox.gifox#{version.major}\"", Self.app("G.app", id: "com.gifox.gifox2")))
    }

    @Test func anEscapedAccentIsRead() {
        #expect(mentioned("  app \"Mousepose.app\", target: \"Mousepose\\314\\201.app\"", Self.app("Mouseposé.app")))
    }

    @Test func appsTheMatcherSkipsFindNothing() {
        #expect(!mentioned("  app \"Things.app\"", Self.app("Things.app", mas: true)))
        #expect(!mentioned("  app \"Safari.app\"", Self.app("Safari.app", id: "com.apple.Safari")))
    }

    @Test func readsOnlyTheCaskTap() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("tankard-tap-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(CaskTapReader.casksDirectory(repository: root.path) == nil)
        for (path, app) in [("homebrew/homebrew-cask/Casks/f/foo.rb", "Foo.app"), ("homebrew/homebrew-cask/Casks/b/bar.rb", "Bar.app"),
                            ("someone/homebrew-tap/Casks/foo2.rb", "Foo.app")] {
            let file = root.appendingPathComponent("Library/Taps/" + path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try "cask \"x\" do\n  app \"\(app)\"\nend\n".write(to: file, atomically: true, encoding: .utf8)
        }
        let dir = try #require(CaskTapReader.casksDirectory(repository: root.path))
        #expect(CaskTapReader.candidates(in: dir, apps: [Self.app("Foo.app")]) == CaskTapCandidates(total: 2, tokens: ["foo"]))
    }
}
