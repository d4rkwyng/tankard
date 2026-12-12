import Foundation
import Testing
@testable import TankardCore

// 0.9.12 (tank-astra-09/10/12/81/87/88): credentials never reach a file
// Tankard writes. Core side: the shared mask and its sed form, the Quit
// Anyway reader that writes upgrade.log after Tankard quits, and the fork
// remotes and Intelbrew values in status.json and `tankard status`. Only
// APIs that predate the fix, so these run (and fail) on the base too; the
// helper's own tests are in V0912CredentialMaskHelperTests.
struct V0912CredentialMaskCoreTests {
    static let secret = "S3CRET-MARKER-0912"

    /// Each shape, masked, with the line around it left as it was.
    static let cases: [(String, String)] = [
        ("==> Tapping me/tools from https://alice:\(secret)@git.example.com/me/tools.git",
         "==> Tapping me/tools from https://•••@git.example.com/me/tools.git"),
        ("git clone https://\(secret)@github.com/me/homebrew-tools",
         "git clone https://•••@github.com/me/homebrew-tools"),
        ("curl https://dl.example.com/x.dmg?access_token=\(secret)&v=2",
         "curl https://dl.example.com/x.dmg?access_token=•••&v=2"),
        ("https://s3.example.com/b.tgz?X-Amz-Credential=\(secret)&X-Amz-Signature=\(secret)",
         "https://s3.example.com/b.tgz?X-Amz-Credential=•••&X-Amz-Signature=•••"),
        ("> Authorization: Bearer \(secret)", "> Authorization: Bearer •••"),
        ("--header 'Authorization: token \(secret)'", "--header 'Authorization: token •••'"),
        ("Private-Token: \(secret)", "Private-Token: •••"),
        ("curl -u alice:\(secret) https://example.com/f", "curl -u ••• https://example.com/f"),
        ("curl --user=alice:\(secret) https://example.com/f", "curl --user=••• https://example.com/f"),
        ("token ghp_\(String(repeating: "a", count: 36)) used", "token ••• used"),
        ("HOMEBREW_GITHUB_API_TOKEN=\(secret) brew update", "HOMEBREW_GITHUB_API_TOKEN=••• brew update"),
        ("export NPM_PASSWORD=\(secret)", "export NPM_PASSWORD=•••"),
        // Rework 1: `;` ends a token parameter's value as well as starting one.
        ("https://example.com/path?token=\(secret);foo=1", "https://example.com/path?token=•••;foo=1"),
    ]

    @Test func everyShapeIsMasked() {
        // ProxySettings.maskText: every writer's mask (LogFile, History's
        // output tail, Health, the Auto-update log).
        for (raw, want) in Self.cases {
            #expect(ProxySettings.maskText(raw) == want, "\(raw)")
        }
    }

