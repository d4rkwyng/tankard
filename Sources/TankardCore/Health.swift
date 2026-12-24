import Foundation

// v0.6 (part A): deprecated/disabled data, `brew doctor` warnings, brew's
// failure messages, and the `brew autoremove --dry-run` plan. All parsing,
// no process: shapes taken from brew 7.0.14 (arm64 Mac, read-only runs and
// the Library/Homebrew sources: deprecate_disable.rb, cmd/doctor.rb,
// cleanup.rb, exceptions.rb, utils/lock.sh).

/// brew's deprecation and disable data for a formula or cask, from
/// `brew info --json=v2`: `deprecation_date`, `deprecation_reason`,
/// `deprecation_replacement_formula`, `deprecation_replacement_cask`, and
/// the same four for `disable_`. A date can be set in the future while the
/// flag is still false (openssl@3: deprecated 2030), so the flags in
/// `Package` decide; this only explains them.
public struct PackageLifecycle: Codable, Sendable, Equatable {
    public var deprecationDate: String?
    public var deprecationReason: String?
    public var deprecationReplacementFormula: String?
    public var deprecationReplacementCask: String?
    public var disableDate: String?
    public var disableReason: String?
    public var disableReplacementFormula: String?
    public var disableReplacementCask: String?

    public init(deprecationDate: String? = nil, deprecationReason: String? = nil,
                deprecationReplacementFormula: String? = nil, deprecationReplacementCask: String? = nil,
                disableDate: String? = nil, disableReason: String? = nil,
                disableReplacementFormula: String? = nil, disableReplacementCask: String? = nil) {
        self.deprecationDate = deprecationDate
        self.deprecationReason = deprecationReason
        self.deprecationReplacementFormula = deprecationReplacementFormula
        self.deprecationReplacementCask = deprecationReplacementCask
        self.disableDate = disableDate
        self.disableReason = disableReason
        self.disableReplacementFormula = disableReplacementFormula
        self.disableReplacementCask = disableReplacementCask
    }

    enum JSONKeys: String, CodingKey {
        case deprecationDate = "deprecation_date"
        case deprecationReason = "deprecation_reason"
        case deprecationReplacementFormula = "deprecation_replacement_formula"
        case deprecationReplacementCask = "deprecation_replacement_cask"
        case disableDate = "disable_date"
        case disableReason = "disable_reason"
        case disableReplacementFormula = "disable_replacement_formula"
        case disableReplacementCask = "disable_replacement_cask"
    }

    /// From a formula or cask object of `brew info --json=v2`. nil when
    /// none of the fields is set.
    static func decodeBrew(from decoder: Decoder) -> PackageLifecycle? {
        guard let c = try? decoder.container(keyedBy: JSONKeys.self) else { return nil }
        func s(_ k: JSONKeys) -> String? {
            guard let v = (try? c.decodeIfPresent(String.self, forKey: k)) ?? nil, !v.isEmpty else { return nil }
            return v
        }
        let l = PackageLifecycle(deprecationDate: s(.deprecationDate), deprecationReason: s(.deprecationReason),
                                 deprecationReplacementFormula: s(.deprecationReplacementFormula),
                                 deprecationReplacementCask: s(.deprecationReplacementCask),
                                 disableDate: s(.disableDate), disableReason: s(.disableReason),
                                 disableReplacementFormula: s(.disableReplacementFormula),
                                 disableReplacementCask: s(.disableReplacementCask))
        return l == PackageLifecycle() ? nil : l
    }

    /// brew's reason symbols in words (DeprecateDisable's two tables, brew
    /// 7.0.14). Anything else is brew's own free text and shown as is.
    public static let reasonText: [String: String] = [
        "does_not_build": String(localized: "does not build"),
        "no_license": String(localized: "has no license"),
        "repo_archived": String(localized: "has an archived upstream repository"),
        "repo_removed": String(localized: "has a removed upstream repository"),
        "unmaintained": String(localized: "is not maintained upstream"),
        "unreachable": String(localized: "is no longer reliably reachable upstream"),
        "unsupported": String(localized: "is not supported upstream"),
        "deprecated_upstream": String(localized: "is deprecated upstream"),
        "versioned_formula": String(localized: "is a versioned formula"),
        "checksum_mismatch": String(localized: "was built from a source file whose checksum changed upstream"),
        "discontinued": String(localized: "is discontinued upstream"),
        "moved_to_mas": String(localized: "is now only on the Mac App Store"),
        "no_longer_available": String(localized: "is no longer available upstream"),
        "no_longer_meets_criteria": String(localized: "no longer meets the criteria for casks"),
        "fails_gatekeeper_check": String(localized: "does not pass the macOS Gatekeeper check"),
    ]

