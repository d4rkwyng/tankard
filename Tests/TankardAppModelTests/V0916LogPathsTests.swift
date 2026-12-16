import Foundation
import Testing
import TankardCore
@testable import TankardAppModel

// tank-astra-15 / tank-astra-78: docs/architecture.md says Tankard's os_log
// lines carry counts and pids only. Replace recovery and the refused
// relaunch logged full home paths (and the app's name) with
// `privacy: .public`, and the relaunch helper script logged `$0`, the
// bundle path, through /usr/bin/logger.

private let packageRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

struct V0916LogPathsTests {
    /// The helper script's own log line, with `logger` swapped for a printf
    /// that shows what would be logged: no path in it.
    @Test func theRelaunchHelperLogsNoBundlePath() throws {
        let path = "/Users/someone/Secret Folder/Tankard.app"
        let c = AppManagement.relaunchCommand(bundlePath: path, pid: 999_999, requirement: "identifier \"net.mindtricks.tankard\"")
        let script = c.arguments[1]
            .replacingOccurrences(of: "exec /usr/bin/open -n", with: "printf OPENED")
            .replacingOccurrences(of: "/usr/bin/logger -t Tankard", with: "printf 'LOGGED %s\\n'")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: c.executable)
        p.arguments = ["-c", script] + c.arguments.dropFirst(2)
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        try p.run()
        p.waitUntilExit()
        let stdout = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let stderr = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        #expect(p.terminationStatus == 2, "the check failed (no such bundle): stdout \(stdout) stderr \(stderr)")
        #expect(stdout.hasPrefix("LOGGED relaunch:"), "it logged: \(stdout)")
        #expect(!stdout.contains("Secret Folder") && !stdout.contains("/Users/"), "the logged line has no path: \(stdout)")
        #expect(!stdout.contains("OPENED"))
    }

    /// The Swift side: the verdict still names the path (the in-memory text
    /// the tests and the alert logic read), but the os_log lines that carry
    /// a path, an app name or that verdict are not public.
    @Test func osLogLinesWithPathsAreNotPublic() throws {
        for file in ["AppStore+ReplaceApp.swift", "AppStore+SelfUpdate.swift"] {
            let src = try String(contentsOf: packageRoot.appendingPathComponent("Sources/TankardAppModel/\(file)"), encoding: .utf8)
            let publicPaths = src.components(separatedBy: "\n").filter { line in
                ["item.path", "recorded", "item.appName", "why"].contains { line.contains("\\(\($0), privacy: .public)") }
            }
            #expect(publicPaths.isEmpty, "\(file): \(publicPaths)")
        }
        let replace = try String(contentsOf: packageRoot.appendingPathComponent("Sources/TankardAppModel/AppStore+ReplaceApp.swift"), encoding: .utf8)
        #expect(replace.components(separatedBy: "\\(item.path, privacy: .private)").count - 1 == 4, "all four leftover lines name the path privately")
        let update = try String(contentsOf: packageRoot.appendingPathComponent("Sources/TankardAppModel/AppStore+SelfUpdate.swift"), encoding: .utf8)
        #expect(update.contains("not reopening: \\(why, privacy: .private)"))
        // The verdict itself still names the path, for the alert's log.
        guard case .refuse(let why) = RelaunchTrust.verdict(bundlePath: "/Applications/Tankard.app", policy: .unverifiable, evaluate: { _, _ in 0 }) else {
            Issue.record("expected a refusal"); return
        }
        #expect(why.contains("/Applications/Tankard.app"))
    }
}
