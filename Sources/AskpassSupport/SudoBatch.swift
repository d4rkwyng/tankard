import Darwin
import Foundation

/// Run-scoped sudo password reuse for Tankard's askpass helper.
///
/// Homebrew runs `sudo --reset-timestamp` at the start of every brew
/// process, so a later cask in the same run cannot reuse sudo's cached
/// credentials. This session keeps the password the user already typed
/// in memory only, answers later `sudo -A` calls of that same run, and
/// wipes the secret when the run finishes, fails, or is stopped.
///
/// The password never goes to disk, logs, process arguments, or the
/// environment. The environment carries only the session id. The helper
/// talks to Tankard over a Unix socket in a 0700 folder.
public enum SudoBatch {
    /// Session id for this run. Not a secret: it names the socket, and
    /// the helper still has to pass the askpass gate.
    public static let sessionKey = "HOMEBREW_TANKARD_SUDO_BATCH"
    /// Longest password the session will hold.
    public static let maxPasswordBytes = 4096
    static let magic: [UInt8] = Array("TB1\n".utf8)
    static let opGet: UInt8 = 1
    static let opPut: UInt8 = 2
    static let opForget: UInt8 = 3
    static let replyMiss: UInt8 = 0
    static let replyHit: UInt8 = 1
    static let replyOK: UInt8 = 2

    /// Whether this action may share one password across its cask steps.
    public static func applies(to action: String) -> Bool {
        action == "upgrade" || action == "install" || action == "reinstall" || action == "uninstall"
    }

    /// Start a session when a run has two or more cask steps that may
    /// ask for sudo, Tankard's helper is present, and brew.env has no
    /// foreign helper. Upgrades also honor Ask for my password once.
    public static func shouldStart(action: String, caskSteps: Int, helper: Bool,
                                   foreign: Bool, askOnce: Bool) -> Bool {
        guard helper, !foreign, caskSteps >= 2, applies(to: action) else { return false }
        if action == "upgrade" { return askOnce }
        return true
    }

    /// What the helper does with a cached password.
    public enum CacheDecision: Equatable, Sendable {
        /// Write the cached password to sudo; no dialog.
        case reuse
        /// Show the dialog (first prompt, retry after a wrong password,
        /// missing cache, or a session that has ended).
        case prompt
    }

    /// A retry after a wrong password never reuses the cache: sudo would
    /// otherwise be fed the same rejected password until it gave up.
    public static func cacheDecision(sessionPresent: Bool, isRetry: Bool, cacheHit: Bool) -> CacheDecision {
        sessionPresent && !isRetry && cacheHit ? .reuse : .prompt
    }

    /// Socket path for `id` in `directory`. Nil when the path would not
    /// fit in `sockaddr_un`.
    public static func socketPath(directory: String, id: String) -> String? {
        guard isSessionID(id) else { return nil }
        let path = directory + "/b." + id
        return path.utf8.count < 104 ? path : nil
    }

    public static func isSessionID(_ id: String) -> Bool {
        id.count == 32 && id.unicodeScalars.allSatisfy { CharacterSet(charactersIn: "0123456789abcdef").contains($0) }
    }

    public static func environment(sessionID: String?) -> [String: String] {
        guard let sessionID, isSessionID(sessionID) else { return [:] }
        return [sessionKey: sessionID]
    }

    /// In-memory store plus the Unix socket the helper talks to.
    public final class Session: @unchecked Sendable {
        public let id: String
        public let socketPath: String
        private let lock = NSLock()
        private var secret: [UInt8] = []
        private var live = true
        private var listenFD: Int32 = -1
        private var thread: Thread?
        /// How many times a helper was given the cached password.
        public private(set) var reuseCount = 0
        /// How many times a helper stored a password after a dialog.
        public private(set) var storeCount = 0

        private init(id: String, socketPath: String) {
            self.id = id
            self.socketPath = socketPath
        }