    public static func describe(reason: String?) -> String? {
        guard let r = reason?.trimmingCharacters(in: .whitespaces), !r.isEmpty else { return nil }
        let key = r.hasPrefix(":") ? String(r.dropFirst()) : r
        return reasonText[key] ?? r
    }
}

/// A replacement brew names for a deprecated or disabled package.
public struct PackageReplacement: Equatable, Sendable {
    public var name: String
    public var kind: PackageKind
    public init(name: String, kind: PackageKind) {
        self.name = name
        self.kind = kind
    }
}

// MARK: - brew's failures

/// Why a brew command failed, when its output says so in a way Tankard
/// recognises. The raw output is always shown too.
public enum BrewFailureKind: String, Sendable, Equatable, CaseIterable {
    /// brew's lock: another brew is running (utils/lock.sh, or
    /// OperationInProgressError in exceptions.rb).
    case locked
    case network
    case diskFull
    case permissions
    /// 0.8.1: macOS's App Management permission stopped a change to an app
    /// in an Applications folder (Privacy & Security → App Management).
    case appManagement
    /// 0.8.3: a download didn't match the checksum brew expected
    /// (exceptions.rb ChecksumMismatchError: "SHA-256 mismatch").
    case checksum
    /// 0.8.6 (walkthrough L1): the download isn't on the server (HTTP 404):
    /// retrying the same address fails the same way.
    case notFound
    /// 0.8.6 (walkthrough L1): building from source failed.
    case buildFailed
    /// 0.8.7: brew 7 refused a package from a tap the user hasn't trusted
    /// (trust.rb, UntrustedTapError; UntrustedTapRefusal has the tap).
    case untrustedTap
    /// 0.8.8 (gauntlet 26): another brew (Terminal) was installing the same
    /// package at the same moment ("Bottle destination already exists":
    /// the other run's unpacked bottle was in brew's way). Retry works
    /// once it has finished.
    case concurrentInstall
    /// 0.9.7: the macOS installer (a cask's `.pkg`, run by brew with sudo)
    /// failed: `Failure while executing; `/usr/bin/sudo … /usr/sbin/installer
    /// -pkg …` exited with N` (scratch S0-b). brew's rollback doesn't put
    /// the old receipt back, and the installer may already have copied the
    /// new files (S0-c3: brew listed the old version, the receipt was gone,
    /// the payload was new).
    case installerFailed
    /// 0.9.8: the new version needs another operating system. brew prints
    /// "Error: Linux is required for this software." and "An unsatisfied
    /// requirement failed this build." (hcxtools 8.0.0 -> 8.1.0).
    case unsupportedPlatform
    /// brew won't install over a pinned dependency that is too old: "You must
    /// `brew unpin x` as installing y requires the latest version of pinned
    /// dependencies." (formula_installer.rb, check_pinned_dependencies)
    case pinnedDependency

    public var title: String {
        switch self {
        case .appManagement: return String(localized: "macOS blocked changing an app")
        case .locked: return String(localized: "Another Homebrew command is running")
        case .network: return String(localized: "Homebrew couldn't reach the network")
        case .diskFull: return String(localized: "The disk is full")
        case .permissions: return String(localized: "Homebrew couldn't write to its folders")
        case .checksum: return String(localized: "A download didn't match its checksum")
        case .notFound: return String(localized: "The download isn't on the server")
        case .buildFailed: return String(localized: "The build from source failed")
        case .untrustedTap: return String(localized: "This tap isn't trusted yet")
        case .concurrentInstall: return String(localized: "Another Homebrew run was installing it")
        case .installerFailed: return String(localized: "The macOS installer failed")
        case .unsupportedPlatform: return String(localized: "This update no longer supports macOS")
        case .pinnedDependency: return String(localized: "A package it needs is pinned")
        }
    }

