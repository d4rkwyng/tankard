import AskpassSupport
import Darwin
import Foundation
import os
import Testing
import TankardCore
@testable import TankardAppModel

// 0.9.5: the session password cache (AskpassAgent). The real agent server
// runs in this test process with an injected peer check (there is no sudo
// and no Tankard above a test); the "helper" is AskpassCachePlan driven by
// the test. No dialog, no real sudo, no real Homebrew, no real password.

private let fakePassword = "correct-horse-\(UUID().uuidString)"
private let helperPath = "/Applications/Tankard.app/Contents/Helpers/TankardPassword.app/Contents/MacOS/tankard-askpass"
private let tankardPath = "/Applications/Tankard.app/Contents/MacOS/Tankard"

/// The real AskpassAgentServer on a thread of its own. Its stop descriptor is
/// the read end of a pipe whose write end is the session's lifeline, the
/// same as the real agent's stdin.
final class InProcessAgent: @unchecked Sendable {
    let server: AskpassAgentServer
    let lifeline: Int32
    private let done = DispatchSemaphore(value: 0)

    init?(socketPath: String, nonce: String, authorize: @escaping @Sendable (AskpassAgentServer.Peer) -> Bool = { _ in true }) {
        guard let server = AskpassAgentServer(socketPath: socketPath, nonce: nonce, authorize: authorize) else { return nil }
        var fds: [Int32] = [-1, -1]
        guard pipe(&fds) == 0 else { return nil }
        self.server = server
        self.lifeline = fds[1]
        let stopFD = fds[0]
        let done = self.done
        Thread {
            server.serve(stopFDs: [stopFD])
            close(stopFD)
            done.signal()
        }.start()
    }

    convenience init?(session: AskpassSession, authorize: @escaping @Sendable (AskpassAgentServer.Peer) -> Bool = { _ in true }) {
        guard let nonce = session.environment[AskpassAgent.nonceKey] else { return nil }
        self.init(socketPath: session.socketPath, nonce: nonce, authorize: authorize)
    }

    /// Waits for the serve loop to end (after the lifeline closed).
    func waitStopped(timeout: TimeInterval = 5) -> Bool {
        done.wait(timeout: .now() + timeout) == .success
    }

    func closeLifeline() { close(lifeline) }
}

/// A session setup whose launcher starts an in-process agent and remembers it.
final class FakeAgentSetup: @unchecked Sendable {
    private let lock = NSLock()
    private var _agents: [InProcessAgent] = []
    private var _allocations = 0
    private var _launches: [String] = []
    var agents: [InProcessAgent] { lock.withLock { _agents } }
    var allocations: Int { lock.withLock { _allocations } }
    var launches: [String] { lock.withLock { _launches } }

    var setup: AskpassCacheSetup {
        AskpassCacheSetup(allocate: { [self] in
            lock.withLock { _allocations += 1 }
            return AskpassSession.allocate()
        }, launcher: { [self] helper, session in
            guard let agent = InProcessAgent(session: session) else { return nil }
            lock.withLock {
                _agents.append(agent)
                _launches.append(helper)
            }
            return (pid: 0, lifeline: agent.lifeline)
        })
    }
}

private func secretString(_ s: SecretBytes) -> String {
    s.withBytes { String(decoding: $0, as: UTF8.self) }
}

@discardableResult
private func put(_ password: String, _ client: AskpassAgentClient?) -> Bool {
    let bytes = Array(password.utf8)
    return bytes.withUnsafeBytes { AskpassCachePlan.remember($0, reuse: true, client: client) }
}

/// A raw request on the agent's socket (what other code of the user's could send).
private func rawRequest(_ path: String, _ text: String) -> String? {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { return nil }
    defer { close(fd) }
    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(path.utf8)
    withUnsafeMutableBytes(of: &addr.sun_path) { raw in
        raw.copyBytes(from: bytes)
        raw[bytes.count] = 0
    }
    let rc = withUnsafePointer(to: &addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
    }
    guard rc == 0 else { return nil }
    var tv = timeval(tv_sec: 3, tv_usec: 0)
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    let out = Array(text.utf8)
    _ = out.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
    var buf = [UInt8](repeating: 0, count: 4096)
    var got: [UInt8] = []
    while true {
        let n = buf.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
        if n <= 0 { break }
        got += buf[0..<n]
    }
    return String(decoding: got, as: UTF8.self)
}

