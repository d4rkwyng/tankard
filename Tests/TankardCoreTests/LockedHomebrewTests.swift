import Foundation
import Testing
@testable import TankardCore

/// Homebrew that another account installed and this one can't open.
struct LockedHomebrewTests {
    let arm = ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"]

    func find(_ entries: [String: LockedHomebrew.Entry], executable: Set<String> = []) -> LockedHomebrew? {
        LockedHomebrew.find(candidates: arm, entry: { entries[$0] ?? .missing }, isExecutable: { executable.contains($0) },
                            accountName: { $0 == 502 ? "Pat Jones" : nil }, me: 501)
    }

    @Test func noHomebrewAnywhere() {
        #expect(find([:]) == nil)
        // A closed /usr/local is no sign of Homebrew by itself.
        #expect(find(["/usr/local/bin/brew": .denied, "/usr/local": .present(owner: 0)]) == nil)
    }

    @Test func aClosedPrefixNamesItsOwner() {
        let closed = find(["/opt/homebrew/bin/brew": .denied, "/opt/homebrew": .present(owner: 502)])
        #expect(closed == LockedHomebrew(prefix: "/opt/homebrew", ownerName: "Pat Jones"))
        let intel = find(["/usr/local/bin/brew": .denied, "/usr/local/Homebrew": .present(owner: 502)])
        #expect(intel == LockedHomebrew(prefix: "/usr/local", ownerName: "Pat Jones"))
    }

    @Test func aBrewThisAccountMayNotRun() {
        #expect(find(["/opt/homebrew/bin/brew": .present(owner: 502)])?.ownerName == "Pat Jones")
        #expect(find(["/opt/homebrew/bin/brew": .present(owner: 502)], executable: ["/opt/homebrew/bin/brew"]) == nil)
    }

    @Test func thisAccountsOwnIsLeftToTheInstaller() {
        #expect(find(["/opt/homebrew/bin/brew": .denied, "/opt/homebrew": .present(owner: 501)]) == nil)
    }

    /// Real files: a folder closed even to its owner reads as denied.
    @Test func entryReadsRealFolders() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tankard-locked-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("bin"), withIntermediateDirectories: true)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
            try? FileManager.default.removeItem(at: dir)
        }
        #expect(LockedHomebrew.entry(dir.path) == .present(owner: getuid()))
        #expect(LockedHomebrew.entry(dir.path + "/bin/brew") == .missing)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: dir.path)
        #expect(LockedHomebrew.entry(dir.path + "/bin/brew") == .denied)
    }

    @Test func administratorAndAnotherAccountsHomebrew() {
        func mode(repository: PathAccess, locks: PathAccess, mine: Bool?) -> TankardRunMode {
            let tree = HomebrewTreeAccess(prefix: .notWritable, cellar: .writable, caskroom: .writable, repository: repository,
                                          locks: locks, repositoryOwnedByCurrentUser: mine)
            return AccountRunability.classify(user: .administrator, tree: tree, prefix: "/usr/local").mode
        }
        #expect(mode(repository: .notWritable, locks: .notWritable, mine: false) == .readOnly)
        // Shared with the admin group, or simply this account's: as before.
        #expect(mode(repository: .writable, locks: .writable, mine: false) == .full)
        #expect(mode(repository: .notWritable, locks: .writable, mine: false) == .full)
        #expect(mode(repository: .writable, locks: .writable, mine: true) == .full)
        #expect(mode(repository: .notWritable, locks: .notWritable, mine: nil) == .full)
    }
}
