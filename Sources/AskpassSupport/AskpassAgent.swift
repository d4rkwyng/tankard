import Darwin
import Foundation

/// 0.9.5: the session password cache.
///
/// One `brew upgrade --cask` runs sudo several times (launchctl, pkgutil,
/// the pkg installer), and an Upgrade All runs one brew per cask, so the
/// one-shot helper asked again and again (hiddenbar: three dialogs). Now the
/// first sudo of a run that may need the password asks; the helper hands
/// the password to a short-lived agent, and every later `sudo -A` of the
/// same run gets it from there without a dialog.
///
/// - The agent is `tankard-askpass --agent`, a child of Tankard started for
///   one session (`AskpassSession`). It holds at most one password, in
///   memory only, and wipes it (memset_s) on INVALIDATE, on exit, on a
///   signal, and when its stdin (a pipe Tankard holds) reaches end-of-file,
///   which is also what happens when Tankard dies. Tankard itself never
///   holds the password.
/// - It listens on a UNIX socket (0600) in a fresh directory (0700) under
///   the user's private temporary folder. The socket path and a random
///   nonce reach the helper in `HOMEBREW_TANKARD_ASKPASS_SOCKET` and
///   `HOMEBREW_TANKARD_ASKPASS_NONCE` (bin/brew keeps `HOMEBREW_*`; sudo
///   hands its environment to the helper). They reach the agent on its
///   stdin, never on its argv.
/// - The agent answers only a peer with this user's uid that presents the
///   nonce and that is, by the kernel's account, this bundle's
///   tankard-askpass run by /usr/bin/sudo for a ticketed brew of this
///   Tankard (the same AskpassGate the helper applies to itself). Code of
///   the same user that only opens the socket gets nothing.
/// - Never in an environment variable, a file, a log, defaults, argv or the
///   Keychain: the password. Only on the socket, between the helper and the
///   agent, and on the pipe to sudo.
public enum AskpassAgent {
    public static let socketKey = "HOMEBREW_TANKARD_ASKPASS_SOCKET"
    public static let nonceKey = "HOMEBREW_TANKARD_ASKPASS_NONCE"
    /// The helper's argv[1] in agent mode (used only by Tankard).
    public static let agentFlag = "--agent"
    public static let socketName = "agent.sock"
    /// Random bytes in the nonce (hex on the wire: twice as many characters).
    public static let nonceBytes = 32
    public static let maxPassword = 1024
    /// sockaddr_un.sun_path holds 104 bytes with the terminating NUL.
    public static let maxSocketPath = 103
    /// The helper's wait for an answer; the agent's for a request. Never a hang.
    public static let clientTimeout: TimeInterval = 3
    public static let serverTimeout: TimeInterval = 1

    // MARK: the wire (one request per connection)
    //
    //   GET <nonce>\n              → HIT <n>\n<n bytes> | EMPTY\n
    //   PUT <nonce> <n>\n<n bytes> → OK\n
    //   INVALIDATE <nonce>\n       → OK\n
    //   anything else, a wrong nonce or a refused peer → DENIED\n

    /// Lowercase hex, `nonceBytes` random bytes.
    public static func makeNonce() -> String {
        var bytes = [UInt8](repeating: 0, count: nonceBytes)
        arc4random_buf(&bytes, bytes.count)
        defer { _ = bytes.withUnsafeMutableBytes { memset_s($0.baseAddress, $0.count, 0, $0.count) } }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    static func validNonce(_ s: String) -> Bool {
        s.utf8.count == nonceBytes * 2 && s.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }
    }

    static func validSocketPath(_ s: String) -> Bool {
        s.hasPrefix("/") && s.utf8.count <= maxSocketPath && !s.utf8.contains(0)
    }

    /// Same length and bytes, in time that doesn't depend on where they differ.
    static func constantTimeEqual(_ a: [UInt8], _ b: [UInt8]) -> Bool {
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for i in a.indices { diff |= a[i] ^ b[i] }
        return diff == 0
    }