/// Every regular file under `dir` (the socket is not one).
private func filesContain(_ dir: String, _ needle: String) -> Bool {
    guard let e = FileManager.default.enumerator(atPath: dir) else { return false }
    let n = Data(needle.utf8)
    for case let name as String in e {
        let path = dir + "/" + name
        var st = stat()
        guard lstat(path, &st) == 0, st.st_mode & S_IFMT == S_IFREG else { continue }
        if let d = FileManager.default.contents(atPath: path), d.range(of: n) != nil { return true }
    }
    return false
}

private func exists(_ path: String) -> Bool {
    var st = stat()
    return lstat(path, &st) == 0
}

private func cask(_ name: String) -> Package {
    var p = Package.command(name)
    p.kind = .cask
    p.installsPkg = true
    return p
}

/// The command a cask step gets from AdminPassword.environment.
private func caskCommand(_ p: Package) -> QueuedCommand {
    let args = ["upgrade", "--cask", p.name]
    let display = "brew upgrade --cask \(p.name)"
    return QueuedCommand(executable: "/opt/homebrew/bin/brew", arguments: args,
                         environment: AdminPassword.environment(helper: helperPath, arguments: args, display: display),
                         display: display)
}

/// A brew run whose steps act as the helper would, with the environment
/// brew was started with: the first asks (the "dialog" answers with the
/// fake password) and caches it; the rest get it from the agent.
struct HelperLikeRunner: StreamingCommandRunning {
    let seen: OSAllocatedUnfairLock<[(env: [String: String], got: [String])]>
    var hold: Latch?

    func stream(_ executable: String, _ arguments: [String], environment: [String: String],
                output: @escaping @Sendable (Data) -> Void) async throws -> Int32 {
        let client = AskpassAgentClient(environment: environment)
        var got: [String] = []
        // Two sudos in one brew command (launchctl, then the installer).
        for _ in 0..<2 {
            switch AskpassCachePlan.begin(isRetry: false, client: client) {
            case .send(let secret): got.append(secretString(secret))
            case .prompt(let reuse):
                // The dialog's OK.
                if reuse { put(fakePassword, client) }
                got.append("dialog")
            }
        }
        let result = got
        seen.withLock { $0.append((environment, result)) }
        if let hold { await hold.wait() }
        output(Data("==> Upgrading \(arguments.last ?? "")\n".utf8))
        return 0
    }
}

struct V095AskpassCacheTests {
    // 1.
    @Test func aSecondGetInTheSessionReturnsTheCachedPasswordWithoutADialog() throws {
        let session = try #require(AskpassSession.allocate())
        defer { session.stop() }
        let agent = try #require(InProcessAgent(session: session))
        let client = AskpassAgentClient(environment: session.environment)
        #expect(client != nil)
        guard case .prompt(let reuse) = AskpassCachePlan.begin(isRetry: false, client: client) else {
            Issue.record("the first sudo must ask")
            return
        }
        #expect(reuse)
        #expect(put(fakePassword, client))
        #expect(agent.server.holdsPassword)
        guard case .send(let secret) = AskpassCachePlan.begin(isRetry: false, client: client) else {
            Issue.record("the second sudo must not show a dialog")
            return
        }
        #expect(secretString(secret) == fakePassword)
        secret.wipe()
        #expect(secret.isWiped && secret.withBytes { $0.count } == 0)
    }

