import Foundation
import Testing
@testable import TankardAppModel

// tank-astra-80: Scripts/rc-selfupdate-signed.sh runs `rm -rf "$OUT/new"`
// (get new) before it copies --new-zip, so a --new-zip that lives under
// $OUT/new (the folder the script itself makes) is deleted before the copy.
private let packageRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

struct TankAstra80RCZipUnderOutTests {
    private func run(_ exe: String, _ args: [String], timeout: TimeInterval = 60) throws -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        let exited = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in exited.signal() }
        try p.run()
        if exited.wait(timeout: .now() + timeout) == .timedOut { p.terminate(); _ = exited.wait(timeout: .now() + 5) }
        return p.terminationStatus
    }

    @Test func aNewZipUnderTheOutFolderIsNotDeleted() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("tankard-astra80-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default
        // A real (made-up) zip with Tankard.app at the top, for --old-zip, so the old half succeeds.
        let src = root.appendingPathComponent("src/Tankard.app/Contents")
        try fm.createDirectory(at: src, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: src.appendingPathComponent("marker"))
        let oldZip = root.appendingPathComponent("old/Tankard.zip")
        try fm.createDirectory(at: oldZip.deletingLastPathComponent(), withIntermediateDirectories: true)
        #expect(try run("/usr/bin/ditto", ["-c", "-k", "--keepParent", root.appendingPathComponent("src/Tankard.app").path, oldZip.path]) == 0)
        // The out folder, with the new zip already inside the folder the script clears.
        let out = root.appendingPathComponent("out")
        let newZip = out.appendingPathComponent("new/zip/Tankard.zip")
        try fm.createDirectory(at: newZip.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not really a zip".utf8).write(to: newZip)
        // out is left by an earlier run of the script (it marks the folders it owns).
        try Data().write(to: out.appendingPathComponent(".rc-selfupdate-signed"))

        _ = try run("/bin/bash", [packageRoot.appendingPathComponent("Scripts/rc-selfupdate-signed.sh").path,
                                  "v0.9.99-rc1", "--prev", "v0.9.98", "--old-zip", oldZip.path, "--new-zip", newZip.path,
                                  "--out", out.path, "--verify-only"])
        #expect(fm.fileExists(atPath: out.appendingPathComponent("old/app/Tankard.app").path), "guard: the old half of the script ran")
        #expect(fm.fileExists(atPath: newZip.path), "the script deleted the --new-zip it was given")
    }
}
