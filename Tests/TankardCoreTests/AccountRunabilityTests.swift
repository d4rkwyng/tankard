import Darwin
import Foundation
import Testing
@testable import TankardCore

struct AccountRunabilityClassifyTests {
    func tree(prefix: PathAccess, cellar: PathAccess = .writable, caskroom: PathAccess = .writable,
              repository: PathAccess = .writable) -> HomebrewTreeAccess {
        HomebrewTreeAccess(prefix: prefix, cellar: cellar, caskroom: caskroom, repository: repository)
    }

    @Test func administratorIsAlwaysFull() {
        for prefix: PathAccess in [.writable, .notWritable, .missing, .unreadable] {
            let r = AccountRunability.classify(user: .administrator, tree: tree(prefix: prefix), prefix: "/opt/homebrew")
            #expect(r.mode == .full)
            #expect(r.user == .administrator)
        }
    }

    @Test func standardUserWritablePrefixIsLimitedNoSudo() {
        let r = AccountRunability.classify(user: .standard, tree: tree(prefix: .writable), prefix: "/Users/pat/homebrew")
        #expect(r.mode == .limitedNoSudo)
        #expect(r.tree.isManageable)
    }

    @Test func standardUserMissingCellarStillManageableWhenPrefixWritable() {
        let r = AccountRunability.classify(user: .standard,
                                           tree: tree(prefix: .writable, cellar: .missing, caskroom: .missing),
                                           prefix: "/Users/pat/homebrew")
        #expect(r.mode == .limitedNoSudo)
    }

    @Test func standardUserUnwritablePrefixIsReadOnly() {
        let r = AccountRunability.classify(user: .standard, tree: tree(prefix: .notWritable), prefix: "/opt/homebrew")
        #expect(r.mode == .readOnly)
        #expect(!r.tree.isManageable)
    }

    @Test func standardUserUnwritableCellarIsReadOnly() {
        let r = AccountRunability.classify(user: .standard,
                                           tree: tree(prefix: .writable, cellar: .notWritable),
                                           prefix: "/opt/homebrew")
        #expect(r.mode == .readOnly)
    }

    @Test func standardUserMissingPrefixIsBlocked() {
        let r = AccountRunability.classify(user: .standard, tree: tree(prefix: .missing, cellar: .missing,
                                                                      caskroom: .missing, repository: .missing),
                                           prefix: "/opt/homebrew")
        #expect(r.mode == .blocked)
    }

    @Test func standardUserUnreadablePrefixIsBlocked() {
        let r = AccountRunability.classify(user: .standard, tree: tree(prefix: .unreadable), prefix: "/opt/homebrew")
        #expect(r.mode == .blocked)
    }
}

