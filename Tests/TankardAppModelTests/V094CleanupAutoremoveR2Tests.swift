import Foundation
import Testing
@testable import TankardCore
@testable import TankardAppModel

// 0.9.4 (QA hold A1, review round 2). Two ways the round-1 proof could pass
// while bin/brew reads a brew.env that turns autoremove back on:
//
// 1. The wrong prefix. bin/brew works out its own HOMEBREW_PREFIX
//    (bin/brew:79-81, `pwd -P` of the executable's folder, two levels up)
//    and can switch it to /usr/local (bin/brew:98-106). The prefix file it
//    then reads can move the user file somewhere the proof never looked.
// 2. The last check is not the last moment. The queue's precondition reads
//    brew.env, then the step's task starts brew; a lock retry starts brew
//    again after a wait with no new check at all.

/// The brew.env files "on disk", by path. `flip(path, to:)`: the next read
/// of `path` still sees the old text, every read after it the new one (a
/// file atomically replaced right after a check read it).
final class V094FlipDisk: @unchecked Sendable {
    private let lock = NSLock()
    private var files: [String: BrewEnvFileRead]
    private var pending: (path: String, value: BrewEnvFileRead)?
    private var _reads: [String] = []
    init(_ files: [String: BrewEnvFileRead] = [:]) { self.files = files }
    func read(_ path: String) -> BrewEnvFileRead {
        lock.withLock {
            _reads.append(path)
            let now = files[path] ?? .missing
            if let p = pending, p.path == path {
                files[path] = p.value
                pending = nil
            }
            return now
        }
    }
    func set(_ path: String, _ value: BrewEnvFileRead?) { lock.withLock { files[path] = value } }
    func flip(_ path: String, to value: BrewEnvFileRead) { lock.withLock { pending = (path, value) } }
    func readCount(_ path: String) -> Int { lock.withLock { _reads.filter { $0 == path }.count } }
}

@MainActor
struct V094CleanupAutoremoveR2Tests {
    typealias Scenario = V094AutoremoveScenario
    nonisolated static let key = "HOMEBREW_NO_AUTOREMOVE"
    nonisolated static let redirect = "HOMEBREW_XDG_CONFIG_HOME"
    nonisolated static let system = "/etc/homebrew/brew.env"
    nonisolated static let optFile = "/opt/homebrew/etc/homebrew/brew.env"
    nonisolated static let usrLocalFile = "/usr/local/etc/homebrew/brew.env"
    // The demo's Intel brew: prefix /usr/local, HOME /Users/demo.
    nonisolated static let intelUser = "/Users/demo/.homebrew/brew.env"
    nonisolated static let others = "HOMEBREW_NO_ANALYTICS=1\nHOMEBREW_CASK_OPTS=--require-sha\n"
    nonisolated static func text(_ lines: String...) -> BrewEnvFileRead { .text(lines.map { $0 + "\n" }.joined()) }
    nonisolated static let lockedLine = "Error: A `brew upgrade` process has already locked /usr/local/Cellar/xz.\n"

    let base = V094CleanupAutoremoveProofTests()

    // MARK: 1. every prefix bin/brew can end up with

    /// Sol's case: the system file moves the user file to /a, the Apple
    /// silicon prefix's file moves it on to /b, /usr/local's file is absent.
    /// When bin/brew takes its /usr/local fallback it never reads the
    /// /opt/homebrew file, so it reads /a's file, which turns autoremove on.
    /// Round 1 followed only the /opt/homebrew chain and checked /b.
    @Test func theUsrLocalFallbackSkipsTheNominalPrefixsRedirect() async throws {
        try await base.expectRefusedEverywhere(Scenario(
            name: "system to /a, /opt/homebrew to /b, off only in /a",
            files: [Self.system: Self.text("\(Self.redirect)=/a"), Self.optFile: Self.text("\(Self.redirect)=/b"),
                    "/a/homebrew/brew.env": Self.text("\(Self.key)=0"), "/b/homebrew/brew.env": .text(Self.others)],
            variant: .arm64, blames: "/a/homebrew/brew.env"))
    }

    /// The same chain with no system redirect: the /usr/local branch reads
    /// the default user file, which is off; the /opt/homebrew branch reads /b.
    @Test func theUsrLocalFallbackReadsTheDefaultUserFile() async throws {
        try await base.expectRefusedEverywhere(Scenario(
            name: "/opt/homebrew to /b, off only in ~/.homebrew",
            files: [Self.optFile: Self.text("\(Self.redirect)=/b"), "/b/homebrew/brew.env": .text(Self.others),
                    "/Users/you/.homebrew/brew.env": Self.text("\(Self.key)=0")],
            variant: .arm64, blames: "/Users/you/.homebrew/brew.env"))
    }

