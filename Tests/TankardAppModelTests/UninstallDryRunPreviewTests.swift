import Foundation
import Testing
import TankardCore
@testable import TankardAppModel

/// `brew uninstall --dry-run` stand-in: answers that one command from a queue
/// (the last answer repeats), everything else goes to the demo's runner.
final class UninstallDryRunStub: CommandRunning, @unchecked Sendable {
    enum Answer {
        /// What brew prints: a "Would uninstall" line per name, then the autoremove list.
        case ok(extras: [String])
        /// An exit code that is not 0.
        case failed
        /// Exit 0 and nothing printed.
        case blank
        /// An autoremove list with no "Would uninstall" line for the names.
        case noUninstallLines(extras: [String])
        /// Exit 0 and exactly this on stdout.
        case raw(String)
        /// brew before 7.0.13: `uninstall` has no --dry-run.
        case tooOld
        /// Exit 1 and exactly this on stderr (a lock, the network, an unknown formula ...).
        case failedWith(String)
    }

    let inner: CommandRunning
    private let lock = NSLock()
    private var answers: [Answer]
    private var seen: [[String]] = []
    init(inner: CommandRunning, answers: [Answer]) {
        self.inner = inner
        self.answers = answers
    }
    func replaceAnswers(_ new: [Answer]) { lock.withLock { answers = new } }
    var dryRuns: [[String]] { lock.withLock { seen } }
    private var envs: [[String: String]] = []
    /// The environment each dry run was started with.
    var dryRunEnvironments: [[String: String]] { lock.withLock { envs } }

    func run(_ executable: String, _ arguments: [String], environment: [String: String]) async throws -> ProcessResult {
        guard arguments.first == "uninstall", arguments.contains("--dry-run") else {
            return try await inner.run(executable, arguments, environment: environment)
        }
        let answer = lock.withLock { () -> Answer in
            seen.append(arguments)
            envs.append(environment)
            return answers.count > 1 ? answers.removeFirst() : answers[0]
        }
        let names = arguments.dropFirst().filter { !$0.hasPrefix("-") }.map { ($0 as NSString).lastPathComponent }
        func list(_ extras: [String]) -> String {
            extras.isEmpty ? "" : "==> Would autoremove \(extras.count) unneeded formulae:\n" + extras.joined(separator: "\n") + "\n"
        }
        switch answer {
        case .ok(let extras):
            let lines = names.map { "Would uninstall \($0) 1.0\n" }.joined()
            return ProcessResult(exitCode: 0, stdout: Data((lines + list(extras)).utf8), stderr: Data())
        case .failed:
            return ProcessResult(exitCode: 1, stdout: Data(), stderr: Data("Error: nope\n".utf8))
        case .blank:
            return ProcessResult(exitCode: 0, stdout: Data(), stderr: Data())
        case .noUninstallLines(let extras):
            return ProcessResult(exitCode: 0, stdout: Data(list(extras).utf8), stderr: Data())
        case .raw(let text):
            return ProcessResult(exitCode: 0, stdout: Data(text.utf8), stderr: Data())
        case .failedWith(let text):
            return ProcessResult(exitCode: 1, stdout: Data(), stderr: Data(text.utf8))
        case .tooOld:
            return ProcessResult(exitCode: 1, stdout: Data(), stderr: Data("Usage: brew uninstall [options]\nError: invalid option: --dry-run\n".utf8))
        }
    }
}

// 2026-12-14: with brew.env turning autoremove on, the
// sheet's Uninstall does not just refuse. It asks brew what the uninstall would
// also remove (`brew uninstall --dry-run`, which lists the autoremove set after
// the named packages are gone) and shows that list: "Uninstall and remove
// these" or Cancel. A list it cannot trust is the refusal.
@MainActor
struct UninstallDryRunPreviewTests {
    func rig(_ answers: [UninstallDryRunStub.Answer], pick: @escaping (Package) -> Bool = { $0.kind == .formula && !$0.pinned && Set($0.installedVersions).count <= 1 },
             lockedFirstUninstall: Bool = false, brewEnv: String? = "HOMEBREW_NO_AUTOREMOVE=0\n") async throws -> (AppStore, CallLog, UninstallDryRunStub, Package) {
        var deps = Demo.dependencies(.intelbrew, pace: 0)
        let log = CallLog()
        if lockedFirstUninstall {
            // brew's lock held at the first start: a step with a lock wait would run again.
            deps.lockWait = BrewLockWait(interval: .milliseconds(10), limit: .seconds(60), maxAttempts: 5, holders: { _ in [] })
        }
        deps.streamRunner = FakeStreamRunner(log: log) { args, out in
            if lockedFirstUninstall, args.first == "uninstall", log.count("uninstall") == 1 {
                out(Data("Error: A `brew uninstall` process has already locked /opt/homebrew/var/homebrew/locks/foo.\n".utf8))
                return 1
            }
            return 0
        }
        let disk = V094BrewEnvDisk(brewEnv.map { ["/Users/demo/.homebrew/brew.env": .text($0)] } ?? [:])
        deps.readBrewEnvFile = { disk.read($0) }
        var client = try deps.makeClient()
        let stub = UninstallDryRunStub(inner: client.runner, answers: answers)
        client.runner = stub
        let fixed = client
        deps.makeClient = { fixed }
        let store = AppStore(deps: deps, settings: testSettings())
        await store.start()
        let p = try #require(store.packages.first(where: pick))
        return (store, log, stub, p)
    }

