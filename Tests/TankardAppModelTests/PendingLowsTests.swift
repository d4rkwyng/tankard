import Foundation
import Testing
import TankardCore
@testable import TankardAppModel

/// The Low rows finished for 0.9.20: the moment between Uninstall and brew's
/// answer, how that answer is read, and a leftover Brewfile temp.
@MainActor
struct PendingLowsTests {
    let preview = UninstallDryRunPreviewTests()

    // MARK: while brew is asked what an uninstall removes

    /// A brew whose dry run waits for `open()`.
    final class Gate: CommandRunning, @unchecked Sendable {
        let inner: CommandRunning
        private let lock = NSLock()
        private var isOpen = false
        init(_ inner: CommandRunning) { self.inner = inner }
        func open() { lock.withLock { isOpen = true } }
        func run(_ executable: String, _ arguments: [String], environment: [String: String]) async throws -> ProcessResult {
            if arguments.first == "uninstall", arguments.contains("--dry-run") {
                while !lock.withLock({ isOpen }) { try await Task.sleep(for: .milliseconds(5)) }
            }
            return try await inner.run(executable, arguments, environment: environment)
        }
    }

    func rig(_ answers: [UninstallDryRunStub.Answer] = [.ok(extras: [])]) async throws -> (AppStore, CallLog, UninstallDryRunStub, Gate, [Package]) {
        var deps = Demo.dependencies(.intelbrew, pace: 0)
        let log = CallLog()
        deps.streamRunner = FakeStreamRunner(log: log) { _, _ in 0 }
        var client = try deps.makeClient()
        let stub = UninstallDryRunStub(inner: client.runner, answers: answers)
        let gate = Gate(stub)
        client.runner = gate
        let fixed = client
        deps.makeClient = { fixed }
        let store = AppStore(deps: deps, settings: testSettings())
        await store.start()
        let formulae = store.packages.filter { $0.kind == .formula && !$0.pinned && Set($0.installedVersions).count <= 1 }
        try #require(formulae.count >= 2)
        return (store, log, stub, gate, formulae)
    }

    @Test func theWindowSaysItIsChecking() async throws {
        let (store, _, _, gate, f) = try await rig()
        #expect(store.uninstallLookNote == nil)
        await store.startSession(.uninstall, packages: [f[0]])
        #expect(store.uninstallLookNote?.contains(f[0].name) == true)
        gate.open()
        #expect(await waitUntil { store.upgrade?.isFinished == true })
        #expect(store.uninstallLookNote == nil)
    }

    @Test func aSecondUninstallDoesNotDropTheFirst() async throws {
        let (store, log, _, gate, f) = try await rig()
        await store.startSession(.uninstall, packages: [f[0]])
        await store.startSession(.uninstall, packages: [f[1]])
        #expect(store.busyNotice?.contains(f[1].name) == true, "\(store.busyNotice ?? "no notice")")
        gate.open()
        #expect(await waitUntil { store.upgrade?.isFinished == true })
        #expect(store.upgrade?.items.map(\.package.id) == [f[0].id])
        #expect(log.count("uninstall") == 1)
    }

    @Test func aQuestionBrewNeverAnswersDoesNotBlockTheNext() async throws {
        let (store, _, _, gate, f) = try await rig()
        await store.startSession(.uninstall, packages: [f[0]])
        store.uninstallLookPatience = 0
        await store.startSession(.uninstall, packages: [f[1]])
        #expect(store.uninstallLookNote?.contains(f[1].name) == true)
        gate.open()
        #expect(await waitUntil { store.upgrade?.isFinished == true })
        #expect(store.upgrade?.items.map(\.package.id) == [f[1].id])
    }

    @Test func stopWhileCheckingUninstallsNothing() async throws {
        let (store, log, _, gate, f) = try await rig()
        await store.startSession(.uninstall, packages: [f[0]])
        store.cancelUninstallAutoremoveReview()
        #expect(store.uninstallLookNote == nil)
        gate.open()
        try await Task.sleep(for: .milliseconds(300))
        #expect(store.upgrade == nil)
        #expect(log.count("uninstall") == 0)
    }

