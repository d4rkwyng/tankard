import Darwin
import Foundation

/// A Homebrew in a standard place that belongs to another account of this
/// Mac and that this account can't open. It is installed: running
/// Homebrew's installer here would give its folders to this account
/// (install.sh runs `chown` on them) and break it for the owner.
public struct LockedHomebrew: Equatable, Sendable {
    public var prefix: String
    /// The owner's full name, or short name. nil: unknown, or root.
    public var ownerName: String?

    public init(prefix: String, ownerName: String?) {
        self.prefix = prefix
        self.ownerName = ownerName
    }

    /// What this account can see of one path, links followed.
    public enum Entry: Equatable, Sendable {
        case missing
        /// A folder above it can't be opened.
        case denied
        case present(owner: uid_t)
    }

    /// The first standard brew that is there but closed to this account.
    /// nil when this account has a Homebrew of its own before it: that is
    /// the one to repair.
    /// Call it only when no candidate can be run.
    public static func find(candidates: [String] = BrewInstallation.candidates,
                            entry: (String) -> Entry = LockedHomebrew.entry,
                            isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) },
                            accountName: (uid_t) -> String? = LockedHomebrew.accountName,
                            me: uid_t = getuid()) -> LockedHomebrew? {
        for brew in candidates {
            let prefix = String(brew.dropLast("/bin/brew".count))
            let owner: uid_t
            switch entry(brew) {
            case .missing: continue
            case .present(let uid):
                if isExecutable(brew) { continue }
                owner = uid
            case .denied:
                // /usr/local isn't Homebrew's alone, so look for its
                // checkout there. /opt/homebrew is.
                let folder = prefix == "/usr/local" ? prefix + "/Homebrew" : prefix
                guard case .present(let uid) = entry(folder) else { continue }
                owner = uid
            }
            // This account's own Homebrew with odd permissions: the
            // installer repairs that.
            if owner == me { return nil }
            return LockedHomebrew(prefix: prefix, ownerName: accountName(owner))
        }
        return nil
    }

    public static func entry(_ path: String) -> Entry {
        var st = stat()
        if stat(path, &st) == 0 { return .present(owner: st.st_uid) }
        return errno == EACCES || errno == EPERM ? .denied : .missing
    }

    /// The name macOS shows for an account; the short name when it has none.
    public static func accountName(_ uid: uid_t) -> String? {
        guard uid != 0, let pw = getpwuid(uid) else { return nil }
        let full = pw.pointee.pw_gecos.map { String(cString: $0) } ?? ""
        let name = full.isEmpty ? String(cString: pw.pointee.pw_name) : full
        return name.isEmpty ? nil : name
    }
}

/// How far Homebrew's own installer has come. `bin/brew` appears early: the
/// installer then still downloads Homebrew's Ruby and runs `brew update`. A
/// brew command at that point fails, or takes the Ruby download's lock and
/// makes the installer fail.
public struct HomebrewSetup: Equatable, Sendable {
    /// Homebrew's own Ruby is in place, so brew can answer.
    public var rubyReady: Bool
    /// A brew is running in this Homebrew.
    public var busy: Bool

    public init(rubyReady: Bool, busy: Bool) {
        self.rubyReady = rubyReady
        self.busy = busy
    }

    public static func rubyPath(repository: String) -> String {
        repository + "/Library/Homebrew/vendor/portable-ruby/current/bin/ruby"
    }
}
