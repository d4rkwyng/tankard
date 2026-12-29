import Foundation
import Testing
@testable import TankardCore
@testable import TankardAppModel

// bin/brew exports each brew.env line over the one before it, so the last
// HOMEBREW_NO_AUTOREMOVE line is the one that counts. A rollback was refused
// for any off line, also one that a later file turns on again.
struct RollbackLastLineWinsTests {
    static let key = "HOMEBREW_NO_AUTOREMOVE"
    static let system = "/etc/homebrew/brew.env"
    static let prefix = "/opt/homebrew/etc/homebrew/brew.env"
    static let user = "/Users/you/.homebrew/brew.env"
    static let priority = "HOMEBREW_SYSTEM_ENV_TAKES_PRIORITY=1"

    struct Case: Sendable, CustomTestStringConvertible {
        var name: String
        var files: [String: String]
        var env: [String: String] = [:]
        /// The file the refusal names.
        var blames = ""
        var testDescription: String { name }
    }

    func refusal(_ c: Case, unreadable: String? = nil) -> String? {
        AppStore.rollbackAutoremoveRefusal(
            environment: ["HOME": "/Users/you"].merging(c.env) { $1 },
            installation: BrewInstallation(brewPath: "/opt/homebrew/bin/brew", prefix: "/opt/homebrew", repository: "/opt/homebrew"), resolve: { $0 },
            read: { path in path == unreadable ? .unreadable : c.files[path].map { .text($0) } ?? .missing })
    }

    static let runs: [Case] = [
        Case(name: "off, then on in the same file", files: [user: "\(key)=0\n\(key)=1\n"]),
        Case(name: "the system file off, the user file on", files: [system: "\(key)=0\n", user: "\(key)=1\n"]),
        Case(name: "the prefix file off, the user file on", files: [prefix: "\(key)=\n", user: "\(key)=yes\n"]),
        Case(name: "priority, but the system file says nothing about it",
             files: [system: priority + "\n", prefix: "\(key)=0\n", user: "\(key)=1\n"]),
        Case(name: "priority, on in the system file, which is read again last",
             files: [system: priority + "\n\(key)=1\n", user: "\(key)=0\n\(key)=1\n"]),
    ]

    @Test(arguments: runs)
    func aRollbackRunsWhenTheLastLineIsOn(_ c: Case) {
        #expect(refusal(c) == nil)
    }

    static let refused: [Case] = [
        Case(name: "on, then off in the same file", files: [user: "\(key)=1\n\(key)=0\n"], blames: user),
        Case(name: "the user file off", files: [system: "\(key)=1\n", user: "\(key)=0\n"], blames: user),
        Case(name: "the prefix file off, no line after it", files: [prefix: "\(key)=0\n", user: "X=1\n"], blames: prefix),
        Case(name: "the on line is the last one, with no newline: brew skips it", files: [user: "\(key)=0\n\(key)=1"], blames: user),
        Case(name: "an off line with no newline", files: [user: "\(key)=1\n\(key)=0"], blames: user),
        Case(name: "a quoted value last", files: [user: "\(key)=1\n\(key)=\"1\"\n"], blames: user),
        Case(name: "priority: the system file is off and read again last",
             files: [system: priority + "\n\(key)=0\n", user: "\(key)=1\n"], blames: system),
        Case(name: "priority set after the off line in the system file",
             files: [system: "\(key)=0\n" + priority + "\n", user: "\(key)=1\n"], blames: system),
        Case(name: "priority from Tankard's own environment",
             files: [system: "\(key)=0\n", user: "\(key)=1\n"], env: ["HOMEBREW_SYSTEM_ENV_TAKES_PRIORITY": "1"], blames: system),
        Case(name: "/usr/local's file off, no line after it",
             files: ["/usr/local/etc/homebrew/brew.env": "\(key)=0\n"], blames: "/usr/local/etc/homebrew/brew.env"),
        Case(name: "only one branch's user file turns it on",
             files: [system: "\(key)=0\n", prefix: "HOMEBREW_XDG_CONFIG_HOME=/b\n", "/b/homebrew/brew.env": "\(key)=1\n"], blames: system),
    ]

    @Test(arguments: refused)
    func aRollbackIsRefusedWhenTheLastLineIsNotOn(_ c: Case) throws {
        let text = try #require(refusal(c))
        #expect(text.contains(c.blames), "\(text)")
    }

    @Test func anUnreadableFileStillRefusesUnderALaterOnLine() {
        #expect(refusal(Case(name: "", files: [Self.user: "\(Self.key)=1\n"]), unreadable: Self.system) != nil)
    }

    /// Clean Up keeps the stricter rule: any off line refuses.
    @Test func cleanUpStillRefusesAnyOffLine() {
        let d = CleanupAutoremoveProof.doubt(environment: ["HOME": "/Users/you", Self.key: "1"], prefixes: ["/opt/homebrew"],
                                             read: { $0 == Self.system ? .text("\(Self.key)=0\n") : $0 == Self.user ? .text("\(Self.key)=1\n") : .missing })
        #expect(d?.subject == Self.system)
    }
}