    /// Nothing extra to confirm, and something took brew meanwhile.
    @Test func anUninstallThatCannotStartAfterTheCheckSaysSo() async throws {
        let (store, log, _, gate, f) = try await rig()
        await store.startSession(.uninstall, packages: [f[0]])
        store.putBackRunning = true
        gate.open()
        #expect(await waitUntil(timeout: .seconds(3)) { store.busyNotice != nil })
        #expect(store.upgrade == nil)
        #expect(log.count("uninstall") == 0)
        store.putBackRunning = false
    }

    @Test func aClickOnAListThatWasReplacedDoesNothing() async throws {
        let (store, log, _, p) = try await preview.rig([.ok(extras: ["extra-a"])])
        await store.startSession(.uninstall, packages: [p])
        #expect(await waitUntil { store.uninstallAutoremoveReview != nil })
        store.confirmUninstallAutoremoveReview(UUID())
        try await Task.sleep(for: .milliseconds(200))
        #expect(store.uninstallAutoremoveReview != nil)
        #expect(log.count("uninstall") == 0)
        store.confirmUninstallAutoremoveReview(store.uninstallAutoremoveReview?.id)
        #expect(await waitUntil { store.upgrade?.isFinished == true })
        #expect(log.count("uninstall") == 1)
    }

    // MARK: reading brew's answer

    @Test func aLineWithoutAVersionIsNotAnAnswer() {
        #expect(!AppStore.wouldUninstall(["Would uninstall xz"], name: "xz", cask: false))
        #expect(!AppStore.wouldUninstall(["Would uninstall xz "], name: "xz", cask: false))
        #expect(AppStore.wouldUninstall(["Would uninstall xz 5.8.3"], name: "xz", cask: false))
        #expect(AppStore.wouldUninstall(["Would uninstall me/tap/xz 5.8.3"], name: "xz", cask: false))
        #expect(AppStore.wouldUninstall(["Would uninstall Cask xz"], name: "xz", cask: true))
    }

    nonisolated static func answer(exit: Int32, out: String = "", err: String = "") async -> AppStore.UninstallDryRunAnswer {
        struct Fixed: CommandRunning {
            var result: ProcessResult
            func run(_ executable: String, _ arguments: [String], environment: [String: String]) async throws -> ProcessResult { result }
        }
        let r = Fixed(result: ProcessResult(exitCode: exit, stdout: Data(out.utf8), stderr: Data(err.utf8)))
        return await AppStore.uninstallDryRunAnswer(["uninstall", "--dry-run", "xz"], witness: {
            AppStore.wouldUninstall($0, name: "xz", cask: false)
        }, brew: "/usr/local/bin/brew", runner: r, env: [:])
    }

    @Test func onlyBrewsOwnWordsMeanTooOld() async {
        let old = "Error: invalid option: --dry-run\n"
        #expect(await Self.answer(exit: 1, err: "Usage: brew uninstall\n" + old) == .tooOld)
        #expect(await Self.answer(exit: 1, out: old) == .tooOld)
        let other = await Self.answer(exit: 1, err: "Error: invalid option: --dry-run-x\n")
        #expect(other == .unreadable("Error: invalid option: --dry-run-x"))
    }

    @Test func terminalCodesDoNotHideOrDirtyWhatBrewSaid() async {
        let list = "\u{1B}[2KWould uninstall xz 5.8.3\r\n\u{1B}[1G\u{1B}[34m==>\u{1B}[0m \u{1B}[1mWould autoremove 1 unneeded formula:\u{1B}[0m\r\nlua\r\n"
        #expect(await Self.answer(exit: 0, out: list) == .extras(["lua"]))
        let dirty = await Self.answer(exit: 1, err: "\u{1B}]0;title\u{07}Error: no\u{202E}pe\u{08}\u{1B}[K\r\n")
        #expect(dirty == .unreadable("Error: nope"))
    }

