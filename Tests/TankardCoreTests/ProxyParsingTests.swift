import Foundation
import Testing
@testable import TankardCore

/// Proxy URL parsing, pass-through, and credential masking: valid values,
/// IPv6, missing scheme, empty/malformed input, and brew.env overrides.
struct ProxyParsingTests {
    let arm = BrewInstallation(brewPath: "/opt/homebrew/bin/brew", prefix: "/opt/homebrew", repository: "/opt/homebrew")
    let none = IntelbrewDetection(detected: false, reasons: [], env: [:], found: [:])

    func build(process: [String: String] = ["HOME": "/h"], profile: [String: String] = [:],
               brewEnv: [String: String] = [:]) -> [String: String] {
        let sources = EnvironmentSources(process: process, shellProfiles: [("~/.zshrc", profile)],
                                         brewEnvFiles: brewEnv.isEmpty ? [] : [("~/.homebrew/brew.env", brewEnv)])
        return BrewEnvironment.build(installation: arm, sources: sources, intelbrew: none, readOnly: true)
    }

    @Test func parseValidAndMissingScheme() {
        let http = ProxySettings.parse("http://proxy.corp:8080")
        #expect(http?.scheme == "http" && http?.host == "proxy.corp" && http?.port == 8080)
        #expect(http?.hasCredentials == false)

        let bare = ProxySettings.parse("proxy.corp:8080")
        #expect(bare?.scheme == nil && bare?.host == "proxy.corp" && bare?.port == 8080)

        let socks = ProxySettings.parse("socks5h://proxy.corp:1080")
        #expect(socks?.scheme == "socks5h" && socks?.port == 1080)

        let creds = ProxySettings.parse("http://user:p:ass@proxy.corp:8080")
        #expect(creds?.user == "user" && creds?.password == "p:ass" && creds?.host == "proxy.corp")

        let atInPass = ProxySettings.parse("http://user:p@ss@proxy.corp:8080")
        #expect(atInPass?.user == "user" && atInPass?.password == "p@ss" && atInPass?.host == "proxy.corp")
    }

    @Test func parseIPv6BracketedHosts() {
        let plain = ProxySettings.parse("http://[::1]:8080")
        #expect(plain?.ipv6 == true && plain?.host == "::1" && plain?.port == 8080)

        let creds = ProxySettings.parse("http://user:secret@[2001:db8::1]:8080")
        #expect(creds?.user == "user" && creds?.password == "secret")
        #expect(creds?.ipv6 == true && creds?.host == "2001:db8::1" && creds?.port == 8080)

        let zone = ProxySettings.parse("http://[fe80::1%en0]:3128")
        #expect(zone?.host == "fe80::1%en0" && zone?.port == 3128)

        let noPort = ProxySettings.parse("socks5://[::1]")
        #expect(noPort?.host == "::1" && noPort?.port == nil && noPort?.ipv6 == true)
    }

    @Test func parseRejectsEmptyAndMalformedWithoutCrashing() {
        #expect(ProxySettings.parse("") == nil)
        #expect(ProxySettings.parse("   ") == nil)
        #expect(ProxySettings.parse("\n") == nil)
        #expect(ProxySettings.parse("http://") == nil)
        #expect(ProxySettings.parse("http://[::1") == nil)
        #expect(ProxySettings.parse("http://proxy:0") == nil)
        #expect(ProxySettings.parse("http://proxy:99999") == nil)
        #expect(ProxySettings.parse("http://proxy:notaport") == nil)
        #expect(ProxySettings.parse("http://user:pass@") == nil)
        #expect(ProxySettings.passableValue("") == nil)
        #expect(ProxySettings.passableValue("  \t") == nil)
        #expect(ProxySettings.passableValue("http://proxy:8080\u{0007}") == nil)
        #expect(ProxySettings.passableValue("  http://proxy:8080  ") == "http://proxy:8080")
    }

