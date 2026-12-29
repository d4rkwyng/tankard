import Darwin
import Foundation

/// Whether this Mac account is an administrator, and whether the active
/// Homebrew prefix can be written by the current user.
///
/// Standard macOS accounts are not in the `admin` group (gid 80). `sudo`
/// then fails even with that account's password. A Homebrew prefix owned
/// by another user is typically not writable, so Tankard can only browse.
/// A user-owned prefix can still manage formulae; casks and other steps
/// that need `sudo` cannot.
public enum MacUserKind: String, Equatable, Sendable {
    case administrator
    case standard
}

/// POSIX access to one Homebrew folder.
public enum PathAccess: String, Equatable, Sendable {
    case writable
    case notWritable
    case missing
    case unreadable
}

/// Access to the folders brew writes when it manages packages.
public struct HomebrewTreeAccess: Equatable, Sendable {
    public var prefix: PathAccess
    public var cellar: PathAccess
    public var caskroom: PathAccess
    public var repository: PathAccess
    /// Prefix owner, when the folder exists and can be stated.
    public var prefixOwnerUID: uid_t?
    public var prefixOwnedByCurrentUser: Bool?
    /// `var/homebrew/locks`: brew writes here for every change.
    public var locks: PathAccess
    /// The Homebrew checkout's owner. On Intel the prefix (/usr/local)
    /// belongs to root whoever installed Homebrew, so this says whose it is.
    public var repositoryOwnedByCurrentUser: Bool?
    public var ownerName: String?

    public init(prefix: PathAccess, cellar: PathAccess, caskroom: PathAccess, repository: PathAccess,
                prefixOwnerUID: uid_t? = nil, prefixOwnedByCurrentUser: Bool? = nil,
                locks: PathAccess = .missing, repositoryOwnedByCurrentUser: Bool? = nil, ownerName: String? = nil) {
        self.prefix = prefix
        self.cellar = cellar
        self.caskroom = caskroom
        self.repository = repository
        self.prefixOwnerUID = prefixOwnerUID
        self.prefixOwnedByCurrentUser = prefixOwnedByCurrentUser
        self.locks = locks
        self.repositoryOwnedByCurrentUser = repositoryOwnedByCurrentUser
        self.ownerName = ownerName
    }

    /// Another account's Homebrew, not shared with this one: brew refuses
    /// every change, for an administrator too.
    public var belongsToAnotherAccount: Bool {
        repositoryOwnedByCurrentUser == false && repository == .notWritable && locks == .notWritable
    }

    /// brew can install, upgrade and uninstall here: the prefix is
    /// writable, and Cellar, Caskroom and the repository are writable or
    /// not created yet (brew creates them on first use).
    public var isManageable: Bool {
        prefix == .writable
            && Self.folderAllowsWrites(cellar)
            && Self.folderAllowsWrites(caskroom)
            && Self.folderAllowsWrites(repository)
    }

    /// The prefix exists and can be listed, even when it is not writable.
    public var prefixReadable: Bool {
        prefix == .writable || prefix == .notWritable
    }

    static func folderAllowsWrites(_ access: PathAccess) -> Bool {
        access == .writable || access == .missing
    }
}

/// What Tankard can do on this account with this Homebrew prefix.
public enum TankardRunMode: String, Equatable, Sendable {
    /// Administrator who can change this Homebrew. Normal behavior.
    case full
    /// Standard user; Homebrew folders are writable. Formulae work; sudo does not.
    case limitedNoSudo
    /// Homebrew folders are not writable: a standard user, or an
    /// administrator when Homebrew belongs to another account. Browse if
    /// brew can run.
    case readOnly
    /// Standard user; prefix missing or unreadable.
    case blocked
}

/// The launch check's result.
public struct AccountRunability: Equatable, Sendable {
    public var user: MacUserKind
    public var tree: HomebrewTreeAccess
    public var mode: TankardRunMode
    public var prefix: String

    public init(user: MacUserKind, tree: HomebrewTreeAccess, mode: TankardRunMode, prefix: String) {
        self.user = user
        self.tree = tree
        self.mode = mode
        self.prefix = prefix
    }

    /// Administrator: `.full`, but `.readOnly` for another account's
    /// Homebrew. Standard user: writable tree is
    /// `.limitedNoSudo`; a readable but unwritable prefix is `.readOnly`;
    /// a missing or unreadable prefix is `.blocked`.
    public static func classify(user: MacUserKind, tree: HomebrewTreeAccess, prefix: String) -> AccountRunability {
        let mode: TankardRunMode
        if user == .administrator {
            mode = tree.belongsToAnotherAccount ? .readOnly : .full
        } else if tree.prefix == .missing || tree.prefix == .unreadable {
            mode = .blocked
        } else if tree.isManageable {
            mode = .limitedNoSudo
        } else {
            mode = .readOnly
        }
        return AccountRunability(user: user, tree: tree, mode: mode, prefix: prefix)
    }
}