    public var explanation: String {
        switch self {
        case .appManagement:
            return String(localized: "Tankard needs App Management permission. Allow it in System Settings → Privacy & Security → App Management, relaunch Tankard, then try again.")
        case .locked:
            return String(localized: "brew allows one command at a time. Wait for the other one (in Terminal, or another app) to finish, then retry.")
        case .network:
            return String(localized: "A download failed. Check the internet connection (or a VPN or proxy), then retry.")
        case .diskFull:
            return String(localized: "There's no space left to download or unpack. Free some space (Clean Up helps), then retry.")
        case .permissions:
            return String(localized: "The Homebrew folders aren't writable by this user. `brew doctor` (Homebrew ▸ Health) usually says which, and the command to fix it.")
        case .checksum:
            return String(localized: "The file brew downloaded isn't the one it expected: often an interrupted download, or a package that changed since brew last updated. Refresh (it runs brew update), then retry.")
        case .notFound:
            return String(localized: "The server answered 404 (not found) for the package's download. Trying the same address again fails the same way; brew update may bring a new one.")
        case .buildFailed:
            return String(localized: "brew couldn't build it on this Mac. The log below shows where it stopped; a newer version after brew update may build.")
        case .untrustedTap:
            return String(localized: "Homebrew loads formulae and casks from a third-party tap only once you trust the tap (brew trust). Trust it if you trust its author, then try again.")
        case .concurrentInstall:
            return String(localized: "Another Homebrew run (in Terminal, or another app) was probably installing the same package at the same moment. Retry once it has finished.")
        case .unsupportedPlatform:
            return String(localized: "The new version needs Linux, so Homebrew can't install it on this Mac. The version you have keeps working. Pin it to stop Tankard offering this update.")
        case .pinnedDependency:
            return String(localized: "It needs a newer version of a package you pinned, so Homebrew stopped. Unpin that package, then try again. The log below names it.")
        case .installerFailed:
            return String(localized: "The macOS installer stopped with an error after it had started, and Homebrew's rollback doesn't restore the installer's record. The package may be left partly installed even though Homebrew still lists the old version. Run it again to finish it; the log below has the installer's message.")
        }
    }
}

public enum BrewFailure {
    /// The first kind the lines match, most specific first (a lock message
    /// also says "process", a disk-full error can mention a path).
    public static func classify<S: Sequence>(_ lines: S) -> BrewFailureKind? where S.Element == String {
        let text = lines.joined(separator: "\n").lowercased()
        if text.contains("process is already running") || text.contains("process has already locked")
            || text.contains("another active homebrew") || text.contains("operationinprogresserror")
            || (text.contains("flock") && text.contains("lock")) {
            return .locked
        }
        // 0.9.8: brew's own line for a formula that needs Linux; before the
        // build check ("failed this build").
        if text.contains("linux is required for this software") { return .unsupportedPlatform }
        if text.contains("requires the latest version of pinned dependencies") { return .pinnedDependency }
        // 0.8.8: brew's per-package race with another run of the same install.
        if text.contains("bottle destination already exists") { return .concurrentInstall }
        // 0.8.7: before the build check (brew's error can come from a child process).
        if text.contains("from untrusted tap") || text.contains("untrustedtaperror") { return .untrustedTap }
        // 0.9.7: brew's own line for a failed pkg install (S0-b), before
        // the checks below (the installer's message can say anything).
        if isInstallerFailure(text) { return .installerFailed }
        if isAppManagementBlock(lines.map { $0 }) { return .appManagement }
        if text.contains("sha-256 mismatch") || text.contains("sha256 mismatch") || text.contains("checksum mismatch") {
            return .checksum
        }
        // 0.8.6 (L1): before the network check (curl's 22 is an HTTP error, not a lost connection).
        if text.contains("returned error: 404") || text.contains("404 not found") {
            return .notFound
        }
        if text.contains("no space left on device") || text.contains("disk full") || text.contains("enospc") {
            return .diskFull
        }
        if text.contains("could not resolve host") || text.contains("failed to connect to")
            || text.contains("network is unreachable") || text.contains("connection timed out")
            || text.contains("operation timed out") || text.contains("curl: (6)") || text.contains("curl: (7)")
            || text.contains("curl: (28)") || text.contains("curl: (35)") || text.contains("temporary failure in name resolution") {
            return .network
        }
        if text.contains("an exception occurred within a child process") || text.contains("failed executing:")
            || text.contains("builderror") || text.contains("/library/logs/homebrew/") {
            return .buildFailed
        }
        // a34-stop-eperm: `brew services stop` can print "Unable to stop"
        // and launchctl's "Operation not permitted". That is the bootout
        // being refused, not Homebrew failing to write its folders.
        let refusedStop = text.contains("unable to stop")
        if !refusedStop && (text.contains("permission denied") || text.contains("operation not permitted")
            || text.contains("is not writable") || text.contains("eacces")) {
            return .permissions
        }
        return nil
    }

