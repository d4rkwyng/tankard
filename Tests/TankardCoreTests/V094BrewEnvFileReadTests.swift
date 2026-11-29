import Foundation
import Testing
@testable import TankardCore

// 0.9.4 (QA hold A1): the on-disk reader behind Clean Up's autoremove check.
// "No such file" is the only answer that lets a file be skipped; anything
// there that cannot be read as text is `unreadable`.
struct V094BrewEnvFileReadTests {
    func scratch() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tankard-test-brewenv-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func aMissingFileIsMissing() throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(BrewEnvFileRead.fromDisk(dir.appendingPathComponent("brew.env").path) == .missing)
        #expect(BrewEnvFileRead.fromDisk(dir.appendingPathComponent("no/such/folder/brew.env").path) == .missing)
        // A parent that is a file: nothing can be there.
        let file = dir.appendingPathComponent("file")
        try Data("x\n".utf8).write(to: file)
        #expect(BrewEnvFileRead.fromDisk(file.appendingPathComponent("brew.env").path) == .missing)
    }

    @Test func aFileIsItsBytes() throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("brew.env")
        try Data("HOMEBREW_NO_AUTOREMOVE=1\r\n\tHOMEBREW_X=é".utf8).write(to: file)
        #expect(BrewEnvFileRead.fromDisk(file.path) == .text("HOMEBREW_NO_AUTOREMOVE=1\r\n\tHOMEBREW_X=é"))
        try Data().write(to: file)
        #expect(BrewEnvFileRead.fromDisk(file.path) == .text(""))
        // A byte order mark stays (bin/brew sees it as part of line one).
        try Data([0xEF, 0xBB, 0xBF] + Array("HOMEBREW_NO_AUTOREMOVE=0\n".utf8)).write(to: file)
        #expect(BrewEnvFileRead.fromDisk(file.path) == .text("\u{FEFF}HOMEBREW_NO_AUTOREMOVE=0\n"))
        // Through a link.
        let link = dir.appendingPathComponent("link.env")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        #expect(BrewEnvFileRead.fromDisk(link.path) == .text("\u{FEFF}HOMEBREW_NO_AUTOREMOVE=0\n"))
    }

    @Test func whatCannotBeReadAsTextIsUnreadable() throws {
        let dir = try scratch()
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.appendingPathComponent("locked").path)
            try? FileManager.default.removeItem(at: dir)
        }
        // A folder named brew.env.
        let folder = dir.appendingPathComponent("brew.env")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        #expect(BrewEnvFileRead.fromDisk(folder.path) == .unreadable)
        // Not UTF-8.
        let binary = dir.appendingPathComponent("binary.env")
        try Data([0x48, 0xFF, 0xFE, 0x0A]).write(to: binary)
        #expect(BrewEnvFileRead.fromDisk(binary.path) == .unreadable)
        // A link to nothing.
        let dangling = dir.appendingPathComponent("dangling.env")
        try FileManager.default.createSymbolicLink(atPath: dangling.path, withDestinationPath: dir.appendingPathComponent("gone").path)
        #expect(BrewEnvFileRead.fromDisk(dangling.path) == .unreadable)
        // No permission to read the file, or to look into its folder.
        try #require(getuid() != 0, "root reads everything")
        let secret = dir.appendingPathComponent("secret.env")
        try Data("HOMEBREW_NO_AUTOREMOVE=0\n".utf8).write(to: secret)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: secret.path)
        #expect(BrewEnvFileRead.fromDisk(secret.path) == .unreadable)
        let locked = dir.appendingPathComponent("locked")
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        try Data("HOMEBREW_NO_AUTOREMOVE=0\n".utf8).write(to: locked.appendingPathComponent("brew.env"))
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        #expect(BrewEnvFileRead.fromDisk(locked.appendingPathComponent("brew.env").path) == .unreadable)
    }
}