    // MARK: a Brewfile temp left by a quit

    static let hourOld = Date(timeIntervalSinceNow: -7200)

    func brewfileFolder() throws -> (dir: URL, target: String) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lows-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return (dir, dir.appendingPathComponent("Brewfile").path)
    }

    func put(_ name: String, in dir: URL, date: Date = hourOld) throws {
        let f = dir.appendingPathComponent(name)
        try Data("brew \"xz\"\n".utf8).write(to: f)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: f.path)
    }

    @Test func theNextExportRemovesAnOldTemp() async throws {
        let (dir, target) = try brewfileFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        try put(".Brewfile.tankard-tmp-0A1B2C3D", in: dir)
        let store = BrewfileStore()
        store.run = { args in
            if let i = args.firstIndex(where: { $0.hasPrefix("--file=") }), args.contains("dump") {
                try Data("brew \"xz\"\n".utf8).write(to: URL(fileURLWithPath: String(args[i].dropFirst("--file=".count))))
            } else if let i = args.firstIndex(of: "--file"), args.contains("dump") {
                try Data("brew \"xz\"\n".utf8).write(to: URL(fileURLWithPath: args[i + 1]))
            }
            return ProcessResult(exitCode: 0, stdout: Data(), stderr: Data())
        }
        store.export(to: target, force: false)
        #expect(await waitUntil { if case .exported = store.page { return true } else { return false } }, "\(store.page)")
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["Brewfile"])
    }

    /// Everything that isn't surely Tankard's own old temp stays.
    @Test func nothingElseIsRemoved() throws {
        let (dir, target) = try brewfileFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fm = FileManager.default
        let kept = ["Brewfile", "Brewfile.tankard-tmp-0A1B2C3D", ".Other.tankard-tmp-0A1B2C3D",
                    ".Brewfile.tankard-tmp-mine", ".Brewfile.tankard-tmp-0A1B2C3D.txt", ".Brewfile.tankard-tmp-"]
        for name in kept { try put(name, in: dir) }
        try put(".Brewfile.tankard-tmp-AAAAAAAA", in: dir, date: Date())
        try fm.createDirectory(at: dir.appendingPathComponent(".Brewfile.tankard-tmp-BBBBBBBB"), withIntermediateDirectories: false)
        try fm.createSymbolicLink(atPath: dir.path + "/.Brewfile.tankard-tmp-CCCCCCCC", withDestinationPath: target)
        try put(".Brewfile.tankard-tmp-DDDDDDDD", in: dir)
        try fm.linkItem(atPath: dir.path + "/.Brewfile.tankard-tmp-DDDDDDDD", toPath: dir.path + "/other-name")
        let before = try fm.contentsOfDirectory(atPath: dir.path).sorted()
        // Two hours on, only the fresh one, the folder and the link could tempt it.
        BrewfileExport.sweepTemps(beside: target)
        #expect(try fm.contentsOfDirectory(atPath: dir.path).sorted() == before)
        BrewfileExport.sweepTemps(beside: target, now: Date(timeIntervalSinceNow: 7200))
        #expect(try fm.contentsOfDirectory(atPath: dir.path).sorted() == before.filter { $0 != ".Brewfile.tankard-tmp-AAAAAAAA" })
    }

    @Test func aFolderItCannotReadOrChangeIsNoError() throws {
        let (dir, target) = try brewfileFolder()
        let fm = FileManager.default
        defer {
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
            try? fm.removeItem(at: dir)
        }
        try put(".Brewfile.tankard-tmp-0A1B2C3D", in: dir)
        for mode in [0o000, 0o555] {
            try fm.setAttributes([.posixPermissions: mode], ofItemAtPath: dir.path)
            BrewfileExport.sweepTemps(beside: target)
        }
        #expect(try fm.contentsOfDirectory(atPath: dir.path).count == 1)
        BrewfileExport.sweepTemps(beside: dir.path + "/missing/Brewfile")
    }
}
