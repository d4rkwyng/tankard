import AskpassSupport
import Foundation
import Testing
@testable import TankardAppModel
@testable import TankardCore

struct SudoBatchDecisionTests {
    @Test func batchingStartsOnlyForMultiCaskRunsWithTheHelper() {
        #expect(SudoBatch.shouldStart(action: "upgrade", caskSteps: 2, helper: true, foreign: false, askOnce: true))
        #expect(!SudoBatch.shouldStart(action: "upgrade", caskSteps: 1, helper: true, foreign: false, askOnce: true))
        #expect(!SudoBatch.shouldStart(action: "upgrade", caskSteps: 2, helper: false, foreign: false, askOnce: true))
        #expect(!SudoBatch.shouldStart(action: "upgrade", caskSteps: 2, helper: true, foreign: true, askOnce: true))
        #expect(!SudoBatch.shouldStart(action: "upgrade", caskSteps: 2, helper: true, foreign: false, askOnce: false))
        #expect(SudoBatch.shouldStart(action: "install", caskSteps: 2, helper: true, foreign: false, askOnce: false))
        #expect(SudoBatch.shouldStart(action: "reinstall", caskSteps: 3, helper: true, foreign: false, askOnce: false))
        #expect(SudoBatch.shouldStart(action: "uninstall", caskSteps: 2, helper: true, foreign: false, askOnce: false))
        #expect(!SudoBatch.shouldStart(action: "cleanup", caskSteps: 2, helper: true, foreign: false, askOnce: true))
    }

    @Test func aRetryNeverReusesTheCachedPassword() {
        #expect(SudoBatch.cacheDecision(sessionPresent: true, isRetry: false, cacheHit: true) == .reuse)
        #expect(SudoBatch.cacheDecision(sessionPresent: true, isRetry: true, cacheHit: true) == .prompt)
        #expect(SudoBatch.cacheDecision(sessionPresent: true, isRetry: false, cacheHit: false) == .prompt)
        #expect(SudoBatch.cacheDecision(sessionPresent: false, isRetry: false, cacheHit: true) == .prompt)
    }

    @Test func environmentCarriesOnlyTheSessionID() {
        let id = String(repeating: "ab", count: 16)
        let env = SudoBatch.environment(sessionID: id)
        #expect(env == [SudoBatch.sessionKey: id])
        #expect(SudoBatch.environment(sessionID: "not-a-session") == [:])
        let password = AdminPassword.environment(helper: "/h/tankard-askpass",
                                                 arguments: ["upgrade", "--cask", "windows-app"],
                                                 display: "brew upgrade --cask windows-app",
                                                 batchSession: id)
        #expect(password[SudoBatch.sessionKey] == id)
        #expect(password.values.contains { $0.contains("secret") } == false)
        #expect(password[Askpass.askpassKey] == "/h/tankard-askpass")
    }

    @Test func inMemorySessionRemembersThenWipes() {
        let session = SudoBatch.Session.inMemory()
        #expect(!session.hasSecret)
        session.remember("correct-horse")
        #expect(session.hasSecret)
        #expect(session.recall() == Array("correct-horse".utf8))
        session.forgetSecret()
        #expect(!session.hasSecret)
        #expect(session.recall() == nil)
        session.remember("again")
        session.invalidate()
        #expect(!session.isLive)
        #expect(!session.hasSecret)
        #expect(session.recall() == nil)
        session.remember("after-end")
        #expect(!session.hasSecret)
    }

