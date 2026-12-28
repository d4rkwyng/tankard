import Foundation
import Testing
@testable import TankardCore
@testable import TankardAppModel

// Adopt Apps in Intelbrew mode: the casks come from the homebrew/cask tap
// on this Mac (and `brew info` for the likely ones), not from
// formulae.brew.sh, which that setup doesn't use.

/// Answers `brew info --cask` from a table; everything else goes to `base`.
/// A name in `broken` fails its whole command, as brew does.
final class CaskInfoRunner: CommandRunning, @unchecked Sendable {
    let base: CommandRunning
    let casks: [String: [String: Any]]
    let broken: Set<String>
    let log = CallLog()

    init(base: CommandRunning, casks: [String: [String: Any]], broken: Set<String> = []) {
        self.base = base
        self.casks = casks
        self.broken = broken
    }

    func run(_ executable: String, _ arguments: [String], environment: [String: String]) async throws -> ProcessResult {
        guard executable.hasSuffix("brew"), arguments.starts(with: ["info", "--json=v2", "--cask", "--"]) else {
            return try await base.run(executable, arguments, environment: environment)
        }
        log.add(arguments)
        let tokens = arguments.dropFirst(4).map { String($0.split(separator: "/").last ?? "") }
        if let bad = tokens.first(where: { broken.contains($0) || casks[$0] == nil }) {
            return ProcessResult(exitCode: 1, stdout: Data(), stderr: Data("Error: Cask '\(bad)' definition is invalid.\n".utf8))
        }
        let out = tokens.map { casks[$0]! }
        return ProcessResult(exitCode: 0, stdout: try JSONSerialization.data(withJSONObject: ["formulae": [], "casks": out]), stderr: Data())
    }
}