    static func setTimeouts(_ fd: Int32, _ seconds: TimeInterval) {
        var tv = timeval(tv_sec: Int(seconds), tv_usec: Int32((seconds - floor(seconds)) * 1_000_000))
        let size = socklen_t(MemoryLayout<timeval>.size)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, size)
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, size)
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
    }

    static func withAddress<T>(_ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) -> T) -> T? {
        guard validSocketPath(path) else { return nil }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        return withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
    }

    static func writeAll(_ fd: Int32, _ buf: UnsafeRawBufferPointer) -> Bool {
        var done = 0
        while done < buf.count {
            let n = write(fd, buf.baseAddress! + done, buf.count - done)
            if n > 0 { done += n } else if n < 0 && errno == EINTR { continue } else { return false }
        }
        return true
    }

    static func writeAll(_ fd: Int32, _ s: String) -> Bool {
        let bytes = Array(s.utf8)
        return bytes.withUnsafeBytes { writeAll(fd, $0) }
    }

    /// Reads exactly `count` bytes into `into` (false on EOF, error or timeout).
    static func readExactly(_ fd: Int32, _ into: UnsafeMutableRawBufferPointer) -> Bool {
        var done = 0
        while done < into.count {
            let n = read(fd, into.baseAddress! + done, into.count - done)
            if n > 0 { done += n } else if n < 0 && errno == EINTR { continue } else { return false }
        }
        return true
    }

    /// One line (UTF-8, at most `limit` bytes before the newline).
    static func readLine(_ fd: Int32, limit: Int = 160) -> String? {
        var line: [UInt8] = []
        var byte: UInt8 = 0
        while line.count <= limit {
            let n = read(fd, &byte, 1)
            if n == 1 {
                if byte == 0x0A { return String(bytes: line, encoding: .utf8) }
                line.append(byte)
            } else if n < 0 && errno == EINTR {
                continue
            } else {
                return nil
            }
        }
        return nil
    }
}

/// Password bytes in memory of their own (not a Swift String or Array,
/// which can be copied where they can't be wiped), overwritten with
/// memset_s when wiped or freed.
public final class SecretBytes: @unchecked Sendable {
    private let pointer: UnsafeMutableRawPointer
    public let count: Int
    private var wiped = false

    public init(count: Int) {
        self.count = count
        pointer = UnsafeMutableRawPointer.allocate(byteCount: max(count, 1), alignment: 1)
        memset_s(pointer, max(count, 1), 0, max(count, 1))
    }

    public convenience init(copying bytes: UnsafeRawBufferPointer) {
        self.init(count: bytes.count)
        if let base = bytes.baseAddress, bytes.count > 0 { pointer.copyMemory(from: base, byteCount: bytes.count) }
    }

    public var isWiped: Bool { wiped }

    public func withBytes<T>(_ body: (UnsafeRawBufferPointer) throws -> T) rethrows -> T {
        try body(UnsafeRawBufferPointer(start: pointer, count: wiped ? 0 : count))
    }

    func withMutableBytes<T>(_ body: (UnsafeMutableRawBufferPointer) throws -> T) rethrows -> T {
        try body(UnsafeMutableRawBufferPointer(start: pointer, count: count))
    }

    public func wipe() {
        memset_s(pointer, max(count, 1), 0, max(count, 1))
        wiped = true
    }

    deinit {
        wipe()
        pointer.deallocate()
    }
}

// MARK: the agent's side

/// The agent's listener and its one cached password. Single-threaded: one
/// connection at a time, each with a short timeout, so a peer that connects
/// and sends nothing holds it up for `serverTimeout` at most.
public final class AskpassAgentServer: @unchecked Sendable {
    /// What the kernel says about the connecting process.
    public struct Peer: Sendable, Equatable {
        public var pid: pid_t
        public var uid: uid_t
    }

    public let socketPath: String
    private let nonce: [UInt8]
    private let authorize: @Sendable (Peer) -> Bool
    private let listenFD: Int32
    private var cache: SecretBytes?
    private let lock = NSLock()
    private var closed = false

