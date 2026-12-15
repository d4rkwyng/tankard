import Foundation
import Testing
@testable import TankardCore

/// 0.9.16: a Restart of a connection-critical cask acts on the FULL remote
/// reading (an SSH peer counts) and an unreadable reading counts as remote.
struct StaleRestartProbeTests {
    static let sshNetstat = """
    tcp4       0      0  192.168.64.4.22        192.168.64.1.50122     ESTABLISHED
    tcp4       0      0  192.168.64.4.50301     17.253.144.10.443      ESTABLISHED
    """
    static let quietNetstat = """
    tcp4       0      0  192.168.64.4.50301     17.253.144.10.443      ESTABLISHED
    """
    static let consoleUser = GUISession.Facts(uid: 501, euid: 501, consoleUID: 501, hasGraphicAccess: true)

    @Test func anSSHPeerIsRemoteForARestartEvenWhereTheConsoleFilterDropsIt() {
        let seen = RemoteSessionProbe.parse(netstat: Self.sshNetstat)
        #expect(!RemoteSessionProbe.consoleDriven(seen, gui: Self.consoleUser).isRemote, "the console filter drops plain SSH")
        #expect(RemoteSessionProbe.restartGuard(seen).isRemote)
    }

    @Test func anUnreadableReadingCountsAsRemoteAndNobodyDoesNot() {
        #expect(RemoteSessionProbe.restartGuard(nil).isRemote)
        #expect(!RemoteSessionProbe.restartGuard(RemoteSessionProbe.parse(netstat: Self.quietNetstat)).isRemote)
        #expect(!RemoteSessionProbe.restartGuard(RemoteSession.none).isRemote)
    }
}