        /// Starts a session in `directory` (created 0700 if needed).
        /// Nil when the folder or socket cannot be made.
        public static func start(directory: String) -> Session? {
            let id = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
            guard let path = SudoBatch.socketPath(directory: directory, id: id) else { return nil }
            guard prepareDirectory(directory) else { return nil }
            unlink(path)
            let fd = socket(AF_UNIX, SOCK_STREAM, 0)
            guard fd >= 0 else { return nil }
            var addr = sockaddr_un()
            addr.sun_family = sa_family_t(AF_UNIX)
            let copied = path.withCString { src -> Bool in
                withUnsafeMutableBytes(of: &addr.sun_path) { dest in
                    guard let base = dest.baseAddress else { return false }
                    strncpy(base.assumingMemoryBound(to: CChar.self), src, dest.count - 1)
                    return true
                }
            }
            guard copied else { close(fd); return nil }
            let bindOK = withUnsafePointer(to: &addr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }
            guard bindOK == 0, chmod(path, 0o600) == 0, listen(fd, 4) == 0 else {
                close(fd)
                unlink(path)
                return nil
            }
            _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
            let session = Session(id: id, socketPath: path)
            session.listenFD = fd
            let thread = Thread { session.serve() }
            thread.name = "sudo-batch"
            thread.start()
            session.thread = thread
            return session
        }

        /// In-process session for tests that do not need a socket.
        public static func inMemory() -> Session {
            let id = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
            return Session(id: id, socketPath: "")
        }

        public var isLive: Bool { lock.lock(); defer { lock.unlock() }; return live }

        public var hasSecret: Bool {
            lock.lock(); defer { lock.unlock() }
            return live && !secret.isEmpty
        }

        /// Stores `password` for later helpers of this run. Empty passwords
        /// are ignored. The previous secret is wiped first.
        public func remember(_ password: String) {
            remember(bytes: Array(password.utf8))
        }

        public func remember(bytes: [UInt8]) {
            lock.lock(); defer { lock.unlock() }
            guard live, !bytes.isEmpty, bytes.count <= maxPasswordBytes else { return }
            wipeLocked()
            secret = bytes
            storeCount += 1
        }

        /// The cached password, or nil when none is held or the session ended.
        public func recall() -> [UInt8]? {
            lock.lock(); defer { lock.unlock() }
            guard live, !secret.isEmpty else { return nil }
            reuseCount += 1
            return secret
        }

        /// Drops the cached password and keeps the session open, so the
        /// next prompt can store a new one (wrong password, or Cancel on
        /// a retry).
        public func forgetSecret() {
            lock.lock(); defer { lock.unlock() }
            wipeLocked()
        }

        /// Ends the session: wipes the password, closes the socket, and
        /// removes the socket file. Later helpers prompt or fail as usual.
        public func invalidate() {
            lock.lock()
            live = false
            wipeLocked()
            let fd = listenFD
            listenFD = -1
            let path = socketPath
            lock.unlock()
            if fd >= 0 {
                shutdown(fd, SHUT_RDWR)
                close(fd)
            }
            if !path.isEmpty { unlink(path) }
        }

        deinit { invalidate() }

        private func wipeLocked() {
            if !secret.isEmpty {
                _ = secret.withUnsafeMutableBytes { buf in
                    memset_s(buf.baseAddress, buf.count, 0, buf.count)
                }
                secret.removeAll(keepingCapacity: false)
            }
        }

        private func serve() {
            while true {
                lock.lock()
                let fd = listenFD
                let running = live
                lock.unlock()
                guard running, fd >= 0 else { return }
                let client = accept(fd, nil, nil)
                if client < 0 {
                    if errno == EINTR { continue }
                    return
                }
                handle(client)
                close(client)
            }
        }

        private func handle(_ client: Int32) {
            var uid: uid_t = 0
            var gid: gid_t = 0
            guard getpeereid(client, &uid, &gid) == 0, uid == getuid() else { return }
            guard let header = readExact(client, count: magic.count + 1),
                  Array(header.prefix(magic.count)) == magic else { return }
            let op = header[magic.count]
            switch op {
            case opGet:
                if let bytes = recallForSocket() {
                    writeReply(client, replyHit, payload: bytes)
                    var wipe = bytes
                    _ = wipe.withUnsafeMutableBytes { memset_s($0.baseAddress, $0.count, 0, $0.count) }
                } else {
                    writeReply(client, replyMiss, payload: [])
                }
            case opPut:
                guard let lenBytes = readExact(client, count: 2) else { return }
                let len = Int(lenBytes[0]) << 8 | Int(lenBytes[1])
                guard len > 0, len <= maxPasswordBytes, let payload = readExact(client, count: len) else { return }
                remember(bytes: Array(payload))
                var wipe = Array(payload)
                _ = wipe.withUnsafeMutableBytes { memset_s($0.baseAddress, $0.count, 0, $0.count) }
                writeReply(client, replyOK, payload: [])
            case opForget:
                forgetSecret()
                writeReply(client, replyOK, payload: [])
            default:
                break
            }
        }

