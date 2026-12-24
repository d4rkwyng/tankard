import Foundation

/// 0.8.3: Tankard's sudo password dialog ("askpass" helper).
///
/// brew runs some cask steps with sudo (a `.pkg` installer, `pkgutil
/// --forget`, removing root-owned files). Tankard runs brew with stdin
/// /dev/null and no terminal, so sudo can't read a password and the step
/// failed. Homebrew passes `-A` to /usr/bin/sudo when `SUDO_ASKPASS` is set
/// (system_command.rb, env_config.rb), and bin/brew keeps `SUDO_ASKPASS`
/// and every `HOMEBREW_*` variable when it rebuilds its environment. With
/// `-A`, sudo runs the helper as the user, with its prompt as argv[1], and
/// reads the password from the helper's stdout. Exiting non-zero (Cancel)
/// makes sudo fail ("no password was provided").
///
/// The helper is `Tankard.app/Contents/Helpers/TankardPassword.app`
/// (Sources/tankard-askpass; before 0.8.8 `Contents/MacOS/tankard-askpass`). This file holds what it and the app share:
/// the variable names, reading the request, and the dialog's words. No
/// password ever passes through here.
public enum Askpass {
    /// The variable Homebrew reads; its value is the helper's path.
    public static let askpassKey = "SUDO_ASKPASS"
    /// The brew command the password is for, as Tankard shows it
    /// ("brew upgrade --cask windows-app"), set per command. 0.8.4: the
    /// dialog derives its one-line purpose from it ("To upgrade
    /// windows-app.") and shows the command itself under Details. A
    /// `HOMEBREW_` name because bin/brew drops every other variable it
    /// doesn't know (it keeps `HOMEBREW_*`); sudo then hands its own
    /// environment to the helper.
    public static let contextKey = "HOMEBREW_TANKARD_ASKPASS_CONTEXT"
    /// Homebrew's switch that makes it never run sudo (env_config.rb). Set
    /// for automatic updates, which must never ask for a password.
    public static let noSudoKey = "HOMEBREW_NO_SUDO"
    /// The helper's executable name.
    public static let helperName = "tankard-askpass"
    /// 0.8.8 (gauntlet 3, B4): the helper is an app of its own inside
    /// Tankard.app, with its own Info.plist: `LSUIElement` (never a Dock
    /// icon) and its own bundle id. In Contents/MacOS it ran under
    /// Tankard's Info.plist and bundle id, and each dialog (one per sudo)
    /// left another Tankard icon in the Dock.
    public static let helperAppName = "TankardPassword.app"
    /// Where the helper's executable is, relative to Tankard.app.
    public static let helperRelativePath = "Contents/Helpers/\(helperAppName)/Contents/MacOS/\(helperName)"

    /// Debug hooks of the helper (never set by Tankard):
    /// - describe: write the dialog's text to stderr and exit 1, no window;
    /// - snapshot: show the dialog, write it as a PNG to this path, exit 1.
    /// Neither reads or prints a password.
    public static let describeKey = "TANKARD_ASKPASS_DESCRIBE"
    public static let snapshotKey = "TANKARD_ASKPASS_SNAPSHOT"
    /// Test hook for the retry wording ("1": show it).
    public static let retryKey = "TANKARD_ASKPASS_RETRY"
    /// Snapshot hook (0.8.4): "1" opens Details before the picture.
    public static let detailsKey = "TANKARD_ASKPASS_DETAILS"

    public static let maxContextLength = 400
    public static let maxPromptLength = 120
    /// The dialog gives up (exit 1, as Cancel) after this long, so a
    /// forgotten dialog doesn't hold brew and the queue forever.
    public static let timeout: TimeInterval = 300
    /// sudo calls the helper again after a wrong password, from the same
    /// sudo process. If that sudo has been running longer than this when
    /// the helper starts, the dialog says the last password was wrong. The
    /// first call comes well under a second after sudo starts; a retry
    /// comes after sudo's ~2 s failure delay (measured: 2 s even when the
    /// wrong answer is instant) plus the user's typing.
    public static let retryThreshold: TimeInterval = 1.5

    /// 0.9.6: Tankard prefixes the context with `TANKARD_PASSWORD=N/M` when
    /// several password steps are planned, so the dialog can say "about N of
    /// M". Display-only: stripped before the brew command is parsed or shown
    /// under Details; never an environment variable brew reads.
    public static let passwordOfKey = "TANKARD_PASSWORD"

