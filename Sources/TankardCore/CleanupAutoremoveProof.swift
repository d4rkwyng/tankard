import Foundation

/// 0.9.4 (QA hold A1): one brew.env file as it is on disk now, for the
/// check that Clean Up cannot autoremove (CleanupAutoremoveProof).
public enum BrewEnvFileRead: Sendable, Equatable {
    /// No such file: bin/brew skips it (`[[ -r file ]] || return 0`).
    case missing
    /// Something is there that Tankard cannot read as text: not a regular
    /// file, no permission, a link to nothing, not UTF-8.
    case unreadable
    /// The file's text, byte for byte (a byte order mark stays in it).
    case text(String)

    /// Reads `path` from the disk.
    public static func fromDisk(_ path: String) -> BrewEnvFileRead {
        var info = stat()
        if lstat(path, &info) != 0 {
            return errno == ENOENT || errno == ENOTDIR ? .missing : .unreadable
        }
        // Through a link, and only a regular file (never a pipe or a folder).
        guard stat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              let data = FileManager.default.contents(atPath: path) else { return .unreadable }
        // Exactly the bytes: String(data:encoding:) drops a byte order mark,
        // which bin/brew does not.
        let text = String(decoding: data, as: UTF8.self)
        guard text.utf8.elementsEqual(data) else { return .unreadable }
        return .text(text)
    }
}

/// 0.9.4 (QA hold A1): whether a `brew cleanup` Tankard starts is sure to
/// run with brew's autoremove off. `brew cleanup` with no arguments also
/// uninstalls every formula nothing needs unless HOMEBREW_NO_AUTOREMOVE is
/// set (cleanup.rb:466), and Clean Up's preview lists files, not formulae.
///
/// Tankard passes HOMEBREW_NO_AUTOREMOVE=1, but bin/brew then `export`s each
/// line of the brew.env files over the environment it was given
/// (bin/brew:128-150), in this order:
///   1. /etc/homebrew/brew.env (bin/brew:153);
///   2. <prefix>/etc/homebrew/brew.env (bin/brew:162);
///   3. the user file (bin/brew:165-175): $XDG_CONFIG_HOME/homebrew/brew.env,
///      else $HOMEBREW_XDG_CONFIG_HOME/homebrew/brew.env, else
///      ~/.homebrew/brew.env. Files 1 and 2 can set
///      HOMEBREW_XDG_CONFIG_HOME, and so move file 3;
///   4. /etc/homebrew/brew.env once more when
///      HOMEBREW_SYSTEM_ENV_TAKES_PRIORITY was set after step 1
///      (bin/brew:155-159, 177-181).
/// Nothing after that changes the variable (bin/brew:300-344 passes every
/// non-empty HOMEBREW_* on; brew.sh never mentions it), and
/// `Homebrew::EnvConfig.no_autoremove?` reads only it (env_config.rb:542).
///
/// The rule is the simplest safe one, and does not depend on the order
/// above or on which line wins: it is proven only when Tankard's own value
/// is plainly on and no file bin/brew reads has a HOMEBREW_NO_AUTOREMOVE
/// line that is anything but exactly `HOMEBREW_NO_AUTOREMOVE=1` (or true,
/// yes, on). brew's own reading is looser (`boolean: true`, env_config.rb
/// 875-930: any value but blank, false, no, off, nil, 0 is on); Tankard does
/// not vouch for the rest. Every doubt refuses: a file that is there but
/// cannot be read, a NUL byte, a user-file folder that cannot be worked out.
///
/// A rollback's uninstall asks with `lastLineWins`: there the order above
/// does count, and an off line is fine when a line brew reads after it, on
/// every branch, is plainly on. All other doubts still refuse. brew's own
/// `uninstall --dry-run` cannot stand in for this proof there: it reads the
/// receipt of the version that is still linked (the one going), so it does
/// not list a dependency only that version needs, which the real run's
/// autoremove then removes.
public enum CleanupAutoremoveProof {
    public static let key = "HOMEBREW_NO_AUTOREMOVE"
    /// What files 1 and 2 can move the user file with.
    public static let configHomeKey = "HOMEBREW_XDG_CONFIG_HOME"
    /// Makes bin/brew read the system file once more, last.
    static let priorityKey = "HOMEBREW_SYSTEM_ENV_TAKES_PRIORITY"
    public static let systemFile = "/etc/homebrew/brew.env"
    static let plainlyOn: Set<String> = ["1", "true", "yes", "on"]

    /// Why it is not proven: the file (its path), or the variable of
    /// Tankard's own environment, that is in the way.
    public struct Doubt: Equatable, Sendable {
        public var subject: String
        public init(subject: String) { self.subject = subject }
    }