/// POSIX and group lookups. Tests inject fakes; `live` talks to this Mac.
public struct AccountRunabilityProbe: Sendable {
    public var userKind: @Sendable () -> MacUserKind
    public var pathAccess: @Sendable (String) -> PathAccess
    public var ownerUID: @Sendable (String) -> uid_t?
    public var currentUID: @Sendable () -> uid_t
    public var fileExists: @Sendable (String) -> Bool
    public var accountName: @Sendable (uid_t) -> String?

    public init(userKind: @escaping @Sendable () -> MacUserKind,
                pathAccess: @escaping @Sendable (String) -> PathAccess,
                ownerUID: @escaping @Sendable (String) -> uid_t? = { _ in nil },
                currentUID: @escaping @Sendable () -> uid_t = { getuid() },
                fileExists: @escaping @Sendable (String) -> Bool = { FileManager.default.fileExists(atPath: $0) },
                accountName: @escaping @Sendable (uid_t) -> String? = { LockedHomebrew.accountName($0) }) {
        self.userKind = userKind
        self.pathAccess = pathAccess
        self.ownerUID = ownerUID
        self.currentUID = currentUID
        self.fileExists = fileExists
        self.accountName = accountName
    }

    /// Real group membership and `access(2)` on this Mac.
    public static let live = AccountRunabilityProbe(
        userKind: { AccountRunabilityPOSIX.currentUserKind() },
        pathAccess: { AccountRunabilityPOSIX.pathAccess($0) },
        ownerUID: { AccountRunabilityPOSIX.ownerUID($0) },
        currentUID: { getuid() },
        fileExists: { FileManager.default.fileExists(atPath: $0) }
    )

    /// Homebrew's Cellar rule: the repository's Cellar when that folder
    /// exists, otherwise the prefix's.
    public func cellarPath(installation: BrewInstallation) -> String {
        let inRepository = installation.repository + "/Cellar"
        return fileExists(inRepository) ? inRepository : installation.prefix + "/Cellar"
    }

    public func tree(installation: BrewInstallation) -> HomebrewTreeAccess {
        let prefix = installation.prefix
        let cellar = cellarPath(installation: installation)
        let caskroom = prefix + "/Caskroom"
        let owner = ownerUID(prefix)
        let uid = currentUID()
        let repositoryOwner = ownerUID(installation.repository)
        return HomebrewTreeAccess(
            prefix: pathAccess(prefix),
            cellar: pathAccess(cellar),
            caskroom: pathAccess(caskroom),
            repository: pathAccess(installation.repository),
            prefixOwnerUID: owner,
            prefixOwnedByCurrentUser: owner.map { $0 == uid },
            locks: pathAccess(prefix + "/var/homebrew/locks"),
            repositoryOwnedByCurrentUser: repositoryOwner.map { $0 == uid },
            ownerName: repositoryOwner.flatMap { $0 == uid ? nil : accountName($0) }
        )
    }

    /// `installation` nil: brew was not found. A standard user then cannot
    /// manage Homebrew here; an administrator keeps `.full` so the usual
    /// no-Homebrew screen stays in charge.
    public func evaluate(installation: BrewInstallation?) -> AccountRunability {
        let user = userKind()
        guard let installation else {
            let tree = HomebrewTreeAccess(prefix: .missing, cellar: .missing, caskroom: .missing, repository: .missing)
            return AccountRunability.classify(user: user, tree: tree, prefix: "")
        }
        return AccountRunability.classify(user: user, tree: tree(installation: installation), prefix: installation.prefix)
    }
}

/// Darwin group and filesystem calls used by the live probe.
public enum AccountRunabilityPOSIX {
    /// macOS `admin` group. Looked up by name; gid 80 if the name is missing.
    public static func adminGroupID() -> gid_t {
        if let grp = getgrnam("admin") {
            return grp.pointee.gr_gid
        }
        return 80
    }

    /// Root, or a member of `admin` (primary or supplementary groups).
    public static func currentUserKind() -> MacUserKind {
        if geteuid() == 0 || getuid() == 0 { return .administrator }
        return userIsInGroup(adminGroupID()) ? .administrator : .standard
    }

    public static func userIsInGroup(_ gid: gid_t) -> Bool {
        if getgid() == gid || getegid() == gid { return true }
        let count = getgroups(0, nil)
        guard count > 0 else { return false }
        var groups = [gid_t](repeating: 0, count: Int(count))
        let got = groups.withUnsafeMutableBufferPointer { buf in
            getgroups(count, buf.baseAddress)
        }
        guard got > 0 else { return false }
        return groups.prefix(Int(got)).contains(gid)
    }

    public static func pathAccess(_ path: String) -> PathAccess {
        var lst = stat()
        if lstat(path, &lst) != 0 {
            return errno == ENOENT ? .missing : .unreadable
        }
        var st = stat()
        if stat(path, &st) != 0 {
            return errno == ENOENT ? .missing : .unreadable
        }
        if access(path, R_OK | X_OK) != 0 { return .unreadable }
        if access(path, W_OK) != 0 { return .notWritable }
        return .writable
    }

    public static func ownerUID(_ path: String) -> uid_t? {
        var st = stat()
        guard stat(path, &st) == 0 else { return nil }
        return st.st_uid
    }
}