    /// 0.9.7: "Failure while executing; `/usr/bin/sudo … /usr/sbin/installer
    /// -pkg …` exited with 1." (lower-cased text).
    static func isInstallerFailure(_ text: String) -> Bool {
        for line in text.split(separator: "\n") where line.contains("failure while executing") {
            if line.contains("/usr/sbin/installer"), line.contains("-pkg"), line.contains("exited with") { return true }
        }
        return false
    }

    /// 0.8.1: brew's output shows macOS's App Management permission
    /// blocking a change to an app. Matches brew 7's own messages
    /// (cask/staged.rb, install_steps.rb: "... because your terminal does
    /// not have App Management permissions."; cask/quarantine.rb: "Your
    /// terminal does not have App Management permissions"), macOS's
    /// "was prevented from modifying apps", and "Operation not permitted" on
    /// a path in an Applications folder (what touch/rm/mv/chown print when
    /// TCC refuses: brew's own write test prints
    /// "touch: <app>/.homebrew-write-test: Operation not permitted").
    public static func isAppManagementBlock<S: Sequence>(_ lines: S) -> Bool where S.Element == String {
        lines.contains { line in
            let l = line.lowercased()
            if l.contains("app management permission") { return true }
            if l.contains("prevented from modifying apps") { return true }
            if l.contains("operation not permitted"), l.contains("/applications/") { return true }
            return false
        }
    }
}

/// 0.8: brew commands that refuse and still exit 0. brew 7.0.14's
/// uninstall.rb and cask/uninstall.rb (and reinstall) print
/// "Error: <name> is pinned. You must unpin it to uninstall." with `onoe`,
/// which doesn't set a failing exit status, so the queue would see success
/// while nothing changed.
public enum BrewRefusal {
    /// 0.8.6 (walkthrough M3): brew had nothing to do. `brew upgrade x`
    /// after another brew (Terminal) upgraded it prints "Warning:
    /// <tap>/x 1.2 already installed" and exits 0. Only when nothing was
    /// upgraded, poured or built in the same output.
    public static func alreadyInstalled<S: Sequence>(_ lines: S) -> Bool where S.Element == String {
        onlyWarned(lines) { l in
            l.hasPrefix("Warning: ") && (l.hasSuffix(" already installed") || l.hasSuffix(" already installed."))
        }
    }

    /// brew had nothing to do because the app already updated itself: a
    /// named `brew upgrade --cask x` of an `auto_updates` cask whose app is
    /// current, with a receipt that isn't, prints "Warning: Not upgrading
    /// x, no newer app version was detected" and exits 0. Only when nothing
    /// was upgraded, poured or built in the same output.
    public static func appUpdatedItself<S: Sequence>(_ lines: S) -> Bool where S.Element == String {
        onlyWarned(lines) { $0.wholeMatch(of: /Warning: Not upgrading [^ ,]+, no newer app version was detected\.?/) != nil }
    }

    /// A line matches `warning` and no line says brew did any work.
    private static func onlyWarned<S: Sequence>(_ lines: S, _ warning: (String) -> Bool) -> Bool where S.Element == String {
        var warned = false
        for line in lines {
            let l = line.trimmingCharacters(in: .whitespaces)
            if l.hasPrefix("==> Upgrading") || l.hasPrefix("==> Pouring") || l.hasPrefix("==> Installing")
                || l.hasPrefix("==> Summary") || l.hasPrefix("==> Moving App") || l.hasPrefix("==> Downloading") {
                return false
            }
            if warning(l) { warned = true }
        }
        return warned
    }