        /// Like `recall`, without counting a reuse until the helper actually
        /// receives the bytes. The serve path uses this so a failed write
        /// does not look like a reuse.
        private func recallForSocket() -> [UInt8]? {
            lock.lock(); defer { lock.unlock() }
            guard live, !secret.isEmpty else { return nil }
            reuseCount += 1
            return secret
        }
    }

    /// Helper-side client. Returns nil on any failure so the helper can
    /// fall through to the dialog.
    public enum Client {
        public static func fetch(sessionID: String, directory: String, timeout: TimeInterval = 2) -> [UInt8]? {
            guard let path = socketPath(directory: directory, id: sessionID) else { return nil }
            guard let fd = connect(path: path, timeout: timeout) else { return nil }
            defer { close(fd) }
            guard writeAll(fd, magic + [opGet]) else { return nil }
            guard let kind = readExact(fd, count: 1) else { return nil }
            guard kind[0] == replyHit else { return nil }
            guard let lenBytes = readExact(fd, count: 2) else { return nil }
            let len = Int(lenBytes[0]) << 8 | Int(lenBytes[1])
            guard len > 0, len <= maxPasswordBytes, let payload = readExact(fd, count: len) else { return nil }
            return Array(payload)
        }

        public static func store(sessionID: String, directory: String, password: [UInt8],
                                 timeout: TimeInterval = 2) -> Bool {
            guard !password.isEmpty, password.count <= maxPasswordBytes,
                  let path = socketPath(directory: directory, id: sessionID) else { return false }
            guard let fd = connect(path: path, timeout: timeout) else { return false }
            defer { close(fd) }
            let len = password.count
            let header = magic + [opPut, UInt8(len >> 8), UInt8(len & 0xff)]
            guard writeAll(fd, header), writeAll(fd, password) else { return false }
            guard let kind = readExact(fd, count: 1) else { return false }
            return kind[0] == replyOK
        }

        public static func forget(sessionID: String, directory: String, timeout: TimeInterval = 2) {
            guard let path = socketPath(directory: directory, id: sessionID) else { return }
            guard let fd = connect(path: path, timeout: timeout) else { return }
            defer { close(fd) }
            _ = writeAll(fd, magic + [opForget])
            _ = readExact(fd, count: 1)
        }
    }
}

private func prepareDirectory(_ dir: String) -> Bool {
    var st = stat()
    if lstat(dir, &st) == 0 {
        guard (st.st_mode & S_IFMT) == S_IFDIR, st.st_uid == getuid() else { return false }
        return chmod(dir, 0o700) == 0
    }
    return mkdir(dir, 0o700) == 0
}

private func connect(path: String, timeout: TimeInterval) -> Int32? {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { return nil }
    _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
    var tv = timeval(tv_sec: Int(timeout), tv_usec: 0)
    _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let copied = path.withCString { src -> Bool in
        withUnsafeMutableBytes(of: &addr.sun_path) { dest in
            guard let base = dest.baseAddress else { return false }
            strncpy(base.assumingMemoryBound(to: CChar.self), src, dest.count - 1)
            return true
        }
    }
    guard copied else { close(fd); return nil }
    let ok = withUnsafePointer(to: &addr) { ptr in
        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
    }
    guard ok == 0 else { close(fd); return nil }
    return fd
}

private func readExact(_ fd: Int32, count: Int) -> [UInt8]? {
    var buf = [UInt8](repeating: 0, count: count)
    var got = 0
    while got < count {
        let n = buf.withUnsafeMutableBytes { raw -> Int in
            Darwin.read(fd, raw.baseAddress!.advanced(by: got), count - got)
        }
        if n > 0 { got += n }
        else if n < 0 && errno == EINTR { continue }
        else { return nil }
    }
    return buf
}

private func writeAll(_ fd: Int32, _ bytes: [UInt8]) -> Bool {
    var sent = 0
    while sent < bytes.count {
        let n = bytes.withUnsafeBytes { raw -> Int in
            Darwin.write(fd, raw.baseAddress!.advanced(by: sent), bytes.count - sent)
        }
        if n > 0 { sent += n }
        else if n < 0 && errno == EINTR { continue }
        else { return false }
    }
    return true
}

private func writeReply(_ fd: Int32, _ kind: UInt8, payload: [UInt8]) {
    if payload.isEmpty {
        _ = writeAll(fd, [kind])
        return
    }
    let len = payload.count
    _ = writeAll(fd, [kind, UInt8(len >> 8), UInt8(len & 0xff)])
    _ = writeAll(fd, payload)
}