    @Test func socketRoundTripNeverWritesThePasswordToDisk() throws {
        let dir = "/tmp/sb-\(UUID().uuidString.prefix(8))"
        let session = try #require(SudoBatch.Session.start(directory: dir))
        defer {
            session.invalidate()
            try? FileManager.default.removeItem(atPath: dir)
        }
        #expect(SudoBatch.Client.fetch(sessionID: session.id, directory: dir) == nil)
        #expect(SudoBatch.Client.store(sessionID: session.id, directory: dir, password: Array("pw-one".utf8)))
        #expect(SudoBatch.Client.fetch(sessionID: session.id, directory: dir) == Array("pw-one".utf8))
        let names = try FileManager.default.contentsOfDirectory(atPath: dir)
        for name in names {
            let url = URL(fileURLWithPath: dir).appendingPathComponent(name)
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue else { continue }
            guard let data = try? Data(contentsOf: url) else { continue }
            #expect(!String(decoding: data, as: UTF8.self).contains("pw-one"), "password must not land in \(name)")
        }
        SudoBatch.Client.forget(sessionID: session.id, directory: dir)
        #expect(SudoBatch.Client.fetch(sessionID: session.id, directory: dir) == nil)
        session.invalidate()
        #expect(SudoBatch.Client.fetch(sessionID: session.id, directory: dir) == nil)
        #expect(!FileManager.default.fileExists(atPath: session.socketPath))
    }
}

@MainActor
struct SudoBatchSessionTests {
    func cask(_ name: String, pkg: Bool = true) -> Package {
        var p = Package.command(name)
        p.id = "cask:\(name)"
        p.kind = .cask
        p.tap = "homebrew/cask"
        p.installedVersion = "1"
        p.installedVersions = ["1"]
        p.currentVersion = "2"
        p.upgradeAvailable = true
        p.installsPkg = pkg
        return p
    }

    func formula(_ name: String) -> Package {
        var p = Package.command(name)
        p.id = "formula:\(name)"
        p.installedVersion = "1.0"
        p.currentVersion = "1.1"
        p.upgradeAvailable = true
        return p
    }

    final class PromptLog: @unchecked Sendable {
        private let lock = NSLock()
        private var _prompts = 0
        private var _reuses = 0
        func prompt() { lock.lock(); _prompts += 1; lock.unlock() }
        func reuse() { lock.lock(); _reuses += 1; lock.unlock() }
        var prompts: Int { lock.lock(); defer { lock.unlock() }; return _prompts }
        var reuses: Int { lock.lock(); defer { lock.unlock() }; return _reuses }
    }

    /// A brew stand-in: a cask step asks the batch session the way the
    /// helper would. The first miss is a prompt; a hit is a reuse.
    func session(packages: [Package], batch: SudoBatch.Session, log: PromptLog,
                 action: SessionAction = .upgrade,
                 brew: @escaping @Sendable ([String], SudoBatch.Session, PromptLog) async throws -> Int32,
                 reset: (@Sendable () async -> Bool)? = nil) -> UpgradeSession {
        let runner = FakeStreamRunner(log: CallLog()) { args, _ in
            try await brew(args, batch, log)
        }
        return UpgradeSession(packages: packages, intelbrewMode: false, action: action,
                              queue: CommandQueue(runner: runner),
                              makeCommand: { p in
                                  QueuedCommand(executable: "/x/brew",
                                                arguments: BrewCommands.arguments(action, for: p),
                                                environment: SudoBatch.environment(sessionID: batch.id),
                                                display: "brew \(action.rawValue) \(p.name)")
                              },
                              logURL: nil, sudoReset: reset, sudoBatch: batch, onFinish: { _ in })
    }

    nonisolated func ask(_ batch: SudoBatch.Session, _ log: PromptLog, password: String = "ok") {
        if batch.recall() != nil {
            log.reuse()
        } else {
            log.prompt()
            batch.remember(password)
        }
    }

    @Test func severalSudoCasksShareOnePrompt() async {
        let batch = SudoBatch.Session.inMemory()
        let log = PromptLog()
        let s = session(packages: [formula("xz"), cask("a"), cask("plain", pkg: false), cask("b")],
                        batch: batch, log: log, brew: { args, batch, log in
            if args.contains("--cask") { self.ask(batch, log) }
            return 0
        })
        #expect(await waitUntil { s.isFinished })
        #expect(log.prompts == 1, "one dialog for the run")
        #expect(log.reuses == 2, "plain and b reuse; xz never asks")
        #expect(!batch.isLive)
        #expect(!batch.hasSecret)
        #expect(s.items.allSatisfy { $0.state == .done })
    }

