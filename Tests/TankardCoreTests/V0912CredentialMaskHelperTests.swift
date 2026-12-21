import Foundation
import Testing
@testable import TankardCore

// 0.9.12: the shared mask's own contract: the sed form used by the Quit
// Anyway reader applies the same rules as the Swift mask, and the reader
// with a log is that sed.
struct V0912CredentialMaskHelperTests {
    @Test func sedFormMatchesTheSwiftMask() throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: StreamingProcessRunner.maskingReaderPath)
        p.arguments = CredentialMask.sedArguments
        #expect(!CredentialMask.sedArguments.contains { $0.hasPrefix("-i") || $0.hasPrefix("-I") }, "never in place")
        p.environment = [:]
        let input = Pipe(), output = Pipe()
        p.standardInput = input
        p.standardOutput = output
        try p.run()
        let lines = V0912CredentialMaskCoreTests.cases.map { $0.0 }
            + ["==> Upgrading xz 5.4.6 -> 5.6.2", "plain line", "https://github.com/Homebrew/brew", "sudo -u root /bin/rm -f /tmp/x",
               "Failed to connect to alice:s3cret@proxy.corp:8080",
               "Using proxy http://bob:hunter2@[2001:db8::1]:8080"]
        input.fileHandleForWriting.write(Data((lines.joined(separator: "\n") + "\n").utf8))
        try input.fileHandleForWriting.close()
        let out = output.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        #expect(p.terminationStatus == 0)
        let got = String(decoding: out, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false).dropLast().map(String.init)
        #expect(got == lines.map { CredentialMask.text($0) })
        #expect(!got.joined().contains(V0912CredentialMaskCoreTests.secret))
    }

    @Test func readerWithALogIsTheMaskingSed() throws {
        #expect(StreamingProcessRunner.readerArguments(log: nil) == ["/bin/cat"])
        #expect(StreamingProcessRunner.readerArguments(log: "/tmp/x.log") == ["/usr/bin/sed"] + CredentialMask.sedArguments)
        var fds: [Int32] = [0, 0]
        #expect(pipe(&fds) == 0)
        let log = FileManager.default.temporaryDirectory.appendingPathComponent("v0912-name-\(UUID().uuidString).log").path
        defer { try? FileManager.default.removeItem(atPath: log) }
        let reader = try #require(StreamingProcessRunner.spawnReader(fd: fds[0], log: log))
        close(fds[0])
        #expect(SystemProcessTable().info(reader)?.name == "sed", "handOff's check")
        close(fds[1])
        var st: Int32 = 0
        #expect(waitpid(reader, &st, 0) == reader)
    }
}
