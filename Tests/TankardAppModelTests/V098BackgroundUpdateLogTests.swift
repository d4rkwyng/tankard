import Foundation
import Testing
import TankardCore
@testable import TankardAppModel

// 0.9.8: successful background updates are logged, not only failures.

@MainActor
struct V098BackgroundUpdateLogTests {
    let base = ParallelLoadTests()

    @Test func aSuccessfulBackgroundUpdateIsLogged() async throws {
        let r = try await base.rig(info: BackgroundUpdateStoreTests.before, backgroundUpdates: true)
        defer { try? FileManager.default.removeItem(at: r.dir) }
        await r.store.start()
        await r.store.insights.waitForIdle()
        r.runner.info = demoIntelInfo()
        #expect(await r.store.runBackgroundUpdate())
        let log = try String(contentsOf: r.dir.appendingPathComponent("upgrade.log"), encoding: .utf8)
        let line = try #require(log.split(separator: "\n").first { $0.contains("background brew update ok") })
        #expect(line.hasPrefix("=== "))
        #expect(line.hasSuffix("s)"))
        #expect(!log.contains("background brew update failed"))
    }

    @Test func eachSuccessIsItsOwnLine() async throws {
        let r = try await base.rig(info: BackgroundUpdateStoreTests.before, backgroundUpdates: true)
        defer { try? FileManager.default.removeItem(at: r.dir) }
        await r.store.start()
        await r.store.insights.waitForIdle()
        r.runner.info = demoIntelInfo()
        #expect(await r.store.runBackgroundUpdate())
        #expect(await r.store.runBackgroundUpdate())
        let log = try String(contentsOf: r.dir.appendingPathComponent("upgrade.log"), encoding: .utf8)
        #expect(log.components(separatedBy: "background brew update ok").count - 1 == 2)
    }

    @Test func aFailureStillLogsAsFailedNotOk() async throws {
        let r = try await base.rig(backgroundUpdates: true, stream: { args, out in
            out(Data("fatal: unable to access 'https://github.com/Homebrew/brew/': Could not resolve host: github.com\n".utf8))
            return args.first == "update" ? 1 : 0
        })
        defer { try? FileManager.default.removeItem(at: r.dir) }
        await r.store.start()
        await r.store.insights.waitForIdle()
        #expect(!(await r.store.runBackgroundUpdate()))
        let log = try String(contentsOf: r.dir.appendingPathComponent("upgrade.log"), encoding: .utf8)
        #expect(log.contains("background brew update failed"))
        #expect(!log.contains("background brew update ok"))
    }
}
