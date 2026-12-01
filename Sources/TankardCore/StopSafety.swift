import Foundation
import os

// 0.9.7: Stop Now at safe points only (scratch/tankard-stopnow-design.md,
// "Addendum: safe points", HK-47's decisions of 2026-12-01).
//
// A SIGINT to brew is an `Interrupt`, which is not a `StandardError`, so
// a cask upgrade's `rescue => e` rollback (cask/upgrade.rb:527-534) never
// runs: an interrupted cask is left half upgraded, and a pkg's root
// installer goes on running after brew has gone (S0-e). Stop Now therefore
// interrupts brew only where nothing is being changed:
//   (a) the password dialog is up (sudo waits for it; nothing root runs),
//   (b) brew is downloading (and has printed nothing that starts a package),
//   (c) between packages, which today is brew's own exit: one brew per
//       package, so the queue starting nothing after it is the stop.
// Anywhere else it holds: no signal, brew finishes the package, and Tankard
// waits for brew's whole process group to end before it reports. One rule
// for formulae and casks. Anything ambiguous is unsafe, and waits.
//
// Option A (several casks in one brew) is not built yet. The hook for it
// is this rule as it stands: a group is one brew, so Stop Now lets that
// brew finish (`StopDecision.hold`); a boundary SIGINT between its casks
// would be a new `StopSafePoint` once brew's stdout timing is proven.

/// What brew's output says it is doing, as far as it can be trusted.
///
/// brew's stdout is block-buffered on a pipe (`brew.rb:40-41` syncs it only
/// with `CI` set) while stderr is not, and both arrive on one pipe. So a
/// line that starts a package (`==> Upgrading`, `==> Pouring`: stdout) can
/// arrive long after brew got there, while `==> Fetching downloads for:`
/// (stderr) arrives at once. `fetching` therefore never proves brew is
/// still downloading; `StopSafety.decide` also wants a download seen now.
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
    /// before 0.9.7): commands that don't install (`brew update`, `fetch`,
    /// `uninstall`, `cleanup`, taps) and anything that isn't brew.
    case interruptAtOnce
    /// Only at a safe point (see the top of this file); otherwise hold and
    /// wait for brew's group. No SIGTERM or SIGKILL while it installs.
    case safePoints

    /// brew's `install`, `upgrade` and `reinstall` (what Upgrade, Install,
    /// Reinstall, Adopt, Replace and a restore's reinstall run) get safe
    /// points; anything else stops at once.
    public static func of(executable: String, arguments: [String]) -> StopPolicy {
        guard (executable as NSString).lastPathComponent == "brew",
              let sub = arguments.first(where: { !$0.hasPrefix("-") }) else { return .interruptAtOnce }
        return ["install", "upgrade", "reinstall"].contains(sub) ? .safePoints : .interruptAtOnce
    }
}

/// Where a stop may interrupt brew.
public enum StopSafePoint: Sendable, Equatable {
    case passwordDialog
    case download
    /// The cancel came before posix_spawn returned: brew had not started.
    case beforeStart
}

/// Why a stop holds (sends nothing).
public enum HoldReason: Sendable, Equatable {
    /// A root process other than sudo runs below brew (installer, pkgutil,
    /// a pkg's scripts): never interrupted.
    case rootWorker
    /// brew's output says it started or changed a package.
    case installing
    /// Neither a download nor the password dialog can be seen now.
    case unknownPhase
}

public enum StopDecision: Sendable, Equatable {
    case interrupt(StopSafePoint)
    case hold(HoldReason)

    public var interrupts: Bool { if case .interrupt = self { true } else { false } }
}

public enum StopSafety {
    static let sudoPath = "/usr/bin/sudo"

    /// Root processes below brew that do the work: everything with uid 0
    /// except sudo itself (setuid, uid 0 while it only waits for the
    /// password).
    public static func rootWorkers(_ tree: [ProcInfo]) -> [ProcInfo] {
        tree.filter { $0.uid == 0 && $0.path != sudoPath }
    }

    /// sudo's password helper: a child of sudo that doesn't run as root.
    public static func passwordHelper(_ tree: [ProcInfo]) -> ProcInfo? {
        let sudos = Set(tree.filter { $0.path == sudoPath }.map(\.pid))
        return tree.first { sudos.contains($0.ppid) && $0.uid != 0 && $0.path != sudoPath }
    }