    /// Control: the same files with every branch's user file harmless runs.
    @Test func everyBranchHarmlessRuns() async throws {
        try await base.expectRuns(Scenario(
            name: "system to /a, /opt/homebrew to /b, both on",
            files: [Self.system: Self.text("\(Self.redirect)=/a"), Self.optFile: Self.text("\(Self.redirect)=/b"),
                    "/a/homebrew/brew.env": Self.text("\(Self.key)=1"), "/b/homebrew/brew.env": .text(Self.others)],
            variant: .arm64))
    }

    // MARK: 2. checked right before every launch

    /// The file is replaced right after the queue's precondition read it
    /// (the next read sees the new text). brew cleanup must not start.
    @Test func aReplaceRightAfterThePreconditionRefuses() async throws {
        var deps = Demo.dependencies(.intelbrew, pace: 0)
        let log = CallLog()
        let gate = Latch()
        deps.streamRunner = FakeStreamRunner(log: log) { args, _ in
            if args == ["blocker"] { await gate.wait() }
            return 0
        }
        let disk = V094FlipDisk()
        deps.readBrewEnvFile = { disk.read($0) }
        let store = AppStore(deps: deps, settings: testSettings())
        await store.start()
        store.queue.enqueue(QueuedCommand(executable: "/usr/bin/true", arguments: ["blocker"], environment: [:],
                                          display: "blocker")) { _ in }
        #expect(await waitUntil { log.count("blocker") == 1 })

        await store.startCleanup()
        let session = try #require(store.upgrade, "nothing is wrong yet: Clean Up is queued")
        let before = disk.readCount(Self.intelUser)
        disk.flip(Self.intelUser, to: Self.text("\(Self.key)=0"))
        gate.release()

        #expect(await waitUntil { session.isFinished })
        #expect(disk.readCount(Self.intelUser) > before + 1, "read again after the precondition")
        #expect(log.count("cleanup") == 0, "brew cleanup must not start under the replaced file")
        #expect(session.failedItems.count == 1)
        #expect(session.log.lines.contains { $0.contains("Clean Up is off.") && $0.contains(Self.intelUser) })
    }

    func lockRig(_ behaviour: @escaping @Sendable (Int, V094FlipDisk) -> Void) async -> (AppStore, CallLog, V094FlipDisk) {
        var deps = Demo.dependencies(.intelbrew, pace: 0)
        let log = CallLog()
        let disk = V094FlipDisk()
        deps.readBrewEnvFile = { disk.read($0) }
        deps.streamRunner = FakeStreamRunner(log: log) { args, out in
            guard args == ["cleanup"] else { return 0 }
            let run = log.count("cleanup")
            behaviour(run, disk)
            if run == 1 {
                out(Data(Self.lockedLine.utf8))
                return 1
            }
            return 0
        }
        // The lock is free at once: the step runs again after one interval.
        deps.lockWait = BrewLockWait(interval: .milliseconds(5), limit: .seconds(3600), maxAttempts: 5, holders: { _ in [] })
        let store = AppStore(deps: deps, settings: testSettings())
        await store.start()
        return (store, log, disk)
    }

    /// The first brew cleanup fails on brew's lock; while it ran (after
    /// every check so far) brew.env was edited. The retry must not start.
    @Test(.timeLimit(.minutes(1)))
    func aLockRetryAfterAnEditRefuses() async throws {
        let (store, log, _) = await lockRig { run, disk in
            if run == 1 { disk.set(Self.intelUser, Self.text("\(Self.key)=0")) }
        }
        await store.startCleanup()
        let session = try #require(store.upgrade)
        #expect(await waitUntil { session.isFinished })
        #expect(log.count("cleanup") == 1, "the retry must not start under the edited file")
        #expect(session.failedItems.count == 1)
        #expect(session.log.lines.contains { $0.contains("Clean Up is off.") && $0.contains(Self.intelUser) })
    }