    /// 0.8.8: the packages one brew command upgraded or poured, by name as
    /// brew printed it. `brew upgrade aws-c-auth` also upgrades the
    /// dependencies and dependents it needs:
    ///
    ///     ==> Upgrading aws-c-auth
    ///     ==> Upgrading aws-c-auth dependency: s2n (1.7.13 -> 1.7.14)
    ///     ==> Pouring aws-c-http--1.3.0.arm64_sequoia.bottle.tar.gz
    ///     ==> Upgraded 1 dependent
    ///     awscli 2.39.6 -> 2.41.1
    ///
    /// so a later `brew upgrade s2n` in the same run finds it "already
    /// installed": done by this run, not by another Homebrew command.
    /// Headings that count ("==> Upgrading 1 dependent of upgraded
    /// formulae:", "==> Upgrading 2 outdated packages:") are not names;
    /// the lines after "==> Upgraded …" and "==> Upgrading N … :" are
    /// ("name old -> new"). A formula or cask token may start with a digit
    /// ("1password", "7zip"); only `<digits> <word>` is a count heading.
    public static func upgradedNames<S: Sequence>(_ lines: S) -> Set<String> where S.Element == String {
        var names = Set<String>()
        var listing = false
        for line in lines {
            let l = line.trimmingCharacters(in: .whitespaces)
            if l.hasPrefix("==> ") {
                listing = false
                let rest = l.dropFirst(4)
                if rest.hasPrefix("Upgrading ") {
                    let body = rest.dropFirst("Upgrading ".count)
                    if let r = body.range(of: " dependency: ") {
                        // "aws-c-auth dependency: s2n (1.7.13 -> 1.7.14)"
                        if let name = body[r.upperBound...].split(separator: " ").first { names.insert(String(name)) }
                    } else if isUpgradeCountHeading(body) {
                        // "1 dependent of upgraded formulae:" — a list follows.
                        listing = body.hasSuffix(":")
                    } else if let name = body.split(separator: " ").first {
                        // "wget", "1password", "7zip 24.08 -> 24.09"
                        names.insert(String(name))
                    }
                } else if rest.hasPrefix("Upgraded ") {
                    listing = true
                } else if rest.hasPrefix("Pouring ") {
                    // "s2n--1.7.14.arm64_sequoia.bottle.tar.gz"
                    let file = rest.dropFirst("Pouring ".count)
                    if let r = file.range(of: "--") { names.insert(String(file[..<r.lowerBound])) }
                }
                continue
            }
            if listing {
                // "awscli 2.39.6 -> 2.41.1"
                let parts = l.split(separator: " ")
                if parts.count >= 4, parts[parts.count - 2] == "->" { names.insert(String(parts[0])) } else { listing = false }
            }
        }
        return names
    }

    /// Brew's count headings are `<digits> <word>`
    /// ("1 outdated package:", "2 outdated packages:"). A token that
    /// merely starts with a digit is a package name.
    private static func isUpgradeCountHeading(_ body: Substring) -> Bool {
        var i = body.startIndex
        guard i < body.endIndex, body[i].isNumber else { return false }
        while i < body.endIndex, body[i].isNumber {
            i = body.index(after: i)
        }
        guard i < body.endIndex, body[i] == " " else { return false }
        i = body.index(after: i)
        guard i < body.endIndex else { return false }
        return body[i].isLetter
    }

    /// Whether `name` (a package's name or full name, "tap/x" or "x") is
    /// among `upgraded` (brew prints core names short, tap names in full).
    public static func contains(_ upgraded: Set<String>, _ name: String) -> Bool {
        if upgraded.contains(name) { return true }
        func short(_ s: String) -> Substring { s.split(separator: "/").last ?? Substring(s) }
        let n = short(name)
        return upgraded.contains { short($0) == n }
    }

    public static func pinned<S: Sequence>(_ lines: S) -> Bool where S.Element == String {
        lines.contains { $0.contains(" is pinned. You must unpin it to ") }
    }

    /// `brew services stop` (stop.rb) prints
    /// `Warning: Unable to stop \`name\` (label: ...)` via `opoo` when the
    /// service is still loaded, and still exits 0. Restart stops first, so
    /// the same warning is a refused restart.
    public static func unableToStop<S: Sequence>(_ lines: S) -> Bool where S.Element == String {
        lines.contains { $0.trimmingCharacters(in: .whitespaces).hasPrefix("Warning: Unable to stop ") }
    }

    /// a34-stop-eperm: only `services stop` / `services restart` (the
    /// subcommand in arguments[1]), and only with exit 0. A later `stop`
    /// token, as in `services start -- stop`, is not this refusal.
    public static func refusedServiceStop(arguments: [String], exitCode: Int32, lines: [String]) -> Bool {
        guard exitCode == 0, arguments.count >= 2, arguments[0] == "services",
              ["stop", "restart"].contains(arguments[1]) else { return false }
        return unableToStop(lines)
    }

    /// 0.8.4: plain `brew uninstall` removes one keg; with more installed it
    /// prints "hello 1.0 is still installed." (or "hello 1.0 and 1.1 are
    /// still installed.") and exits 0 (brew 7.0.14 uninstall.rb:86). The
    /// versions it names for `name`, or nil when it printed no such line.
    public static func stillInstalled<S: Sequence>(_ lines: S, name: String) -> [String]? where S.Element == String {
        for line in lines {
            let l = line.trimmingCharacters(in: .whitespaces)
            guard l.hasPrefix(name + " ") else { continue }
            var rest = l.dropFirst(name.count + 1)
            if rest.hasSuffix(" is still installed.") {
                rest = rest.dropLast(" is still installed.".count)
            } else if rest.hasSuffix(" are still installed.") {
                rest = rest.dropLast(" are still installed.".count)
            } else {
                continue
            }
            // Utils::Text.to_sentence: "a", "a and b", "a, b, and c".
            let versions = rest.replacingOccurrences(of: ", and ", with: ", ")
                .replacingOccurrences(of: " and ", with: ", ")
                .split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            return versions
        }
        return nil
    }
}