    /// Binds `socketPath` (mode 0600) inside its directory, which must be a
    /// real directory of this user's with mode 0700. `authorize` is the
    /// peer check beyond the uid (which is always checked) and the nonce.
    public init?(socketPath: String, nonce: String, authorize: @escaping @Sendable (Peer) -> Bool) {
        guard AskpassAgent.validNonce(nonce), AskpassAgent.validSocketPath(socketPath) else { return nil }
        let dir = (socketPath as NSString).deletingLastPathComponent
        guard AskpassSession.isPrivateDirectory(dir) else { return nil }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        unlink(socketPath)
        let bound = AskpassAgent.withAddress(socketPath) { bind(fd, $0, $1) } ?? -1
        guard bound == 0, chmod(socketPath, 0o600) == 0, listen(fd, 8) == 0 else {
            close(fd)
            unlink(socketPath)
            return nil
        }
        self.socketPath = socketPath
        self.nonce = Array(nonce.utf8)
        self.authorize = authorize
        self.listenFD = fd
    }

    /// Whether a password is cached (tests).
    public var holdsPassword: Bool { lock.withLock { cache != nil } }

    /// Forgets the password (memset_s).
    public func wipe() {
        lock.withLock {
            cache?.wipe()
            cache = nil
        }
    }

    /// Wipes, stops listening and removes the socket. Idempotent.
    public func shutdown() {
        wipe()
        lock.withLock {
            guard !closed else { return }
            closed = true
            close(listenFD)
            unlink(socketPath)
        }
    }

    /// Serves until one of `stopFDs` is readable or reaches end-of-file
    /// (Tankard's pipe, a signal's self-pipe), then shuts down.
    public func serve(stopFDs: [Int32]) {
        defer { shutdown() }
        while true {
            var fds = [pollfd(fd: listenFD, events: Int16(POLLIN), revents: 0)]
                + stopFDs.map { pollfd(fd: $0, events: Int16(POLLIN), revents: 0) }
            let n = poll(&fds, nfds_t(fds.count), -1)
            if n < 0 {
                if errno == EINTR { continue }
                return
            }
            if fds.dropFirst().contains(where: { $0.revents != 0 }) { return }
            if fds[0].revents & Int16(POLLIN) != 0 {
                let client = accept(listenFD, nil, nil)
                if client >= 0 {
                    handle(client)
                    close(client)
                }
            } else if fds[0].revents != 0 {
                return
            }
        }
    }

    /// The peer's uid and pid, from the kernel (getpeereid, LOCAL_PEERPID).
    static func peer(of fd: Int32) -> Peer? {
        var uid: uid_t = 0
        var gid: gid_t = 0
        guard getpeereid(fd, &uid, &gid) == 0 else { return nil }
        var pid: pid_t = 0
        var size = socklen_t(MemoryLayout<pid_t>.size)
        // SOL_LOCAL 0, LOCAL_PEERPID 0x002 (sys/un.h).
        guard getsockopt(fd, 0, 0x002, &pid, &size) == 0, pid > 0 else { return nil }
        return Peer(pid: pid, uid: uid)
    }

    func handle(_ fd: Int32) {
        AskpassAgent.setTimeouts(fd, AskpassAgent.serverTimeout)
        guard let peer = Self.peer(of: fd), peer.uid == getuid(),
              let header = AskpassAgent.readLine(fd) else {
            _ = AskpassAgent.writeAll(fd, "DENIED\n")
            return
        }
        let words = header.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        guard words.count >= 2, AskpassAgent.constantTimeEqual(Array(words[1].utf8), nonce), authorize(peer) else {
            _ = AskpassAgent.writeAll(fd, "DENIED\n")
            return
        }
        switch (words[0], words.count) {
        case ("GET", 2):
            let answered: Bool = lock.withLock {
                guard let cache else { return AskpassAgent.writeAll(fd, "EMPTY\n") }
                return AskpassAgent.writeAll(fd, "HIT \(cache.count)\n") && cache.withBytes { AskpassAgent.writeAll(fd, $0) }
            }
            _ = answered
        case ("PUT", 3):
            guard let n = Int(words[2]), n > 0, n <= AskpassAgent.maxPassword else {
                _ = AskpassAgent.writeAll(fd, "DENIED\n")
                return
            }
            let incoming = SecretBytes(count: n)
            guard incoming.withMutableBytes({ AskpassAgent.readExactly(fd, $0) }) else { return }
            lock.withLock {
                cache?.wipe()
                cache = incoming
            }
            _ = AskpassAgent.writeAll(fd, "OK\n")
        case ("INVALIDATE", 2):
            wipe()
            _ = AskpassAgent.writeAll(fd, "OK\n")
        default:
            _ = AskpassAgent.writeAll(fd, "DENIED\n")
        }
    }
}