    /// 0.9.6: this step is N of M planned password prompts (M > 1).
    public struct PasswordOf: Equatable, Sendable {
        public var n: Int
        public var m: Int
        public init(n: Int, m: Int) { self.n = n; self.m = m }
    }

    /// The environment for one brew command that may run sudo: the helper
    /// and the dialog's context. Empty without a helper.
    public static func environment(helper: String?, context: String) -> [String: String] {
        guard let helper, !helper.isEmpty else { return [:] }
        return [askpassKey: helper, contextKey: sanitize(context, limit: maxContextLength)]
    }

    /// 0.9.6: the context string for one step. With `passwordOf` (N of M,
    /// M > 1), prefixes `TANKARD_PASSWORD=N/M` so the dialog can count;
    /// otherwise the command alone. Always sanitized by `environment`.
    public static func context(command: String, passwordOf: PasswordOf? = nil) -> String {
        guard let passwordOf, passwordOf.m > 1, passwordOf.n >= 1, passwordOf.n <= passwordOf.m else {
            return command
        }
        return "\(passwordOfKey)=\(passwordOf.n)/\(passwordOf.m) \(command)"
    }

    /// 0.9.6: N/M from a leading `TANKARD_PASSWORD=N/M`, when present and valid.
    public static func passwordOf(context: String) -> PasswordOf? {
        let first = context.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true).first.map(String.init) ?? ""
        guard first.hasPrefix(passwordOfKey + "=") else { return nil }
        let rest = String(first.dropFirst(passwordOfKey.count + 1))
        let parts = rest.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2, let n = Int(parts[0]), let m = Int(parts[1]), m > 1, n >= 1, n <= m else { return nil }
        return PasswordOf(n: n, m: m)
    }

    /// 0.9.6: the brew command as shown under Details (no password counter prefix).
    public static func displayCommand(from context: String) -> String {
        let first = context.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true).first.map(String.init) ?? ""
        guard first.hasPrefix(passwordOfKey + "="),
              let rest = context.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true).dropFirst().first else {
            return context
        }
        return String(rest)
    }

    /// Single line, no control characters (a newline or escape can't fake a
    /// second paragraph or button text), at most `limit` characters.
    /// 0.8.4: a longer text is cut after the last whole word that fits and
    /// ends in " …" (a word of its own), so a package name is never cut in
    /// half; only a single word longer than the limit is cut mid-word.
    public static func sanitize(_ s: String, limit: Int) -> String {
        let cleaned = String(String.UnicodeScalarView(s.unicodeScalars.map { scalar in
            CharacterSet.controlCharacters.contains(scalar) || CharacterSet.newlines.contains(scalar) ? " " : scalar
        }))
        let collapsed = cleaned.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
        guard collapsed.count > limit else { return collapsed }
        // Room for " …"; the cut falls on a space within it.
        let head = collapsed.prefix(max(limit - 1, 0))
        if let space = head.lastIndex(of: " ") {
            return collapsed[..<space].trimmingCharacters(in: .whitespaces) + " " + ellipsis
        }
        return String(collapsed.prefix(max(limit - 1, 0))) + ellipsis
    }

    /// The mark a cut text ends with.
    public static let ellipsis = "…"

    /// What the helper was asked, read from its argv and environment.
    public struct Request: Equatable, Sendable {
        /// sudo's prompt ("Password:", or "Password for alex:" when brew
        /// asks for another user), cleaned.
        public var prompt: String
        /// Tankard's sentence about the step; nil when not set (the helper
        /// run some other way) or empty.
        public var context: String?
        public var isRetry: Bool

        public init(prompt: String, context: String?, isRetry: Bool) {
            self.prompt = prompt
            self.context = context
            self.isRetry = isRetry
        }
    }

    /// `arguments` is the full argv (argv[0] first). `parentAge`: how long
    /// the calling sudo has been running, when known.
    public static func request(arguments: [String], environment: [String: String],
                               parentAge: TimeInterval? = nil) -> Request {
        let raw = arguments.count > 1 ? arguments[1] : ""
        var prompt = sanitize(raw, limit: maxPromptLength)
        if prompt.isEmpty { prompt = "Password:" }
        let context = environment[contextKey].map { sanitize($0, limit: maxContextLength) }.flatMap { $0.isEmpty ? nil : $0 }
        let retry = environment[retryKey] == "1" || (parentAge.map { $0 > retryThreshold } ?? false)
        return Request(prompt: prompt, context: context, isRetry: retry)
    }

    /// What a brew command does, for the dialog's one line (0.8.4).
    public struct Step: Equatable, Sendable {
        public enum Action: String, Sendable { case install, reinstall, upgrade, uninstall }
        public var action: Action
        /// The package names, without a tap ("homebrew/cask/x" is "x").
        public var names: [String]
        /// 0.8.4: the command was cut (it ends in "…"), so there are more
        /// names than `names`; a name cut in half is left out.
        public var isCut: Bool
        /// 0.9.6: planned password-step index (N of M), when the context
        /// carried `TANKARD_PASSWORD=N/M` (M > 1).
        public var passwordOf: PasswordOf?

        public init(action: Action, names: [String], isCut: Bool = false, passwordOf: PasswordOf? = nil) {
            self.action = action
            self.names = names
            self.isCut = isCut
            self.passwordOf = passwordOf
        }
    }

    /// Reads a command as Tankard displays it: optional `NAME=value`
    /// settings, `brew` (or a path ending in /brew), the verb, then options
    /// and package names. nil for anything else. Text only: nothing is run.
    /// 0.9.6: a leading `TANKARD_PASSWORD=N/M` is recorded on the step and
    /// dropped like other `NAME=value` prefixes.
    public static func step(command: String) -> Step? {
        var words = command.split(separator: " ").map(String.init)
        // 0.8.4: a cut command ("… a b …" or, for one overlong word, "ab…"):
        // drop the mark and whatever word it ends.
        var isCut = false
        if let last = words.last, last.hasSuffix(ellipsis) {
            words.removeLast()
            isCut = true
        }
        var passwordOf: PasswordOf?
        while let w = words.first, w.contains("="), !w.hasPrefix("-") {
            if passwordOf == nil { passwordOf = Self.passwordOf(context: w) }
            words.removeFirst()
        }
        guard words.count >= 3, words[0] == "brew" || words[0].hasSuffix("/brew"),
              let action = Step.Action(rawValue: words[1]) else { return nil }
        let names = words.dropFirst(2).filter { !$0.hasPrefix("-") }.map { word -> String in
            let unquoted = word.count >= 2 && word.hasPrefix("'") && word.hasSuffix("'") ? String(word.dropFirst().dropLast()) : word
            return unquoted.split(separator: "/").last.map(String.init) ?? unquoted
        }.filter { !$0.isEmpty }
        return names.isEmpty ? nil : Step(action: action, names: names, isCut: isCut, passwordOf: passwordOf)
    }

    /// The helper inside an app bundle, when it is there and executable.
    public static func helperPath(appBundle: URL, fileManager: FileManager = .default) -> String? {
        guard appBundle.pathExtension == "app" else { return nil }
        let path = appBundle.appendingPathComponent(helperRelativePath).path
        return fileManager.isExecutableFile(atPath: path) ? path : nil
    }
}