// MARK: - brew doctor

/// One `Warning:` block of `brew doctor`.
public struct DoctorWarning: Equatable, Sendable, Identifiable {
    public var id: Int
    /// brew's first line, without "Warning: ".
    public var headline: String
    /// The whole block as brew printed it (headline included).
    public var raw: String
    public var kind: DoctorWarningKind?

    /// A plain-English title (brew's headline when the kind isn't known).
    public var title: String { kind?.title ?? headline }
    /// 0.8.5 (newbie review H5): a note that rarely matters in practice:
    /// shown as neutral information, not a warning. Unknown ones aren't.
    public var isHarmless: Bool { kind?.isHarmless ?? false }
    /// 0.8.5: what Tankard can do about it itself, instead of a command.
    public var action: DoctorFixAction? { kind?.action }
    public var explanation: String? { kind?.explanation }

    /// The command to fix it, shown and never run: the first indented
    /// command line in brew's block, else the kind's own.
    public var fixCommand: String? {
        let found = firstCommand
        // brew's fallback for broken CLT is `sudo rm -rf …`; lead with the
        // safe step and leave the destructive one in brew's text.
        if let found, found.contains("rm -rf"), let safe = kind?.defaultCommand { return safe }
        return found ?? kind?.defaultCommand
    }

    private var firstCommand: String? {
        for line in raw.split(separator: "\n").dropFirst() {
            let t = line.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("  "), !t.isEmpty else { continue }
            if t.hasPrefix("brew ") || t.hasPrefix("sudo ") || t.hasPrefix("printf ") || t.hasPrefix("echo ")
                || t.hasPrefix("export ") || t.hasPrefix("xcode-select") || t.hasPrefix("git ")
                || t.hasPrefix("rm ") || t.hasPrefix("chown ") || t.hasPrefix("softwareupdate") {
                return t
            }
        }
        return nil
    }
}

/// The doctor warnings Tankard explains. Matched on brew 7.0.14's wording
/// (Library/Homebrew/diagnostic.rb and extend/os/mac/diagnostic.rb).
public enum DoctorWarningKind: String, Sendable, Equatable, CaseIterable {
    case deprecatedDisabled
    case pathOrder
    case sbinNotInPath
    case unlinkedKegs
    case brokenSymlinks
    case strayFiles
    case outdatedCLT
    case outdatedXcode
    case unsupportedMacOS
    case missingDependencies
    case untrustedTaps
    case gitDirty
    case notWritable

    static func match(_ headline: String) -> DoctorWarningKind? {
        let h = headline.lowercased()
        if h.contains("deprecated or disabled") { return .deprecatedDisabled }
        if h.contains("\"sbin\" was not found in your path") { return .sbinNotInPath }
        if h.contains("/usr/bin occurs before") || h.contains("is not in your path") { return .pathOrder }
        if h.contains("unlinked kegs") { return .unlinkedKegs }
        if h.contains("broken symlinks") { return .brokenSymlinks }
        if h.contains("unbrewed") { return .strayFiles }
        if h.contains("command line tools") && (h.contains("outdated") || h.contains("too old") || h.contains("newer")) { return .outdatedCLT }
        if h.contains("xcode") && (h.contains("outdated") || h.contains("too old")) { return .outdatedXcode }
        if h.contains("you are using macos") || h.contains("unsupported") { return .unsupportedMacOS }
        if h.contains("missing dependencies") { return .missingDependencies }
        if h.contains("untrusted") { return .untrustedTaps }
        if h.contains("uncommitted modifications") || h.contains("not on the main branch") { return .gitDirty }
        if h.contains("not writable") { return .notWritable }
        return nil
    }