struct AccountRunabilityPOSIXTests {
    func tempPrefix() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tankard-runability-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("Cellar"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("Caskroom"), withIntermediateDirectories: true)
        return dir
    }

    func restoreWritable(_ url: URL) {
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.appendingPathComponent("Cellar").path)
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.appendingPathComponent("Caskroom").path)
    }

    @Test func adminGroupIDIsEightyOrNamedAdmin() {
        let gid = AccountRunabilityPOSIX.adminGroupID()
        if let grp = getgrnam("admin") {
            #expect(gid == grp.pointee.gr_gid)
        } else {
            #expect(gid == 80)
        }
    }

    @Test func liveUserKindIsAdministratorOrStandard() {
        let kind = AccountRunabilityPOSIX.currentUserKind()
        #expect(kind == .administrator || kind == .standard)
        if geteuid() == 0 {
            #expect(kind == .administrator)
        } else {
            #expect(AccountRunabilityPOSIX.userIsInGroup(AccountRunabilityPOSIX.adminGroupID()) == (kind == .administrator))
        }
    }

    @Test func writableTempPrefixIsWritable() throws {
        let dir = try tempPrefix()
        defer {
            restoreWritable(dir)
            try? FileManager.default.removeItem(at: dir)
        }
        #expect(AccountRunabilityPOSIX.pathAccess(dir.path) == .writable)
        #expect(AccountRunabilityPOSIX.pathAccess(dir.appendingPathComponent("Cellar").path) == .writable)
        #expect(AccountRunabilityPOSIX.ownerUID(dir.path) == getuid())
    }

    @Test func missingPathIsMissing() {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("tankard-missing-\(UUID().uuidString)").path
        #expect(AccountRunabilityPOSIX.pathAccess(path) == .missing)
        #expect(AccountRunabilityPOSIX.ownerUID(path) == nil)
    }

    @Test func chmodReadOnlyPrefixIsNotWritable() throws {
        let dir = try tempPrefix()
        defer {
            restoreWritable(dir)
            try? FileManager.default.removeItem(at: dir)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dir.path)
        if geteuid() == 0 {
            #expect(AccountRunabilityPOSIX.pathAccess(dir.path) == .writable)
        } else {
            #expect(AccountRunabilityPOSIX.pathAccess(dir.path) == .notWritable)
        }
    }

    @Test func chmodUnreadablePrefixIsUnreadable() throws {
        let dir = try tempPrefix()
        defer {
            restoreWritable(dir)
            try? FileManager.default.removeItem(at: dir)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: dir.path)
        if geteuid() == 0 {
            #expect(AccountRunabilityPOSIX.pathAccess(dir.path) == .writable)
        } else {
            #expect(AccountRunabilityPOSIX.pathAccess(dir.path) == .unreadable)
        }
    }

    @Test func probeUsesInjectedAccessAndNeverHostHomebrew() {
        let installation = BrewInstallation(brewPath: "/tmp/tankard-fake/bin/brew",
                                            prefix: "/tmp/tankard-fake",
                                            repository: "/tmp/tankard-fake")
        let probe = AccountRunabilityProbe(
            userKind: { .standard },
            pathAccess: { path in
                if path.hasSuffix("/Cellar") { return .notWritable }
                if path == "/tmp/tankard-fake" { return .writable }
                return .missing
            },
            ownerUID: { _ in 501 },
            currentUID: { 502 },
            fileExists: { $0.hasSuffix("/Cellar") }
        )
        let r = probe.evaluate(installation: installation)
        #expect(r.user == .standard)
        #expect(r.mode == .readOnly)
        #expect(r.tree.cellar == .notWritable)
        #expect(r.tree.prefixOwnedByCurrentUser == false)
        #expect(r.prefix == "/tmp/tankard-fake")
    }

    @Test func probeMissingInstallationBlocksStandardUser() {
        let probe = AccountRunabilityProbe(userKind: { .standard }, pathAccess: { _ in .writable })
        let r = probe.evaluate(installation: nil)
        #expect(r.mode == .blocked)
        #expect(r.tree.prefix == .missing)
    }

    @Test func probeMissingInstallationKeepsAdministratorFull() {
        let probe = AccountRunabilityProbe(userKind: { .administrator }, pathAccess: { _ in .missing })
        let r = probe.evaluate(installation: nil)
        #expect(r.mode == .full)
    }

    @Test func liveProbeOnTempPrefixDoesNotTouchOptHomebrew() throws {
        let dir = try tempPrefix()
        defer {
            restoreWritable(dir)
            try? FileManager.default.removeItem(at: dir)
        }
        let brew = dir.appendingPathComponent("bin/brew")
        try FileManager.default.createDirectory(at: brew.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: brew.path, contents: Data("#!/bin/sh\n".utf8))
        let installation = BrewInstallation.from(brewPath: brew.path)
        #expect(installation.prefix == dir.path)
        let r = AccountRunabilityProbe.live.evaluate(installation: installation)
        #expect(r.prefix == dir.path)
        #expect(r.tree.prefix == .writable)
        #expect(r.tree.isManageable)
        if r.user == .administrator {
            #expect(r.mode == .full)
        } else {
            #expect(r.mode == .limitedNoSudo)
        }
    }
}