/// The dialog's words. In the app's string catalog: bundle-app.sh copies
/// the app's .lproj folders into the helper's own bundle (0.8.8), so it
/// reads the same Localizable.strings as the app.
///
/// 0.8.4: short. A title, one line for what the password is for, one line
/// on where it goes; the brew command itself under a collapsed Details.
public enum AskpassText {
    public static var title: String { String(localized: "Tankard needs your password") }
    public static var retryTitle: String { String(localized: "Wrong password, try again.") }
    /// Where the password goes.
    public static var promise: String { String(localized: "Goes only to sudo, never stored.") }
    /// The disclosure that shows the command.
    public static var details: String { String(localized: "Details") }
    public static var ok: String { String(localized: "OK") }
    public static var cancel: String { String(localized: "Cancel") }
    /// sudo's usual prompt in the user's language; any other prompt
    /// ("Password for alex:") is shown as sudo wrote it.
    public static func promptLabel(_ prompt: String) -> String {
        prompt == "Password:" ? String(localized: "Password:") : prompt
    }

    /// "To upgrade windows-app." from the command in the context; a
    /// generic line when there is no context or it isn't a brew install,
    /// reinstall, upgrade or uninstall. 0.9.6: with a planned password
    /// count, "To upgrade windows-app (about 2 of 4 that need your password)."
    /// ("about": a runtime sudo can still ask for one that wasn't counted,
    /// or the same step can ask twice).
    public static func purpose(_ r: Askpass.Request) -> String {
        guard let step = r.context.flatMap(Askpass.step(command:)) else {
            return String(localized: "For a brew step that needs administrator rights.")
        }
        let names = nameList(step)
        if let of = step.passwordOf {
            switch step.action {
            case .install: return String(localized: "To install \(names) (about \(of.n) of \(of.m) that need your password).")
            case .reinstall: return String(localized: "To reinstall \(names) (about \(of.n) of \(of.m) that need your password).")
            case .upgrade: return String(localized: "To upgrade \(names) (about \(of.n) of \(of.m) that need your password).")
            case .uninstall: return String(localized: "To uninstall \(names) (about \(of.n) of \(of.m) that need your password).")
            }
        }
        switch step.action {
        case .install: return String(localized: "To install \(names).")
        case .reinstall: return String(localized: "To reinstall \(names).")
        case .upgrade: return String(localized: "To upgrade \(names).")
        case .uninstall: return String(localized: "To uninstall \(names).")
        }
    }

