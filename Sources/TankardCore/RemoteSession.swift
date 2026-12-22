import Darwin
import Foundation
import Security

/// 0.9.10: is someone connected to this Mac from elsewhere (SSH or Screen
/// Sharing)? Read with no special privileges from `netstat -an -p tcp`: an
/// ESTABLISHED socket whose local port is 22 (sshd) or 5900 (Screen Sharing)
/// and whose foreign address isn't this Mac. A peer in Tailscale's
/// 100.64.0.0/10 is flagged `viaTailscale`.
///
/// 0.9.12: `parse` still reports every peer, but what the app acts on is
/// `RemoteSessionProbe.consoleDriven`: a plain SSH login does not drive the
/// GUI, so while Tankard runs in the console user's own desktop session only
/// Screen Sharing peers count as remote.
///
/// Heuristic by design: other remote tools (AnyDesk, Parsec, Tailscale SSH
/// handled by tailscaled) use their own ports and are not seen here; the
/// connection-critical list covers those by app. Unreadable output means
/// "unknown", which the caller treats as not remote (it never blocks).
public struct RemoteSession: Equatable, Sendable {
    public enum Service: String, Sendable { case ssh, screenSharing }

    public struct Peer: Equatable, Sendable {
        public var service: Service
        public var address: String
        public var viaTailscale: Bool
        public init(service: Service, address: String, viaTailscale: Bool) {
            self.service = service
            self.address = address
            self.viaTailscale = viaTailscale
        }
    }

    public var peers: [Peer]
    public init(peers: [Peer] = []) { self.peers = peers }

    public static let none = RemoteSession()
    public var isRemote: Bool { !peers.isEmpty }
    public var viaTailscale: Bool { peers.contains { $0.viaTailscale } }
}

public enum RemoteSessionProbe {
    /// Local ports whose ESTABLISHED sockets mean a remote session.
    static let ports: [String: RemoteSession.Service] = ["22": .ssh, "5900": .screenSharing]

    /// Pure: the session `netstat -an -p tcp` output describes.
    public static func parse(netstat output: String) -> RemoteSession {
        var peers: [RemoteSession.Peer] = []
        for line in output.split(whereSeparator: \.isNewline) {
            let f = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            // tcp4  0  0  local  foreign  ESTABLISHED
            guard f.count >= 6, f[0].hasPrefix("tcp"), f[5] == "ESTABLISHED",
                  let local = splitPort(f[3]), let service = ports[local.port] else { continue }
            // 0.9.12: the row is ESTABLISHED on port 22 or 5900, so it is a
            // peer unless the foreign side is clearly this Mac. A foreign
            // field that can't be read (netstat cuts long IPv6 addresses to
            // 22 characters and keeps the port, as the VM capture in the
            // tests shows; anything else odd) is an unknown remote peer, never
            // a reason to drop the row.
            let address: String
            if let foreign = splitPort(f[4]) {
                if isThisMac(foreign.address) { continue }
                address = foreign.address
            } else {
                if looksLikeThisMac(f[4]) { continue }
                address = f[4]
            }
            let peer = RemoteSession.Peer(service: service, address: address,
                                          viaTailscale: isTailscale(address))
            if !peers.contains(peer) { peers.append(peer) }
        }
        return RemoteSession(peers: peers)
    }

    /// "192.168.1.9.51234" is address 192.168.1.9, port 51234; IPv6 the same
    /// ("fe80::1%en0.51234"); an IPv4-mapped IPv6 address loses its prefix.
    static func splitPort(_ s: String) -> (address: String, port: String)? {
        guard let dot = s.lastIndex(of: "."), dot != s.startIndex else { return nil }
        var address = String(s[..<dot])
        let port = String(s[s.index(after: dot)...])
        guard !port.isEmpty, port.allSatisfy(\.isNumber) else { return nil }
        if address.lowercased().hasPrefix("::ffff:") { address = String(address.dropFirst(7)) }
        return (address, port)
    }

    /// Loopback and the unspecified address: a connection from this Mac itself.
    static func isThisMac(_ address: String) -> Bool {
        address.hasPrefix("127.") || address == "::1" || address == "*" || address == "::" || address == "0.0.0.0"
    }

    /// An unreadable foreign field that is still clearly this Mac: 127.x or
    /// ::1 (with or without a port), or netstat's own "*.*".
    static func looksLikeThisMac(_ raw: String) -> Bool {
        let r = raw.lowercased()
        return r.hasPrefix("127.") || r == "::1" || r.hasPrefix("::1.") || r.hasPrefix("::ffff:127.") || r == "*.*"
    }

    /// 100.64.0.0/10 (carrier-grade NAT space, what Tailscale hands out), and
    /// Tailscale's IPv6 range fd7a:115c:a1e0::/48 (the IPv6 range is from
    /// Tailscale's documentation, not checked on a live tailnet).
    public static func isTailscale(_ address: String) -> Bool {
        let parts = address.split(separator: ".")
        if parts.count == 4, parts[0] == "100", let second = Int(parts[1]) { return (64...127).contains(second) }
        return address.lowercased().hasPrefix("fd7a:115c:a1e0:")
    }

