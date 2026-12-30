import Foundation
import os

// 0.9.7: Stop Now at safe points only (scratch/tankard-stopnow-design.md,
// "Addendum: safe points", decisions of 2026-12-01, review round 2).
//
// A SIGINT to brew is an `Interrupt`, which is not a `StandardError`, so
// a cask upgrade's `rescue => e` rollback (cask/upgrade.rb:527-534) never
// runs: an interrupted cask is left half upgraded, and a pkg's root
// installer goes on running after brew has gone (S0-e).
//
// The safe points (round 2: exact, never inferred from a snapshot race):
//   1. Not started: a Stop Now that lands before posix_spawn means brew is
//      never spawned (no signal at all).
//   2. A download-only step (`brew fetch`, the queue's prefetch step,
//      `StopPolicy.interruptAtOnce`): SIGINT at once. It installs nothing.
//   3. Inside an install or uninstall step (`brew install/upgrade/reinstall/uninstall/autoremove`,
//      `StopPolicy.safePoints`), only:
//      a. the password dialog: Tankard's own askpass helper (the exact
//         SUDO_ASKPASS path) runs under sudo, below brew, with no root
//         worker. Gate S3/B5 (option b): also after brew has started
//         a package (on a pkg cask upgrade the first sudo is the uninstall
//         step, after "==> Upgrading"). Stop Now asks the helper to CANCEL
//         THE DIALOG (AskpassTicket.requestStop); the helper takes it
//         through its one decision (first wins, as a screen lock): sudo
//         fails, and brew handles an ordinary error in its `rescue => e`
//         with its normal rollback. If the user's OK came first, the stop
//         holds as anywhere else. No signal anywhere on that path.
//      b. a formula's build from source (`interruptSourceBuilds`, on): the
//         step is a formula the plan builds from source AND a build tool
//         (compiler, make, cmake, ninja, cargo, ...) runs below brew now.
//         SIGINT once (brew and the build's own session), never SIGTERM or
//         SIGKILL: brew's build `rescue Exception` + Utils::Interrupts.ignore
//         removes the unfinished keg (formula_installer.rb:1313-1330).
//         Never for a cask, never for pour, link or post_install.
//   4. Between packages: brew's own exit. One brew per package, so the
//      queue starting nothing after it is the stop.
// Anywhere else it holds: no signal, brew finishes the package, and Tankard
// waits for brew's whole process group to end before it reports. There is
// no SIGTERM/SIGKILL escalation for install steps at all.
//
// Option A (several casks in one brew) is not built yet. The hook for it
// is this rule as it stands: a group is one brew, so Stop Now lets that
// brew finish (`StopDecision.hold`).

/// What brew's output says it is doing, as far as it can be trusted.
///
/// brew's stdout is block-buffered on a pipe (`brew.rb:40-41` syncs it only
/// with `CI` set) while stderr is not, and both arrive on one pipe. So a
/// line that starts a package (`==> Upgrading`, `==> Pouring`: stdout) can
/// arrive long after brew got there, while `==> Fetching downloads for:`
/// (stderr) arrives at once. Round 2: the phase is never a reason to
/// signal. (Gate S3/B5: it no longer ends the password safe point either;
/// `installing` only makes Stop Now hold when no dialog is up.)
public enum BrewPhase: Sendable, Equatable {
    /// Nothing that tells the phase yet.
    case idle
    /// A fetch or download heading, and nothing after it that starts or
    /// changes a package.
    case fetching
    /// A line that starts or changes a package was seen. Stays so for the
    /// rest of this brew (v1: a brew with several units is one unit).
    case installing
}

/// Reads brew's output (chunks, not lines) and keeps `BrewPhase`.
public struct PhaseDetector: Sendable, Equatable {
    public private(set) var phase: BrewPhase = .idle
    private var partial = ""

    public init() {}

    /// Headings that mean downloads (`install.rb:154,167,285,321`,
    /// `cmd/fetch.rb`).
    static let fetchPrefixes = ["==> Fetching", "==> Downloading"]
    /// Headings that start or change a package (formula_installer.rb,
    /// cask/upgrade.rb:455, cask/installer.rb, artifact/moved.rb, pkg.rb).
    static let installPrefixes = [
        "==> Upgrading", "==> Installing", "==> Reinstalling", "==> Pouring", "==> Moving", "==> Backing up",
        "==> Uninstalling", "==> Running installer", "==> Linking", "==> Unlinking", "==> Finishing up",
        "==> Purging", "==> Removing", "==> Caveats", "==> Summary", "==> Artifact", "==> Staging",
        "==> Running uninstall", "==> Quitting", "==> Upgraded", "==> Installed", "==> Cleaning", "🍺",
    ]