    /// Control: with nothing edited, the retry runs (the path above is the
    /// lock retry, not some other failure).
    @Test(.timeLimit(.minutes(1)))
    func aLockRetryWithNoEditRuns() async throws {
        let (store, log, _) = await lockRig { _, _ in }
        await store.startCleanup()
        let session = try #require(store.upgrade)
        #expect(await waitUntil { session.isFinished })
        #expect(log.count("cleanup") == 2)
        #expect(session.failedItems.count == 0)
    }
}

// MARK: 1b. a brew whose bin folder is a link (bin/brew:79-81, `pwd -P`)

@MainActor
struct V094CleanupAutoremoveLinkedBinTests {
    typealias Scenario = V094AutoremoveScenario
    nonisolated static let key = "HOMEBREW_NO_AUTOREMOVE"
    nonisolated static let redirect = "HOMEBREW_XDG_CONFIG_HOME"
    nonisolated static func text(_ lines: String...) -> BrewEnvFileRead { .text(lines.map { $0 + "\n" }.joined()) }
    /// /opt/homebrew/bin is a link to /Volumes/Real/homebrew/bin: bin/brew's
    /// prefix is /Volumes/Real/homebrew, and it reads that prefix's file.
    nonisolated static let linked: @Sendable (String) -> String? = { $0 == "/opt/homebrew/bin" ? "/Volumes/Real/homebrew/bin" : $0 }
    nonisolated static let realFile = "/Volumes/Real/homebrew/etc/homebrew/brew.env"

    let base = V094CleanupAutoremoveProofTests()

    nonisolated static let refused: [Scenario] = [
        Scenario(name: "the real prefix's file is off", files: [realFile: text("\(key)=0")],
                 variant: .arm64, blames: realFile, resolve: linked),
        Scenario(name: "the real prefix's file moves the user file, off there",
                 files: [realFile: text("\(redirect)=/c"), "/c/homebrew/brew.env": text("\(key)=0")],
                 variant: .arm64, blames: "/c/homebrew/brew.env", resolve: linked),
        Scenario(name: "the brew folder cannot be resolved", variant: .arm64, resolve: { _ in nil }),
    ]

    @Test(arguments: refused)
    func aLinkedBinFolderIsFollowed(_ s: Scenario) async throws {
        try await base.expectRefusedEverywhere(s)
    }

    /// Control: the link followed, nothing off anywhere: Clean Up runs.
    @Test func aLinkedBinFolderWithNothingOffRuns() async throws {
        try await base.expectRuns(Scenario(name: "linked, harmless",
                                           files: [Self.realFile: .text("HOMEBREW_NO_ANALYTICS=1\n")],
                                           variant: .arm64, resolve: Self.linked))
    }

    /// The live resolver gives what bin/brew's `cd "${0%/*}/" && pwd -P`
    /// gives, for a bin folder that is a link (in a temporary folder).
    @Test func theLiveResolverMatchesPwdP() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("tankard-a1r2-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let realBin = root.appendingPathComponent("real/homebrew/bin")
        try fm.createDirectory(at: realBin, withIntermediateDirectories: true)
        let nominal = root.appendingPathComponent("opt/homebrew")
        try fm.createDirectory(at: nominal, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: nominal.appendingPathComponent("bin"), withDestinationURL: realBin)
        let given = nominal.appendingPathComponent("bin").path

        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = ["-c", "CDPATH='' cd -- \"$1/\" && pwd -P", "pwd-p", given]
        let pipe = Pipe()
        p.standardOutput = pipe
        try p.run()
        let out = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let pwdP = String(decoding: out, as: UTF8.self).trimmingCharacters(in: .newlines)
        #expect(p.terminationStatus == 0)
        #expect(!pwdP.isEmpty)
        #expect(CleanupAutoremoveProof.physicalDirectory(given) == pwdP)
        #expect(pwdP.hasSuffix("/real/homebrew/bin"))
        #expect(CleanupAutoremoveProof.physicalDirectory(root.appendingPathComponent("missing").path) == nil)
    }
}