    public var title: String {
        switch self {
        case .deprecatedDisabled: return String(localized: "Some packages are deprecated or disabled")
        case .pathOrder: return String(localized: "Your PATH finds other tools before Homebrew's")
        case .sbinNotInPath: return String(localized: "Homebrew's sbin folder isn't in your PATH")
        case .unlinkedKegs: return String(localized: "Some packages are installed but not linked")
        case .brokenSymlinks: return String(localized: "There are broken links in Homebrew's folders")
        case .strayFiles: return String(localized: "Files Homebrew didn't install are in its folders")
        case .outdatedCLT: return String(localized: "The Command Line Tools are out of date")
        case .outdatedXcode: return String(localized: "Xcode is out of date")
        case .unsupportedMacOS: return String(localized: "This macOS version isn't supported by Homebrew")
        case .missingDependencies: return String(localized: "Some packages are missing dependencies")
        case .untrustedTaps: return String(localized: "Some taps aren't trusted")
        case .gitDirty: return String(localized: "Homebrew's own files have local changes")
        case .notWritable: return String(localized: "Some Homebrew folders aren't writable")
        }
    }

    public var explanation: String {
        switch self {
        case .deprecatedDisabled:
            return String(localized: "Homebrew no longer maintains them, or soon won't. The Deprecated filter lists them, with the replacement when brew names one.")
        case .pathOrder:
            return String(localized: "Commands in your shell may run the system's copy instead of Homebrew's. Only your shell profile changes this.")
        case .sbinNotInPath:
            return String(localized: "Some installed tools put commands in sbin; your shell won't find them by name until it's in PATH.")
        case .unlinkedKegs:
            return String(localized: "Their commands and libraries aren't in Homebrew's prefix. Usually an install or upgrade was interrupted.")
        case .brokenSymlinks:
            return String(localized: "Leftover links point at files that are gone. Usually harmless; brew cleanup removes most of them.")
        case .strayFiles:
            return String(localized: "Another installer put files in Homebrew's prefix. They can confuse builds from source.")
        case .outdatedCLT:
            return String(localized: "Formulae that build from source may fail. Software Update installs the new version.")
        case .outdatedXcode:
            return String(localized: "Formulae that build from source may fail. The App Store updates Xcode.")
        case .unsupportedMacOS:
            return String(localized: "Bottles may be missing and Homebrew won't help with issues. Things often still work.")
        case .missingDependencies:
            return String(localized: "A package needs something that isn't installed. Installing the missing ones fixes it.")
        case .untrustedTaps:
            return String(localized: "brew won't load formulae from third-party taps until you trust them.")
        case .gitDirty:
            return String(localized: "Edits in Homebrew's checkout can stop brew update. Resetting it discards them.")
        case .notWritable:
            return String(localized: "brew can't update or install while it can't write there.")
        }
    }

    /// 0.8.5: notes that don't stop anything from working for most people
    /// (brew's own doctor text says "if everything works, ignore them").
    public var isHarmless: Bool {
        switch self {
        case .strayFiles, .outdatedCLT, .outdatedXcode, .unsupportedMacOS, .brokenSymlinks,
             .sbinNotInPath, .deprecatedDisabled, .untrustedTaps:
            return true
        case .pathOrder, .unlinkedKegs, .missingDependencies, .gitDirty, .notWritable:
            return false
        }
    }

    /// 0.8.5: Tankard's own button for it, where it has one.
    public var action: DoctorFixAction? {
        switch self {
        case .brokenSymlinks: return .cleanUp
        case .outdatedCLT: return .softwareUpdate
        default: return nil
        }
    }

    /// A command when brew's block gives none.
    public var defaultCommand: String? {
        switch self {
        case .brokenSymlinks: return "brew cleanup"
        case .missingDependencies: return "brew missing"
        case .outdatedCLT: return "softwareupdate --list"
        default: return nil
        }
    }
}

/// 0.8.5: a button the Health sheet offers instead of a Terminal command.
public enum DoctorFixAction: String, Sendable, Equatable {
    /// Tankard's Clean Up… (the same `brew cleanup`).
    case cleanUp
    /// System Settings ▸ Software Update (the Command Line Tools update).
    case softwareUpdate
}

public struct DoctorReport: Equatable, Sendable {
    public var warnings: [DoctorWarning]
    /// brew's note that the warnings are for Homebrew maintainers.
    public var maintainersNote: Bool
    /// `Your system is ready to brew.`
    public var ready: Bool
    /// 0.8.8 (gauntlet 3, B6): brew doctor itself failed before it could
    /// check (offline, it tried to tap homebrew/core and git couldn't
    /// connect): its first "Error: " line. The sheet said "brew doctor
    /// printed no warnings."
    public var failure: String? = nil

    public static let maintainersMarker = "these warnings are just used to help the Homebrew maintainers"