/// The agent's peer check, as a pure function over what the kernel says
/// about the connecting process (gathered in tankard-askpass/main.swift).
/// The uid and the nonce are checked by `AskpassAgentServer` itself.
public enum AskpassAgentGate {
    public struct PeerFacts: Sendable {
        /// The peer's resolved executable path.
        public var peerPath: String?
        /// Its parent's (must be /usr/bin/sudo).
        public var parentPath: String?
        /// Above that sudo: brew's ruby, bash, …, Tankard.
        public var ancestors: [(pid: pid_t, path: String?)]
        /// The peer's and Tankard's Team IDs (only read with an agent team).
        public var peerTeam: String?
        public var tankardTeam: String?
        /// A ticketed brew of this step is above that sudo (AskpassTicket)…
        public var ticketMatched: Bool
        /// …and its dialog was cancelled.
        public var ticketCancelled: Bool

        public init(peerPath: String?, parentPath: String?, ancestors: [(pid: pid_t, path: String?)],
                    peerTeam: String? = nil, tankardTeam: String? = nil,
                    ticketMatched: Bool, ticketCancelled: Bool = false) {
            self.peerPath = peerPath
            self.parentPath = parentPath
            self.ancestors = ancestors
            self.peerTeam = peerTeam
            self.tankardTeam = tankardTeam
            self.ticketMatched = ticketMatched
            self.ticketCancelled = ticketCancelled
        }
    }

    /// - agentPath: the agent's own resolved path (the peer must run it).
    /// - tankardPID: the agent's parent, the Tankard of this session.
    /// - agentTeam: the agent's Team ID (nil: ad-hoc build).
    public static func decide(_ f: PeerFacts, agentPath: String, tankardPID: pid_t, agentTeam: String?) -> AskpassGate.Decision {
        guard !agentPath.isEmpty, f.peerPath == agentPath else {
            return .deny("peer is not this bundle's \(Askpass.helperName)")
        }
        if let agentTeam, f.peerTeam != agentTeam {
            return .deny("peer is not signed by team \(agentTeam)")
        }
        guard f.ancestors.prefix(AskpassGate.maxAncestors).contains(where: { $0.pid == tankardPID }) else {
            return .deny("the session's Tankard is not above the peer's sudo")
        }
        guard !f.ticketCancelled else { return .deny("this step's password dialog was cancelled") }
        return AskpassGate.decide(parentPath: f.parentPath, ancestorPaths: f.ancestors.map(\.path), helperPath: agentPath,
                                  helperTeam: agentTeam, tankardTeam: f.tankardTeam, ticketMatched: f.ticketMatched)
    }
}

// MARK: the helper's side

/// The helper's connection to the session's agent, from its environment.
/// Every call gives up after `clientTimeout`; none ever fails the sudo.
public struct AskpassAgentClient: Sendable {
    public let socketPath: String
    let nonce: String

    /// nil without both variables, or with values that aren't Tankard's.
    public init?(environment: [String: String]) {
        guard let path = environment[AskpassAgent.socketKey], let nonce = environment[AskpassAgent.nonceKey],
              AskpassAgent.validSocketPath(path), AskpassAgent.validNonce(nonce) else { return nil }
        self.socketPath = path
        self.nonce = nonce
    }

    public enum Lookup {
        case hit(SecretBytes)
        /// The agent answered and holds no password.
        case empty
        /// No agent, a refusal, or no answer in time.
        case unavailable
    }

