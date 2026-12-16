import Foundation
import Testing
@testable import TankardAppModel

// tank-astra-80, second Grok round on the final script: files of the script's
// own (marker, verify.txt) passed as a zip, an unreadable --out, and a Finder
// folder refused for its .DS_Store.
private let packageRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

struct TankAstra80Grok2Tests {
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
        let r = fm.temporaryDirectory.appendingPathComponent("tankard-astra80h-\(UUID().uuidString)")
        try fm.createDirectory(at: r, withIntermediateDirectories: true)
        return r
    }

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

    @Test func aZipThatIsTheMarkerIsRefusedAndNotEmptied() throws {
        let r = try root()
        defer { try? fm.removeItem(at: r) }
        let old = try realZip(in: r)
        let out = try markedOut(r)
        let mark = out.appendingPathComponent(".rc-selfupdate-signed")
        try Data("the only copy of a zip".utf8).write(to: mark)
        let result = try run(args(old, mark.path, out))
        #expect((try? String(contentsOf: mark, encoding: .utf8)) == "the only copy of a zip", "the marker file given as a zip was emptied: \(result.1)")
        #expect(result.0 != 0)
    }

    @Test func aZipThatIsTheVerifyLogIsRefusedAndNotOverwritten() throws {
        let r = try root()
        defer { try? fm.removeItem(at: r) }
        let old = try realZip(in: r)
        let out = try markedOut(r)
        let log = out.appendingPathComponent("verify.txt")
        try fm.copyItem(at: old, to: log)   // a real zip, so the run gets as far as writing verify.txt
        let before = try Data(contentsOf: log)
        let result = try run(args(old, log.path, out))
        #expect((try? Data(contentsOf: log)) == before, "verify.txt given as a zip was overwritten: \(result.1)")
        #expect(result.0 != 0)
    }

    @Test func anOutFolderThatCannotBeListedIsNotTakenForEmpty() throws {
        let r = try root()
        defer {
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: r.appendingPathComponent("secret").path)
            try? fm.removeItem(at: r)
        }
        let old = try realZip(in: r)
        let secret = r.appendingPathComponent("secret")
        let theirs = secret.appendingPathComponent("old/archive.txt")
        try fm.createDirectory(at: theirs.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("mine".utf8).write(to: theirs)
        try fm.setAttributes([.posixPermissions: 0o311], ofItemAtPath: secret.path)   // searchable and writable, not readable
        let result = try run(args(old, old.path, secret))
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: secret.path)
        #expect(fm.fileExists(atPath: theirs.path), "a folder that could not be listed was treated as empty and its old/ was cleared")
        #expect(result.0 != 0)
    }

    /// A new folder made in Finder holds only .DS_Store: it is empty for this purpose.
    @Test func aFinderFolderWithOnlyDSStoreIsNotRefused() throws {
        let r = try root()
        defer { try? fm.removeItem(at: r) }
        let old = try realZip(in: r)
        let out = r.appendingPathComponent("fresh")
        try fm.createDirectory(at: out, withIntermediateDirectories: true)
        try Data().write(to: out.appendingPathComponent(".DS_Store"))
        _ = try run(args(old, old.path, out))
        #expect(fm.fileExists(atPath: out.appendingPathComponent("old/app/Tankard.app").path), "the run did not start")
    }
}

// tank-astra-80, closing Grok round: verify.txt as a link, and a failed rm.
extension TankAstra80Grok2Tests {
    @Test func aVerifyLogThatIsALinkIsReplacedNotWrittenThrough() throws {
        let r = try root()
        defer { try? fm.removeItem(at: r) }
        let old = try realZip(in: r)
        let out = try markedOut(r)
        let victim = r.appendingPathComponent("only-copy.txt")
        try Data("the only copy".utf8).write(to: victim)
        try fm.createSymbolicLink(at: out.appendingPathComponent("verify.txt"), withDestinationURL: victim)
        _ = try run(args(old, old.path, out))
        #expect((try? String(contentsOf: victim, encoding: .utf8)) == "the only copy", "tee wrote through the verify.txt link")
    }

    @Test func aFolderThatCannotBeClearedStopsTheRun() throws {
        let r = try root()
        defer {
            _ = try? Process.run(URL(fileURLWithPath: "/usr/bin/chflags"), arguments: ["-R", "nouchg", r.path]).waitUntilExit()
            try? fm.removeItem(at: r)
        }
        let old = try realZip(in: r)
        let out = try markedOut(r)
        let locked = out.appendingPathComponent("old/locked.txt")
        try fm.createDirectory(at: locked.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("busy".utf8).write(to: locked)
        let chflags = try Process.run(URL(fileURLWithPath: "/usr/bin/chflags"), arguments: ["uchg", locked.path])
        chflags.waitUntilExit()
        let result = try run(args(old, old.path, out))
        #expect(!fm.fileExists(atPath: out.appendingPathComponent("old/app/Tankard.app").path),
                "the run went on and wrote into a folder it could not clear: \(result.1)")
        #expect(result.0 != 0)
    }
}