    /// 0.8.4: at most `maxNames` names in the line. More (or a cut command)
    /// show the first `shownWhenMore` and a count: "xz, wget and 7 more", or
    /// "xz, wget and more" when the command was cut and the count unknown.
    public static let maxNames = 3
    public static let shownWhenMore = 2

    static func nameList(_ step: Askpass.Step) -> String {
        if step.names.count <= maxNames && !step.isCut {
            return step.names.joined(separator: ", ")
        }
        let shown = step.names.prefix(shownWhenMore).joined(separator: ", ")
        if step.isCut { return String(localized: "\(shown) and more") }
        return String(localized: "\(shown) and \(step.names.count - shownWhenMore) more")
    }

    /// The text under the title: two short lines.
    public static func body(_ r: Askpass.Request) -> String {
        purpose(r) + "\n" + promise
    }

    /// What Details shows: the command, as Tankard displays it; nil without one.
    /// 0.9.6: without the password-counter prefix (display-only for the purpose line).
    public static func command(_ r: Askpass.Request) -> String? {
        r.context.map(Askpass.displayCommand(from:))
    }

    /// The describe hook's output: every visible string, one per line.
    public static func describe(_ r: Askpass.Request) -> String {
        var lines = [r.isRetry ? retryTitle : title, body(r), promptLabel(r.prompt) + " [secure text field]"]
        if let c = command(r) { lines.append("[▸ \(details)] \(c)") }
        lines.append("[\(ok)] [\(cancel)]")
        return lines.joined(separator: "\n") + "\n"
    }
}

/// 0.8.3 (security review): the helper answers only Tankard's own brew run.
/// Without this, any process could run
/// `SUDO_ASKPASS=…/tankard-askpass sudo -A <anything>` with friendly
/// context text and get a signed, Tankard-branded password dialog, or run
/// the helper with its stdout on a pipe and read the password.
///
/// The helper allows a request only when
/// 1. its parent is the real sudo: the kernel's path of the parent process
///    (proc_pidpath, symlinks resolved) is `/usr/bin/sudo`, which SIP
///    protects. A process name (p_comm) is not enough: anyone can name a
///    program "sudo". Any other parent (a shell, `| cat`, a file) is refused.
/// 2. walking up from sudo's parent (brew's Ruby, bash, …), at most
///    `maxAncestors` steps, it finds the Tankard executable of the helper's
///    own bundle: `<bundle>/Contents/MacOS/Tankard`, from the helper's own
///    kernel path (so a symlink to the helper resolves to the real one),
///    and the helper must itself sit at
///    `<bundle>.app/Contents/Helpers/TankardPassword.app/Contents/MacOS/tankard-askpass`
///    (0.8.8; before, `<bundle>.app/Contents/MacOS/tankard-askpass`).
///    A helper copied elsewhere has no Tankard of its own above it.
/// 3. when the helper is signed with a Team ID (a Developer ID release),
///    that Tankard process is validly signed by the same team. This stops a
///    copy of the helper placed in a home-made bundle next to a program
///    called "Tankard". Ad-hoc builds have no Team ID; there only 1 and 2 apply.
///
/// The decision is this pure function; `tankard-askpass/main.swift` gathers
/// its inputs from the kernel and Security.framework.
public enum AskpassGate {
    public static let sudoPath = "/usr/bin/sudo"
    public static let maxAncestors = 10
    static let helperSuffix = ".app/" + Askpass.helperRelativePath

    public enum Decision: Equatable, Sendable {
        case allow
        case deny(String)
    }

    /// The Tankard executable that must be above sudo, from the helper's
    /// own resolved path; nil when the helper isn't inside an app bundle.
    public static func expectedTankard(helperPath: String) -> String? {
        guard helperPath.hasPrefix("/"), helperPath.hasSuffix(helperSuffix) else { return nil }
        return String(helperPath.dropLast(Askpass.helperRelativePath.count)) + "Contents/MacOS/Tankard"
    }