    func connect() -> Int32? {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        AskpassAgent.setTimeouts(fd, AskpassAgent.clientTimeout)
        let flags = fcntl(fd, F_GETFL)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        var rc = AskpassAgent.withAddress(socketPath) { Darwin.connect(fd, $0, $1) } ?? -1
        if rc != 0 && (errno == EINPROGRESS || errno == EAGAIN) {
            var p = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            var err: Int32 = 0
            var size = socklen_t(MemoryLayout<Int32>.size)
            if poll(&p, 1, Int32(AskpassAgent.clientTimeout * 1000)) == 1,
               getsockopt(fd, SOL_SOCKET, SO_ERROR, &err, &size) == 0, err == 0 {
                rc = 0
            }
        }
        guard rc == 0 else { close(fd); return nil }
        _ = fcntl(fd, F_SETFL, flags)
        return fd
    }

    public func get() -> Lookup {
        guard let fd = connect() else { return .unavailable }
        defer { close(fd) }
        guard AskpassAgent.writeAll(fd, "GET \(nonce)\n"), let line = AskpassAgent.readLine(fd) else { return .unavailable }
        if line == "EMPTY" { return .empty }
        let words = line.split(separator: " ")
        guard words.count == 2, words[0] == "HIT", let n = Int(words[1]), n > 0, n <= AskpassAgent.maxPassword else {
            return .unavailable
        }
        let secret = SecretBytes(count: n)
        guard secret.withMutableBytes({ AskpassAgent.readExactly(fd, $0) }) else { return .unavailable }
        return .hit(secret)
    }

    /// Caches `password` for the rest of the session. False when not cached.
    @discardableResult
    public func put(_ password: UnsafeRawBufferPointer) -> Bool {
        guard password.count > 0, password.count <= AskpassAgent.maxPassword, let fd = connect() else { return false }
        defer { close(fd) }
        guard AskpassAgent.writeAll(fd, "PUT \(nonce) \(password.count)\n"), AskpassAgent.writeAll(fd, password) else { return false }
        return AskpassAgent.readLine(fd) == "OK"
    }

    /// Forgets the cached password (a retry after a wrong one). False when
    /// the agent couldn't be told (it is gone, or refused).
    @discardableResult
    public func invalidate() -> Bool {
        guard let fd = connect() else { return false }
        defer { close(fd) }
        return AskpassAgent.writeAll(fd, "INVALIDATE \(nonce)\n") && AskpassAgent.readLine(fd) == "OK"
    }
}

/// What the helper does after its gate and cancel checks.
public enum AskpassCachePlan {
    public enum Start {
        /// A cached password: send it to sudo, no window.
        case send(SecretBytes)
        /// Show the dialog. `reuse`: the agent answered, so the password
        /// will be cached (the dialog says it is used for the rest of the run).
        case prompt(reuse: Bool)
    }

    /// A retry (sudo's last password was wrong): the cache is invalidated
    /// first, so the same wrong password is never fed to sudo again.
    /// Otherwise a cached password is used; with none, the dialog asks.
    public static func begin(isRetry: Bool, client: AskpassAgentClient?) -> Start {
        guard let client else { return .prompt(reuse: false) }
        if isRetry { return .prompt(reuse: client.invalidate()) }
        switch client.get() {
        case .hit(let secret): return .send(secret)
        case .empty: return .prompt(reuse: true)
        case .unavailable: return .prompt(reuse: false)
        }
    }

    /// After OK: cache the password when the dialog said it would be. Never
    /// after Cancel (the caller doesn't call this then).
    @discardableResult
    public static func remember(_ password: UnsafeRawBufferPointer, reuse: Bool, client: AskpassAgentClient?) -> Bool {
        guard reuse, let client else { return false }
        return client.put(password)
    }
}

// MARK: the app's side

/// One session's agent: its private directory, socket path and nonce (all
/// Tankard holds; never the password), and the agent process.
public final class AskpassSession: @unchecked Sendable {
    public let directory: String
    public let socketPath: String
    let nonce: String
    private let lock = NSLock()
    private var agentPID: pid_t = 0
    private var lifeline: Int32 = -1
    private var started = false
    private var stopped = false
    private var onStop: (@Sendable () -> Void)?

