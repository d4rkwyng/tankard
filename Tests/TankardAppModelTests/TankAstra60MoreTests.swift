import Foundation
import Testing
@testable import TankardAppModel

// tank-astra-60, after the Grok review: the same script, the ways the first
// guard still let it delete the app (or something else of the user's).
private let packageRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

struct TankAstra60MoreTests {
    let fm = FileManager.default

    /// A fake Tankard.app at `dir`/Tankard.app: its executable path is returned.
    private func fakeApp(in dir: URL) throws -> URL {
        let app = dir.appendingPathComponent("Tankard.app")
        let macOS = app.appendingPathComponent("Contents/MacOS")
        try fm.createDirectory(at: macOS, withIntermediateDirectories: true)
        let exe = macOS.appendingPathComponent("Tankard")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: exe)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: exe.path)
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <plist version="1.0"><dict><key>CFBundleIdentifier</key><string>net.mindtricks.redtest.astra60</string></dict></plist>
        """
        try Data(plist.utf8).write(to: app.appendingPathComponent("Contents/Info.plist"))
        return exe
    }

    private func runScript(app: String, work: String) throws -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        p.arguments = ["WORK=\(work)", "ALLOW_RUNNING=1", "/bin/bash",
                       packageRoot.appendingPathComponent("Scripts/theme-geometry-check.sh").path, app]
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        let exited = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in exited.signal() }
        try p.run()
        if exited.wait(timeout: .now() + 60) == .timedOut { p.terminate(); _ = exited.wait(timeout: .now() + 5) }
        return p.terminationStatus
    }

    private func root() throws -> URL {
        let r = fm.temporaryDirectory.appendingPathComponent("tankard-astra60b-\(UUID().uuidString)")
        try fm.createDirectory(at: r, withIntermediateDirectories: true)
        return r
    }

    @Test func aLinkToAnAppInsideOutIsStillTheAppItWasGiven() throws {
        let r = try root()
        defer { try? fm.removeItem(at: r) }
        let work = r.appendingPathComponent("work")
        let exe = try fakeApp(in: work.appendingPathComponent("out"))
        let links = r.appendingPathComponent("links")
        try fm.createDirectory(at: links, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: links.appendingPathComponent("Tankard.app"),
                                  withDestinationURL: work.appendingPathComponent("out/Tankard.app"))
        _ = try runScript(app: links.appendingPathComponent("Tankard.app").path, work: work.path)
        #expect(fm.fileExists(atPath: exe.path), "the script removed the app a link pointed at")
    }

    @Test func dotDotAfterALinkIsResolvedOnTheDisk() throws {
        let r = try root()
        defer { try? fm.removeItem(at: r) }
        let work = r.appendingPathComponent("work")
        let exe = try fakeApp(in: work)
        // alias -> the app itself, so alias/../Tankard.app is the app on the disk and r/Tankard.app does not exist.
        try fm.createSymbolicLink(at: r.appendingPathComponent("alias"), withDestinationURL: work.appendingPathComponent("Tankard.app"))
        _ = try runScript(app: r.path + "/alias/../Tankard.app", work: work.path)
        #expect(fm.fileExists(atPath: exe.path), "the script removed the app named through alias/..")
    }

    @Test func aWorkFolderHoldingSomeoneElsesOutAndAppIsRefused() throws {
        let r = try root()
        defer { try? fm.removeItem(at: r) }
        let given = r.appendingPathComponent("given")
        _ = try fakeApp(in: given)
        let work = r.appendingPathComponent("work")
        let theirs = work.appendingPathComponent("out/precious.txt")
        try fm.createDirectory(at: theirs.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("mine".utf8).write(to: theirs)
        let theirApp = try fakeApp(in: work)
        _ = try runScript(app: given.appendingPathComponent("Tankard.app").path, work: work.path)
        #expect(fm.fileExists(atPath: theirs.path), "the script removed a folder it did not make (out/)")
        #expect(fm.fileExists(atPath: theirApp.path), "the script removed a Tankard.app it did not make")
    }

    @Test func aWorkFolderInsideTheAppIsRefusedBeforeAnythingIsCreated() throws {
        let r = try root()
        defer { try? fm.removeItem(at: r) }
        let given = r.appendingPathComponent("given")
        let exe = try fakeApp(in: given)
        let app = given.appendingPathComponent("Tankard.app")
        let work = app.appendingPathComponent("Contents/Resources/scratch/deeper")
        let status = try runScript(app: app.path, work: work.path)
        #expect(status != 0)
        #expect(fm.fileExists(atPath: exe.path))
        #expect(!fm.fileExists(atPath: app.appendingPathComponent("Contents/Resources").path), "the script made folders inside the app")
    }

    @Test func dotDotThroughAFolderThatIsNotThereIsRefused() throws {
        let r = try root()
        defer { try? fm.removeItem(at: r) }
        let given = r.appendingPathComponent("given")
        let exe = try fakeApp(in: given)
        let work = r.appendingPathComponent("work")
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        // work/no-such/../../given is r/given once no-such has been made: the app's own folder.
        let status = try runScript(app: given.appendingPathComponent("Tankard.app").path,
                                   work: work.path + "/no-such/../../given")
        #expect(status != 0)
        #expect(fm.fileExists(atPath: exe.path), "the script removed the app through WORK=.../no-such/../..")
    }

    @Test func aMarkerThatIsALinkProvesNothingAndIsNotWrittenThrough() throws {
        let r = try root()
        defer { try? fm.removeItem(at: r) }
        let given = r.appendingPathComponent("given")
        _ = try fakeApp(in: given)
        let work = r.appendingPathComponent("work")
        let theirs = work.appendingPathComponent("out/precious.txt")
        try fm.createDirectory(at: theirs.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("mine".utf8).write(to: theirs)
        let victim = r.appendingPathComponent("victim.txt")
        try Data("keep me".utf8).write(to: victim)
        try fm.createSymbolicLink(at: work.appendingPathComponent(".theme-geometry-check"), withDestinationURL: victim)
        _ = try runScript(app: given.appendingPathComponent("Tankard.app").path, work: work.path)
        #expect(fm.fileExists(atPath: theirs.path), "a linked marker was taken as proof that out/ was the script's")
        #expect((try? String(contentsOf: victim, encoding: .utf8)) == "keep me", "the marker link was written through")
    }

    /// Guard: an empty work folder is not refused (the script gets past the check and marks it).
    @Test func guardAnEmptyWorkFolderIsNotRefused() throws {
        let r = try root()
        defer { try? fm.removeItem(at: r) }
        let given = r.appendingPathComponent("given")
        let exe = try fakeApp(in: given)
        let work = r.appendingPathComponent("work")
        _ = try runScript(app: given.appendingPathComponent("Tankard.app").path, work: work.path)
        #expect(fm.fileExists(atPath: exe.path))
        #expect(fm.fileExists(atPath: work.appendingPathComponent("out").path), "the script did not get past the check")
    }
}
