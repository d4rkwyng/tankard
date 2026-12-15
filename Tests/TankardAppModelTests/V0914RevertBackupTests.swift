import Foundation
import Testing
import TankardCore
@testable import TankardAppModel

// 0.9.14: temp dirs only; bash runs the plan's commands against them.

/// tank-astra-58: the Revert script's profile backup never replaces an earlier one.
@MainActor struct RevertBackupTests {
    static let line = "export HOMEBREW_CORE_GIT_REMOTE=https://github.com/d4rkwyng/intelbrew-core\n"

    static func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tankard-0914-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func plan(home: URL) -> RevertPlan {
        RevertPlan.make(home: home.path, zdotdir: nil, repository: "/nonexistent", brewPath: "/nonexistent/brew",
                        brewEnvFiles: [], date: Date(timeIntervalSince1970: 1_800_000_000))
    }

    /// Runs the plan's file commands (backup and edit of each profile) as the
    /// script does: bash, set -e. Returns the exit status. `path` replaces PATH when given.
    func runFileCommands(_ p: RevertPlan, path: String? = nil) throws -> Int32 {
        let files = p.commands.prefix(2 * p.edits.filter(\.isAutomatic).count).joined(separator: "\n")
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/bash")
        proc.arguments = ["-c", "set -e\n" + files]
        if let path { proc.environment = ["PATH": path] }
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try proc.run()
        proc.waitUntilExit()
        return proc.terminationStatus
    }

    func backups(in dir: URL) throws -> [String: String] {
        var out: [String: String] = [:]
        for u in try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        where u.lastPathComponent.hasPrefix(".zshenv.tankard-backup-") {
            out[u.lastPathComponent] = try String(contentsOf: u, encoding: .utf8)
        }
        return out
    }

    /// Retrying the script after an interruption must not replace the
    /// backup of the original with the already-edited profile.
    @Test func aSecondRunKeepsTheFirstBackup() throws {
        let dir = try Self.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let zshenv = dir.appendingPathComponent(".zshenv")
        let original = "export PATH=x\n" + Self.line
        try original.write(to: zshenv, atomically: true, encoding: .utf8)
        let p = plan(home: dir)
        #expect(p.edits.count == 1)
        #expect(try runFileCommands(p) == 0)
        let afterFirst = try String(contentsOf: zshenv, encoding: .utf8)
        #expect(afterFirst == "export PATH=x\n")
        // The profile gets another matching line (or the script is run again
        // after `brew update` failed); the commands run a second time.
        try (afterFirst + Self.line).write(to: zshenv, atomically: true, encoding: .utf8)
        #expect(try runFileCommands(p) == 0)
        let b = try backups(in: dir)
        #expect(b.count == 2)
        #expect(b.values.contains(original))                         // the original survives
        #expect(b.values.contains(afterFirst + Self.line))          // the second run's own copy
        #expect(try String(contentsOf: zshenv, encoding: .utf8) == "export PATH=x\n")
    }

    /// A backup that can't be made stops the script before the profile is edited.
    /// Guard: this already holds (set -e), and must keep holding.
    @Test func aFailedBackupLeavesTheProfileAlone() throws {
        let dir = try Self.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let zshenv = dir.appendingPathComponent(".zshenv")
        let original = "export PATH=x\n" + Self.line
        try original.write(to: zshenv, atomically: true, encoding: .utf8)
        let stub = dir.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: stub, withIntermediateDirectories: true)
        for tool in ["cp", "ln", "cat", "dd"] {
            let f = stub.appendingPathComponent(tool)
            try "#!/bin/sh\nexit 1\n".write(to: f, atomically: true, encoding: .utf8)
            chmod(f.path, 0o755)
        }
        let status = try runFileCommands(plan(home: dir), path: stub.path)
        #expect(status != 0)
        #expect(try String(contentsOf: zshenv, encoding: .utf8) == original)
        #expect(try backups(in: dir).isEmpty)
    }
}