    @Test(arguments: [
        ("http://user:pass@proxy:8080", "http://•••@proxy:8080"),
        ("http://user:p@ss@proxy:8080", "http://•••@proxy:8080"),
        ("http://user:p:ass@proxy:8080", "http://•••@proxy:8080"),
        ("http://user:p/ss@proxy:8080", "http://•••@proxy:8080"),
        ("http://user:pass@[::1]:8080", "http://•••@[::1]:8080"),
        ("http://user:p@ss@[2001:db8::1]:8080", "http://•••@[2001:db8::1]:8080"),
        ("https://user:secret@[::1]", "https://•••@[::1]"),
        ("user:pass@proxy:8080", "•••@proxy:8080"),
        ("user:pass@[::1]:8080", "•••@[::1]:8080"),
        ("socks5h://alice@proxy:1080", "socks5h://•••@proxy:1080"),
        ("http://[::1]:8080", "http://[::1]:8080"),
        ("http://proxy:8080/path@x", "http://proxy:8080/path@x"),
        ("localhost,.corp,::1,[::1]", "localhost,.corp,::1,[::1]"),
        ("", ""),
        ("  http://user:secret@proxy:8080", "  http://•••@proxy:8080"),
    ])
    func maskingKeepsHostAndHidesSecrets(value: String, shown: String) {
        #expect(ProxySettings.mask(value) == shown, "\(value)")
        for secret in ["pass", "secret", "p/ss", "p@ss", "p:ass"] {
            if value.contains(secret) { #expect(!ProxySettings.mask(value).contains(secret), "\(value)") }
        }
    }

    @Test func maskTextHidesSchemeLessAndIPv6Credentials() {
        let schemeLess = ProxySettings.maskText("Failed to connect to alice:s3cret@proxy.corp:8080")
        #expect(!schemeLess.contains("s3cret"))
        #expect(schemeLess.contains("•••@proxy.corp:8080"))

        let ipv6 = ProxySettings.maskText("Using proxy http://bob:hunter2@[2001:db8::1]:8080")
        #expect(!ipv6.contains("hunter2"))
        #expect(ipv6.contains("http://•••@[2001:db8::1]:8080"))

        let slash = ProxySettings.maskText("curl failed http://user:p/ss@proxy:8080")
        #expect(!slash.contains("p/ss"))
        #expect(slash.contains("http://•••@proxy:8080"))

        let git = ProxySettings.maskText("Core tap origin: git@github.com:o/r.git")
        #expect(git.contains("git@github.com:o/r.git"))
    }

    @Test func emptyAndWhitespaceProxiesAreNotPassed() {
        let env = build(process: ["HOME": "/h", "http_proxy": "   ", "https_proxy": "\n"],
                        profile: ["http_proxy": "http://profile:2", "https_proxy": "http://profile:3",
                                  "all_proxy": ""])
        #expect(env["http_proxy"] == nil)
        #expect(env["https_proxy"] == nil)
        #expect(env["all_proxy"] == nil)
    }

    @Test func missingSchemeAndIPv6ArePassedUnchanged() {
        let env = build(profile: ["http_proxy": "proxy.corp:8080",
                                  "https_proxy": "http://[::1]:8080",
                                  "all_proxy": "socks5://user:p@ss@[::1]:1080"])
        #expect(env["http_proxy"] == "proxy.corp:8080")
        #expect(env["https_proxy"] == "http://[::1]:8080")
        #expect(env["all_proxy"] == "socks5://user:p@ss@[::1]:1080")
    }

    @Test func invalidProxyIsPassedAndDoesNotCrash() {
        // curl reports the error; dropping it would send traffic direct.
        let env = build(profile: ["http_proxy": "http://[::1"])
        #expect(env["http_proxy"] == "http://[::1")
        #expect(ProxySettings.parse("http://[::1") == nil)
        #expect(ProxySettings.mask("http://user:secret@[::1") == "http://•••@[::1")
    }

    @Test func caseSensitiveNamesMatchBrew() {
        let env = build(profile: ["HTTP_PROXY": "http://upper:1", "http_proxy": "http://lower:2",
                                  "NO_PROXY": "upper.example", "no_proxy": "lower.example",
                                  "HTTPS_PROXY": "http://https-upper:3", "https_proxy": "http://https-lower:4"])
        #expect(env["HTTP_PROXY"] == nil)
        #expect(env["NO_PROXY"] == nil)
        #expect(env["http_proxy"] == "http://lower:2")
        #expect(env["no_proxy"] == "lower.example")
        #expect(env["HTTPS_PROXY"] == "http://https-upper:3")
        #expect(env["https_proxy"] == "http://https-lower:4")
        #expect(EnvironmentPolicy.status(of: "HTTP_PROXY") == .droppedByBrew)
        #expect(EnvironmentPolicy.status(of: "http_proxy") == .passed)
    }

    @Test func brewEnvOverridesAreShownMaskedAndLeftToBrew() {
        #expect(build(profile: ["http_proxy": "http://profile:1"],
                      brewEnv: ["http_proxy": "http://brewenv:2"])["http_proxy"] == "http://profile:1")
        let sources = EnvironmentSources(
            process: ["HOME": "/h"],
            shellProfiles: [("~/.zshrc", ["http_proxy": "http://alice:s3cret@profile:8080"])],
            brewEnvFiles: [("~/.homebrew/brew.env", ["http_proxy": "http://carol:pw@[::1]:8080",
                                                     "https_proxy": "http://dave:zz@proxy:9"])])
        let rows = Dictionary(uniqueKeysWithValues: EnvironmentPolicy.entries(sources: sources, intelbrew: none).map { ($0.key, $0) })
        #expect(rows["http_proxy"]?.status == .brewEnv)
        #expect(rows["http_proxy"]?.value == "http://•••@[::1]:8080")
        #expect(rows["http_proxy"]?.source == "~/.homebrew/brew.env")
        #expect(rows["https_proxy"]?.value == "http://•••@proxy:9")
        for e in rows.values {
            for secret in ["s3cret", ":pw@", ":zz@"] { #expect(!(e.value ?? "").contains(secret)) }
        }
    }