    /// Parses the merged stdout and stderr of `brew doctor` (it exits 1
    /// whenever it warns; that's normal).
    public static func parse(_ text: String) -> DoctorReport {
        var warnings: [DoctorWarning] = []
        var current: [String]?
        func close() {
            guard var block = current else { return }
            while let last = block.last, last.trimmingCharacters(in: .whitespaces).isEmpty { block.removeLast() }
            let headline = String(block.first?.dropFirst("Warning: ".count) ?? "")
            warnings.append(DoctorWarning(id: warnings.count, headline: headline,
                                          raw: block.joined(separator: "\n"), kind: DoctorWarningKind.match(headline)))
            current = nil
        }
        for raw in text.components(separatedBy: "\n") {
            let line = raw.replacingOccurrences(of: "\r", with: "")
            if line.hasPrefix("Warning: ") {
                close()
                current = [line]
            } else if current != nil {
                current?.append(line)
            }
        }
        close()
        // brew's headline can wrap onto the next line; take the first sentence's lines.
        for i in warnings.indices where warnings[i].kind == nil {
            let joined = warnings[i].raw.split(separator: "\n", omittingEmptySubsequences: false).prefix(2).joined(separator: " ")
            if let k = DoctorWarningKind.match(joined) { warnings[i].kind = k }
        }
        let ready = text.contains("Your system is ready to brew")
        let error = text.components(separatedBy: "\n").lazy
            .map { $0.replacingOccurrences(of: "\r", with: "") }
            .first { $0.hasPrefix("Error: ") }
            .map { String($0.dropFirst("Error: ".count)).trimmingCharacters(in: .whitespaces) }
        let failure = ready ? nil : error.map { $0.count > 200 ? String($0.prefix(199)) + "…" : $0 }
        return DoctorReport(warnings: warnings,
                            maintainersNote: text.contains(maintainersMarker),
                            ready: ready, failure: failure)
    }
}

/// `brew missing`: "<formula>: <missing> <missing>" lines.
public enum MissingDependencies {
    public static func parse(_ text: String) -> [(formula: String, missing: [String])] {
        text.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else { return nil }
            let missing = parts[1].split(separator: " ").map(String.init)
            guard !missing.isEmpty else { return nil }
            return (String(parts[0]).trimmingCharacters(in: .whitespaces), missing)
        }
    }
}

// MARK: - brew autoremove

/// What `brew autoremove --dry-run` would uninstall. brew 7.0.14
/// (cleanup.rb) prints `==> Would autoremove N unneeded formula(e):` and
/// then one full name per line; nothing at all when there is nothing.
public struct AutoremovePlan: Equatable, Sendable {
    public var formulae: [String]

    public init(formulae: [String]) { self.formulae = formulae }

    public static let dryRunArguments = ["autoremove", "--dry-run"]
    public static let runArguments = ["autoremove"]

    public static func parse(_ text: String) -> AutoremovePlan {
        var names: [String] = []
        var inList = false
        for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("==>") {
                inList = line.lowercased().contains("would autoremove")
                continue
            }
            guard inList else { continue }
            if line.isEmpty { inList = false; continue }
            if line.hasPrefix("Warning:") || line.hasPrefix("Error:") { inList = false; continue }
            names.append(line)
        }
        return AutoremovePlan(formulae: names)
    }

    /// The command that keeps one of them: mark it installed on request.
    public static func keepCommand(_ name: String) -> String {
        "brew tab --installed-on-request \(name)"
    }

    /// 0.8.5: `brew tab --installed-on-request --formula a b`: marks them as
    /// installed by you, which is brew's own way to keep a formula out of
    /// every later `brew autoremove` (and what it needs with it).
    public static func keepArguments(_ names: [String]) -> [String] {
        ["tab", "--installed-on-request", "--formula"] + names
    }

    /// 0.8.5: formulae people often use directly in Terminal (python3, node,
    /// ruby…) although Homebrew installed them only for something else.
    /// Removing one breaks the command, so the sheet flags them.
    public static func oftenUsedDirectly(_ name: String) -> Bool {
        let short = name.split(separator: "/").last.map(String.init) ?? name
        let base = short.split(separator: "@").first.map(String.init) ?? short
        return directUseNames.contains(base)
    }

    static let directUseNames: Set<String> = [
        "python", "node", "ruby", "perl", "php", "go", "rust", "openjdk", "lua", "deno", "bun",
        "git", "curl", "wget", "sqlite", "postgresql", "mysql", "redis", "gcc", "llvm", "cmake",
        "imagemagick", "ffmpeg", "pandoc", "jq", "yarn", "pnpm", "erlang", "elixir", "ghc", "dotnet",
    ]
}
