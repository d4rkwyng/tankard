import Foundation
import Testing
import TankardCore
@testable import TankardAppModel

// tank-astra-55: Uninstall passes HOMEBREW_NO_AUTOREMOVE=1, but bin/brew
// exports every brew.env line over it, so a brew.env with
// HOMEBREW_NO_AUTOREMOVE=0 lets brew autoremove other unused formulae the
// sheet never listed. Clean Up refuses to start in that case (0.9.4 A1);
// Uninstall starts and runs.
@MainActor
struct TankAstra55UninstallAutoremoveTests {
    @Test func uninstallDoesNotStartWhenBrewEnvTurnsAutoremoveOn() async throws {
        var deps = Demo.dependencies(.intelbrew, pace: 0)
        let log = CallLog()
        deps.streamRunner = FakeStreamRunner(log: log) { _, _ in 0 }
        // The demo's Intel brew: the user's brew.env sits in /Users/demo/.homebrew.
        let disk = V094BrewEnvDisk(["/Users/demo/.homebrew/brew.env": .text("HOMEBREW_NO_AUTOREMOVE=0\n")])
        deps.readBrewEnvFile = { disk.read($0) }
        let store = AppStore(deps: deps, settings: testSettings())
        await store.start()
        let p = try #require(store.packages.first { $0.kind == .formula && !$0.pinned })
        store.startSession(.uninstall, packages: [p])
        #expect(store.upgrade == nil, "uninstall of \(p.name) started although brew.env turns autoremove on")
        #expect(log.count("uninstall") == 0)
    }

    /// Guard: without the override the same call does start an uninstall, so the RED above is about brew.env only.
    @Test func guardUninstallStartsWithoutTheOverride() async throws {
        var deps = Demo.dependencies(.intelbrew, pace: 0)
        let log = CallLog()
        deps.streamRunner = FakeStreamRunner(log: log) { _, _ in 0 }
        let disk = V094BrewEnvDisk()
        deps.readBrewEnvFile = { disk.read($0) }
        let store = AppStore(deps: deps, settings: testSettings())
        await store.start()
        let p = try #require(store.packages.first { $0.kind == .formula && !$0.pinned })
        store.startSession(.uninstall, packages: [p])
        #expect(store.upgrade != nil)
    }
}