    @Test func shellParserReadsIPv6AndCredentialProxies() {
        let text = """
        export http_proxy=http://[::1]:8080
        export https_proxy="http://user:p@ss@[2001:db8::1]:8443"
        export all_proxy='socks5://proxy.corp:1080'
        export no_proxy=localhost,::1,[::1]
        """
        let v = EnvFileParser.parseShell(text)
        #expect(v["http_proxy"] == "http://[::1]:8080")
        #expect(v["https_proxy"] == "http://user:p@ss@[2001:db8::1]:8443")
        #expect(v["all_proxy"] == "socks5://proxy.corp:1080")
        #expect(v["no_proxy"] == "localhost,::1,[::1]")
    }

    @Test func brewEnvParserKeepsIPv6AndCredentialsLiteral() {
        let v = EnvFileParser.parseBrewEnv("""
        http_proxy=http://user:p@ss@[::1]:8080
        https_proxy=http://[2001:db8::1]:8443
        no_proxy=localhost,::1
        HTTP_PROXY=http://ignored:1
        """)
        #expect(v["http_proxy"] == "http://user:p@ss@[::1]:8080")
        #expect(v["https_proxy"] == "http://[2001:db8::1]:8443")
        #expect(v["no_proxy"] == "localhost,::1")
        #expect(v["HTTP_PROXY"] == nil)
    }

    @Test func environmentViewMasksIPv6AndSlashPasswords() {
        let sources = EnvironmentSources(
            process: ["HOME": "/h", "https_proxy": "http://bob:hun/ter2@[::1]:3128"],
            shellProfiles: [("~/.zshrc", ["http_proxy": "http://alice:s3cret@[2001:db8::1]:8080"])])
        let entries = EnvironmentPolicy.entries(sources: sources, intelbrew: none, readOnly: true)
        let rows = Dictionary(uniqueKeysWithValues: entries.map { ($0.key, $0) })
        #expect(rows["http_proxy"]?.value == "http://•••@[2001:db8::1]:8080")
        #expect(rows["https_proxy"]?.value == "http://•••@[::1]:3128")
        for e in entries {
            #expect(!(e.value ?? "").contains("s3cret"))
            #expect(!(e.value ?? "").contains("hun/ter2"))
        }
    }

    @Test func commandFailedDescriptionMasksProxyCredentials() {
        let err = BrewClientError.commandFailed(command: "brew info", exitCode: 1,
                                                stderr: "Failed to connect via http://alice:s3cret@proxy:8080\n")
        #expect(!err.description.contains("s3cret"))
        #expect(err.description.contains("http://•••@proxy:8080"))
    }

    @Test func sedMaskAgreesOnSchemeLessAndIPv6() throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/sed")
        p.arguments = CredentialMask.sedArguments
        p.environment = [:]
        let input = Pipe(), output = Pipe()
        p.standardInput = input
        p.standardOutput = output
        try p.run()
        let lines = [
            "Failed to connect to alice:s3cret@proxy.corp:8080",
            "Using proxy http://bob:hunter2@[2001:db8::1]:8080",
            "Core tap origin: git@github.com:o/r.git",
        ]
        input.fileHandleForWriting.write(Data((lines.joined(separator: "\n") + "\n").utf8))
        try input.fileHandleForWriting.close()
        let out = output.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        #expect(p.terminationStatus == 0)
        let got = String(decoding: out, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false).dropLast().map(String.init)
        #expect(got == lines.map { CredentialMask.text($0) })
        #expect(!got.joined().contains("s3cret"))
        #expect(!got.joined().contains("hunter2"))
        #expect(got.last == "Core tap origin: git@github.com:o/r.git")
    }
}
