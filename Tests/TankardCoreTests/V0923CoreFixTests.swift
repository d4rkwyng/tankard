import Foundation
import Testing
@testable import TankardCore

// Smaller problems found in 0.9.21 by reading the code. Each test failed before its fix.

struct V0923LockedHomebrewTests {
    /// Intel paths second: the candidates' order decides which one is this account's to repair.
    func find(_ entries: [String: LockedHomebrew.Entry]) -> LockedHomebrew? {
        LockedHomebrew.find(candidates: ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"], entry: { entries[$0] ?? .missing },
                            isExecutable: { _ in false }, accountName: { _ in "Pat Jones" }, me: 501)
    }

    @Test func thisAccountsBrokenHomebrewIsNotHiddenByAnothers() {
        #expect(find(["/opt/homebrew/bin/brew": .present(owner: 501), "/usr/local/bin/brew": .present(owner: 502)]) == nil)
        #expect(find(["/opt/homebrew/bin/brew": .denied, "/opt/homebrew": .present(owner: 501), "/usr/local/bin/brew": .present(owner: 502)]) == nil)
    }

    /// GUARD: another account's comes first, so it is still named.
    @Test func anothersFirstIsStillNamed() {
        #expect(find(["/opt/homebrew/bin/brew": .present(owner: 502), "/usr/local/bin/brew": .present(owner: 501)])?.prefix == "/opt/homebrew")
    }
}

struct V0923ServiceFileTests {
    func file(_ loaded: String) throws -> String? {
        let j = Data(#"{"name":"redis","status":"started","file":"/opt/homebrew/opt/redis/homebrew.mxcl.redis.plist","loaded_file":"\#(loaded)"}"#.utf8)
        return BrewServices.customFile(of: try JSONDecoder().decode(BrewService.self, from: j))
    }

    /// `brew services run` deletes the file it loaded.
    @Test(arguments: ["/private/var/folders/x/T/homebrew.mxcl.redis20261230-1-abc.plist", "/private/tmp/homebrew.redis20261230-81234-x1y2z3.plist",
                      "/private/var/folders/x/T/sh.brew.redis20261230-1-abc.plist"])
    func brewsTemporaryFileIsNotACustomOne(path: String) throws {
        #expect(try file(path) == nil)
    }

    /// GUARD
    @Test(arguments: ["/Users/me/redis.plist", "/Users/me/homebrew.mxcl.redis.plist", "/private/tmp/redis-20261230.plist"])
    func aFileOfOnesOwnIsKept(path: String) throws {
        #expect(try file(path) == path)
    }
}
