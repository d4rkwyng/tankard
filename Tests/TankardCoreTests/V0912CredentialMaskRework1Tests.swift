import Foundation
import Testing
@testable import TankardCore

// 0.9.12 cred-mask rework 1 (second-family review): a credential in an
// Intelbrew remote the user set (HOMEBREW_BREW_GIT_REMOTE /
// HOMEBREW_CORE_GIT_REMOTE in the fork's own spelling) is masked in the
// report Tankard writes, while brew still gets it as set; and a token
// parameter's value ends at `;`. Only APIs that predate the rework.
struct V0912CredentialMaskRework1Tests {
    static let secret = "S3CRET-MARKER-0912R"
    static let brewFork = "ssh://alice:\(secret)@github.com/d4rkwyng/brew.git"
    static let coreFork = "ssh://alice:\(secret)@github.com/d4rkwyng/intelbrew-core.git"

    /// Intelbrew detected from HOMEBREW_CORE_GIT_REMOTE; both remotes are the
    /// forks in an ssh spelling with a password, so detection keeps them as
    /// the values brew gets. The git origins are plain.
    static func client() -> (BrewClient, FakeRunner) {
        let runner = FakeRunner { exe, args in
            if exe.hasSuffix("brew") { return ok(try! Fixture.data("sonoma-intelbrew-info")) }
            let rest = Array(args.dropFirst(2))
            switch rest {
            case ["config", "--get", "remote.origin.url"]: return ok("https://github.com/Homebrew/homebrew-core\n")
            case ["describe", "--tags"], ["describe", "--tags", "--exact-match", "HEAD"]: return ok("7.0.14\n")
            default: return failed
            }
        }
        let installation = BrewInstallation(brewPath: "/opt/homebrew/bin/brew", prefix: "/opt/homebrew", repository: "/opt/homebrew")
        let client = BrewClient(installation: installation, runner: runner,
                                sources: EnvironmentSources(process: ["HOME": "/Users/x",
                                                                      Intelbrew.coreRemoteKey: coreFork,
                                                                      Intelbrew.brewRemoteKey: brewFork],
                                                            shellProfiles: []),
                                fileExists: { _ in true })
        return (client, runner)
    }

    /// GUARD: masking never reaches execution. The environment brew runs
    /// with, built from a report decoded from JSON (status.json, the cache
    /// the app shows first), is the one live detection gives, byte for
    /// byte, with the remotes as the user set them.
    @Test func brewGetsTheLiveRemoteEvenFromADecodedReport() async throws {
        let (client, _) = Self.client()
        let live = await client.detectIntelbrew()
        #expect(live.detected)
        let report = try await client.status(detection: live)
        let decoded = try StatusReport.jsonDecoder().decode(StatusReport.self, from: try StatusReport.jsonEncoder().encode(report))
        for readOnly in [true, false] {
            let fromLive = client.environment(for: live, readOnly: readOnly)
            let fromDecoded = client.environment(for: decoded.intelbrew, readOnly: readOnly)
            #expect(fromLive[Intelbrew.brewRemoteKey] == Self.brewFork)
            #expect(fromLive[Intelbrew.coreRemoteKey] == Self.coreFork)
            #expect(fromDecoded == fromLive, "a decoded report gives brew the real remotes")
        }
    }

    /// tank-astra-10 (rework, item 1): `tankard status --json` (and the
    /// status.json the app writes with the same encoder) holds no credential
    /// from an Intelbrew remote, `env` included.
    @Test func credentialedIntelbrewRemoteIsMaskedInJSON() async throws {
        let (client, _) = Self.client()
        let report = try await client.status()
        #expect(report.intelbrew.env[Intelbrew.brewRemoteKey] == Self.brewFork, "in memory: as brew gets it")
        let json = String(decoding: try StatusReport.jsonEncoder().encode(report), as: UTF8.self)
        #expect(json.contains("ssh://•••@github.com/d4rkwyng/brew.git"), "the remote is there, masked")
        #expect(!json.contains(Self.secret), "status --json")
    }

    static let semicolonCases: [(String, String)] = [
        ("https://example.com/path?token=abc;foo=1", "https://example.com/path?token=•••;foo=1"),
        ("https://example.com/path;token=abc;foo=1", "https://example.com/path;token=•••;foo=1"),
        ("https://example.com/p?a=1&sig=\(secret);v=2&x=y", "https://example.com/p?a=1&sig=•••;v=2&x=y"),
    ]

    /// Item 3: `;` starts a parameter, so it ends a value too (Swift/ICU).
    @Test func tokenParamValueEndsAtSemicolon() {
        for (raw, want) in Self.semicolonCases {
            #expect(CredentialMask.text(raw) == want, "\(raw)")
            #expect(ProxySettings.maskText(raw) == want, "\(raw)")
        }
    }

    /// Item 3, the sed form (the Quit Anyway reader): the same, directly,
    /// and the same as the Swift mask.
    @Test func sedTokenParamValueEndsAtSemicolon() throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/sed")
        p.arguments = CredentialMask.sedArguments
        p.environment = [:]
        let input = Pipe(), output = Pipe()
        p.standardInput = input
        p.standardOutput = output
        try p.run()
        let lines = Self.semicolonCases.map { $0.0 }
        input.fileHandleForWriting.write(Data((lines.joined(separator: "\n") + "\n").utf8))
        try input.fileHandleForWriting.close()
        let out = output.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        #expect(p.terminationStatus == 0)
        let got = String(decoding: out, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false).dropLast().map(String.init)
        #expect(got == Self.semicolonCases.map { $0.1 }, "sed")
        #expect(got == lines.map { CredentialMask.text($0) }, "sed and Swift agree")
    }
}