    /// What a step's environment gets: the socket and the nonce, nothing else.
    public var environment: [String: String] {
        [AskpassAgent.socketKey: socketPath, AskpassAgent.nonceKey: nonce]
    }

    /// Starts the agent for a session; returns its pid and the write end of
    /// the pipe that is its stdin (closing it stops the agent). Tests inject
    /// an in-process server.
    public typealias Launcher = @Sendable (_ helper: String, _ session: AskpassSession) -> (pid: pid_t, lifeline: Int32)?

    init(directory: String, nonce: String) {
        self.directory = directory
        self.socketPath = directory + "/" + AskpassAgent.socketName
        self.nonce = nonce
    }

    /// The user's private temporary folder (confstr _CS_DARWIN_USER_TEMP_DIR,
    /// itself 0700), not $TMPDIR.
    public static func defaultBase() -> String {
        let n = confstr(_CS_DARWIN_USER_TEMP_DIR, nil, 0)
        if n > 0 {
            var buf = [CChar](repeating: 0, count: n)
            if confstr(_CS_DARWIN_USER_TEMP_DIR, &buf, n) > 0 {
                let s = String(cString: buf)
                if !s.isEmpty { return s.hasSuffix("/") ? String(s.dropLast()) : s }
            }
        }
        return "/tmp"
    }

    /// A new 0700 directory and nonce, or nil (then the run asks per sudo,
    /// as before 0.9.5).
    public static func allocate(base: String = defaultBase()) -> AskpassSession? {
        var template = Array((base + "/tankard-askpass.XXXXXX").utf8CString)
        guard template.withUnsafeMutableBufferPointer({ mkdtemp($0.baseAddress) }) != nil else { return nil }
        let dir = String(cString: template)
        guard chmod(dir, 0o700) == 0, isPrivateDirectory(dir),
              AskpassAgent.validSocketPath(dir + "/" + AskpassAgent.socketName) else {
            rmdir(dir)
            return nil
        }
        return AskpassSession(directory: dir, nonce: AskpassAgent.makeNonce())
    }

    /// A real directory (not a symlink) of this user's, mode 0700.
    public static func isPrivateDirectory(_ dir: String) -> Bool {
        var st = stat()
        return lstat(dir, &st) == 0 && st.st_mode & S_IFMT == S_IFDIR && st.st_uid == getuid() && st.st_mode & 0o777 == 0o700
    }

    public var isStarted: Bool { lock.withLock { started } }
    public var isStopped: Bool { lock.withLock { stopped } }

    /// Starts the agent once (later calls, and any call after `stop`, do
    /// nothing). False when it couldn't start: the helper then asks per sudo.
    @discardableResult
    public func start(helper: String, launcher: Launcher = AskpassSession.liveLauncher) -> Bool {
        lock.lock()
        guard !started, !stopped else { lock.unlock(); return started && !stopped }
        started = true
        lock.unlock()
        let launched = launcher(helper, self)
        lock.lock()
        defer { lock.unlock() }
        guard let launched else { return false }
        if stopped {
            // Stopped while it was starting.
            close(launched.lifeline)
            if launched.pid > 0 { kill(launched.pid, SIGTERM) }
            return false
        }
        agentPID = launched.pid
        lifeline = launched.lifeline
        return true
    }

    /// For an in-process agent (tests): called by `stop`.
    public func whenStopped(_ body: @escaping @Sendable () -> Void) {
        lock.withLock { onStop = body }
    }

    /// Ends the session: the agent's stdin closes (it wipes the password and
    /// exits), it gets SIGTERM, and the socket and directory are removed.
    /// Idempotent; also from deinit.
    public func stop() {
        let (pid, fd, extra): (pid_t, Int32, (@Sendable () -> Void)?) = lock.withLock {
            guard !stopped else { return (0, -1, nil) }
            stopped = true
            defer { agentPID = 0; lifeline = -1; onStop = nil }
            return (agentPID, lifeline, onStop)
        }
        if fd >= 0 { close(fd) }
        if pid > 0 { kill(pid, SIGTERM) }
        extra?()
        Self.removeTree(directory)
    }