    // 2. and 5.
    @Test func twoTicketedBrewsShareTheCacheAndAnUnticketedOneIsDenied() throws {
        let session = try #require(AskpassSession.allocate())
        defer { session.stop() }
        let tankardPID: pid_t = 500
        let ruby = "/opt/homebrew/Library/Homebrew/vendor/portable-ruby/current/bin/ruby"
        // The peer the "kernel" reports for the next connection.
        let current = OSAllocatedUnfairLock<AskpassAgentGate.PeerFacts?>(initialState: nil)
        @Sendable func brew(_ pid: pid_t, ticket: Bool) -> AskpassAgentGate.PeerFacts {
            AskpassAgentGate.PeerFacts(peerPath: helperPath, parentPath: AskpassGate.sudoPath,
                                       ancestors: [(pid, ruby), (tankardPID, tankardPath)], ticketMatched: ticket)
        }
        _ = try #require(InProcessAgent(session: session) { _ in
            guard let f = current.withLock({ $0 }) else { return false }
            return AskpassAgentGate.decide(f, agentPath: helperPath, tankardPID: tankardPID, agentTeam: nil) == .allow
        })
        let client = AskpassAgentClient(environment: session.environment)
        // windows-app's brew asks and caches.
        current.withLock { $0 = brew(101, ticket: true) }
        #expect(put(fakePassword, client))
        // hiddenbar's brew, another ticketed process of the same run, gets it.
        current.withLock { $0 = brew(202, ticket: true) }
        guard case .hit(let secret) = try #require(client).get() else {
            Issue.record("a second ticketed brew of the run must share the cache")
            return
        }
        #expect(secretString(secret) == fakePassword)
        // A sudo whose brew has no ticket (formula step, other code) gets nothing.
        current.withLock { $0 = brew(303, ticket: false) }
        guard case .unavailable = try #require(client).get() else {
            Issue.record("an unticketed process must be refused")
            return
        }
        #expect(!put("other", client))
        #expect(AskpassGate.decide(parentPath: AskpassGate.sudoPath, ancestorPaths: [ruby, tankardPath],
                                   helperPath: helperPath, ticketMatched: false) != .allow)
    }

    @Test func theAgentGateChecksThePeerItself() {
        let ruby = "/opt/homebrew/bin/ruby"
        let ok = AskpassAgentGate.PeerFacts(peerPath: helperPath, parentPath: AskpassGate.sudoPath,
                                            ancestors: [(10, ruby), (9, tankardPath)], ticketMatched: true)
        #expect(AskpassAgentGate.decide(ok, agentPath: helperPath, tankardPID: 9, agentTeam: nil) == .allow)
        var f = ok
        f.peerPath = "/tmp/nc"
        #expect(AskpassAgentGate.decide(f, agentPath: helperPath, tankardPID: 9, agentTeam: nil) != .allow)
        f = ok
        f.parentPath = "/bin/zsh"
        #expect(AskpassAgentGate.decide(f, agentPath: helperPath, tankardPID: 9, agentTeam: nil) != .allow)
        // Another Tankard (not the agent's parent) above sudo.
        #expect(AskpassAgentGate.decide(ok, agentPath: helperPath, tankardPID: 77, agentTeam: nil) != .allow)
        f = ok
        f.ticketCancelled = true
        #expect(AskpassAgentGate.decide(f, agentPath: helperPath, tankardPID: 9, agentTeam: nil) != .allow)
        // With a Team ID, the peer and Tankard must carry it.
        f = ok
        f.peerTeam = "TEAM1"
        f.tankardTeam = "TEAM1"
        #expect(AskpassAgentGate.decide(f, agentPath: helperPath, tankardPID: 9, agentTeam: "TEAM1") == .allow)
        f.peerTeam = nil
        #expect(AskpassAgentGate.decide(f, agentPath: helperPath, tankardPID: 9, agentTeam: "TEAM1") != .allow)
        f.peerTeam = "TEAM1"
        f.tankardTeam = "OTHER"
        #expect(AskpassAgentGate.decide(f, agentPath: helperPath, tankardPID: 9, agentTeam: "TEAM1") != .allow)
    }

    // 4.
    @Test func noNonceOrAWrongNonceIsDenied() throws {
        let session = try #require(AskpassSession.allocate())
        defer { session.stop() }
        let agent = try #require(InProcessAgent(session: session))
        let good = try #require(AskpassAgentClient(environment: session.environment))
        #expect(put(fakePassword, good))
        let path = session.socketPath
        // Opening the socket and asking, without the nonce or with another.
        #expect(rawRequest(path, "GET\n") == "DENIED\n")
        #expect(rawRequest(path, "GET \n") == "DENIED\n")
        #expect(rawRequest(path, "GET " + String(repeating: "0", count: 64) + "\n") == "DENIED\n")
        #expect(rawRequest(path, "INVALIDATE " + AskpassAgent.makeNonce() + "\n") == "DENIED\n")
        let wrong = try #require(AskpassAgentClient(environment: [AskpassAgent.socketKey: path,
                                                                  AskpassAgent.nonceKey: AskpassAgent.makeNonce()]))
        guard case .unavailable = wrong.get() else {
            Issue.record("a wrong nonce must get nothing")
            return
        }
        #expect(!wrong.invalidate())
        // Without the nonce variable there is no client at all.
        #expect(AskpassAgentClient(environment: [AskpassAgent.socketKey: path]) == nil)
        #expect(AskpassAgentClient(environment: [AskpassAgent.socketKey: path, AskpassAgent.nonceKey: "short"]) == nil)
        // Still cached for the right nonce.
        #expect(agent.server.holdsPassword)
        guard case .hit = good.get() else {
            Issue.record("the right nonce still gets it")
            return
        }
    }

    // 6.
    @Test func aRetryInvalidatesTheCacheBeforeTheDialog() throws {
        let session = try #require(AskpassSession.allocate())
        defer { session.stop() }
        let agent = try #require(InProcessAgent(session: session))
        let client = AskpassAgentClient(environment: session.environment)
        #expect(put("wrong-one", client))
        let retry = Askpass.request(arguments: ["a", "Password:"], environment: [:], parentAge: Askpass.retryThreshold + 1)
        #expect(retry.isRetry)
        guard case .prompt(let reuse) = AskpassCachePlan.begin(isRetry: retry.isRetry, client: client) else {
            Issue.record("a retry must never send the cached password")
            return
        }
        #expect(reuse)
        #expect(!agent.server.holdsPassword)
        var shown = retry
        shown.reuse = reuse
        #expect(AskpassText.describe(shown).hasPrefix("Wrong password, try again.\n"))
        // The next sudo (no retry) finds nothing and asks again.
        guard case .prompt = AskpassCachePlan.begin(isRetry: false, client: client) else {
            Issue.record("the wrong password must be gone")
            return
        }
        // OK on the retry dialog caches the new one.
        #expect(put(fakePassword, client))
        guard case .send(let s) = AskpassCachePlan.begin(isRetry: false, client: client) else {
            Issue.record("the new password is cached")
            return
        }
        #expect(secretString(s) == fakePassword)
    }

    // 7.
    @Test func cancelMarksTheTicketAndCachesNothing() throws {
        let session = try #require(AskpassSession.allocate())
        defer { session.stop() }
        let ticketDir = try tempDir()
        defer { try? FileManager.default.removeItem(at: ticketDir) }
        let dir = ticketDir.appendingPathComponent("askpass-tickets").path
        let me = getpid()
        let start = try #require(AskpassTicket.processStart(me))
        let ticket = AskpassTicket.Ticket(pid: me, start: start)
        _ = try #require(AskpassTicket.write(ticket, in: dir, isAlive: { _ in true }))
        let agent = try #require(InProcessAgent(session: session) { _ in
            // The agent's own check: a cancelled step's peers are refused.
            let f = AskpassAgentGate.PeerFacts(peerPath: helperPath, parentPath: AskpassGate.sudoPath,
                                               ancestors: [(me, tankardPath)], ticketMatched: true,
                                               ticketCancelled: AskpassTicket.isCancelled(ticket, in: dir))
            return AskpassAgentGate.decide(f, agentPath: helperPath, tankardPID: me, agentTeam: nil) == .allow
        })
        let client = AskpassAgentClient(environment: session.environment)
        guard case .prompt(let reuse) = AskpassCachePlan.begin(isRetry: false, client: client) else {
            Issue.record("the first sudo asks")
            return
        }
        #expect(reuse)
        // The user cancels: the helper marks the ticket and exits 1, no PUT.
        #expect(AskpassTicket.markCancelled(ticket, in: dir))
        #expect(!agent.server.holdsPassword)
        // The step's later sudos: refused before any dialog (the helper's
        // existing check), and the agent answers them nothing either.
        #expect(AskpassTicket.isCancelled(ticket, in: dir))
        guard case .prompt(let again) = AskpassCachePlan.begin(isRetry: false, client: client) else {
            Issue.record("nothing cached after a cancel")
            return
        }
        #expect(!again)
    }

    // 8.
    @Test func theFirstDialogNamesThePackageAndSaysItIsReused() {
        let r = Askpass.Request(prompt: "Password:", context: "brew upgrade --cask homebrew/cask/windows-app", isRetry: false, reuse: true)
        #expect(AskpassText.body(r) == "To upgrade windows-app.\nUsed for the rest of this run, then forgotten.\nGoes only to sudo, never stored.")
        #expect(AskpassText.describe(r).hasPrefix("Tankard needs your password\nTo upgrade windows-app.\nUsed for the rest of this run, then forgotten.\nGoes only to sudo, never stored.\n"))
        // Without a cache to hold it: no promise of reuse.
        var plain = r
        plain.reuse = false
        #expect(AskpassText.body(plain) == "To upgrade windows-app.\nGoes only to sudo, never stored.")
        #expect(!AskpassText.describe(plain).contains("rest of this run"))
    }

    // 9.
    @Test func aDeadAgentMeansTheDialogAsksAndNothingHangs() throws {
        let session = try #require(AskpassSession.allocate())
        defer { session.stop() }
        let client = AskpassAgentClient(environment: session.environment)
        // Never started: no socket.
        var t = Date()
        guard case .prompt(let reuse) = AskpassCachePlan.begin(isRetry: false, client: client) else {
            Issue.record("no agent, no password")
            return
        }
        #expect(!reuse)
        guard case .prompt(let retryReuse) = AskpassCachePlan.begin(isRetry: true, client: client) else {
            Issue.record("no agent, retry asks")
            return
        }
        #expect(!retryReuse)
        #expect(!put(fakePassword, client))
        #expect(Date().timeIntervalSince(t) < 1)
        // An agent that has gone (its stdin closed): nobody answers.
        let agent = try #require(InProcessAgent(session: session))
        agent.closeLifeline()
        #expect(agent.waitStopped())
        t = Date()
        guard case .prompt(let deadReuse) = AskpassCachePlan.begin(isRetry: false, client: client) else {
            Issue.record("a dead agent gives nothing")
            return
        }
        #expect(!deadReuse)
        #expect(Date().timeIntervalSince(t) < 1)
        // A socket that accepts but never answers: given up after the timeout.
        let stuckPath = session.directory + "/stuck.sock"
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        defer { close(fd) }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(stuckPath.utf8)
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        #expect(bound == 0 && listen(fd, 4) == 0)
        let stuck = AskpassAgentClient(environment: [AskpassAgent.socketKey: stuckPath,
                                                     AskpassAgent.nonceKey: AskpassAgent.makeNonce()])
        t = Date()
        guard case .prompt(let stuckReuse) = AskpassCachePlan.begin(isRetry: false, client: stuck) else {
            Issue.record("a silent agent gives nothing")
            return
        }
        #expect(!stuckReuse)
        #expect(Date().timeIntervalSince(t) < AskpassAgent.clientTimeout + 2)
        // No session configured at all: as before 0.9.5.
        guard case .prompt(let none) = AskpassCachePlan.begin(isRetry: false, client: AskpassAgentClient(environment: [:])) else {
            Issue.record("no session, the dialog asks")
            return
        }
        #expect(!none)
    }

    // 3. and 10.
    @Test func stopWipesAndRemovesTheSocketAndDirectoryAndNothingIsOnDisk() throws {
        let session = try #require(AskpassSession.allocate())
        var st = stat()
        #expect(lstat(session.directory, &st) == 0 && st.st_mode & 0o777 == 0o700 && st.st_uid == getuid())
        let agent = try #require(InProcessAgent(session: session))
        #expect(session.start(helper: helperPath) { _, _ in (pid: 0, lifeline: agent.lifeline) })
        #expect(lstat(session.socketPath, &st) == 0 && st.st_mode & S_IFMT == S_IFSOCK && st.st_mode & 0o777 == 0o600)
        let client = AskpassAgentClient(environment: session.environment)
        #expect(put(fakePassword, client))
        // Never on disk under the session directory; the environment holds
        // only the socket and the nonce.
        #expect(!filesContain(session.directory, fakePassword))
        let names = try FileManager.default.contentsOfDirectory(atPath: session.directory)
        #expect(names == [AskpassAgent.socketName])
        #expect(Set(session.environment.keys) == [AskpassAgent.socketKey, AskpassAgent.nonceKey])
        #expect(!session.environment.values.contains { $0.contains(fakePassword) })
        #expect(!UserDefaults.standard.dictionaryRepresentation().description.contains(fakePassword))

        session.stop()
        #expect(agent.waitStopped())
        #expect(!agent.server.holdsPassword)
        #expect(!exists(session.socketPath))
        #expect(!exists(session.directory))
        guard case .unavailable = try #require(client).get() else {
            Issue.record("after stop the cache is gone")
            return
        }
        // Stopped is final: no restart.
        #expect(!session.start(helper: helperPath) { _, _ in (pid: 0, lifeline: -1) })
    }

    // 3. (the run): the whole run shares one cache; it ends with the run.
    @Test @MainActor func aRunAsksOnceAndWipesWhenItFinishes() async throws {
        let fake = FakeAgentSetup()
        let seen = OSAllocatedUnfairLock<[(env: [String: String], got: [String])]>(initialState: [])
        let logDir = try tempDir()
        defer { try? FileManager.default.removeItem(at: logDir) }
        let logURL = logDir.appendingPathComponent("upgrade.log")
        let s = UpgradeSession(packages: [cask("windows-app"), cask("hiddenbar"), cask("zoom")], intelbrewMode: false,
                               queue: CommandQueue(runner: HelperLikeRunner(seen: seen)),
                               makeCommand: caskCommand, logURL: logURL, askpassCache: fake.setup, onFinish: { _ in })
        let session = try #require(s.askpassSession)
        #expect(fake.allocations == 1)
        let dir = session.directory
        // Every step carries the same socket and nonce, next to the helper and context.
        for item in s.items {
            #expect(item.command.environment[AskpassAgent.socketKey] == session.socketPath)
            #expect(item.command.environment[AskpassAgent.nonceKey] == session.environment[AskpassAgent.nonceKey])
            #expect(item.command.environment[Askpass.contextKey] == item.command.display)
            #expect(!item.command.display.contains(AskpassAgent.nonceKey))
        }
        #expect(await waitUntil { s.isFinished })
        let calls = seen.withLock { $0 }
        #expect(calls.count == 3)
        // windows-app's first sudo asked (its second got the cache); the
        // other packages never saw a dialog.
        #expect(calls.map(\.got) == [["dialog", fakePassword], [fakePassword, fakePassword], [fakePassword, fakePassword]])
        #expect(fake.launches == [helperPath])
        let agent = try #require(fake.agents.first)
        #expect(agent.waitStopped())
        #expect(!agent.server.holdsPassword)
        #expect(session.isStopped)
        #expect(!exists(dir))
        let log = (try? String(contentsOf: logURL, encoding: .utf8)) ?? ""
        #expect(!log.contains(fakePassword))
        #expect(!s.log.lines.joined(separator: "\n").contains(fakePassword))
        #expect(!log.contains(session.environment[AskpassAgent.nonceKey] ?? "-"))
    }

    // 3. (Stop Now and Stop After Current).
    @Test @MainActor func stopNowWipesAndStopAfterCurrentWaitsForTheEnd() async throws {
        for stopNow in [true, false] {
            let fake = FakeAgentSetup()
            let seen = OSAllocatedUnfairLock<[(env: [String: String], got: [String])]>(initialState: [])
            let hold = Latch()
            let s = UpgradeSession(packages: [cask("windows-app"), cask("hiddenbar")], intelbrewMode: false,
                                   queue: CommandQueue(runner: HelperLikeRunner(seen: seen, hold: hold)),
                                   makeCommand: caskCommand, logURL: nil, askpassCache: fake.setup, onFinish: { _ in })
            let session = try #require(s.askpassSession)
            #expect(await waitUntil { seen.withLock { $0.count } == 1 && s.current != nil })
            let agent = try #require(fake.agents.first)
            #expect(agent.server.holdsPassword)
            if stopNow {
                s.stopNow()
                #expect(agent.waitStopped())
                #expect(!agent.server.holdsPassword)
                #expect(!exists(session.directory))
                hold.release()
            } else {
                s.stopAfterCurrent()
                // The running step may still run sudo: the cache stays.
                try await Task.sleep(for: .milliseconds(100))
                #expect(agent.server.holdsPassword)
                #expect(exists(session.socketPath))
                hold.release()
                #expect(await waitUntil { s.isFinished })
                #expect(agent.waitStopped())
                #expect(!agent.server.holdsPassword)
                #expect(!exists(session.directory))
            }
            #expect(await waitUntil { s.isFinished })
        }
    }

    // 11.
    @Test @MainActor func formulaeAndUnattendedStepsGetNoSession() async throws {
        let fake = FakeAgentSetup()
        let formula = Package.command("xz")
        let plain = UpgradeSession(packages: [formula], intelbrewMode: false,
                                   queue: CommandQueue(runner: FakeStreamRunner(log: CallLog()) { _, _ in 0 }),
                                   makeCommand: { p in QueuedCommand(executable: "/opt/homebrew/bin/brew", arguments: ["upgrade", p.name],
                                                                     environment: AdminPassword.environment(helper: helperPath, arguments: ["upgrade", "--formula", p.name], display: p.name),
                                                                     display: p.name) },
                                   logURL: nil, askpassCache: fake.setup, onFinish: { _ in })
        #expect(plain.askpassSession == nil)
        #expect(plain.items.allSatisfy { $0.command.environment[AskpassAgent.socketKey] == nil && $0.command.environment[AskpassAgent.nonceKey] == nil })
        #expect(await waitUntil { plain.isFinished })
        // Automatic updates: HOMEBREW_NO_SUDO, even next to a SUDO_ASKPASS.
        let unattended = QueuedCommand(executable: "/b", arguments: ["upgrade", "--cask", "x"],
                                       environment: AdminPassword.unattendedEnvironment, display: "x")
        let both = QueuedCommand(executable: "/b", arguments: ["upgrade", "--cask", "x"],
                                 environment: AdminPassword.unattendedEnvironment.merging([Askpass.askpassKey: helperPath]) { a, _ in a },
                                 display: "x")
        let (cmds, session) = UpgradeSession.attachAskpassSession([unattended, both], setup: fake.setup)
        #expect(session == nil)
        #expect(cmds == [unattended, both])
        #expect(!UpgradeSession.usesAskpassAgent(AdminPassword.unattendedEnvironment))
        #expect(!UpgradeSession.usesAskpassAgent([Askpass.askpassKey: ""]))
        #expect(UpgradeSession.usesAskpassAgent([Askpass.askpassKey: helperPath]))
        #expect(fake.allocations == 0)
        #expect(fake.launches.isEmpty)
        // The live launcher starts only the running app's own helper (none in tests).
        #expect(AskpassSession.ownHelper == nil)
        #expect(AskpassSession.liveLauncher(helperPath, try #require(AskpassSession.allocate())) == nil)
    }
}

/// The built helper refuses agent mode unless Tankard of its own bundle started it.
struct V095AgentProcessTests {
    static func builtHelper() -> String? {
        var dir = URL(fileURLWithPath: #filePath)
        while dir.path != "/" {
            dir.deleteLastPathComponent()
            let p = dir.appendingPathComponent(".build/debug/tankard-askpass").path
            if FileManager.default.isExecutableFile(atPath: p) { return p }
        }
        return nil
    }

    @Test(.enabled(if: builtHelper() != nil)) func agentModeRefusesAnyOtherParent() async throws {
        let helper = try #require(Self.builtHelper())
        let r = try await ProcessRunner().run(helper, [AskpassAgent.agentFlag], environment: [:])
        #expect(r.exitCode == 1)
        #expect(r.stdout.isEmpty)
        #expect(r.stderrString.contains("agent: refused"))
    }
}