    /// Feeds raw output. Lines end at "\n" or "\r"; the unfinished tail is
    /// kept, and already counts when it holds a whole install heading.
    public mutating func feed(_ data: Data) {
        feed(String(decoding: data, as: UTF8.self))
    }

    public mutating func feed(_ text: String) {
        var buffer = partial + text
        while let end = buffer.firstIndex(where: { $0 == "\n" || $0 == "\r" }) {
            see(String(buffer[..<end]))
            buffer = String(buffer[buffer.index(after: end)...])
        }
        partial = buffer
        let t = partial.trimmingCharacters(in: .whitespaces)
        if phase != .installing, !Self.isPlan(t), Self.installPrefixes.contains(where: { t.hasPrefix($0) }) {
            // An unfinished "==> Upgrading 2 outd…" could still be the plan.
            if !(t.hasPrefix("==> Upgrading ") && t.dropFirst("==> Upgrading ".count).first?.isNumber == true) {
                phase = .installing
            }
        }
    }

    /// "==> Upgrading 2 outdated packages:" (the plan, not a package).
    static func isPlan(_ t: String) -> Bool {
        guard t.hasPrefix("==> Upgrading ") else { return false }
        let rest = t.dropFirst("==> Upgrading ".count)
        guard rest.first?.isNumber == true else { return false }
        return rest.contains("outdated")
    }

    public mutating func see(_ line: String) {
        guard phase != .installing else { return }
        let t = line.trimmingCharacters(in: .whitespaces)
        // The plan brew prints before it downloads ("==> Upgrading 2
        // outdated packages:") changes nothing.
        if Self.isPlan(t) { return }
        if Self.installPrefixes.contains(where: { t.hasPrefix($0) }) {
            phase = .installing
        } else if Self.fetchPrefixes.contains(where: { t.hasPrefix($0) }) {
            phase = .fetching
        }
    }
}

/// How a stop treats the running command.
public enum StopPolicy: Sendable, Equatable {
    /// SIGINT at once, then SIGTERM and SIGKILL after the graces (as
    /// before 0.9.7): commands that don't change a package on disk
    /// (`brew fetch`, `update`, `cleanup`, taps) and anything that isn't brew.
    case interruptAtOnce
    /// Only at a safe point (see the top of this file); otherwise hold and
    /// wait for brew's group. Never SIGTERM or SIGKILL.
    case safePoints

    /// brew's `install`, `upgrade`, `reinstall`, `uninstall` and `autoremove` (what
    /// Upgrade, Install, Reinstall, Uninstall, Adopt, Replace and a
    /// restore's reinstall run) get safe points; anything else stops at once.
    /// Uninstall and autoremove (which uninstalls formulae) are included
    /// because interrupting a cask removal or a keg unlink can leave the
    /// package half gone.
    public static func of(executable: String, arguments: [String]) -> StopPolicy {
        guard (executable as NSString).lastPathComponent == "brew",
              let sub = arguments.first(where: { !$0.hasPrefix("-") }) else { return .interruptAtOnce }
        return ["install", "upgrade", "reinstall", "uninstall", "autoremove"].contains(sub) ? .safePoints : .interruptAtOnce
    }
}

/// Where a stop may act inside an install step.
public enum StopSafePoint: Sendable, Equatable {
    /// The password dialog was cancelled (no signal).
    case passwordDialog
    /// A formula's build from source got SIGINT.
    case sourceBuild
}

/// Why a stop holds (sends nothing).
public enum HoldReason: Sendable, Equatable {
    /// A root process other than sudo runs below brew (installer, pkgutil,
    /// a pkg's scripts): never interrupted.
    case rootWorker
    /// brew's output says it started or changed a package.
    case installing
    /// No safe point can be seen now.
    case unknownPhase
}

public enum StopDecision: Sendable, Equatable {
    /// Cancel this helper's dialog (the askpass ticket), signal nothing.
    case cancelPassword(helper: ProcInfo)
    /// SIGINT to a formula's build from source.
    case interruptBuild
    case hold(HoldReason)
}

public enum StopSafety {
    static let sudoPath = "/usr/bin/sudo"

    /// 2026-12-01: a formula's build from source may be interrupted
    /// (brew removes the unfinished keg). The one switch: false makes every
    /// build wait like any other install ("Stop will wait for this build to
    /// finish"). The VM gate (G11) checks the keg and links after a real
    /// interrupted build; any mess turns it off.
    public static let interruptSourceBuilds = true

