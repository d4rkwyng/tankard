import Foundation
import Testing
import TankardCore
@testable import TankardAppModel

/// tank-astra-56: `brew autoremove` removes what is unused when it runs, so the
/// dry run is repeated right before it, and a changed list is shown, not removed.
@MainActor struct AutoremoveRecheckTests {
    /// Answers `autoremove --dry-run` from a script (the last answer repeats),
    /// everything else from the wrapped runner.
    final class ScriptedDryRun: CommandRunning, @unchecked Sendable {
        private let lock = NSLock()
        private var answers: [ProcessResult]
        private var used = 0
        private let inner: CommandRunning
        init(_ answers: [ProcessResult], inner: CommandRunning) { self.answers = answers; self.inner = inner }
        var dryRuns: Int { lock.withLock { used } }
        func run(_ executable: String, _ arguments: [String], environment: [String: String]) async throws -> ProcessResult {
            guard arguments == AutoremovePlan.dryRunArguments else {
                return try await inner.run(executable, arguments, environment: environment)
            }
            return lock.withLock {
                let r = answers[min(used, answers.count - 1)]
                used += 1
                return r
            }
        }
    }

    static func listing(_ names: [String]) -> ProcessResult {
        ProcessResult(exitCode: 0, stdout: Data(("==> Would autoremove \(names.count) unneeded formulae:\n" + names.joined(separator: "\n") + "\n").utf8), stderr: Data())
    }

    func rig(_ answers: [ProcessResult]) async -> (AppStore, CallLog, ScriptedDryRun) {
        var deps = Demo.dependencies(.intelbrew, pace: 0)
        let log = CallLog()
        deps.streamRunner = FakeStreamRunner(log: log) { _, _ in 0 }
        let make = deps.makeClient
        let box = ScriptBox()
        deps.makeClient = {
            var c = try make()
            let scripted = ScriptedDryRun(answers, inner: c.runner)
            box.set(scripted)
            c.runner = scripted
            return c
        }
        let store = AppStore(deps: deps)
        await store.start()
        store.openAutoremove()
        return (store, log, box.get()!)
    }

    final class ScriptBox: @unchecked Sendable {
        private let lock = NSLock()
        private var v: ScriptedDryRun?
        func set(_ x: ScriptedDryRun) { lock.withLock { v = x } }
        func get() -> ScriptedDryRun? { lock.withLock { v } }
    }

    @Test func aListThatGrewAfterThePreviewIsNotRemoved() async throws {
        let (store, log, script) = await rig([Self.listing(["icu4c@78", "libyaml"]),
                                              Self.listing(["icu4c@78", "libyaml", "node"])])
        let a = try #require(store.autoremove)
        #expect(await waitUntil { a.phase == .ready })
        #expect(a.plan?.formulae == ["icu4c@78", "libyaml"])
        await store.startAutoremove()
        #expect(log.count("autoremove") == 0)
        #expect(log.count("tab") == 0)
        #expect(store.upgrade == nil)
        #expect(store.toolSheet == .autoremove)
        #expect(a.phase == .ready)
        #expect(a.plan?.formulae == ["icu4c@78", "libyaml", "node"])   // the fresh preview
        #expect(a.changedNote != nil)
        #expect(script.dryRuns == 2)
        // A new confirm on the unchanged list runs it.
        await store.startAutoremove()
        let session = try #require(store.upgrade)
        #expect(await waitUntil { session.isFinished })
        #expect(log.count("autoremove") == 1)
    }

    @Test func aListThatShrankIsNotRemovedEither() async throws {
        let (store, log, _) = await rig([Self.listing(["icu4c@78", "libyaml"]), Self.listing(["icu4c@78"])])
        let a = try #require(store.autoremove)
        #expect(await waitUntil { a.phase == .ready })
        await store.startAutoremove()
        #expect(log.count("autoremove") == 0)
        #expect(store.upgrade == nil)
        #expect(a.plan?.formulae == ["icu4c@78"])
    }

    @Test func aFailedRecheckRemovesNothing() async throws {
        let failed = ProcessResult(exitCode: 1, stdout: Data(), stderr: Data("Error: busy\n".utf8))
        let (store, log, _) = await rig([Self.listing(["icu4c@78", "libyaml"]), failed])
        let a = try #require(store.autoremove)
        #expect(await waitUntil { a.phase == .ready })
        await store.startAutoremove()
        #expect(log.count("autoremove") == 0)
        #expect(store.upgrade == nil)
        guard case .failed = a.phase else { Issue.record("phase \(a.phase)"); return }
    }

    /// Guard: the same names in another order are the same list.
    @Test func sameListRunsAfterTheRecheck() async throws {
        let (store, log, _) = await rig([Self.listing(["icu4c@78", "libyaml"]), Self.listing(["libyaml", "icu4c@78"])])
        let a = try #require(store.autoremove)
        #expect(await waitUntil { a.phase == .ready })
        await store.startAutoremove()
        let session = try #require(store.upgrade)
        #expect(await waitUntil { session.isFinished })
        #expect(log.count("autoremove") == 1)
    }
}