    /// curl running below brew: brew downloads now (bottles, manifests).
    public static func downloading(_ tree: [ProcInfo]) -> Bool {
        tree.contains { $0.name == "curl" && $0.uid != 0 }
    }

    /// The rule. `tree`: brew's descendants now; `phase`: what its output
    /// said; `downloadSeen`: the session's download watcher sees a file
    /// growing in brew's downloads folder now.
    public static func decide(tree: [ProcInfo], phase: BrewPhase, downloadSeen: Bool) -> StopDecision {
        if !rootWorkers(tree).isEmpty { return .hold(.rootWorker) }
        if phase == .installing { return .hold(.installing) }
        if passwordHelper(tree) != nil { return .interrupt(.passwordDialog) }
        if downloading(tree) || downloadSeen { return .interrupt(.download) }
        return .hold(.unknownPhase)
    }
}

/// What a stop is doing, reported to whoever runs the command (the queue
/// turns it into `CommandEvent.stopProgress`).
public enum StopProgress: Sendable, Equatable {
    /// Stop Now holds: brew is changing a package; nothing was sent.
    case holding(HoldReason)
    /// SIGINT went to brew at a safe point.
    case interrupted(StopSafePoint)
    /// brew has exited; these members of its group still run (names).
    case waitingForGroup([String])
    /// The soft limit passed and something still runs. Nothing is killed;
    /// the watch goes on.
    case stillRunning
    /// brew and its whole group are gone. `exitCode`: brew's own;
    /// `signalled`: whether any signal was sent to it.
    case ended(exitCode: Int32, signalled: Bool)
}

/// 0.9.7: set by the queue around one command's run (a task local, so
/// runners that don't use it, test fakes, need no change).
public struct StopContext: Sendable {
    /// nil: from the command (`StopPolicy.of`).
    public var policy: StopPolicy?
    /// The session's download watcher sees a download now.
    public var downloadSeen: @Sendable () -> Bool
    public var report: @Sendable (StopProgress) -> Void

    public init(policy: StopPolicy? = nil, downloadSeen: @escaping @Sendable () -> Bool = { false },
                report: @escaping @Sendable (StopProgress) -> Void = { _ in }) {
        self.policy = policy
        self.downloadSeen = downloadSeen
        self.report = report
    }

    @TaskLocal public static var current: StopContext?
}

/// The wait for brew's process group after a stop. brew leads its own
/// session and group (POSIX_SPAWN_SETSID), so pgid == brew's pid, and the
/// kernel can't give that number to a new group while a member lives. Once
/// brew has exited, its children belong to launchd and a walk from brew's
/// pid finds nothing; the group still does.
public struct GroupWait: Sendable {
    public var pgid: pid_t
    /// Processes seen below brew before it exited (a worker that left the
    /// group still counts while it is the same process).
    public var snapshot: [ProcInfo]
    public var table: ProcessTable
    public var poll: Double
    /// From the stop; after it `stillRunning` is reported once. Never a kill.
    public var softLimit: Double

    public init(pgid: pid_t, snapshot: [ProcInfo], table: ProcessTable, poll: Double = 0.25, softLimit: Double = 600) {
        self.pgid = pgid
        self.snapshot = snapshot
        self.table = table
        self.poll = poll
        self.softLimit = softLimit
    }

    /// Something of brew's still runs: its group, or a recorded worker.
    public func anythingLeft() -> Bool {
        if table.group(pgid) == .alive { return true }
        return snapshot.contains { table.isSame($0.pid, start: $0.start) && $0.pid != pgid }
    }

    /// Names of what still runs (for the log), at most 8.
    public func leftNames() -> [String] {
        var names: [String] = []
        for pid in table.members(ofGroup: pgid) {
            if let n = table.info(pid)?.name, !n.isEmpty, !names.contains(n) { names.append(n) }
        }
        for p in snapshot where p.pgid != pgid && table.isSame(p.pid, start: p.start) && !names.contains(p.name) && !p.name.isEmpty {
            names.append(p.name)
        }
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