    /// nil: proven. `environment` is exactly what the brew process gets,
    /// `brewPath` the executable it is started as, `nominalPrefix` the prefix
    /// Tankard works with (two levels above `brewPath`), `resolveDirectory`
    /// a folder with its links resolved (`physicalDirectory` on the disk),
    /// `read` a brew.env by path.
    ///
    /// bin/brew picks its prefix itself, and Tankard does not bet on
    /// knowing which: every prefix it can end up with is a branch, each
    /// with its own prefix file and the user file that branch chooses, and
    /// every branch must be proven.
    ///   - the physical one: `pwd -P` of the executable's folder, two
    ///     levels up (bin/brew:79-87);
    ///   - the nominal one (the same unless a folder on the way is a link);
    ///   - /usr/local, which bin/brew:98-106 switches to when
    ///     /usr/local/bin/brew links into the same repository and the
    ///     prefix's Cellar is not a link. Tankard does not work that
    ///     condition out: when /usr/local is not one of the two above, its
    ///     file must also move nothing.
    public static func doubt(environment env: [String: String], brewPath: String, nominalPrefix: String,
                             resolveDirectory: (String) -> String?, lastLineWins: Bool = false,
                             read: (String) -> BrewEnvFileRead) -> Doubt? {
        guard let physical = physicalPrefix(brewPath: brewPath, resolveDirectory: resolveDirectory) else {
            return Doubt(subject: (brewPath as NSString).deletingLastPathComponent)
        }
        var prefixes: [String] = []
        for p in [physical, nominalPrefix] where !prefixes.contains(p) { prefixes.append(p) }
        return doubt(environment: env, prefixes: prefixes, lastLineWins: lastLineWins, read: read)
    }

    /// The same for a known list of prefixes brew can take (/usr/local's
    /// fallback is added here).
    public static func doubt(environment env: [String: String], prefixes: [String], lastLineWins: Bool = false,
                             read: (String) -> BrewEnvFileRead) -> Doubt? {
        guard let own = env[key], plainlyOn.contains(own.lowercased()) else { return Doubt(subject: key) }
        guard let home = env["HOME"], home.hasPrefix("/") else { return Doubt(subject: "HOME") }
        // File 1, the same for every branch.
        guard let system = scan(read(systemFile), followsConfigHome: true, lastLineWins: lastLineWins) else { return Doubt(subject: systemFile) }
        let systemAgain = system.setsPriority || env[priorityKey] != nil
        let usrLocal = "/usr/local"
        let fallback = !prefixes.contains(usrLocal)
        // File 2 of each branch: a later HOMEBREW_XDG_CONFIG_HOME line
        // replaces an earlier one and the value brew was started with.
        // `off`: the file whose off line still counts after this branch's file 2.
        var branches: [(configHome: String, off: String?)] = []
        for prefix in prefixes + (fallback ? [usrLocal] : []) {
            let path = prefixFile(prefix)
            guard let found = scan(read(path), followsConfigHome: true, lastLineWins: lastLineWins),
                  !(fallback && prefix == usrLocal && found.configHome != nil) else { return Doubt(subject: path) }
            let configHome = found.configHome ?? system.configHome ?? env[configHomeKey] ?? ""
            let off = stillOff(found, path, before: stillOff(system, systemFile, before: nil))
            if !branches.contains(where: { $0.configHome == configHome && $0.off == off }) { branches.append((configHome, off)) }
        }
        // File 3 of each branch. No brew.env line can set XDG_CONFIG_HOME
        // itself (bin/brew:137 takes only HOMEBREW_*, SUDO_ASKPASS and
        // proxy lines).
        for (configHome, offBefore) in branches {
            let folder: String
            if let xdg = env["XDG_CONFIG_HOME"], !xdg.isEmpty {
                guard isFullPath(xdg) else { return Doubt(subject: "XDG_CONFIG_HOME") }
                folder = xdg + "/homebrew"
            } else if !configHome.isEmpty {
                guard isFullPath(configHome) else { return Doubt(subject: configHomeKey) }
                folder = configHome + "/homebrew"
            } else {
                folder = home + "/.homebrew"
            }
            let user = folder + "/brew.env"
            // Its own HOMEBREW_XDG_CONFIG_HOME line moves nothing: it is already chosen.
            guard let found = scan(read(user), followsConfigHome: false, lastLineWins: lastLineWins) else { return Doubt(subject: user) }
            if let off = stillOff(found, user, before: offBefore) { return Doubt(subject: off) }
            // File 4.
            if systemAgain, system.lastIsOn == false { return Doubt(subject: systemFile) }
        }
        return nil
    }

    /// The file whose off line counts once `file` is read too; nil: on.
    private static func stillOff(_ scan: Scan, _ file: String, before: String?) -> String? {
        switch scan.lastIsOn {
        case nil: before
        case true?: nil
        case false?: file
        }
    }