    /// Executables that mean a build is running below brew right now.
    public static let buildTools: Set<String> = [
        "cc", "c++", "clang", "clang++", "gcc", "g++", "cpp", "ld", "ld64", "as", "swiftc", "swift-build", "swift-frontend",
        "make", "gmake", "cmake", "ninja", "meson", "scons", "cargo", "rustc", "go", "xcodebuild", "bazel", "javac",
        "gfortran", "ghc", "zig", "autoreconf", "configure",
    ]

    /// Root processes below brew that do the work: everything with uid 0
    /// except sudo itself (setuid, uid 0 while it only waits for the
    /// password).
    public static func rootWorkers(_ tree: [ProcInfo]) -> [ProcInfo] {
        tree.filter { $0.uid == 0 && $0.path != sudoPath }
    }

    /// Tankard's own password helper: exactly the SUDO_ASKPASS path Tankard
    /// gave this step, not root, and a child of /usr/bin/sudo below brew.
    public static func passwordHelper(_ tree: [ProcInfo], helperPath: String?) -> ProcInfo? {
        guard let helperPath, !helperPath.isEmpty else { return nil }
        let sudos = Set(tree.filter { $0.path == sudoPath }.map(\.pid))
        return tree.first { $0.path == helperPath && $0.uid != 0 && sudos.contains($0.ppid) }
    }

    /// A build tool runs below brew (and as the user: a build never runs as root).
    public static func building(_ tree: [ProcInfo]) -> Bool {
        tree.contains { $0.uid != 0 && buildTools.contains($0.name) }
    }

    /// The rule for an install step. `tree`: brew's descendants now;
    /// `phase`: what its output said; `helperPath`: the step's SUDO_ASKPASS;
    /// `formulaBuild`: the plan builds this formula from source.
    public static func decide(tree: [ProcInfo], phase: BrewPhase, helperPath: String?, formulaBuild: Bool,
                              buildsMayStop: Bool = interruptSourceBuilds) -> StopDecision {
        if !rootWorkers(tree).isEmpty { return .hold(.rootWorker) }
        // Gate S3/B5: our dialog is up: brew waits on sudo, so nothing of
        // the package moves until the dialog ends, whatever the phase.
        if let helper = passwordHelper(tree, helperPath: helperPath) { return .cancelPassword(helper: helper) }
        if formulaBuild, buildsMayStop, building(tree) { return .interruptBuild }
        if phase == .installing { return .hold(.installing) }
        return .hold(.unknownPhase)
    }
}

/// What a stop is doing, reported to whoever runs the command (the queue
/// turns it into `CommandEvent.stopProgress`).
public enum StopProgress: Sendable, Equatable {
    /// Stop Now holds: brew is changing a package; nothing was sent.
    case holding(HoldReason)
    /// Stop Now acted at a safe point: the dialog cancelled (no signal),
    /// or a source build interrupted (SIGINT).
    case interrupted(StopSafePoint)
    /// brew has exited; these members of its group still run (names).
    case waitingForGroup([String])
    /// The soft limit passed and something still runs. Nothing is killed;
    /// the watch goes on.
    case stillRunning
    /// 0.9.7 (batching round 2b): posix_spawn succeeded (reported under the
    /// run's lock, right after the spawn). The one fact "this step's brew
    /// ran" is decided from; `.started` comes before the spawn and a cancel
    /// can still prevent it.
    case spawned(pid: pid_t, start: ProcessStart?)
    /// 0.9.7 (round 3): the brew a safe-point stop watches (pid and start
    /// time), so a quit that leaves it running can name it for the next launch.
    case brewProcess(pid: pid_t, start: ProcessStart?)
    /// brew and its whole group are gone. `exitCode`: brew's own;
    /// `signalled`: whether any signal was sent to it.
    case ended(exitCode: Int32, signalled: Bool)
}

/// 0.9.7: set by the queue around one command's run (a task local, so
/// runners that don't use it, test fakes, need no change).
public struct StopContext: Sendable {
    /// nil: from the command (`StopPolicy.of`).
    public var policy: StopPolicy?
    /// The plan builds this step's formula from source (the session knows).
    public var formulaBuild: @Sendable () -> Bool
    public var report: @Sendable (StopProgress) -> Void

    public init(policy: StopPolicy? = nil, formulaBuild: @escaping @Sendable () -> Bool = { false },
                report: @escaping @Sendable (StopProgress) -> Void = { _ in }) {
        self.policy = policy
        self.formulaBuild = formulaBuild
        self.report = report
    }