/// The prefix arithmetic of bin/brew:79-87, on its own.
struct V094CleanupAutoremovePrefixTests {
    @Test func thePhysicalPrefixIsTwoLevelsAboveTheResolvedFolder() {
        let same: (String) -> String? = { $0 }
        #expect(CleanupAutoremoveProof.physicalPrefix(brewPath: "/opt/homebrew/bin/brew", resolveDirectory: same) == "/opt/homebrew")
        #expect(CleanupAutoremoveProof.physicalPrefix(brewPath: "/opt/homebrew/bin/brew",
                                                      resolveDirectory: { _ in "/Volumes/Real/hb/bin" }) == "/Volumes/Real/hb")
        // "${HOMEBREW_BREW_FILE%/*/*}" empty, or no match: "/".
        #expect(CleanupAutoremoveProof.physicalPrefix(brewPath: "/bin/brew", resolveDirectory: same) == "/")
        #expect(CleanupAutoremoveProof.physicalPrefix(brewPath: "/x/brew", resolveDirectory: { _ in "/" }) == "/")
        #expect(CleanupAutoremoveProof.prefixFile("/") == "/etc/homebrew/brew.env")
    }

    @Test func aPathTankardCannotWorkOutRefuses() {
        let env = ["HOMEBREW_NO_AUTOREMOVE": "1", "HOME": "/Users/you"]
        for path in ["opt/homebrew/bin/brew", "/opt/homebrew/../homebrew/bin/brew", "/opt/./homebrew/bin/brew"] {
            #expect(CleanupAutoremoveProof.doubt(environment: env, brewPath: path, nominalPrefix: "/opt/homebrew",
                                                 resolveDirectory: { $0 }, read: { _ in .missing }) != nil, "\(path)")
        }
        #expect(CleanupAutoremoveProof.doubt(environment: env, brewPath: "/opt/homebrew/bin/brew", nominalPrefix: "/opt/homebrew",
                                             resolveDirectory: { $0 }, read: { _ in .missing }) == nil, "control")
    }

    /// bin/brew:79 takes `pwd -P` in a command substitution, which strips
    /// trailing newlines, then bin/brew:81 drops the last two components.
    /// A physical folder whose last component is a newline therefore gives
    /// bash another prefix than the one Tankard would take from the same
    /// text. Not worked out: refuse.
    @Test func aPhysicalFolderEndingInANewlineRefuses() {
        let endsInNewline: (String) -> String? = { _ in "/Volumes/Brew/slot/\n" }
        #expect(CleanupAutoremoveProof.physicalPrefix(brewPath: "/opt/homebrew/bin/brew", resolveDirectory: endsInNewline) == nil)
        let env = ["HOMEBREW_NO_AUTOREMOVE": "1", "HOME": "/Users/you"]
        #expect(CleanupAutoremoveProof.doubt(environment: env, brewPath: "/opt/homebrew/bin/brew", nominalPrefix: "/opt/homebrew",
                                             resolveDirectory: endsInNewline, read: { _ in .missing }) != nil)
        // Controls: a newline inside the path, not at its end, and an
        // ordinary folder, are still worked out.
        #expect(CleanupAutoremoveProof.physicalPrefix(brewPath: "/opt/homebrew/bin/brew",
                                                      resolveDirectory: { _ in "/Volumes/a\nb/hb/bin" }) == "/Volumes/a\nb/hb")
        #expect(CleanupAutoremoveProof.physicalPrefix(brewPath: "/opt/homebrew/bin/brew", resolveDirectory: { $0 }) == "/opt/homebrew")
    }

    /// Every branch's files are read: the physical prefix's, the nominal
    /// one's, /usr/local's, and each branch's user file.
    @Test func everyBranchIsRead() {
        let reads = CallLog()
        let env = ["HOMEBREW_NO_AUTOREMOVE": "1", "HOME": "/Users/you"]
        let files: [String: BrewEnvFileRead] = [
            "/etc/homebrew/brew.env": .text("HOMEBREW_XDG_CONFIG_HOME=/a\n"),
            "/opt/homebrew/etc/homebrew/brew.env": .text("HOMEBREW_XDG_CONFIG_HOME=/b\n"),
            "/real/etc/homebrew/brew.env": .text("HOMEBREW_XDG_CONFIG_HOME=/c\n"),
        ]
        let d = CleanupAutoremoveProof.doubt(environment: env, brewPath: "/opt/homebrew/bin/brew", nominalPrefix: "/opt/homebrew",
                                             resolveDirectory: { _ in "/real/bin" },
                                             read: { reads.add([$0]); return files[$0] ?? .missing })
        #expect(d == nil)
        let read = Set(reads.calls.map { $0[0] })
        #expect(read == ["/etc/homebrew/brew.env", "/real/etc/homebrew/brew.env", "/opt/homebrew/etc/homebrew/brew.env",
                         "/usr/local/etc/homebrew/brew.env", "/a/homebrew/brew.env", "/b/homebrew/brew.env",
                         "/c/homebrew/brew.env"])
    }
}