    deinit { stop() }

    /// Removes the session directory: its socket and anything else in it
    /// (never following a symlink out of it).
    static func removeTree(_ dir: String) {
        if let names = try? FileManager.default.contentsOfDirectory(atPath: dir) {
            for name in names { unlink(dir + "/" + name) }
        }
        rmdir(dir)
    }

    /// The real agent: `helper --agent`, its stdin a pipe whose first two
    /// lines are the socket path and the nonce, its stdout and stderr
    /// /dev/null, no other descriptor. Only the helper inside the running
    /// app's own bundle (`ownHelper`), never another path from an environment.
    public static let liveLauncher: Launcher = { helper, session in
        guard let own = ownHelper, own == helper else { return nil }
        return spawnAgent(helper: helper, socketPath: session.socketPath, nonce: session.nonce)
    }

    /// The running app's helper, when this process is Tankard.app.
    public static let ownHelper: String? = Askpass.helperPath(appBundle: Bundle.main.bundleURL)

    static func spawnAgent(helper: String, socketPath: String, nonce: String) -> (pid: pid_t, lifeline: Int32)? {
        var fds: [Int32] = [0, 0]
        guard pipe(&fds) == 0 else { return nil }
        for fd in fds { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) }
        _ = fcntl(fds[1], F_SETNOSIGPIPE, 1)

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_adddup2(&actions, fds[0], 0)
        posix_spawn_file_actions_addopen(&actions, 1, "/dev/null", O_WRONLY, 0)
        posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0)

        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        let flags = Int16(POSIX_SPAWN_SETSIGMASK) | Int16(POSIX_SPAWN_SETSIGDEF) | Int16(POSIX_SPAWN_CLOEXEC_DEFAULT)
        posix_spawnattr_setflags(&attr, flags)
        var noSignals = sigset_t()
        sigemptyset(&noSignals)
        posix_spawnattr_setsigmask(&attr, &noSignals)
        var defaults = sigset_t()
        sigfillset(&defaults)
        posix_spawnattr_setsigdefault(&attr, &defaults)

        // No nonce here: argv is the path and the flag, the environment PATH only.
        let argv = [strdup(helper), strdup(AskpassAgent.agentFlag), nil]
        let envp = [strdup("PATH=/usr/bin:/bin"), nil]
        defer {
            argv.forEach { free($0) }
            envp.forEach { free($0) }
        }
        var pid: pid_t = 0
        let rc = posix_spawn(&pid, helper, &actions, &attr, argv, envp)
        close(fds[0])
        guard rc == 0 else { close(fds[1]); return nil }
        guard AskpassAgent.writeAll(fds[1], socketPath + "\n" + nonce + "\n") else {
            close(fds[1])
            kill(pid, SIGTERM)
            reap(pid)
            return nil
        }
        reap(pid)
        return (pid, fds[1])
    }

    /// Waits for the agent's exit on a thread of its own (no zombie).
    static func reap(_ pid: pid_t) {
        let thread = Thread {
            var status: Int32 = 0
            while waitpid(pid, &status, 0) == -1 && errno == EINTR {}
        }
        thread.name = "net.mindtricks.tankard.askpass-agent"
        thread.start()
    }

    /// The agent's side of `spawnAgent`: the socket path and nonce from the
    /// first two lines of `fd` (stdin). nil when they aren't Tankard's.
    public static func readLaunchConfig(_ fd: Int32) -> (socketPath: String, nonce: String)? {
        guard let path = AskpassAgent.readLine(fd, limit: AskpassAgent.maxSocketPath + 1),
              let nonce = AskpassAgent.readLine(fd, limit: AskpassAgent.nonceBytes * 2 + 1),
              AskpassAgent.validSocketPath(path), AskpassAgent.validNonce(nonce) else { return nil }
        return (path, nonce)
    }
}