    @TaskLocal public static var current: StopContext?
}

/// The wait for brew's process group after a stop. brew leads its own
/// session and group (POSIX_SPAWN_SETSID), so pgid == brew's pid. Once brew
/// has exited, its children belong to launchd and a walk from brew's pid
/// finds nothing; the group's members still do.
///
/// Round 2 (pgid reuse): a member counts only when it is provably brew's:
/// started no earlier than brew, and either seen below brew while it ran
/// (same pid and start time) or a child of a process already counted.
/// Once brew's last process is gone the kernel may give that number to an
/// unrelated new group; its members fail the test and the wait ends.
public struct GroupWait: Sendable {
    public var pgid: pid_t
    /// brew's start time, read at spawn; nil when it couldn't be read
    /// (then only the ancestry test applies).
    public var brewStart: ProcessStart?
    /// Processes seen below brew while it ran.
    public var snapshot: [ProcInfo]
    public var table: ProcessTable
    public var poll: Double
    /// From the stop; after it `stillRunning` is reported once. Never a kill.
    public var softLimit: Double

    public init(pgid: pid_t, brewStart: ProcessStart? = nil, snapshot: [ProcInfo], table: ProcessTable,
                poll: Double = 0.25, softLimit: Double = 600) {
        self.pgid = pgid
        self.brewStart = brewStart
        self.snapshot = snapshot
        self.table = table
        self.poll = poll
        self.softLimit = softLimit
    }

    static func notBefore(_ a: ProcessStart, _ b: ProcessStart) -> Bool {
        a.sec > b.sec || (a.sec == b.sec && a.usec >= b.usec)
    }

    /// What of brew's still runs: the group's members and recorded workers
    /// that are provably brew's (see above).
    public func left() -> [ProcInfo] {
        var candidates: [pid_t: ProcInfo] = [:]
        for pid in table.members(ofGroup: pgid) { if let p = table.info(pid) { candidates[pid] = p } }
        for p in snapshot { if let now = table.info(p.pid) { candidates[p.pid] = now } }
        let known = Dictionary(snapshot.map { ($0.pid, $0.start) }, uniquingKeysWith: { a, _ in a })
        var accepted: [pid_t: ProcInfo] = [:]
        var trusted: [pid_t: ProcessStart] = [:]
        for (pid, p) in candidates {
            if let brewStart, !Self.notBefore(p.start, brewStart) { continue }
            if known[pid] == p.start {
                accepted[pid] = p
                trusted[pid] = p.start
            }
        }
        var grew = true
        while grew {
            grew = false
            for (pid, p) in candidates where accepted[pid] == nil {
                if let brewStart, !Self.notBefore(p.start, brewStart) { continue }
                // A child of brew while brew still exists as that process,
                // or of an accepted one (and started after its parent).
                let parentOK: Bool
                if let ps = trusted[p.ppid] { parentOK = Self.notBefore(p.start, ps) }
                else if p.ppid == pgid, let brewStart, table.info(pgid)?.start == brewStart { parentOK = true }
                else { parentOK = false }
                if parentOK {
                    accepted[pid] = p
                    trusted[pid] = p.start
                    grew = true
                }
            }
        }
        return accepted.values.sorted { $0.pid < $1.pid }
    }

    /// Something of brew's still runs.
    public func anythingLeft() -> Bool { !left().isEmpty }

    /// Names of what still runs (for the log), at most 8.
    public func leftNames() -> [String] {
        var names: [String] = []
        for p in left() where !p.name.isEmpty && !names.contains(p.name) { names.append(p.name) }
        return Array(names.prefix(8))
    }

    /// Polls until nothing is left. `elapsed`: seconds since the stop when
    /// the wait begins. `stillRunningReported`: shared with the hold's own
    /// timer so the soft limit is reported once. Sends no signal: it has
    /// no way to.
    public func run(elapsed: Double, stillRunningReported: OSAllocatedUnfairLock<Bool>,
                    report: @Sendable (StopProgress) -> Void,
                    sleep: (Double) -> Void = { usleep(useconds_t(max(0, $0) * 1_000_000)) }) {
        var t = elapsed
        var said = false
        while anythingLeft() {
            if !said {
                said = true
                report(.waitingForGroup(leftNames()))
            }
            if t >= softLimit, stillRunningReported.withLock({ r in defer { r = true }; return !r }) {
                report(.stillRunning)
            }
            sleep(poll)
            t += poll
        }
    }
}
