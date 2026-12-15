import Foundation
import Testing
@testable import TankardAppModel

// tank-astra-80, after the Grok review of the fix: ways a zip, or a folder of
// the user's, was still removed. Every case is a run of
// Scripts/rc-selfupdate-signed.sh --verify-only with made-up zips.
private let packageRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

struct TankAstra80GrokTests {
    let fm = FileManager.default

    private func run(_ args: [String]) throws -> (Int32, String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = [packageRoot.appendingPathComponent("Scripts/rc-selfupdate-signed.sh").path] + args
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        let err = Pipe()
        p.standardError = err
        try p.run()
        let data = err.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    private func root() throws -> URL {
        let r = fm.temporaryDirectory.appendingPathComponent("tankard-astra80g-\(UUID().uuidString)")
        try fm.createDirectory(at: r, withIntermediateDirectories: true)
        return r
    }

    /// A real (made-up) zip with Tankard.app at the top, outside any out folder.
    private func realZip(in root: URL) throws -> URL {
        let src = root.appendingPathComponent("src/Tankard.app/Contents")
        try fm.createDirectory(at: src, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: src.appendingPathComponent("marker"))
        let zip = root.appendingPathComponent("keep/Tankard.zip")
        try fm.createDirectory(at: zip.deletingLastPathComponent(), withIntermediateDirectories: true)
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-c", "-k", "--keepParent", root.appendingPathComponent("src/Tankard.app").path, zip.path]
        try ditto.run()
        ditto.waitUntilExit()
        return zip
    }

    private func args(_ old: URL, _ new: String, _ out: URL) -> [String] {
        ["v0.9.99-rc1", "--prev", "v0.9.98", "--old-zip", old.path, "--new-zip", new, "--out", out.path, "--verify-only"]
    }

    private func markedOut(_ r: URL) throws -> URL {
        let out = r.appendingPathComponent("out")
        try fm.createDirectory(at: out, withIntermediateDirectories: true)
        try Data().write(to: out.appendingPathComponent(".rc-selfupdate-signed"))
        return out
    }

    @Test func aLinkToAZipInsideNewIsTheSameZip() throws {
        let r = try root()
        defer { try? fm.removeItem(at: r) }
        let old = try realZip(in: r)
        let out = try markedOut(r)
        let real = out.appendingPathComponent("new/zip/Tankard.zip")
        try fm.createDirectory(at: real.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not really a zip".utf8).write(to: real)
        let link = r.appendingPathComponent("link.zip")
        try fm.createSymbolicLink(at: link, withDestinationURL: real)
        _ = try run(args(old, link.path, out))
        #expect(fm.fileExists(atPath: real.path), "the zip a link pointed at was deleted")
    }

    @Test func dotDotAfterALinkIsResolvedOnTheDisk() throws {
        let r = try root()
        defer { try? fm.removeItem(at: r) }
        let old = try realZip(in: r)
        let out = try markedOut(r)
        let real = out.appendingPathComponent("new/secret.zip")
        try fm.createDirectory(at: real.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("the only copy".utf8).write(to: real)
        // jump -> out/new, so jump/../new/secret.zip is out/new/secret.zip on the disk
        // (read as a path in the text it would be r/new/secret.zip, which is not there).
        // r/new exists too, as another folder: the text path cancels jump/.. and lands there.
        try fm.createDirectory(at: r.appendingPathComponent("new"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: r.appendingPathComponent("jump"), withDestinationURL: out.appendingPathComponent("new"))
        _ = try run(args(old, r.path + "/jump/../new/secret.zip", out))
        #expect(fm.fileExists(atPath: real.path), "the zip named through jump/.. was deleted")
    }

    @Test func anOutFolderWithTheUsersOwnFilesIsRefused() throws {
        let r = try root()
        defer { try? fm.removeItem(at: r) }
        let old = try realZip(in: r)
        let out = r.appendingPathComponent("Downloads")
        let theirs = out.appendingPathComponent("new/notes.txt")
        try fm.createDirectory(at: theirs.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("mine".utf8).write(to: theirs)
        let result = try run(args(old, old.path, out))
        #expect(fm.fileExists(atPath: theirs.path), "the script removed a folder of the user's inside --out")
        #expect(result.0 != 0)
        #expect(result.1.contains("--out"), "no refusal naming --out: \(result.1)")
    }

    @Test func anOutFolderThatCannotBeEnteredStopsTheRun() throws {
        let r = try root()
        defer {
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: r.appendingPathComponent("locked").path)
            try? fm.removeItem(at: r)
        }
        let old = try realZip(in: r)
        let locked = r.appendingPathComponent("locked")
        try fm.createDirectory(at: locked, withIntermediateDirectories: true)
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        let result = try run(args(old, old.path, locked))
        #expect(result.0 != 0)
        #expect(result.1.contains("--out"), "no refusal naming --out (the run went on with an empty folder name): \(result.1)")
    }

    /// Guard: a fresh, empty --out is fine (the script gets as far as unzipping the old zip).
    @Test func guardAnEmptyOutIsNotRefused() throws {
        let r = try root()
        defer { try? fm.removeItem(at: r) }
        let old = try realZip(in: r)
        let out = r.appendingPathComponent("fresh")
        _ = try run(args(old, old.path, out))
        #expect(fm.fileExists(atPath: out.appendingPathComponent("old/app/Tankard.app").path), "the run did not start")
    }
}
