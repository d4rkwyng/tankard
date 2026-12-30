import Foundation
import Testing
import os
import TankardCore
@testable import TankardAppModel

// A formula with two versions, brew's autoremove on in brew.env. Homebrew
// 7.0.24 in a VM (2026-12-29): tkprobe 1.1 needs tklibb, 1.0 needs tkliba.
// `brew uninstall --dry-run tkprobe` removes only 1.1 and still counts what
// 1.1 needs as needed, so it listed tkliba alone; the real run then removed
// tklibb too. With `--force` (every version) the preview lists both.
@MainActor
struct UninstallSeveralVersionsTests {
    /// What that Homebrew printed and did.
    final class Brew: CommandRunning, @unchecked Sendable {
        let inner: any CommandRunning
        private let lock = OSAllocatedUnfairLock(initialState: (versions: ["1.0", "1.1"], libs: ["tkliba", "tklibb"], asked: [[String]]()))
        init(inner: any CommandRunning) { self.inner = inner }
        var libs: [String] { lock.withLock { $0.libs } }
        var versions: [String] { lock.withLock { $0.versions } }
        var asked: [[String]] { lock.withLock { $0.asked } }

        func run(_ executable: String, _ arguments: [String], environment: [String: String]) async throws -> ProcessResult {
            guard arguments.first == "uninstall", arguments.contains("--dry-run") else {
                return try await inner.run(executable, arguments, environment: environment)
            }
            let text = lock.withLock { s -> String in
                s.asked.append(arguments)
                let gone = arguments.contains("--force") ? s.versions : Array(s.versions.suffix(1))
                // Not --force: the newest version is still on disk, so what it needs stays.
                let needed = gone.count == s.versions.count ? [] : ["tklibb"]
                let extras = s.libs.filter { !needed.contains($0) }
                return gone.map { "Would uninstall tkprobe \($0)\n" }.joined()
                    + (extras.isEmpty ? "" : "==> Would autoremove \(extras.count) unneeded formulae:\n" + extras.joined(separator: "\n") + "\n")
            }
            return ProcessResult(exitCode: 0, stdout: Data(text.utf8), stderr: Data())
        }

        /// The real `brew uninstall tkprobe`: the newest version, then the
        /// autoremove by what is left.
        func uninstall() {
            lock.withLock { s in
                s.versions.removeLast()
                let needed = s.versions.isEmpty ? [] : ["tkliba"]
                s.libs.removeAll { !needed.contains($0) }
            }
        }
    }

    func rig() async throws -> (AppStore, Brew, Package) {
        var deps = Demo.dependencies(.intelbrew, pace: 0)
        var client = try deps.makeClient()
        let brew = Brew(inner: client.runner)
        client.runner = brew
        let fixed = client
        deps.makeClient = { fixed }
        deps.streamRunner = FakeStreamRunner(log: CallLog()) { args, _ in
            if args.first == "uninstall" { brew.uninstall() }
            return 0
        }
        let disk = V094BrewEnvDisk(["/Users/demo/.homebrew/brew.env": .text("HOMEBREW_NO_AUTOREMOVE=0\n")])
        deps.readBrewEnvFile = { disk.read($0) }
        let store = AppStore(deps: deps, settings: testSettings())
        await store.start()
        var p = try #require(store.packages.first { $0.kind == .formula && !$0.pinned })
        p.name = "tkprobe"
        p.fullName = "tkmk/probe/tkprobe"
        p.installedVersion = "1.1"
        p.installedVersions = ["1.0", "1.1"]
        return (store, brew, p)
    }

    @Test func everythingBrewRemovesIsListedFirst() async throws {
        let (store, brew, p) = try await rig()
        await store.startSession(.uninstall, packages: AppStore.uninstallSteps([p]))
        #expect(await waitUntil { store.uninstallAutoremoveReview != nil || store.upgrade != nil })
        let review = try #require(store.uninstallAutoremoveReview)
        #expect(review.extras == ["tkliba", "tklibb"])
        #expect(brew.libs == ["tkliba", "tklibb"] && brew.versions.count == 2, "asked first")

        store.confirmUninstallAutoremoveReview(review.id)
        #expect(await waitUntil { store.upgrade?.isFinished == true })
        #expect(store.upgrade?.items.map(\.state) == [.done, .done], "the second version isn't held over the confirmed list")
        #expect(brew.versions.isEmpty && brew.libs.isEmpty)
        #expect(brew.asked.count == 3, "asked again before each version")
    }

    /// One version: as before. `--force` also skips brew's own look at pins.
    @Test func oneVersionIsAskedAboutWithoutForce() throws {
        var p = Package.command("xz")
        p.kind = .formula
        p.installedVersions = ["5.8.3"]
        #expect(AppStore.uninstallDryRunArguments([p])?.contains("--force") == false)
        p.installedVersions = ["5.8.2", "5.8.3"]
        #expect(AppStore.uninstallDryRunArguments([p])?.prefix(3) == ["uninstall", "--dry-run", "--force"])
    }
}