    /// `${HOMEBREW_PREFIX}/etc/homebrew/brew.env` (bin/brew:162).
    static func prefixFile(_ prefix: String) -> String {
        (prefix == "/" ? "" : prefix) + "/etc/homebrew/brew.env"
    }

    /// bin/brew:79-87: `cd "${0%/*}/" && pwd -P`, then the executable's
    /// path with two components dropped ("/" when nothing is left). nil:
    /// not worked out. A path with `.` or `..` in it is not worked out:
    /// bash's `cd` drops those by name before it follows links, realpath
    /// after. Nor is a physical folder that ends in a newline.
    static func physicalPrefix(brewPath: String, resolveDirectory: (String) -> String?) -> String? {
        guard brewPath.hasPrefix("/") else { return nil }
        let folder = (brewPath as NSString).deletingLastPathComponent
        guard !folder.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }),
              let physical = resolveDirectory(folder), physical.hasPrefix("/"),
              // `$(... pwd -P)` strips trailing newlines (bin/brew:79): a
              // folder whose name ends in one gives bash another path.
              !physical.hasSuffix("\n") else { return nil }
        let parent = (physical as NSString).deletingLastPathComponent
        return parent.isEmpty ? "/" : parent
    }

    /// `path` with every link resolved, as `cd path && pwd -P` gives it
    /// (bin/brew:79); nil when it is not there or not a folder.
    public static func physicalDirectory(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        var isDirectory: ObjCBool = false
        let result = String(cString: resolved)
        guard FileManager.default.fileExists(atPath: result, isDirectory: &isDirectory), isDirectory.boolValue else { return nil }
        return result
    }

    struct Scan: Equatable {
        /// The last HOMEBREW_XDG_CONFIG_HOME line's folder, if any.
        var configHome: String?
        /// Whether the last HOMEBREW_NO_AUTOREMOVE line is plainly on; nil:
        /// no such line. Only `lastLineWins` gets as far as false.
        var lastIsOn: Bool?
        var setsPriority = false
    }

    /// One file, line by line as bin/brew's `while read -r line` sees it:
    /// split at newlines only, spaces and tabs trimmed at both ends, and a
    /// line counts only when it starts with the variable's name
    /// (`^HOMEBREW_`, bin/brew:137; a comment or an `export` line is
    /// skipped by brew too). nil: a doubt.
    static func scan(_ file: BrewEnvFileRead, followsConfigHome: Bool, lastLineWins: Bool = false) -> Scan? {
        let text: String
        switch file {
        case .missing: return Scan()
        case .unreadable: return nil
        case .text(let t): text = t
        }
        let bytes = Array(text.utf8)
        // bash drops NUL bytes while reading; Tankard does not guess the result.
        guard !bytes.contains(0) else { return nil }
        var lines = bytes.split(separator: 0x0A, omittingEmptySubsequences: false)
        let endsWithNewline = bytes.last == 0x0A
        if endsWithNewline { lines.removeLast() }
        var result = Scan()
        for (i, raw) in lines.enumerated() {
            let line = trimmed(raw)
            // brew skips a last line with no newline.
            let skippedByBrew = !endsWithNewline && i == lines.count - 1
            if line.starts(with: key.utf8) {
                // Exactly NAME=1 (true, yes, on). A last line with no
                // newline is skipped by brew; an off one still refuses.
                let isOn = value(of: key, in: line).map { plainlyOn.contains($0.lowercased()) } ?? false
                guard isOn || lastLineWins else { return nil }
                if !(isOn && skippedByBrew) { result.lastIsOn = isOn }
            } else if line.starts(with: priorityKey.utf8) {
                result.setsPriority = true
            } else if followsConfigHome, line.starts(with: configHomeKey.utf8) {
                // A skipped line moves nothing; Tankard does not rely on
                // that either way.
                guard !skippedByBrew, let value = value(of: configHomeKey, in: line), isFullPath(value) else { return nil }
                result.configHome = value
            }
        }
        return result
    }

    /// A folder Tankard can follow: from the root, no control characters.
    /// bin/brew takes the value as written (no ~, no $HOME, quotes kept), and
    /// a relative one depends on where brew is started.
    static func isFullPath(_ value: String) -> Bool {
        value.hasPrefix("/") && !value.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F }
    }

    private static func trimmed(_ line: ArraySlice<UInt8>) -> ArraySlice<UInt8> {
        var line = line
        while let first = line.first, first == 0x20 || first == 0x09 { line = line.dropFirst() }
        while let last = line.last, last == 0x20 || last == 0x09 { line = line.dropLast() }
        return line
    }

    /// The text after `name=`; nil when the line is not exactly that form.
    private static func value(of name: String, in line: ArraySlice<UInt8>) -> String? {
        let head = Array((name + "=").utf8)
        guard line.starts(with: head) else { return nil }
        return String(decoding: line.dropFirst(head.count), as: UTF8.self)
    }
}
