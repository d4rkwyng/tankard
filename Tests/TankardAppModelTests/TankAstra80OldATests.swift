import Foundation
import Testing
@testable import TankardAppModel

// tank-astra-80, the same bug class one phase later: Scripts/rc-selfupdate-signed.sh
// clears $OUT/old-a before building the rc's own tree (phase A), after the zips
// were copied, so a --old-zip or --new-zip under it was deleted too. The script
// now refuses at the start, before anything is downloaded, unzipped or removed.
private let packageRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

struct TankAstra80OldATests {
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

    private func rig(zipPath: (URL, URL) -> URL, makeLink: Bool = false) throws -> (root: URL, out: URL, zip: URL, result: (Int32, String)) {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("tankard-astra80a-\(UUID().uuidString)")
        let out = root.appendingPathComponent("out")
        let oldA = out.appendingPathComponent("old-a")
        try fm.createDirectory(at: oldA, withIntermediateDirectories: true)
        let real = oldA.appendingPathComponent("new.zip")
        try Data("a zip the user keeps".utf8).write(to: real)
        // out is left by an earlier run of the script (it marks the folders it owns).
        try Data().write(to: out.appendingPathComponent(".rc-selfupdate-signed"))
        let given = zipPath(root, oldA)
        if makeLink { try fm.createSymbolicLink(at: root.appendingPathComponent("link"), withDestinationURL: oldA) }
        // A real (made-up) zip for --old-zip, outside out, so no step reaches for the network.
        let src = root.appendingPathComponent("src/Tankard.app/Contents")
        try fm.createDirectory(at: src, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: src.appendingPathComponent("marker"))
        let oldZip = root.appendingPathComponent("keep/Tankard.zip")
        try fm.createDirectory(at: oldZip.deletingLastPathComponent(), withIntermediateDirectories: true)
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-c", "-k", "--keepParent", root.appendingPathComponent("src/Tankard.app").path, oldZip.path]
        try ditto.run()
        ditto.waitUntilExit()
        let result = try run(["v0.9.99-rc1", "--prev", "v0.9.98", "--old-zip", oldZip.path, "--new-zip", given.path,
                              "--out", out.path, "--verify-only"])
        return (root, out, real, result)
    }

    @Test func aZipUnderOldAIsRefusedAndKept() throws {
        let r = try rig { _, oldA in oldA.appendingPathComponent("new.zip") }
        defer { try? FileManager.default.removeItem(at: r.root) }
        #expect(FileManager.default.fileExists(atPath: r.zip.path), "the --new-zip under old-a was deleted")
        #expect(r.result.0 != 0)
        #expect(r.result.1.contains("old-a"), "no refusal naming old-a: \(r.result.1)")
        #expect(!FileManager.default.fileExists(atPath: r.out.appendingPathComponent("old").path), "the script started work before refusing")
    }

    @Test func aZipReachedThroughALinkToOldAIsRefusedAndKept() throws {
        let r = try rig(zipPath: { root, _ in root.appendingPathComponent("link/new.zip") }, makeLink: true)
        defer { try? FileManager.default.removeItem(at: r.root) }
        #expect(FileManager.default.fileExists(atPath: r.zip.path), "the --new-zip under old-a was deleted")
        #expect(r.result.1.contains("old-a"), "no refusal naming old-a: \(r.result.1)")
        #expect(!FileManager.default.fileExists(atPath: r.out.appendingPathComponent("old").path), "the script started work before refusing")
    }
}