    /// 0.9.12: the peers that can be driving this GUI session. Pure.
    ///
    /// A plain SSH login (an automation agent over the tailnet, say) gives
    /// its peer a shell, not the screen, so while Tankard runs in the console
    /// user's own graphic session (`GUISession.allowsNoQuit`: the real and
    /// effective user is the owner of /dev/console, not root, and the
    /// security session has graphic access) SSH peers are dropped. A Screen
    /// Sharing peer (port 5900) connects to the console session, so it stays.
    /// One exception: Screen Sharing tunnelled over SSH (`ssh -L 5900:...`)
    /// reaches screensharingd from sshd on loopback, which `parse` rightly
    /// ignores as this Mac itself; `loopbackViewer` says such a connection
    /// exists, and then the SSH peers stay as the reason it is remote.
    /// Anything else is ambiguous (Tankard runs as another user, as root,
    /// outside a graphic session, or the console owner can't be read) and
    /// keeps every peer: the conservative, remote-safe direction.
    public static func consoleDriven(_ session: RemoteSession, gui: GUISession.Facts,
                                     loopbackViewer: Bool = false) -> RemoteSession {
        guard GUISession.allowsNoQuit(gui) else { return session }
        return RemoteSession(peers: session.peers.filter { $0.service == .screenSharing || loopbackViewer })
    }

    /// Pure: is there an ESTABLISHED connection whose local port is 5900 and
    /// whose foreign address is this Mac (a viewer arriving through a tunnel)?
    /// netstat lists a tunnelled pair as two rows, `127.0.0.1.5900` to
    /// `127.0.0.1.<p>` and the reverse; the first is the one matched.
    public static func hasLoopbackViewer(netstat output: String) -> Bool {
        for line in output.split(whereSeparator: \.isNewline) {
            let f = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard f.count >= 6, f[0].hasPrefix("tcp"), f[5] == "ESTABLISHED",
                  let local = splitPort(f[3]), let foreign = splitPort(f[4]),
                  local.port == "5900", isThisMac(foreign.address) else { continue }
            return true
        }
        return false
    }

    /// What the app acts on: netstat read through `consoleDriven`. nil when
    /// netstat can't be read (not remote).
    public static func runForConsole(gui: @autoclosure () -> GUISession.Facts = GUISession.current()) -> RemoteSession? {
        guard let text = netstatText() else { return nil }
        return consoleDriven(parse(netstat: text), gui: gui(), loopbackViewer: hasLoopbackViewer(netstat: text))
    }

    /// 0.9.16: what a Restart of a connection-critical cask acts on: the FULL
    /// reading (SSH peers included, never `consoleDriven`), and an unreadable
    /// reading counts as remote (a peer of unknown address), never as nobody.
    public static func restartGuard(_ reading: RemoteSession?) -> RemoteSession {
        reading ?? RemoteSession(peers: [.init(service: .ssh, address: "unreadable", viaTailscale: false)])
    }

    /// Runs netstat (no privileges needed). nil when it can't be read: the
    /// caller treats that as not remote.
    public static func run(netstat path: String = "/usr/sbin/netstat") -> RemoteSession? {
        netstatText(path).map { parse(netstat: $0) }
    }

    static func netstatText(_ path: String = "/usr/sbin/netstat", timeout: TimeInterval = 3) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = ["-an", "-p", "tcp"]
        p.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL": "C"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        // Read while the process runs. Waiting for exit first deadlocks once
        // netstat fills the pipe, and a hung netstat must not stall the caller.
        let box = NetstatRead()
        let reader = Thread {
            box.data = out.fileHandleForReading.readDataToEndOfFile()
        }
        reader.start()
        let deadline = Date().addingTimeInterval(timeout)
        while p.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.02) }
        if p.isRunning { p.terminate() }
        p.waitUntilExit()
        let joinDeadline = Date().addingTimeInterval(1)
        while !box.done && Date() < joinDeadline { Thread.sleep(forTimeInterval: 0.01) }
        guard p.terminationStatus == 0, let data = box.data,
              let text = String(data: data, encoding: .utf8), !text.isEmpty else { return nil }
        return text
    }

    private final class NetstatRead: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: Data?
        var data: Data? {
            get { lock.lock(); defer { lock.unlock() }; return stored }
            set { lock.lock(); stored = newValue; lock.unlock() }
        }
        var done: Bool { data != nil }
    }
}

/// 0.9.10: whether Tankard runs in the user's own GUI (Aqua) session, as
/// the console user and not as root. brew's `--no-quit` is passed only then:
/// the pkg installer has to be able to quit and reopen the app, and over
/// plain ssh (no graphic access) the pkg's quit fails and brew reverts the
/// upgrade (measured on macOS 15.7.7 with tailscale-app 1.104.5 to 1.106.3).
public enum GUISession {
    public struct Facts: Equatable, Sendable {
        public var uid: UInt32
        public var euid: UInt32
        /// The owner of /dev/console: the user at the screen. nil: unknown.
        public var consoleUID: UInt32?
        /// The security session's `sessionHasGraphicAccess` attribute.
        public var hasGraphicAccess: Bool
        public init(uid: UInt32, euid: UInt32, consoleUID: UInt32?, hasGraphicAccess: Bool) {
            self.uid = uid
            self.euid = euid
            self.consoleUID = consoleUID
            self.hasGraphicAccess = hasGraphicAccess
        }
    }

    /// Never root, the effective user is the real user, that user is the
    /// console user, and the session has graphic access.
    public static func allowsNoQuit(_ f: Facts) -> Bool {
        f.euid != 0 && f.uid != 0 && f.uid == f.euid && f.consoleUID == f.uid && f.hasGraphicAccess
    }

    public static func current() -> Facts {
        var st = stat()
        let console: UInt32? = stat("/dev/console", &st) == 0 ? UInt32(st.st_uid) : nil
        var id: SecuritySessionId = 0
        var attrs: SessionAttributeBits = []
        let rc = SessionGetInfo(SecuritySessionId(bitPattern: -1), &id, &attrs)
        return Facts(uid: UInt32(getuid()), euid: UInt32(geteuid()), consoleUID: console,
                     hasGraphicAccess: rc == 0 && attrs.contains(.sessionHasGraphicAccess))
    }
}