    /// - parentPath: the parent process's resolved executable path (nil: unknown).
    /// - ancestorPaths: resolved paths of sudo's parent, its parent, … in
    ///   order, as far as they could be read (nil entries: unreadable).
    /// - helperPath: the helper's own resolved path.
    /// - helperTeam / tankardTeam: Team IDs (nil: none, or the Tankard
    ///   process's signature didn't check out).
    /// - ticketMatched: 0.8.8 (security review #3): one of sudo's ancestors
    ///   is a brew Tankard started for a step that may need a password
    ///   (`AskpassTicket.matches`). The helper always passes it; the default
    ///   is for tests of the other checks.
    public static func decide(parentPath: String?, ancestorPaths: [String?], helperPath: String,
                              helperTeam: String? = nil, tankardTeam: String? = nil,
                              ticketMatched: Bool = true) -> Decision {
        guard parentPath == sudoPath else {
            return .deny("parent is not \(sudoPath) (\(parentPath ?? "unknown"))")
        }
        guard let expected = expectedTankard(helperPath: helperPath) else {
            return .deny("helper is not inside an app bundle (\(helperPath))")
        }
        guard ancestorPaths.prefix(maxAncestors).contains(where: { $0 == expected }) else {
            return .deny("no \(expected) above sudo within \(maxAncestors) processes")
        }
        if let helperTeam, helperTeam != tankardTeam {
            return .deny("\(teamMismatch) \(helperTeam)")
        }
        guard ticketMatched else {
            return .deny("this sudo doesn't come from a Tankard step that may need a password (no matching ticket in \(AskpassTicket.directory(home: "~")))")
        }
        return .allow
    }

    /// Whether the Tankard that was above sudo when the dialog opened has
    /// gone (it crashed, or was force quit): its open dialog ends as Cancel
    /// does, since `decide` would refuse to show one now. The start time
    /// tells a reused pid apart. nil (it couldn't be read then): unknown, so
    /// the dialog stays.
    public static func tankardGone(_ tankard: AskpassTicket.Ticket?,
                                   start: (Int32) -> AskpassTicket.ProcessStart? = { AskpassTicket.processStart($0) }) -> Bool {
        guard let tankard else { return false }
        return start(tankard.pid) != tankard.start
    }

    /// The team check's refusal, before the Team ID.
    static let teamMismatch = "Tankard process is not signed by team"

    /// 0.9.11: the helper's refusal line names this when the Tankard above
    /// sudo failed its signature check because its bundle was replaced on
    /// disk while it ran (brew upgraded the tankard cask). Words for the log
    /// only: the app never reads a refusal from brew's output (a cask can
    /// print this line); it reads the step's refusal mark
    /// (AskpassTicket.markRefused) and decides "replaced" from its own
    /// bundle (SelfBundleIdentity).
    public static let replacedMarker = "the running Tankard was replaced on disk"

    /// errSecCSStaticCodeChanged (-67034): "the code on disk does not match
    /// what is running". Measured with SecCodeCheckValidity on a running
    /// process whose bundle was removed and a new one moved in at the same
    /// path (brew's cask upgrade); its proc_pidpath is the old path again.
    public static let staticCodeChanged: Int32 = -67034
    /// errSecCSBadObjectFormat (-67049): what SecCodeCopyGuestWithAttributes
    /// itself returned for a running Tankard 0.9.9 once brew had replaced
    /// /Applications/Tankard.app with 0.9.10 (macOS 26 VM, 2026-12-05); it
    /// returned success for the same process before the replacement.
    public static let badObjectFormat: Int32 = -67049

    /// Either failure: the running code no longer matches its bundle on disk.
    public static func isCodeChanged(_ status: Int32) -> Bool { status == staticCodeChanged || status == badObjectFormat }

    /// 0.9.11: the line after "tankard-askpass: " for a refusal. The decision
    /// is the same either way (a refusal); only the words differ: when the
    /// team check refused because the running Tankard's code no longer
    /// matches its bundle on disk, say that and what to do.
    public static func refusal(_ why: String, tankardCodeChanged: Bool) -> String {
        if tankardCodeChanged, why.hasPrefix(teamMismatch) {
            return "refused: \(replacedMarker) (\(why)); its password dialog works again once Tankard is relaunched."
        }
        return "refused: \(why). Only Tankard's own brew commands can use this dialog."
    }
}
