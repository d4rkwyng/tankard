import Testing
@testable import TankardCore

/// 0.9.10: who is connected to this Mac (netstat parsing) and whether
/// Tankard runs in the user's GUI session (the `--no-quit` guard).
struct V0910RemoteSessionTests {
    static let header = """
    Active Internet connections (including servers)
    Proto Recv-Q Send-Q  Local Address          Foreign Address        (state)
    """

    @Test func anSshPeerIsRemote() {
        let out = Self.header + """

        tcp4       0      0  192.168.64.4.22        192.168.64.1.50122     ESTABLISHED
        tcp4       0      0  192.168.64.4.50301     17.253.144.10.443      ESTABLISHED
        tcp4       0      0  *.22                   *.*                    LISTEN
        """
        let s = RemoteSessionProbe.parse(netstat: out)
        #expect(s.isRemote && !s.viaTailscale)
        #expect(s.peers == [.init(service: .ssh, address: "192.168.64.1", viaTailscale: false)])
    }

    @Test func screenSharingAndTailscalePeersAreFlagged() {
        let out = Self.header + """

        tcp4       0      0  100.89.204.83.5900     100.101.2.3.61000      ESTABLISHED
        tcp6       0      0  fd7a:115c:a1e0::1.22   fd7a:115c:a1e0::9.40001 ESTABLISHED
        tcp4       0      0  192.168.1.5.5900       192.168.1.9.60000      ESTABLISHED
        """
        let s = RemoteSessionProbe.parse(netstat: out)
        #expect(s.peers.map(\.service) == [.screenSharing, .ssh, .screenSharing])
        #expect(s.peers.map(\.viaTailscale) == [true, true, false])
        #expect(s.viaTailscale)
    }

    @Test func loopbackListenersAndOtherPortsAreNotRemote() {
        let out = Self.header + """

        tcp4       0      0  127.0.0.1.22           127.0.0.1.50000        ESTABLISHED
        tcp6       0      0  ::1.5900               ::1.50001              ESTABLISHED
        tcp4       0      0  10.0.0.2.2222          10.0.0.9.50002         ESTABLISHED
        tcp4       0      0  10.0.0.2.22            10.0.0.9.50003         TIME_WAIT
        tcp4       0      0  10.0.0.2.50004         10.0.0.9.22            ESTABLISHED
        garbage line
        """
        #expect(RemoteSessionProbe.parse(netstat: out) == .none)
        #expect(RemoteSessionProbe.parse(netstat: "") == .none)
    }

    @Test func tailscaleRangeIsCgnat() {
        #expect(RemoteSessionProbe.isTailscale("100.64.0.1") && RemoteSessionProbe.isTailscale("100.127.255.254"))
        #expect(!RemoteSessionProbe.isTailscale("100.63.255.255") && !RemoteSessionProbe.isTailscale("100.128.0.1"))
        #expect(!RemoteSessionProbe.isTailscale("10.64.0.1") && !RemoteSessionProbe.isTailscale("192.168.1.1"))
        #expect(RemoteSessionProbe.isTailscale("fd7a:115c:a1e0::5"))
    }

    @Test func mappedAddressesLoseTheirPrefix() {
        let out = Self.header + "\ntcp46      0      0  ::ffff:192.168.0.2.22   ::ffff:100.70.1.1.55555  ESTABLISHED"
        #expect(RemoteSessionProbe.parse(netstat: out).peers == [.init(service: .ssh, address: "100.70.1.1", viaTailscale: true)])
    }

    /// `--no-quit` only in the user's own GUI session: never root, never
    /// over ssh (no graphic access), never as a user who isn't at the screen.
    @Test func noQuitGuardNeedsTheConsoleUsersGuiSession() {
        let ok = GUISession.Facts(uid: 501, euid: 501, consoleUID: 501, hasGraphicAccess: true)
        #expect(GUISession.allowsNoQuit(ok))
        var f = ok; f.hasGraphicAccess = false
        #expect(!GUISession.allowsNoQuit(f), "plain ssh: no graphic access")
        f = ok; f.consoleUID = 502
        #expect(!GUISession.allowsNoQuit(f), "another user is at the screen")
        f = ok; f.consoleUID = nil
        #expect(!GUISession.allowsNoQuit(f), "console unknown")
        f = ok; f.euid = 0
        #expect(!GUISession.allowsNoQuit(f), "effective root")
        f = .init(uid: 0, euid: 0, consoleUID: 0, hasGraphicAccess: true)
        #expect(!GUISession.allowsNoQuit(f), "root, even at the console")
        f = ok; f.euid = 502
        #expect(!GUISession.allowsNoQuit(f), "setuid to another user")
    }

    // MARK: 0.9.12: a plain SSH login doesn't drive the GUI