    @Test func installAndUninstallReuseTheSameWay() async {
        for action in [SessionAction.install, .reinstall, .uninstall] {
            let batch = SudoBatch.Session.inMemory()
            let log = PromptLog()
            let s = session(packages: [cask("a"), cask("b")], batch: batch, log: log, action: action,
                            brew: { _, batch, log in
                self.ask(batch, log)
                return 0
            })
            #expect(await waitUntil { s.isFinished })
            #expect(log.prompts == 1, "\(action)")
            #expect(log.reuses == 1, "\(action)")
            #expect(!batch.hasSecret)
        }
    }

    @Test func cancelDoesNotCacheAndTheNextCaskAsksAgain() async {
        let batch = SudoBatch.Session.inMemory()
        let log = PromptLog()
        let s = session(packages: [cask("a"), cask("b")], batch: batch, log: log, brew: { args, batch, log in
            log.prompt()
            if args.contains("a") { return 1 }
            batch.remember("ok")
            return 0
        })
        #expect(await waitUntil { s.isFinished })
        #expect(log.prompts == 2)
        #expect(s.items[0].state == .failed(1))
        #expect(s.items[1].state == .done)
        #expect(!batch.hasSecret)
    }

    @Test func wrongPasswordClearsTheCacheSoTheNextCaskAsksAgain() async {
        let batch = SudoBatch.Session.inMemory()
        let log = PromptLog()
        let runner = FakeStreamRunner(log: CallLog()) { args, out in
            if args.contains(where: { $0.contains("/a") || $0 == "a" }) {
                log.prompt()
                batch.remember("wrong")
                out(Data("sudo: a password is required\nsudo: 3 incorrect password attempts\n".utf8))
                return 1
            }
            if batch.recall() != nil { log.reuse() } else { log.prompt(); batch.remember("ok") }
            return 0
        }
        let session = UpgradeSession(packages: [cask("a"), cask("b")], intelbrewMode: false, action: .upgrade,
                                     queue: CommandQueue(runner: runner),
                                     makeCommand: { p in QueuedCommand(executable: "/x/brew", arguments: BrewCommands.arguments(.upgrade, for: p),
                                                                       environment: [:], display: p.name) },
                                     logURL: nil, sudoBatch: batch, onFinish: { _ in })
        #expect(await waitUntil { session.isFinished })
        #expect(session.sudoOutcome == .wrongPassword)
        #expect(log.prompts == 2, "b asks again after a rejected password")
        #expect(log.reuses == 0)
        #expect(!batch.hasSecret)
    }

    @Test func stopNowInvalidatesTheSession() async {
        let batch = SudoBatch.Session.inMemory()
        let log = PromptLog()
        let gate = Latch()
        let s = session(packages: [cask("a"), cask("b")], batch: batch, log: log, brew: { args, batch, log in
            self.ask(batch, log)
            if args.contains(where: { $0.contains("/a") || $0 == "a" }) {
                await gate.wait()
            }
            return 0
        })
        #expect(await waitUntil { s.items[0].state == .running })
        #expect(batch.hasSecret)
        s.stopNow()
        #expect(!batch.isLive)
        #expect(!batch.hasSecret)
        gate.release()
        #expect(await waitUntil { s.isFinished })
        #expect(!batch.hasSecret)
        #expect(s.items[1].state != .done)
    }

    @Test func completionRunsSudoResetAndWipesTheCache() async {
        let batch = SudoBatch.Session.inMemory()
        let log = PromptLog()
        let resets = PromptLog()
        let s = session(packages: [cask("a"), cask("b")], batch: batch, log: log, brew: { _, batch, log in
            self.ask(batch, log)
            return 0
        }, reset: { resets.prompt(); return true })
        #expect(await waitUntil { s.isFinished })
        #expect(resets.prompts == 1)
        #expect(!batch.isLive)
        #expect(!batch.hasSecret)
        #expect(s.log.lines.contains("tankard: sudo -k: the password's sudo access ended with the run."))
    }
}
