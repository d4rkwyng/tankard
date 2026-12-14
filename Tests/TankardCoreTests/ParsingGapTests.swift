import Foundation
import Testing
@testable import TankardCore

// Direct tests for small parsers that were only reached through bigger flows
// (or not at all): BrewClient.lastFetch, BrewClient.diskUsage,
// BrewInfoJSON.Formula.kegOnlyText, VulnerabilityScan.stripRevision.
struct ParsingGapTests {
    func client(repository: String = "/usr/local/Homebrew", runner: FakeRunner, fileExists: @escaping @Sendable (String) -> Bool = { _ in true }) -> BrewClient {
        BrewClient(installation: BrewInstallation(brewPath: "/usr/local/bin/brew", prefix: "/usr/local", repository: repository),
                   platform: .intelSonoma, runner: runner,
                   sources: EnvironmentSources(process: ["HOME": "/Users/x"]), fileExists: fileExists)
    }

    // MARK: diskUsage (du -sk, KiB to bytes)

    @Test func diskUsageReadsKibibytesAsBytes() async {
        let runner = FakeRunner { _, _ in ok("2048\t/Users/x/Library/Caches/Homebrew\n") }
        let bytes = await client(runner: runner).diskUsage("/Users/x/Library/Caches/Homebrew", duPath: "/usr/bin/du")
        let expected: Int64 = 2_097_152
        #expect(bytes == expected)
        #expect(runner.calls.count == 1)
        #expect(runner.calls.first?.executable == "/usr/bin/du")
        #expect(runner.calls.first?.arguments == ["-sk", "/Users/x/Library/Caches/Homebrew"])
    }

    @Test func diskUsageIsNilWhenDuSaysNothingUseful() async {
        #expect(await client(runner: FakeRunner { _, _ in failed }).diskUsage("/x") == nil)
        #expect(await client(runner: FakeRunner { _, _ in ok("") }).diskUsage("/x") == nil)
        #expect(await client(runner: FakeRunner { _, _ in ok("du: /x: No such file or directory\n") }).diskUsage("/x") == nil)
    }

    // MARK: lastFetch (FETCH_HEAD mtime)

    @Test func lastFetchIsTheFetchHeadModificationTime() throws {
        let repo = FileManager.default.temporaryDirectory.appendingPathComponent("tankard-test-lastfetch-\(UUID().uuidString)")
        let git = repo.appendingPathComponent(".git")
        try FileManager.default.createDirectory(at: git, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: repo) }
        let when = Date(timeIntervalSince1970: 1_700_000_000)
        let head = git.appendingPathComponent("FETCH_HEAD")
        try Data("abc\n".utf8).write(to: head)
        try FileManager.default.setAttributes([.modificationDate: when], ofItemAtPath: head.path)
        let c = client(repository: repo.path, runner: FakeRunner { _, _ in failed }, fileExists: { FileManager.default.fileExists(atPath: $0) })
        #expect(c.lastFetch() == when)
    }

    @Test func lastFetchIsNilWithoutFetchHead() {
        let c = client(repository: "/nonexistent/tankard-test-repo", runner: FakeRunner { _, _ in failed }, fileExists: { _ in false })
        #expect(c.lastFetch() == nil)
    }

    // MARK: kegOnlyText

    @Test func kegOnlyTextPrefersBrewsExplanation() {
        #expect(BrewInfoJSON.Formula.kegOnlyText(reason: ":versioned_formula", explanation: "it conflicts with foo") == "it conflicts with foo")
        #expect(BrewInfoJSON.Formula.kegOnlyText(reason: nil, explanation: "because reasons") == "because reasons")
    }

    @Test func kegOnlyTextPutsKnownReasonsInWords() {
        #expect(BrewInfoJSON.Formula.kegOnlyText(reason: ":provided_by_macos", explanation: nil) == "macOS already provides this software")
        #expect(BrewInfoJSON.Formula.kegOnlyText(reason: ":shadowed_by_macos", explanation: "") == "macOS provides a similar version, which this would shadow")
        #expect(BrewInfoJSON.Formula.kegOnlyText(reason: ":versioned_formula", explanation: nil) == "it is a versioned formula")
    }

    @Test func kegOnlyTextFallsBackToTheSymbolOrNothing() {
        #expect(BrewInfoJSON.Formula.kegOnlyText(reason: ":some_new_reason", explanation: nil) == "some new reason")
        #expect(BrewInfoJSON.Formula.kegOnlyText(reason: "plain words", explanation: nil) == "plain words")
        #expect(BrewInfoJSON.Formula.kegOnlyText(reason: nil, explanation: nil) == nil)
        #expect(BrewInfoJSON.Formula.kegOnlyText(reason: "", explanation: "") == nil)
    }

    // MARK: stripRevision

    @Test func stripRevisionDropsOnlyATrailingRevision() {
        #expect(VulnerabilityScan.stripRevision("3.5.0_1") == "3.5.0")
        #expect(VulnerabilityScan.stripRevision("3.5.0_12") == "3.5.0")
        #expect(VulnerabilityScan.stripRevision("3.5.0") == "3.5.0")
        #expect(VulnerabilityScan.stripRevision("1.0_beta") == "1.0_beta")
        #expect(VulnerabilityScan.stripRevision("1.0_2_3") == "1.0_2")
    }
}