    static let console = GUISession.Facts(uid: 501, euid: 501, consoleUID: 501, hasGraphicAccess: true)
    static let sshOnly = Self.header + "\ntcp4  0  0  100.89.204.83.22  100.70.1.1.50122  ESTABLISHED"
    static let viewer = Self.header + "\ntcp4  0  0  100.89.204.83.5900  100.70.1.2.61000  ESTABLISHED"

    @Test func sshOnlyWithLocalConsoleIsLocal() {
        let seen = RemoteSessionProbe.parse(netstat: Self.sshOnly)
        #expect(seen.isRemote, "parse still reports the raw peer")
        #expect(RemoteSessionProbe.consoleDriven(seen, gui: Self.console) == .none)
    }

    @Test func screenSharingViewerOnTheConsoleIsRemote() {
        let seen = RemoteSessionProbe.parse(netstat: Self.viewer)
        let s = RemoteSessionProbe.consoleDriven(seen, gui: Self.console)
        #expect(s.isRemote && s.viaTailscale)
        #expect(s.peers.map(\.service) == [.screenSharing])
    }

    @Test func sshPlusViewerKeepsOnlyTheViewer() {
        let both = RemoteSessionProbe.parse(netstat: Self.sshOnly + "\ntcp4  0  0  100.89.204.83.5900  100.70.1.2.61000  ESTABLISHED")
        #expect(both.peers.count == 2)
        let s = RemoteSessionProbe.consoleDriven(both, gui: Self.console)
        #expect(s.peers.map(\.service) == [.screenSharing])
    }

    /// Every case where Tankard can't show it is the console user's own
    /// graphic session keeps the SSH peer: the conservative direction.
    @Test func ambiguousFactsStayRemoteSafe() {
        let seen = RemoteSessionProbe.parse(netstat: Self.sshOnly)
        var f = Self.console; f.hasGraphicAccess = false
        #expect(RemoteSessionProbe.consoleDriven(seen, gui: f) == seen, "run over ssh itself")
        f = Self.console; f.consoleUID = 502
        #expect(RemoteSessionProbe.consoleDriven(seen, gui: f) == seen, "another user at the screen")
        f = Self.console; f.consoleUID = nil
        #expect(RemoteSessionProbe.consoleDriven(seen, gui: f) == seen, "console owner unknown")
        f = Self.console; f.euid = 0
        #expect(RemoteSessionProbe.consoleDriven(seen, gui: f) == seen, "root")
        #expect(RemoteSessionProbe.consoleDriven(.none, gui: f) == .none)
    }

    // Screen Sharing tunnelled over SSH: sshd connects to 5900 on loopback.
    static let tunnel = Self.sshOnly + """

    tcp4  0  0  127.0.0.1.5900   127.0.0.1.52311  ESTABLISHED
    tcp4  0  0  127.0.0.1.52311  127.0.0.1.5900   ESTABLISHED
    """

    @Test func tunnelledViewerPlusSshIsRemote() {
        let seen = RemoteSessionProbe.parse(netstat: Self.tunnel)
        let viewer = RemoteSessionProbe.hasLoopbackViewer(netstat: Self.tunnel)
        #expect(viewer)
        let s = RemoteSessionProbe.consoleDriven(seen, gui: Self.console, loopbackViewer: viewer)
        #expect(s.isRemote && s.viaTailscale)
        #expect(s.peers.map(\.service) == [.ssh], "the SSH peer stays as the reason")
    }

    @Test func sshAloneStaysLocalWithoutALoopbackViewer() {
        #expect(!RemoteSessionProbe.hasLoopbackViewer(netstat: Self.sshOnly))
        let s = RemoteSessionProbe.consoleDriven(RemoteSessionProbe.parse(netstat: Self.sshOnly), gui: Self.console,
                                                 loopbackViewer: RemoteSessionProbe.hasLoopbackViewer(netstat: Self.sshOnly))
        #expect(s == .none)
    }

    @Test func loopbackViewerWithoutSshIsLocal() {
        let out = Self.header + "\ntcp4  0  0  127.0.0.1.5900  127.0.0.1.52311  ESTABLISHED"
        let viewer = RemoteSessionProbe.hasLoopbackViewer(netstat: out)
        #expect(viewer)
        #expect(RemoteSessionProbe.consoleDriven(RemoteSessionProbe.parse(netstat: out), gui: Self.console, loopbackViewer: viewer) == .none)
        #expect(!RemoteSessionProbe.hasLoopbackViewer(netstat: Self.header + "\ntcp4  0  0  127.0.0.1.5900  *.*  LISTEN"))
        #expect(!RemoteSessionProbe.hasLoopbackViewer(netstat: Self.header + "\ntcp4  0  0  127.0.0.1.52311  127.0.0.1.5900  ESTABLISHED"),
                "only the 5900 side's own row is matched")
    }
}