@MainActor
struct V0919AdoptIntelbrewTests {
    /// A brew repository with a homebrew/cask tap holding `files` (token → source).
    nonisolated static func repository(_ files: [String: String]?) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("tankard-adopt-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for (token, source) in files ?? [:] {
            let dir = root.appendingPathComponent("Library/Taps/homebrew/homebrew-cask/Casks/\(token.prefix(1))")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try source.write(to: dir.appendingPathComponent("\(token).rb"), atomically: true, encoding: .utf8)
        }
        return root
    }

    nonisolated static func source(_ token: String, app: String) -> String {
        "cask \"\(token)\" do\n  version \"1.0\"\n  app \"\(app)\"\nend\n"
    }

    /// The Intelbrew demo with the real Adopt loader, on `root`'s taps.
    static func store(root: URL, casks: [String: [String: Any]] = [:]) throws -> (AppStore, CaskInfoRunner) {
        var deps = Demo.dependencies(.intelbrew, pace: 0)
        deps.adoptLoader = nil
        var client = try deps.makeClient()
        let runner = CaskInfoRunner(base: client.runner, casks: casks)
        client.runner = runner
        client.installation.repository = root.path
        let ready = client
        deps.makeClient = { ready }
        return (AppStore(deps: deps), runner)
    }

    @Test func intelbrewWithTheCaskTapScans() async throws {
        let root = try Self.repository(["nosuch": Self.source("nosuch", app: "No Such App \(UUID().uuidString).app")])
        defer { try? FileManager.default.removeItem(at: root) }
        let (store, _) = try Self.store(root: root)
        await store.start()
        #expect(store.intelbrewMode)
        store.openAdopt()
        #expect(await waitUntil { store.adopt.phase != .idle && store.adopt.phase != .scanning })
        #expect(store.adopt.phase == .ready)
        #expect(store.adopt.source.contains("homebrew/cask"))
    }

    @Test func withoutTheCaskTapItOffersToTurnAppsOn() async throws {
        let root = try Self.repository(nil)
        defer { try? FileManager.default.removeItem(at: root) }
        let (store, runner) = try Self.store(root: root)
        await store.start()
        store.openAdopt()
        #expect(await waitUntil { store.adopt.casksOff })
        #expect(store.adopt.phase == .failed(CasksBanner.title))
        #expect(runner.log.calls.isEmpty)
        store.requestEnableCasks(from: .adopt)
        let req = try #require(store.taps.pendingAdd)
        // Its own source: Discover's alert must not open behind the sheet.
        #expect(req.source == .adopt)
        #expect(req.arguments == ["tap", "homebrew/cask"])
        // The tap is there now: Scan Again works without reopening.
        let casks = root.appendingPathComponent("Library/Taps/homebrew/homebrew-cask/Casks/n")
        try FileManager.default.createDirectory(at: casks, withIntermediateDirectories: true)
        try Self.source("nosuch", app: "No Such App.app").write(to: casks.appendingPathComponent("nosuch.rb"), atomically: true, encoding: .utf8)
        await store.adopt.load()
        #expect(store.adopt.phase == .ready)
        #expect(!store.adopt.casksOff)
    }

    // MARK: the loader

    nonisolated static func app(_ name: String, id: String, version: String = "1.0") -> InstalledApp {
        InstalledApp(path: "/Applications/\(name)", root: "/Applications", relativePath: name, bundleID: id,
                     shortVersion: version, bundleVersion: version, displayName: nil, hasMASReceipt: false, isSymlink: false)
    }

    nonisolated static func json(_ token: String, app: String, id: String, version: String = "1.0") -> [String: Any] {
        ["token": token, "full_token": token, "tap": "homebrew/cask", "name": [token], "version": version,
         "artifacts": [["app": [app]], ["uninstall": [["quit": id]]]]]
    }

    static func load(_ files: [String: String], casks: [String: [String: Any]], broken: Set<String> = [],
                     apps: [InstalledApp]) async throws -> (AdoptInput, CaskInfoRunner) {
        let root = try repository(files)
        defer { try? FileManager.default.removeItem(at: root) }
        let runner = CaskInfoRunner(base: FakeFailingRunner(), casks: casks, broken: broken)
        var client = makeClient(runner)
        client.installation.repository = root.path
        let detection = IntelbrewDetector.detect(coreOrigin: Intelbrew.coreRemote, sources: client.sources)
        let input = try await AppStore.tapAdoptLoader(client: client, detection: detection, scan: { apps }, receipts: { _ in [:] })()
        return (input, runner)
    }

    @Test func anAppIsReadyToAdoptFromTheTap() async throws {
        let (input, runner) = try await Self.load(
            ["foo": Self.source("foo", app: "Foo.app"), "bar": Self.source("bar", app: "Bar.app")],
            casks: ["foo": Self.json("foo", app: "Foo.app", id: "com.example.foo")],
            apps: [Self.app("Foo.app", id: "com.example.foo")])
        // brew is asked about the one cask that can match, by its full name.
        #expect(runner.log.calls == [["info", "--json=v2", "--cask", "--", "homebrew/cask/foo"]])
        #expect(input.source.contains("2"))
        let store = AdoptStore()
        store.apply(input)
        let row = try #require(store.rows(.ready).first)
        #expect(store.token(row) == "foo")
        #expect(store.isTicked(row))
        #expect(store.plan.map(\.command) == ["brew install --cask --adopt homebrew/cask/foo"])
    }

    @Test func aCaskBrewCantLoadIsNamedAndTheRestStillMatch() async throws {
        let names = (1...9).map { "app\($0)" }
        let files = Dictionary(uniqueKeysWithValues: names.map { ($0, Self.source($0, app: "\($0).app")) })
        let casks = Dictionary(uniqueKeysWithValues: names.map { ($0, Self.json($0, app: "\($0).app", id: "com.example.\($0)")) })
        let (input, _) = try await Self.load(files, casks: casks, broken: ["app4"],
                                             apps: names.map { Self.app("\($0).app", id: "com.example.\($0)") })
        #expect(Set(input.index.byToken.keys) == Set(names).subtracting(["app4"]))
        #expect(input.source.contains("app4"))
    }

    @Test func aBrewThatFailsEveryTimeIsAnErrorNotAnEmptyList() async throws {
        let names = (1...200).map { "app\($0)" }
        let runner = CaskInfoRunner(base: FakeFailingRunner(), casks: [:])
        let details = TapCaskDetails(client: makeClient(runner), env: [:])
        await #expect(throws: BrewClientError.self) { try await details.load(names) }
        #expect(runner.log.calls.count == details.maxFailures) // it gives up
        await #expect(throws: BrewClientError.self) { try await details.load(["app1"]) }
    }
}

struct FakeFailingRunner: CommandRunning {
    func run(_ executable: String, _ arguments: [String], environment: [String: String]) async throws -> ProcessResult {
        ProcessResult(exitCode: 1, stdout: Data(), stderr: Data())
    }
}