    @Test func theConfirmationListsWhatBrewWouldAlsoRemove() async throws {
        let (store, log, stub, p) = try await rig([.ok(extras: ["extra-a", "extra-b"])])
        await store.startSession(.uninstall, packages: [p])
        #expect(store.upgrade == nil)
        #expect(await waitUntil { store.uninstallAutoremoveReview != nil || store.busyNotice != nil })
        let review = try #require(store.uninstallAutoremoveReview, "no confirmation: \(store.busyNotice ?? "no notice")")
        #expect(review.extras == ["extra-a", "extra-b"])
        #expect(review.subject.contains(p.name))
        #expect(store.upgrade == nil)
        #expect(log.count("uninstall") == 0)
        #expect(stub.dryRuns.count == 1)
        #expect(stub.dryRuns[0].contains("--dry-run") && stub.dryRuns[0].contains(p.qualifiedName))
    }

    @Test func cancelUninstallsNothing() async throws {
        let (store, log, _, p) = try await rig([.ok(extras: ["extra-a"])])
        await store.startSession(.uninstall, packages: [p])
        #expect(await waitUntil { store.uninstallAutoremoveReview != nil })
        store.cancelUninstallAutoremoveReview()
        try await Task.sleep(for: .milliseconds(300))
        #expect(store.uninstallAutoremoveReview == nil)
        #expect(store.upgrade == nil)
        #expect(log.count("uninstall") == 0)
    }

    @Test func confirmRunsTheUninstall() async throws {
        let (store, log, stub, p) = try await rig([.ok(extras: ["extra-a"])])
        await store.startSession(.uninstall, packages: [p])
        #expect(await waitUntil { store.uninstallAutoremoveReview != nil })
        store.confirmUninstallAutoremoveReview()
        #expect(await waitUntil { store.upgrade?.isFinished == true })
        #expect(log.count("uninstall") == 1)
        #expect(store.uninstallAutoremoveReview == nil)
        #expect(stub.dryRuns.count == 2, "the list is asked for again right before the uninstall: \(stub.dryRuns.count)")
    }

    /// A confirmed list is for one start of brew: if brew's lock is held, the step
    /// ends as failed; it does not wait and start again (with whatever the cellar
    /// holds by then) on a list nobody looked at.
    @Test func aConfirmedUninstallIsNotStartedAgainAfterALockWait() async throws {
        let (store, log, _, p) = try await rig([.ok(extras: ["extra-a"])], lockedFirstUninstall: true)
        await store.startSession(.uninstall, packages: [p])
        #expect(await waitUntil { store.uninstallAutoremoveReview != nil })
        store.confirmUninstallAutoremoveReview()
        #expect(await waitUntil { store.upgrade?.isFinished == true })
        #expect(log.count("uninstall") == 1, "the confirmed uninstall was started again after waiting for the lock: \(log.count("uninstall")) starts")
    }

    @Test func aListThatChangedAfterTheConfirmationStopsTheUninstall() async throws {
        let (store, log, _, p) = try await rig([.ok(extras: ["extra-a"]), .ok(extras: ["extra-a", "surprise"])])
        await store.startSession(.uninstall, packages: [p])
        #expect(await waitUntil { store.uninstallAutoremoveReview != nil })
        store.confirmUninstallAutoremoveReview()
        #expect(await waitUntil { store.upgrade?.isFinished == true })
        #expect(log.count("uninstall") == 0, "brew would have removed surprise too")
    }

    @Test func aListBrewCannotGiveIsTheRefusal() async throws {
        for answer in [UninstallDryRunStub.Answer.failed, .blank, .noUninstallLines(extras: ["x"])] {
            let (store, log, _, p) = try await rig([answer])
            await store.startSession(.uninstall, packages: [p])
            #expect(await waitUntil { store.uninstallAutoremoveReview != nil || store.busyNotice != nil })
            #expect(store.uninstallAutoremoveReview == nil)
            #expect(store.busyNotice?.contains("Uninstall did not start") == true, "\(answer): \(store.busyNotice ?? "no notice")")
            if case .failed = answer {
                #expect(store.busyNotice?.contains("Error: nope") == true, "the refusal shows brew's own error: \(store.busyNotice ?? "no notice")")
            } else {
                #expect(store.busyNotice?.contains("brew uninstall --dry-run") == true, "the refusal says how to see what would go: \(store.busyNotice ?? "no notice")")
            }
            #expect(store.upgrade == nil)
            #expect(log.count("uninstall") == 0)
        }
    }

    @Test func nothingExtraNeedsNoConfirmation() async throws {
        let (store, log, _, p) = try await rig([.ok(extras: [])])
        await store.startSession(.uninstall, packages: [p])
        #expect(await waitUntil { store.upgrade?.isFinished == true })
        #expect(store.uninstallAutoremoveReview == nil)
        #expect(log.count("uninstall") == 1)
    }
}
