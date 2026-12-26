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

    @Test func aHungNetstatTimesOutInsteadOfBlocking() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("stale-netstat-hang-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let path = dir.appendingPathComponent("netstat").path
        try "#!/bin/sh\nsleep 30\n".write(toFile: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
        let (reading, took) = await Self.timed { RemoteSessionProbe.run(netstat: path) }
        #expect(reading == nil)
        #expect(took < 15, "a hung netstat must time out")
    }

    /// Runs `body` on a thread of its own and times only the call. In a
    /// task, the time also held the wait for one of the pool's few threads
    /// (17 s on GitHub's runner for a call that gives up after 4), and the
    /// call kept that thread from the other tests.
    static func timed<T: Sendable>(_ body: @escaping @Sendable () -> T) async -> (T, TimeInterval) {
        await withCheckedContinuation { c in
            Thread {
                let started = Date()
                let result = body()
                c.resume(returning: (result, Date().timeIntervalSince(started)))
            }.start()
        }
    }
}
