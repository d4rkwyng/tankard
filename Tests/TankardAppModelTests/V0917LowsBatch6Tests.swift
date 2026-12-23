import Foundation
import Testing
import TankardCore
@testable import TankardAppModel

/// brew.env edited while a started Clean Up waits for brew's lock.
@MainActor
struct V0917CleanupLockWaitTests {
    nonisolated static let userFile = "/Users/demo/.homebrew/brew.env"

    /// The first `brew cleanup` finds the lock held, and `edit` replaces
    /// brew.env while it runs. The retry is due at once.
    private func run(_ before: [String: String], edit: [String: String]) async throws -> (UpgradeSession, CallLog) {
        let box = V0916BrewEnvBox([(Self.userFile, before)])
        let log = CallLog()
        var deps = Demo.dependencies(.intelbrew, pace: 0)
        deps.brewEnvFiles = { _ in box.files }
        deps.streamRunner = FakeStreamRunner(log: log) { args, out in
            guard args == ["cleanup"], log.count("cleanup") == 1 else { return 0 }
            box.files = [(Self.userFile, edit)]
            out(Data(V094CleanupAutoremoveR2Tests.lockedLine.utf8))
            return 1
        }
        deps.lockWait = BrewLockWait(interval: .milliseconds(5), limit: .seconds(3600), maxAttempts: 5, holders: { _ in [] })
        let store = AppStore(deps: deps, settings: testSettings())
        await store.start()
        await store.startCleanup()
        let session = try #require(store.upgrade)
        #expect(await waitUntil { session.isFinished })
        return (session, log)
    }

    nonisolated static let edits: [[String: String]] = [
        ["HOMEBREW_CACHE": "/Users/demo/cache-b"],
        ["HOMEBREW_CACHE": "/Users/demo/cache-a", "HOMEBREW_CLEANUP_MAX_AGE_DAYS": "1"],
        ["HOMEBREW_CACHE": "/Users/demo/cache-a", "HOMEBREW_NO_CLEANUP_FORMULAE": "xz"],
    ]

    @Test(.timeLimit(.minutes(1)), arguments: edits)
    func theRetryDoesNotStart(_ edit: [String: String]) async throws {
        let (session, log) = try await run(["HOMEBREW_CACHE": "/Users/demo/cache-a"], edit: edit)
        #expect(log.count("cleanup") == 1)
        #expect(session.failedItems.count == 1)
        let said = session.log.lines.contains { $0.contains("brew.env changed after you clicked") }
        #expect(said)
    }

    @Test(.timeLimit(.minutes(1)))
    func anUnrelatedLineChangesNothing() async throws {
        let (session, log) = try await run(["HOMEBREW_CACHE": "/Users/demo/cache-a"],
                                           edit: ["HOMEBREW_CACHE": "/Users/demo/cache-a", "HOMEBREW_NO_ANALYTICS": "1"])
        #expect(log.count("cleanup") == 2)
        #expect(session.failedItems.isEmpty)
    }
}

/// Tests never read or write the installed app's settings.
struct V0917TestDomainTests {
    @Test func noTestUsesTheAppsOwnDefaults() throws {
        let tests = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let bad = ["UserDefaults" + ".standard", "UserDefaults" + "()", "suiteName: \"net.mindtricks" + ".tankard\""]
            + ["AppSettings", "InsightSettings", "AutoUpdateSettings", "RollbackSettings", "AppearanceSettings"].map { $0 + "()" }
        let files = try #require(FileManager.default.enumerator(at: tests, includingPropertiesForKeys: nil))
        var seen = 0, found: [String] = []
        for case let url as URL in files where url.pathExtension == "swift" {
            seen += 1
            let text = try String(contentsOf: url, encoding: .utf8)
            for (n, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated()
            where bad.contains(where: line.contains) { found.append("\(url.lastPathComponent):\(n + 1)") }
        }
        #expect(seen > 100)
        #expect(found == [])
    }
}