    @Test func ordinaryTextIsLeftAloneAndMaskingTwiceChangesNothing() {
        let plain = [
            "==> Upgrading xz 5.4.6 -> 5.6.2",
            "brew tap me/tools git@github.com:me/homebrew-tools.git",
            "https://github.com/Homebrew/brew",
            "https://ghcr.io/v2/homebrew/core/xz/blobs/sha256:abc?x=1",
            "Error: me/tools: not a valid tap name",
            "sudo -u root /bin/rm -f /tmp/x",
        ]
        for line in plain { #expect(ProxySettings.maskText(line) == line, "\(line)") }
        for (raw, _) in Self.cases {
            let once = ProxySettings.maskText(raw)
            #expect(ProxySettings.maskText(once) == once)
        }
    }

    /// tank-astra-12: after Quit Anyway, what brew prints reaches
    /// upgrade.log through the handed-off reader: masked.
    @Test func quitAnywayReaderWritesTheLogMasked() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("v0912-reader-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let log = dir.appendingPathComponent("upgrade.log").path
        var fds: [Int32] = [0, 0]
        #expect(pipe(&fds) == 0)
        let reader = try #require(StreamingProcessRunner.spawnReader(fd: fds[0], log: log))
        close(fds[0])
        let text = "==> Downloading https://alice:\(Self.secret)@dl.example.com/x.dmg?token=\(Self.secret)\nAuthorization: Bearer \(Self.secret)\n==> Done\n"
        _ = text.withCString { write(fds[1], $0, strlen($0)) }
        close(fds[1])
        var st: Int32 = 0
        let end = ContinuousClock.now + .seconds(20)
        var exited = false
        while ContinuousClock.now < end {
            if waitpid(reader, &st, WNOHANG) == reader { exited = true; break }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(exited, "EOF ends the reader")
        let written = try String(contentsOfFile: log, encoding: .utf8)
        #expect(!written.contains(Self.secret))
        #expect(written == "==> Downloading https://•••@dl.example.com/x.dmg?token=•••\nAuthorization: Bearer •••\n==> Done\n")
    }

    static let credOrigin = "https://alice:\(secret)@github.com/me/brew-private.git"

    /// tank-astra-10: a credential in Homebrew/brew's or homebrew/core's
    /// origin stays out of the report (status.json, `tankard status` and its
    /// --json), while ls-remote still gets the real remote.
    @Test func forkRemotesAreMaskedInTheReportButLsRemoteGetsTheRealOne() async throws {
        let runner = FakeRunner { exe, args in
            if exe.hasSuffix("brew") { return ok(try! Fixture.data("sonoma-intelbrew-info")) }
            let rest = Array(args.dropFirst(2))
            switch rest {
            case ["config", "--get", "remote.origin.url"]: return ok(Self.credOrigin + "\n")
            case ["describe", "--tags"], ["describe", "--tags", "--exact-match", "HEAD"]: return ok("7.0.14\n")
            default: return rest.first == "ls-remote" ? ok("abc\trefs/tags/7.0.14\n") : failed
            }
        }
        let installation = BrewInstallation(brewPath: "/opt/homebrew/bin/brew", prefix: "/opt/homebrew", repository: "/opt/homebrew")
        let client = BrewClient(installation: installation, runner: runner,
                                sources: EnvironmentSources(process: ["HOME": "/Users/x",
                                                                      Intelbrew.coreRemoteKey: Intelbrew.coreRemote,
                                                                      Intelbrew.brewRemoteKey: Self.credOrigin],
                                                            shellProfiles: []),
                                fileExists: { _ in true })
        let report = try await client.status(checkRemote: true)
        let lsRemote = runner.calls.map(\.arguments).filter { $0.contains("ls-remote") }
        #expect(lsRemote.count == 1 && lsRemote.first?.last == Self.credOrigin, "the command run keeps its remote")
        #expect(report.fork.brewOrigin == "https://•••@github.com/me/brew-private.git")
        #expect(report.fork.coreOrigin == "https://•••@github.com/me/brew-private.git")
        #expect(report.intelbrew.found[Intelbrew.brewRemoteKey]?.value == Self.credOrigin, "in memory: as set")
        let json = String(decoding: try StatusReport.jsonEncoder().encode(report), as: UTF8.self)
        #expect(json.contains("brew-private"))
        #expect(!json.contains(Self.secret), "status.json / --json")
        let text = TextReport.render(report, filter: nil)
        #expect(text.contains("brew-private"))
        #expect(!text.contains(Self.secret), "tankard status")
        #expect(!report.warnings.joined().contains(Self.secret))
    }

    /// The Intelbrew values are masked when written, `env` included (rework
    /// 1: brew's environment is built from the live settings, never from a
    /// written report; see V0912CredentialMaskRework1Tests).
    @Test func intelbrewValuesAreMaskedWhenWritten() throws {
        let sshFork = "ssh://git@github.com/d4rkwyng/brew.git"
        let d = IntelbrewDetection(detected: true, reasons: ["\(Intelbrew.coreRemoteKey) set in ~/.zshenv"],
                                   env: [Intelbrew.brewRemoteKey: sshFork],
                                   found: [Intelbrew.coreRemoteKey: EnvSetting(value: Self.credOrigin, source: "~/.zshenv")])
        let data = try StatusReport.jsonEncoder().encode(d)
        #expect(!String(decoding: data, as: UTF8.self).contains(Self.secret))
        let back = try StatusReport.jsonDecoder().decode(IntelbrewDetection.self, from: data)
        #expect(back.env == [Intelbrew.brewRemoteKey: "ssh://•••@github.com/d4rkwyng/brew.git"])
        #expect(back.found[Intelbrew.coreRemoteKey]?.value == "https://•••@github.com/me/brew-private.git")
        #expect(back.reasons == d.reasons)
    }

    /// brew's reason for a package it can't read is kept in status.json.
    @Test func unreadableReasonIsMasked() {
        let why = UnreadableKegs.reason(stderr: "Error: me/tools/x: fetch failed from https://alice:\(Self.secret)@git.example.com/x\n")
        #expect(why == "me/tools/x: fetch failed from https://•••@git.example.com/x")
    }
}
