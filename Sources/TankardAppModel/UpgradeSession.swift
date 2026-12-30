import AskpassSupport
import Foundation
import Observation
import os
import TankardCore

/// What a sheet run does to its packages.
public enum SessionAction: String, Sendable {
    case upgrade, install, uninstall
    /// `brew reinstall` of an installed package (the context menu).
    case reinstall
    /// 0.3: `brew reinstall --force-bottle` of a source build.
    case replaceBottle
    /// 0.3: `brew cleanup` (one command, no packages).
    case cleanup
    /// 0.6: `brew autoremove` (one command, no packages).
    case autoremove
    /// 0.7: `brew tap` / `brew untap` (one command; the row is the tap).
    case tap, untap
    /// 0.7: a restore point's plan (reinstall, uninstall + link, pin).
    case restore
    /// 0.8: `brew install --cask --adopt` of an app already in /Applications.
    case adopt
    /// 0.8.10: `brew install --cask --force`: Adopt Apps' Replace with
    /// Homebrew's Version, for an app older than the cask's.
    case replaceApp

    /// "Upgrade", "Install", "Uninstall", "Reinstall", "Cleanup"
    public var verb: String {
        switch self {
        case .upgrade: return String(localized: "Upgrade")
        case .install: return String(localized: "Install")
        case .uninstall: return String(localized: "Uninstall")
        case .reinstall, .replaceBottle: return String(localized: "Reinstall")
        case .cleanup: return String(localized: "Cleanup")
        case .autoremove: return String(localized: "Remove unused")
        case .tap: return String(localized: "Add tap")
        case .untap: return String(localized: "Remove tap")
        case .restore: return String(localized: "Restore")
        case .adopt: return String(localized: "Adopt")
        case .replaceApp: return String(localized: "Replace")
        }
    }
    /// "Upgrading", "Installing", "Uninstalling", "Reinstalling", "Cleaning up"
    public var gerund: String {
        switch self {
        case .upgrade: return String(localized: "Upgrading")
        case .install: return String(localized: "Installing")
        case .uninstall: return String(localized: "Uninstalling")
        case .reinstall, .replaceBottle: return String(localized: "Reinstalling")
        case .cleanup: return String(localized: "Cleaning up")
        case .autoremove: return String(localized: "Removing unused dependencies")
        case .tap: return String(localized: "Adding tap")
        case .untap: return String(localized: "Removing tap")
        case .restore: return String(localized: "Restoring")
        case .adopt: return String(localized: "Adopting")
        case .replaceApp: return String(localized: "Replacing")
        }
    }
    /// "upgraded", "installed", "uninstalled", "reinstalled", "done": the
    /// finished line's word after a count ("5 upgraded", "1 upgraded"), so
    /// the same for one or many.
    public var past: String {
        switch self {
        case .upgrade: return String(localized: "upgraded")
        case .install: return String(localized: "installed")
        case .uninstall: return String(localized: "uninstalled")
        case .reinstall, .replaceBottle: return String(localized: "reinstalled")
        case .cleanup: return String(localized: "done")
        case .autoremove: return String(localized: "done")
        case .tap: return String(localized: "tapped")
        case .untap: return String(localized: "untapped")
        case .restore: return String(localized: "done")
        case .adopt: return String(localized: "adopted")
        case .replaceApp: return String(localized: "replaced")
        }
    }
}

/// A result note the sheet shows in full under the result line. `addNote`
/// records these (Replace: the recovery command, a kept copy, "Stop came
/// too late", "may be incomplete"). Running commentary stays in the log.
///
/// A command Copy should paste is stored beside the sentence. It is not
/// found by scanning `text` for backticks: an app name or a path can
/// contain one, and that would move the span.
public struct SessionNote: Equatable, Sendable, Identifiable {
    public let id: Int
    public let text: String
    /// Nil: Copy reads paired `code` spans in `text` (a sentence written
    /// with those spans on purpose). Empty: nothing to copy, and a
    /// backtick in `text` is a character. Otherwise the commands Copy
    /// pastes, which are not found by scanning `text`.
    private let givenCommands: [String]?

    public init(id: Int, text: String) {
        self.id = id
        self.text = text
        self.givenCommands = nil
    }

    /// `command` is what Copy pastes. A backtick in `text` cannot change it.
    public init(id: Int, text: String, command: String) {
        self.id = id
        self.text = text
        if command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            self.givenCommands = []
        } else {
            self.givenCommands = [command]
        }
    }

    /// A sentence with no command. Backticks in it are characters.
    init(id: Int, literal text: String) {
        self.id = id
        self.text = text
        self.givenCommands = []
    }

    /// Commands Copy pastes, in order. Empty when there is nothing to copy.
    public var commands: [String] {
        if let givenCommands { return givenCommands }
        return NoticeText.codeSpans(text)
    }

    /// What Copy puts on the pasteboard: the commands, one per line.
    /// Nil when `commands` is empty.
    public var copyText: String? {
        let cmds = commands
        return cmds.isEmpty ? nil : cmds.joined(separator: "\n")
    }

    /// The sheet's text. A given command is styled where the sentence
    /// quotes it, and the rest is shown as typed. A literal note is not
    /// scanned, so a backtick in a name or a path is not a span.
    public var attributed: AttributedString {
        if let givenCommands {
            return Self.styling(text, commands: givenCommands) ?? AttributedString(text)
        }
        return NoticeText.attributed(text)
    }

    /// Styles each command where `` `command` `` sits in `text`. The
    /// surrounding characters are not scanned. Nil if a command is not
    /// there as its own span, so the caller shows the sentence as typed
    /// and Copy still has the command.
    private static func styling(_ text: String, commands: [String]) -> AttributedString? {
        var rest = Substring(text)
        var out = AttributedString()
        for command in commands {
            let wrapped = "`\(command)`"
            guard let range = rest.range(of: wrapped) else { return nil }
            out += AttributedString(String(rest[..<range.lowerBound]))
            var code = AttributedString(command)
            code.inlinePresentationIntent = .code
            out += code
            rest = rest[range.upperBound...]
        }
        out += AttributedString(String(rest))
        return out
    }
}

/// One run of the upgrade sheet: a queued `brew upgrade` per package, the
/// live log, and per-package state.
///
/// Events from the queue arrive on a background thread. They go through an
/// `AsyncStream` and one consumer task applies them on the main actor, so
/// they are handled in exactly the order they happened.
@Observable @MainActor
public final class UpgradeSession: Identifiable {
    public enum ItemState: Equatable, Sendable {
        case waiting, running, done, failed(Int32), cancelled
        /// 0.8: not run: a check right before it said it no longer should.
        case skipped

        public var isTerminal: Bool {
            switch self {
            case .waiting, .running: return false
            default: return true
            }
        }
    }

    public struct Item: Identifiable, Equatable {
        /// The queue's id for this command.
        public var id: UUID
        public var package: Package
        public var command: QueuedCommand
        public var state: ItemState {
            didSet { if state == .done, oldValue != .done { doneAt = Date() } }
        }
        /// When it was done.
        public internal(set) var doneAt: Date?
    }

    public let id = UUID()
    public private(set) var items: [Item]
    public private(set) var log = LineAssembler()
    /// 0.9.12: lines for the sheet about apps Tankard quit for their upgrade
    /// (an input-hook app, `InputHookApps`) or held because one wouldn't quit.
    public internal(set) var appNotices: [String] = []
    /// brew uninstalled, exited 0, and could not remove something that goes
    /// with it; `appNotices` names it.
    public private(set) var leftBehind = false

    /// The casks an uninstall left half removed (HalfRemovedApps.swift).
    public internal(set) var halfRemoved: [HalfRemovedNote] = []

    func noteLeftBehind(_ line: String) {
        leftBehind = true
        appNotices.append(line)
    }

    private func noteCouldNotRemove(_ w: UninstallWarnings, _ p: Package) {
        var w = w
        // The confirmed list is looked at on the disk after the run.
        let listed = Set(p.confirmedZap?.items.map(\.path) ?? [])
        w.files.removeAll { listed.contains($0) }
        LeftoverText.couldNotRemove(w).forEach(noteLeftBehind)
    }

    /// 0.9.12: the notice for a finished step (`succeeded` or not) of a
    /// package whose app Tankard quit; nil for any other. Set by the store.
    @ObservationIgnored var appNoticeAfter: (@MainActor (Package, _ succeeded: Bool) -> String?)?
    /// 0.9.16: after a cask upgrade step exits 0, whether that cask's app
    /// is still running the old version (or its system extension is).
    /// nil: not checked (tests that don't set it finish as before).
    @ObservationIgnored var staleAfterStep: (@MainActor (Package) async -> StaleUpgradeMark?)?
    /// Steps whose app or system extension is still the old one. The step
    /// stays `.done` and History stays succeeded.
    public private(set) var needsRestart: Set<UUID> = []
    /// Steps whose running app could not be checked (never shown as clean).
    public private(set) var restartUnverified: Set<UUID> = []
    /// Their names, in the run's order.
    private var restartUnverifiedNames: [String] = []

    /// One quiet line under the finished run, for all of them together.
    /// The upgrades worked, so this is not a warning and changes neither
    /// the title nor the counts. nil: every open app could be checked.
    public var restartUnverifiedLine: String? {
        guard !restartUnverifiedNames.isEmpty else { return nil }
        let names = ListFormatter.localizedString(byJoining: restartUnverifiedNames)
        return String(localized: "Reopen \(names) to be sure of using the new version.")
    }

    private func markRestartUnverified(_ id: UUID, name: String) {
        guard restartUnverified.insert(id).inserted else { return }
        restartUnverifiedNames.append(name)
    }
    @ObservationIgnored private var restartMarks: [UUID: StaleUpgradeMark] = [:]
    @ObservationIgnored private var staleChecked = false
    /// The stale read is running: the run isn't finished until it answers.
    public private(set) var checkingStaleApps = false
    /// Result notes, in the order `addNote` recorded them. The sheet shows
    /// these in full under the result line. The log keeps the same words.
    public private(set) var sessionNotes: [SessionNote] = []
    /// Ids are never reused: a replaced restart note leaves a gap.
    @ObservationIgnored private var nextNoteID = 0
    @ObservationIgnored private var restartNoteIDs: [UUID: Int] = [:]
    /// Set when a step failed because it needed sudo: the command to run in
    /// Terminal instead.
    public private(set) var sudoCommand: String?
    /// 0.8.3: why that step didn't get administrator rights (the dialog
    /// was cancelled, the password was wrong, no dialog could ask).
    public private(set) var sudoOutcome: SudoOutcome?
    /// 0.9.7: the cancelled password dialog was cancelled by the helper
    /// because the screen locked (the ticket's reason), not by the user.
    public private(set) var cancelledByScreenLock = false
    /// 0.9.11: a step that needed the password was held (not started)
    /// because Tankard had been replaced on disk during the run.
    public private(set) var heldForRelaunch = false
    /// 0.9.11: whether the running Tankard has been replaced on disk (the
    /// store's `selfBundleReplaced`); nil: unknown (tests, demo).
    public var selfReplacedCheck: (@Sendable () -> SelfBundleIdentity.State)?
    /// 0.9.11 (hardening): the steps that didn't run because Tankard had been
    /// replaced on disk (held before they started, or refused by the
    /// helper), in run order. They need the password, so they need a
    /// relaunched Tankard: the finished sheet names them. The run journal
    /// is gone once the run finished, so nothing offers them again after
    /// the relaunch on its own.
    public private(set) var waitingForRelaunch: [UUID] = []

    /// 0.9.11 (hardening): the packages of `waitingForRelaunch`, in order.
    public var waitingForRelaunchPackages: [Package] {
        waitingForRelaunch.compactMap { id in items.first { $0.id == id }?.package }
    }

    private func needsRelaunch(_ i: Int) {
        if !waitingForRelaunch.contains(items[i].id) { waitingForRelaunch.append(items[i].id) }
    }

    /// 0.9.11 (hardening): the disk says this Tankard's bundle was replaced
    /// (SelfBundleIdentity), and nothing else: never brew's output, and
    /// never a held step (a hold can come from one unreadable read). Only
    /// positive evidence: the executable's device/inode or a version differs.
    public var bundleReplacedOnDisk: Bool {
        selfReplacedCheck?() == .replaced
    }

    /// 0.9.11: Tankard replaced itself during this run: its own cask's step
    /// finished, or the disk says so.
    public var tankardReplacedDuringRun: Bool {
        items.contains { $0.state == .done && AdminPassword.isSelfCask($0.package) } || selfReplacedCheck?() == .replaced
    }

    /// 0.9.11: a refusal by the password helper after Tankard replaced
    /// itself is that, whatever words the helper could find (the window
    /// between removing the old bundle and moving in the new one fails the
    /// path check instead of the signature check).
    func refinedRefusal(_ outcome: SudoOutcome) -> SudoOutcome {
        outcome == .helperRefused && tankardReplacedDuringRun ? .tankardReplaced : outcome
    }
    /// Only a reason recorded since this step started counts (`cancelsAtStart`);
    /// without that start count, no reason: the normal cancel text.
    /// Shared by the single-step path (`cancelsAtStart`) and the password
    /// group (`groupCancelsAtStart`): one rule, one helper.
    private func lockCancelReason(since: Int?) -> Bool {
        cancelReason(since: since) == .screenLocked
    }

    /// The reason of a dialog cancel recorded since `since` (the helper's
    /// mark, read when brew exits), under the same since-count rule.
    private func cancelReason(since: Int?) -> AskpassTicket.CancelReason? {
        guard let since else { return nil }
        return (passwordFocus?.cancelReason ?? { AskpassCancels.reason(since: $0) })(since)
    }

    /// 0.9.7 (re-gate H1/H2): Stop Now closed this step's (or the group's)
    /// password dialog: the runner said so, or, when brew ended before the
    /// runner saw the helper's mark, the mark's own reason (`stopNow`) says
    /// so. Decided from the stop FIRST: such a step is "stopped", never
    /// "failed", never an installer failure, never a Terminal command.
    /// The ids are queue ids (a step's, or the group's), for History.
    public private(set) var stoppedAtPasswordDialog: Set<UUID> = []

    func stopClosedTheDialog(_ id: UUID, since: Int?) -> Bool {
        if stoppedAtPasswordDialog.contains(id) { return true }
        guard stopRequested, cancelReason(since: since) == .stopNow else { return false }
        stoppedAtPasswordDialog.insert(id)
        note("Stop Now: Tankard cancelled the password dialog, so sudo fails and brew handles it as an ordinary error, with its own rollback. No signal was sent; Tankard checks the result afterwards.")
        return true
    }
    /// 0.3: cask steps macOS blocked (App Management), by item id.
    public private(set) var appManagementBlocked: [UUID] = []
    /// 0.6: recognised failures (brew's lock, network, disk, permissions), in order.
    public private(set) var failureKinds: [BrewFailureKind] = []
    /// 0.8.6 (L1): each failed step's recognised failure.
    public private(set) var failureKindByItem: [UUID: BrewFailureKind] = [:]
    /// 0.8.7: the last untrusted-tap refusal in a failed step's output
    /// (the tap the sheet offers to trust).
    public private(set) var untrustedTap: UntrustedTapRefusal?
    /// 0.3: this run is the one retry after the App Management sheet.
    public var isRetry = false
    /// The plan this run came from. The blocked-retry prompt
    /// carries it, so a skip or hold gained while that prompt is up still
    /// applies to an Upgrade All run. Hand-picked runs keep `handPicked`.
    var origin: PlanOrigin = .handPicked
    public private(set) var stopRequested = false
    /// Stop Now was clicked (including a second click, which is a no-op).
    public private(set) var stopNowRequested = false
    /// 0.8.3: Stop Now was clicked: brew is being interrupted (it can take
    /// a few seconds to undo its unfinished step).
    public private(set) var stoppingNow = false
    /// 0.9.7: Stop Now holds: brew is changing a package, so Tankard lets
    /// it finish (and waits for what it started) instead of interrupting it.
    public private(set) var finishingBeforeStop = false
    /// 0.9.7: when that hold began (the status line's elapsed time).
    public private(set) var finishingSince: Date?
    /// 0.9.7: the hold passed its soft limit (10 minutes). Nothing is
    /// killed; Tankard keeps watching.
    public private(set) var stillRunningAfterStop = false
    /// 0.9.7: what each stopped step really left, read once brew and its
    /// process group were gone (StopTruth).
    public private(set) var stopOutcomes: [UUID: StopOutcome] = [:]
    /// 0.9.7: that read is running; the run isn't finished until it answers.
    public private(set) var checkingStopped = false
    @ObservationIgnored private var stopChecked = false
    /// 0.9.7 (batching round 2b): steps whose brew was spawned.
    public private(set) var spawnedItems: Set<UUID> = []
    /// 0.9.7: steps whose brew ran (spawned) when they were stopped.
    public private(set) var stoppedWhileRunning: Set<UUID> = []
    /// 0.9.7: brew's own exit code after a stop, and whether a signal was sent.
    /// Steps a stop acted on (its password dialog closed, a build interrupted).
    @ObservationIgnored private var stopActed: Set<UUID> = []
    @ObservationIgnored private(set) var stopEnded: [UUID: (code: Int32, signalled: Bool)] = [:]
    /// 0.9.7: the steps the plan builds from source (`compilingItems`),
    /// read by the queue's thread when Stop Now decides (a formula's build
    /// is a safe point, StopSafety.interruptSourceBuilds).
    private nonisolated let buildFlags = OSAllocatedUnfairLock<Set<UUID>>(initialState: [])
    /// 0.9.7: reads receipts (`pkgutil --pkg-info`) for the stop's check.
    @ObservationIgnored private let receiptCheck: (@Sendable ([String]) async -> [String: ReceiptState])?
    /// 0.9.7 (option A): the password group (one `brew upgrade --cask a b c`
    /// for the casks that need the password), nil when none.
    public private(set) var group: PasswordGroup?
    /// The group's brew has ended and its members are being read again.
    public private(set) var checkingGroup = false
    @ObservationIgnored private let sudoReset: (@Sendable () async -> Bool)?
    @ObservationIgnored private var sendEvent: (@Sendable (UUID, CommandEvent) -> Void)?
    @ObservationIgnored private var groupCancelsAtStart: Int?
    /// 0.8.3: the running step waits for another brew to release brew's
    /// lock (the holder, "pid command", or "" when not known).
    public private(set) var lockWait: String?
    /// 0.8.3: the sheet's "Stop now?" confirmation is up.
    public var confirmingStop = false
    public private(set) var isFinished = false
    public let intelbrewMode: Bool
    public let action: SessionAction
    /// The packages the user asked to uninstall (not the unused
    /// dependencies that follow). Empty: treat every package as a root.
    public var uninstallRootIDs: Set<String> = []
    /// Packages of the confirmed uninstall that brew refuses to remove
    /// because something installed needs them, and by what; nil: none.
    public internal(set) var uninstallStaysNote: String?
    public let logURL: URL?
    /// 0.8: what the running command is downloading now (nil: nothing, or
    /// not known). Watched from brew's downloads folder, not its output.
    public private(set) var download: DownloadProgress?
    /// 0.8: how many times a download was seen (e2e checks, tests).
    public private(set) var downloadObservations = 0
    /// 0.8.5: when each step started (the build line's time so far).
    public private(set) var itemStartedAt: [UUID: Date] = [:]
    /// 0.8.5: steps the plan says build from source, and this Mac's
    /// estimate for each (BuildProgress.swift).
    public private(set) var compilingItems: Set<UUID> = []
    public private(set) var buildEstimates: [UUID: TimeInterval] = [:]
    /// 0.8.5: compile steps where brew poured a bottle after all.
    public private(set) var pouringItems: Set<UUID> = []
    /// The clock for `itemStartedAt` (tests set it).
    @ObservationIgnored public var now: @Sendable () -> Date = { Date() }
    /// 0.9.4: the download's speed, fed by each poll with `now()`
    /// (UpgradeSession+Speed.swift).
    @ObservationIgnored var downloadSpeed = DownloadSpeed()

    func setBuildProgress(compiling: Set<UUID>, estimates: [UUID: TimeInterval]) {
        compilingItems = compiling
        buildEstimates = estimates
        // Only formulae: a cask is never interrupted mid-install.
        let formulae = Set(items.filter { compiling.contains($0.id) && $0.package.kind == .formula }.map(\.id))
        buildFlags.withLock { $0 = formulae }
    }

    @ObservationIgnored private let queue: CommandQueue
    @ObservationIgnored private let logFile: LogFile?
    @ObservationIgnored private var onFinish: (@MainActor (UpgradeSession) -> Void)?
    /// Finished lines of the running command (for sudo detection).
    @ObservationIgnored private(set) var commandLines: [String] = []
    /// 0.8.8: when the running step last printed a line or its download
    /// moved (`networkHint`).
    @ObservationIgnored public private(set) var lastActivityAt: Date?
    /// 0.8.4: the running step's password note is in the log.
    @ObservationIgnored private var passwordNoted = false
    /// 0.8.8 (gauntlet 3, B2): `AskpassCancels.count` when the step started.
    /// 0.8.9: as its `.started` event arrived (nil: no count then).
    @ObservationIgnored private var cancelsAtStart: Int?
    /// 0.8.8 (gauntlet 3, B2): steps brew finished (exit 0) although the
    /// password dialog was cancelled during them: brew skipped what needed
    /// sudo. The value: the launchctl services brew was removing (empty
    /// when its output named none).
    public private(set) var sudoSkipped: [UUID: [String]] = [:]
    /// Why no password came for it, when nobody cancelled the dialog.
    private var sudoSkippedWhy: [UUID: AskpassTicket.CancelReason] = [:]
    @ObservationIgnored private var consumer: Task<Void, Never>?
    /// 0.7: steps sharing a key run as a chain: when one fails, the rest of
    /// its chain still waiting is skipped (a restore's link after a failed
    /// uninstall).
    @ObservationIgnored private var chainKey: ((Package) -> String?)?
    /// 0.9.15: when a failed step should cancel a later
    /// one that is not in the same chain (a restore's reinstall, then its
    /// rollbacks).
    @ObservationIgnored private var failureCancels: ((_ failed: Package, _ later: Package) -> Bool)?
    /// 0.9.15: set when a failed reinstall cancelled later rollback steps.
    public private(set) var blockedRestoreSteps: (failed: String, steps: [String])?
    @ObservationIgnored private let downloads: DownloadMonitor?
    @ObservationIgnored private var downloadTask: Task<Void, Never>?
    /// 0.8.3: the `brew fetch` steps queued before the packages (Prefetch.swift).
    public let prefetch: [PrefetchStep]
    @ObservationIgnored private let prefetchIDs: [UUID]
    /// Per fetch step (by id): its state, and how many of its packages it finished.
    public private(set) var fetchStates: [UUID: ItemState] = [:]
    private var fetchFinished: [UUID: Int] = [:]
    /// 0.8.3: brew's sudo is showing Tankard's password dialog now (the
    /// helper process is running for this command). The sheet then keeps
    /// the Terminal route in view.
    public private(set) var awaitingPassword = false
    /// 0.8.3: finds the helper and hands it focus (AskpassFocus). nil: no
    /// watching (tests that don't ask, demo mode).
    @ObservationIgnored public var passwordFocus: AskpassFocus? {
        didSet {
            let count = passwordFocus?.cancelCount
            cancelCounter.withLock { $0 = count }
        }
    }
    /// 0.8.9 (confirm run on 15, MED): `passwordFocus.cancelCount`, read
    /// where the queue's events arrive (off the main actor) rather than
    /// where the main actor applies them. A step's `.started` and
    /// `.finished` each carry the count at that moment. Read when applied,
    /// both could see a Cancel made in between: while the main actor was
    /// held (the quit question's modal alert, 0.8.8), the steps' events
    /// waited in the stream, the step's brew exited with its dialog
    /// cancelled, and by the time `.started` was applied the count already
    /// held that Cancel, so the step ended as a plain ✓.
    private nonisolated let cancelCounter = OSAllocatedUnfairLock<(@Sendable () -> Int)?>(initialState: nil)
    /// 0.8.4: brew.env's own password helper, when the session started with
    /// one (ForeignAskpass): sudo-capable steps run without sudo or are
    /// refused, and the sheet says why with the Terminal command.
    @ObservationIgnored public var foreignAskpass: ForeignAskpass?
    @ObservationIgnored private var passwordTask: Task<Void, Never>?
    /// 0.8.4: an uninstall left versions installed (brew's "is still
    /// installed", or the check after the run): name → versions.
    public private(set) var stillInstalled: [String: [String]] = [:]
    /// 0.8.4: the run is over and what is still installed is being read
    /// again; the sheet doesn't say "complete" before that has answered.
    public private(set) var checkingInstalled = false
    /// 0.8.6 (VM test M1): reads the installed version of each package
    /// (id → version and linked keg) after an upgrade run with failed
    /// steps; nil: the read failed. brew exits 1 for the whole command
    /// when a later part fails (a dependent it upgrades next, refused over
    /// a pinned dependency), after it has upgraded the package asked for.
    @ObservationIgnored private let upgradeCheck: (@Sendable ([Package]) async -> [String: InstalledNow]?)?
    /// 0.9.12 (g44 #1): each step's precondition and lock wait, kept for the
    /// password group's fallback steps (enqueued once the group has ended).
    @ObservationIgnored private let stepPrecondition: ((Package) -> CommandQueue.Precondition?)?
    @ObservationIgnored private let stepLockWait: BrewLockWait?
    @ObservationIgnored private var upgradeChecked = false
    /// The read is running: the run isn't finished until it answers.
    public private(set) var checkingUpgraded = false
    /// 0.9.0: a Replace is reading the new app's signature, off the main
    /// actor. The run isn't finished until that answers.
    public private(set) var checkingNewApp = false
    /// Set by the store for a Replace. Runs before the session is finished,
    /// so the signature read can be awaited without blocking the main actor.
    @ObservationIgnored private var replaceCheck: (@MainActor (UpgradeSession) async -> Void)?
    private var replaceCheckStarted = false
    /// 0.8.6: called when that read starts. Every step has
    /// run by then and no quit prompt stops a ⌘Q, so the app settles the
    /// run journal here rather than only at the end.
    @ObservationIgnored var onUpgradeCheckStarted: (@MainActor (UpgradeSession) -> Void)?
    /// Called when a step or download reaches a terminal state, so the
    /// interrupted-run journal can drop packages that already finished.
    @ObservationIgnored var onItemsChanged: (@MainActor (UpgradeSession) -> Void)?
    /// Steps brew exited non-zero for although the package was upgraded.
    public private(set) var upgradedAnyway: Set<UUID> = []
    /// 0.8.10: a Replace whose brew exited non-zero after the app at the
    /// path was already a whole bundle of the cask's version. Counted as
    /// replaced, with a warning. The failure kind is cleared.
    public private(set) var replacedDespiteError: Set<UUID> = []
    /// 0.8.6: those of them whose output names another
    /// package as what failed.
    public private(set) var upgradedOverAnotherPackage: Set<UUID> = []
    /// The output of each upgrade step brew exited non-zero for.
    @ObservationIgnored private var failedStepOutput: [UUID: [String]] = [:]
    /// Full brew output of a failed cask upgrade, used to see whether an
    /// App artifact was left in Caskroom. Group members share the group's log.
    @ObservationIgnored private var caskUpgradeOutput: [UUID: [String]] = [:]
    /// Failed cask upgrades whose log shows an App backup or removal with
    /// no later `Reverting upgrade`.
    public private(set) var missingAppBackups: [UUID: CaskUpgradeAppBackup] = [:]

    init(packages: [Package], intelbrewMode: Bool, action: SessionAction = .upgrade, queue: CommandQueue,
         makeCommand: (Package) -> QueuedCommand, logURL: URL?,
         chainKey: ((Package) -> String?)? = nil,
         precondition: ((Package) -> (@Sendable () -> String?)?)? = nil,
         launchCheck: ((Package) -> CommandQueue.Precondition?)? = nil,
         skipCheck: ((Package) -> CommandQueue.SkipCheck?)? = nil,
         failureCancels: ((_ failed: Package, _ later: Package) -> Bool)? = nil,
         downloads: DownloadMonitor? = nil,
         prefetch: [PrefetchStep] = [],
         lockWait: BrewLockWait? = nil,
         upgradeCheck: (@Sendable ([Package]) async -> [String: InstalledNow]?)? = nil,
         receiptCheck: (@Sendable ([String]) async -> [String: ReceiptState])? = nil,
         passwordGroup: PasswordGroupPlan? = nil,
         groupPrecondition: ((QueuedCommand, [Package]) -> CommandQueue.Precondition?)? = nil,
         sudoReset: (@Sendable () async -> Bool)? = nil,
         passwordFocus: AskpassFocus? = nil,
         onFinish: @escaping @MainActor (UpgradeSession) -> Void) {
        self.chainKey = chainKey
        self.failureCancels = failureCancels
        self.stepPrecondition = precondition
        // 0.8.10: never for Replace (see below).
        self.stepLockWait = action == .replaceApp ? nil : lockWait
        self.upgradeCheck = upgradeCheck
        self.receiptCheck = receiptCheck
        self.sudoReset = sudoReset
        self.prefetch = prefetch
        let prefetchIDs = prefetch.map { _ in UUID() }
        self.prefetchIDs = prefetchIDs
        self.downloads = DownloadMonitor.watches(action) ? downloads : nil
        self.intelbrewMode = intelbrewMode
        self.action = action
        self.queue = queue
        self.logURL = logURL
        self.logFile = logURL.map(LogFile.init)
        self.onFinish = onFinish
        self.items = packages.map { p in
            Item(id: UUID(), package: p, command: makeCommand(p), state: .waiting)
        }
        for id in prefetchIDs { fetchStates[id] = .waiting }

        // 0.8.9: each event with the password dialog's cancel count as it
        // arrived (`cancelCounter`).
        // 0.9.2 (CI run 45241315816): the cancel count is in place before
        // the first step is enqueued. Set by the caller after init, a step
        // the queue started in between sent `.started` with no count, and
        // a Cancel during it went unrecorded (a plain ✓).
        self.passwordFocus = passwordFocus
        cancelCounter.withLock { $0 = passwordFocus?.cancelCount }
        let (stream, continuation) = AsyncStream.makeStream(of: (UUID, CommandEvent, Int?).self, bufferingPolicy: .unbounded)
        let counter = cancelCounter
        let send: @Sendable (UUID, CommandEvent) -> Void = { id, event in
            let count: Int?
            switch event {
            case .started, .finished: count = counter.withLock { $0 }?()
            default: count = nil
            }
            continuation.yield((id, event, count))
        }
        consumer = Task { @MainActor [weak self] in
            for await (itemID, event, cancels) in stream {
                self?.apply(event, to: itemID, cancels: cancels)
            }
        }
        // 0.7: for each step, the later steps of its chain. Cancelled from
        // the queue's own thread, before the queue takes its next job, so a
        // failed step's chain can never start.
        var chainRest: [UUID: [UUID]] = [:]
        if let chainKey {
            let keys = items.map { chainKey($0.package) }
            for (i, item) in items.enumerated() {
                guard let k = keys[i] else { continue }
                chainRest[item.id] = items.indices.filter { $0 > i && keys[$0] == k }.map { items[$0].id }
            }
        }
        // 0.9.15: a failed reinstall also cancels later
        // rollback steps, on the queue's own thread, before they can start.
        if let failureCancels {
            for (i, item) in items.enumerated() {
                let extra = items.indices.filter { j in
                    j > i && failureCancels(item.package, items[j].package)
                }.map { items[$0].id }
                guard !extra.isEmpty else { continue }
                var rest = chainRest[item.id] ?? []
                for id in extra where !rest.contains(id) { rest.append(id) }
                chainRest[item.id] = rest
            }
        }
        // 0.8.3: the downloads first, all at once; then each package's step
        // pours from the cache. A failed fetch stops nothing: the steps run.
        for (i, step) in prefetch.enumerated() {
            let stepID = prefetchIDs[i]
            queue.enqueue(step.command, id: stepID) { event in
                send(stepID, event)
            }
        }
        sendEvent = send
        // 0.9.7 (option A): the password group's members are one queue job.
        if let plan = passwordGroup {
            let members = items.filter { plan.packageIDs.contains($0.package.id) }.map(\.id)
            if members.count >= 2 {
                group = PasswordGroup(id: UUID(), memberIDs: members, command: plan.command)
            }
        }
        // Enqueued in package order; the queue runs them strictly in order.
        let skipEndsChain = action == .restore
        for item in items {
            let itemID = item.id
            if let g = group, g.memberIDs.contains(itemID) {
                // The group job goes where its first member was; the other
                // members are part of it.
                guard g.memberIDs.first == itemID else { continue }
                let gid = g.id
                // 0.9.12 (g44 #1): the same last look as a single password
                // step right before it starts (brew.env read again, the hold
                // once Tankard was replaced on disk), for the group's own
                // command and every member; and the same wait for brew's lock.
                let members = items.filter { g.memberIDs.contains($0.id) }.map(\.package)
                let check = groupPrecondition?(g.command, members) ?? Self.allOf(members.compactMap { precondition?($0) })
                queue.enqueue(g.command, id: gid, precondition: check, lockWait: stepLockWait) { event in send(gid, event) }
                continue
            }
            let rest = chainRest[itemID] ?? []
            // 0.8.10: Replace does not wait and run brew again when the lock
            // is held. The retry would start with no new check that the app
            // is still closed, and brew --force can delete a running app.
            // A lock failure stops the run (CommandQueue skips
            // runWaitingForLock when lockWait is nil).
            let waitForLock = stepLockWait
            let flags = buildFlags
            queue.enqueue(item.command, id: itemID, precondition: precondition?(item.package),
                          launchCheck: launchCheck?(item.package),
                          skipCheck: skipCheck?(item.package), lockWait: waitForLock,
                          formulaBuild: { flags.withLock { $0.contains(itemID) } }) { [queue] event in
                if !rest.isEmpty {
                    switch event {
                    case .finished(let code) where code != 0: queue.cancel(rest)
                    case .failed: queue.cancel(rest)
                    // 0.9.15: a rollback's uninstall that was skipped leaves the
                    // version to leave in place: linking and pinning it is wrong.
                    // In an uninstall of several, a skipped one is only its own.
                    case .skipped where skipEndsChain: queue.cancel(rest)
                    default: break
                    }
                }
                send(itemID, event)
            }
        }
    }

    // MARK: derived state for the sheet

    public var total: Int { items.count }
    public var completedCount: Int { items.filter { $0.state.isTerminal }.count }
    /// 0.8.4: the packages, once each (an uninstall runs one step per
    /// installed version of a formula).
    public var packages: [Package] {
        var seen = Set<Package.ID>()
        return items.map(\.package).filter { seen.insert($0.id).inserted }
    }
    /// A restore's rollbacks, each with its uninstall and link rows.
    @ObservationIgnored var rollbackChains: [RollbackChain] = []
    /// Set when a restore ends: one line per package whose newer version
    /// was removed and whose older one was not linked.
    public internal(set) var unlinkedLines: [String] = []

    /// Finished with nothing wrong: no failed step, nothing left installed,
    /// and no replace that brew reported an error for after the app was replaced.
    public var hasProblems: Bool {
        !failedItems.isEmpty || !stillInstalled.isEmpty || !replacedDespiteError.isEmpty || stopLeftProblems
            || !unlinkedLines.isEmpty || leftBehind || !missingAppBackups.isEmpty
    }
    public var succeededCount: Int { items.filter { $0.state == .done && !unchanged.contains($0.id) }.count }
    /// 0.8.6 (M3): steps brew found already done ("already installed",
    /// exit 0): another Homebrew command, often in Terminal while Tankard
    /// waited for brew's lock, did the work. Not counted as Tankard's.
    public private(set) var doneElsewhere: Set<UUID> = []
    /// Steps brew did nothing for because the app had already updated
    /// itself ("no newer app version was detected", exit 0). Not an upgrade.
    public private(set) var appUpdatedItself: Set<UUID> = []
    /// Steps that ended done with nothing changed by this run.
    private var unchanged: Set<UUID> { doneElsewhere.union(appUpdatedItself) }
    /// 0.8.8 (VM retest): steps brew found "already installed" because an
    /// earlier step of this same run upgraded them (as a dependency or a
    /// dependent of what it upgraded); the value is that step's package.
    /// Counted as upgraded by this run, not as done elsewhere.
    public private(set) var doneByEarlierStep: [UUID: String] = [:]
    /// What this run's finished steps upgraded or poured (brew's names),
    /// each with the step's package name.
    private var upgradedThisRun: [String: String] = [:]
    public var failedItems: [Item] { items.filter { if case .failed = $0.state { true } else { false } } }
    public var current: Item? { items.first { $0.state == .running } }

    /// 0.8.5 (test pass L3): an uninstall with one step per installed
    /// version of a formula: its count says versions, not packages.
    public var countsVersions: Bool { action == .uninstall && total > packages.count }

    /// 0.8.5: the version each uninstall step removed, from brew's
    /// "Uninstalling /opt/homebrew/Cellar/xz/5.8.3... (95 files, 1.9MB)".
    public private(set) var removedVersions: [UUID: String] = [:]

    /// 0.8.5 (test pass L3): a step's chip. A formula uninstalled version
    /// by version: "xz 5.8.3" once brew has said which one it removed;
    /// before that, the version the step expects (the linked one first,
    /// then newest first, as brew picks them), else "xz (1 of 2)".
    public func chipName(_ item: Item) -> String {
        let name = item.package.name
        guard action == .uninstall else { return name }
        let steps = items.filter { $0.package.id == item.package.id }
        guard steps.count > 1 else { return name }
        if let v = removedVersions[item.id] { return "\(name) \(v)" }
        // Until brew says which: the version the step expects to remove
        // (AppStore.uninstallSteps, bug hunt L9), when each step has its own.
        let expected = item.package.installedVersion
        if !expected.isEmpty, Set(steps.map(\.package.installedVersion)).count == steps.count { return "\(name) \(expected)" }
        let k = (steps.firstIndex { $0.id == item.id } ?? 0) + 1
        return String(localized: "\(name) (\(k) of \(steps.count))")
    }

    /// 0.8.8: the earlier step whose brew output upgraded `name`, if any.
    nonisolated static func earlierStep(_ upgraded: [String: String], name: String) -> String? {
        guard BrewRefusal.contains(Set(upgraded.keys), name) else { return nil }
        if let by = upgraded[name] { return by }
        let short = name.split(separator: "/").last.map(String.init) ?? name
        return upgraded.first { ($0.key.split(separator: "/").last.map(String.init) ?? $0.key) == short }?.value
    }

    /// The version in brew's "Uninstalling <cellar>/<name>/<version>..."
    /// line, if `lines` have one for `name`.
    nonisolated static func removedVersion(_ lines: [String], name: String) -> String? {
        for line in lines {
            let t = line.trimmingCharacters(in: .whitespaces)
            guard t.hasPrefix("Uninstalling /"), let end = t.range(of: "...") else { continue }
            let path = t[t.index(t.startIndex, offsetBy: "Uninstalling ".count)..<end.lowerBound]
            let parts = path.split(separator: "/")
            guard parts.count >= 2, parts[parts.count - 2] == name else { continue }
            return String(parts[parts.count - 1])
        }
        return nil
    }
    /// The packages whose step macOS blocked.
    public var blockedPackages: [Package] { items.filter { appManagementBlocked.contains($0.id) }.map(\.package) }

    /// 0...1, counting finished packages (while prefetching, downloaded ones).
    public var fraction: Double {
        if isFetching { return fetchTotal == 0 ? 0 : Double(fetchedCount) / Double(fetchTotal) }
        return total == 0 ? 1 : Double(completedCount) / Double(total)
    }

    // MARK: prefetch (0.8.3)

    /// A `brew fetch` step is running.
    public var isFetching: Bool { fetchStates.values.contains(.running) }
    /// The packages the fetch steps download, and how many of them are done.
    public var fetchTotal: Int { prefetch.reduce(0) { $0 + $1.targets.count } }
    public var fetchedCount: Int {
        zip(prefetchIDs, prefetch).reduce(0) { $0 + min(fetchFinished[$1.0] ?? 0, $1.1.targets.count) }
    }
    /// The running fetch command (the sheet's command box).
    public var runningFetch: QueuedCommand? {
        zip(prefetchIDs, prefetch).first { fetchStates[$0.0] == .running }?.1.command
    }

    /// 0.8.8: finished, the only failure a cancelled password dialog, and
    /// no step done.
    public var passwordCancelledOnly: Bool {
        isFinished && sudoOutcome == .cancelled && failedItems.count == 1 && !items.contains { $0.state == .done }
            && missingAppBackups.isEmpty && halfRemoved.isEmpty
    }

    /// The finished sheet's subtitle when only the password was cancelled.
    /// 0.9.7 (gate nit): "use Retry" only where the sheet offers Retry.
    var lockOrCancelSubtitle: String {
        if cancelledByScreenLock { return SudoOutcome.screenLockedMessage(retry: Self.retriesInSheet(action)) }
        return String(localized: "The password dialog was cancelled, so brew didn't run the step that needed it.")
    }

    /// 0.9.7 (gate, S1 "(0:3x)"): the status line changes with the clock
    /// alone (a download's speed, a held stop's elapsed time), so the sheet
    /// redraws it every second.
    public var statusTicks: Bool { download != nil || finishingBeforeStop }

    /// "Upgrading 5 packages" / "Installing xz"
    public var title: String {
        let verb = action.verb
        if isFinished {
            if stopRequested && items.contains(where: { $0.state == .cancelled }) { return String(localized: "\(verb) stopped") }
            if checkingInstalled { return String(localized: "Checking what is still installed…") }
            // 0.8.8 (gauntlet 26, P6): the password dialog was cancelled and
            // nothing else was done: that is a cancel, not a problem.
            if passwordCancelledOnly { return String(localized: "\(verb) cancelled") }
            // 0.8.6 (UI M5): the same phrase as the progress window's title.
            if !failedItems.isEmpty { return String(localized: "\(verb) finished with problems") }
            // 0.8.10: the app is the cask's version; brew's exit is a warning.
            if !replacedDespiteError.isEmpty { return String(localized: "\(verb) finished with a warning") }
            if !stillInstalled.isEmpty { return String(localized: "Uninstall incomplete") }
            if leftBehind { return String(localized: "\(verb) finished with a warning") }
            // 0.9.17: every step was held (its app is open, or may be): nothing was upgraded.
            if action == .upgrade, !appNotices.isEmpty, !items.isEmpty, items.allSatisfy({ $0.state == .skipped }) {
                return String(localized: "Upgrade held")
            }
            if !unchanged.isEmpty, succeededCount == 0 {
                if appUpdatedItself.isEmpty { return String(localized: "Already up to date (done elsewhere)") }
                if doneElsewhere.isEmpty { return String(localized: "Already up to date (app updated itself)") }
                return String(localized: "Already up to date")
            }
            // 0.9.16: brew exited 0, but a cask's app is still the old one.
            if !needsRestart.isEmpty { return String(localized: "Upgrade finished; restart needed") }
            return String(localized: "\(verb) complete")
        }
        if action == .cleanup { return String(localized: "Cleaning up") }
        if action == .restore { return String(localized: "Restoring (\(total) steps)", bundle: L10n.bundle) }
        if action == .replaceBottle {
            return total == 1 ? String(localized: "Reinstalling \(items[0].package.name) from a bottle") : String(localized: "Reinstalling \(total) packages from bottles")
        }
        if action == .uninstall && packages.count == 1 { return String(localized: "\(action.gerund) \(items[0].package.name)") }
        if action != .upgrade && total == 1 { return String(localized: "\(action.gerund) \(items[0].package.name)") }
        // An uninstall counts packages, not its one-per-version steps: a
        // formula with two kegs and one dependency is 2 packages, not 3.
        let n = action == .uninstall ? packages.count : total
        return n == 1 ? String(localized: "\(action.gerund) \(n) package") : String(localized: "\(action.gerund) \(n) packages")
    }

    /// "4 bottles from Intelbrew · 1 build from source (rust)"
    public var subtitle: String {
        if action == .uninstall {
            // 0.9.7 (gate nit): a cancelled password: say that, not the plan.
            if passwordCancelledOnly { return lockOrCancelSubtitle }
            // 0.8: extra packages beyond the ones the user chose are the
            // no-longer-needed dependencies. A multi-selection uninstall
            // of several chosen packages is not that.
            if uninstallRootIDs.isEmpty {
                // 0.8: more than one item is the package and its no-longer-needed dependencies.
                if packages.count > 1 { return String(localized: "With the dependencies nothing else needs") }
            } else {
                if packages.contains(where: { !uninstallRootIDs.contains($0.id) }) {
                    return String(localized: "With the dependencies nothing else needs")
                }
                if uninstallRootIDs.count > 1 { return String(localized: "One brew uninstall each") }
            }
            // 0.8.4: one step per installed version.
            if total > 1 { return String(localized: "Every installed version, one brew uninstall each") }
            if items.first?.package.confirmedZap != nil { return String(localized: "brew uninstall --cask --zap also removes its settings and data") }
            // 0.9.7 (gate nit): a cask has no dependencies to keep.
            if items.first?.package.kind == .cask { return String(localized: "brew uninstall --cask removes what this cask installed") }
            return String(localized: "Its dependencies stay installed (brew autoremove removes unused ones)")
        }
        if action == .cleanup {
            return String(localized: "Removes old versions, stale downloads and old logs")
        }
        if action == .restore {
            if let blocked = blockedRestoreSteps {
                let steps = blocked.steps.joined(separator: "; ")
                return String(localized: "\(blocked.failed) could not be put back, so these steps did not run: \(steps). Restore again from Restore Points to retry.")
            }
            return String(localized: "Back to a restore point, one brew command at a time")
        }
        // A tap is a list of packages, not a package with a bottle.
        if action == .tap || action == .untap, failedItems.isEmpty {
            return action == .tap ? String(localized: "Downloads the tap's list of packages")
                : String(localized: "Removes Homebrew's copy of the tap")
        }
        if action == .replaceBottle {
            let ib = items.filter { BottleReplacement.origin($0.package) == .intelbrew }.count
            let n = items.count
            return intelbrewMode && ib == n ? String(localized: "Swaps installs without a bottle for Intelbrew bottles")
                : (n == 1 ? String(localized: "Swaps an install without a bottle for a bottle") : String(localized: "Swaps installs without a bottle for bottles"))
        }
        // 0.8.5: Remove Unused whose keep step failed
        // removed nothing (the autoremove was skipped).
        if action == .autoremove, let kept = keepStepFailed {
            return String(localized: "Nothing was removed because keeping \(kept) failed.")
        }
        // 0.8.4: once finished with failures, what was actually done, not
        // the plan: a failed download said "1 build from source" although
        // nothing was built. Nothing done: why, when brew's output says.
        // 0.8.6 (M3): steps brew found already done aren't Tankard's work.
        var packages = items.filter { !unchanged.contains($0.id) }.map(\.package)
        let already = unchanged.count
        if isFinished, failedItems.isEmpty, !missingAppBackups.isEmpty { return CaskUpgradeAppBackup.subtitle }
        if isFinished && !failedItems.isEmpty {
            packages = items.filter { $0.state == .done && !unchanged.contains($0.id) }.map(\.package)
            if packages.isEmpty {
                if passwordCancelledOnly { return lockOrCancelSubtitle }
                if !missingAppBackups.isEmpty { return CaskUpgradeAppBackup.subtitle }
                return failureKinds.last?.title ?? String(localized: "The log below shows what brew printed")
            }
        }
        // 0.8.6 (VM test L3): a tap formula's ready-made download isn't a build.
        let readyMade = packages.filter { $0.kind == .formula && $0.prebuiltDownload == true }.count
        let formulae = packages.filter { $0.kind == .formula && $0.prebuiltDownload != true }
        let bottles = formulae.filter { $0.upgradeHasBottle == true }
        let compiles = formulae.filter { $0.upgradeHasBottle != true }
        let casks = packages.filter { $0.kind == .cask }.count
        var parts: [String] = []
        if !bottles.isEmpty && action == .install && intelbrewMode {
            // Installs know whose bottle it is (from the catalogue).
            let ib = bottles.filter { $0.bottleOrigin == .intelbrew }.count
            if ib > 0 { parts.append(String(localized: "\(ib) bottles from Intelbrew", bundle: L10n.bundle)) }
            let other = bottles.count - ib
            if other > 0 { parts.append(String(localized: "\(other) Homebrew bottles", bundle: L10n.bundle)) }
        } else if !bottles.isEmpty {
            let from = intelbrewMode ? String(localized: " from Intelbrew") : ""
            parts.append((String(localized: "\(bottles.count) bottles", bundle: L10n.bundle)) + from)
        }
        if !compiles.isEmpty {
            let names = compiles.count <= 3 ? " (\(compiles.map(\.name).joined(separator: ", ")))" : ""
            parts.append((String(localized: "\(compiles.count) builds from source", bundle: L10n.bundle)) + names)
        }
        if readyMade > 0 {
            parts.append(String(localized: "\(readyMade) ready-made programs", bundle: L10n.bundle))
        }
        if casks > 0 { parts.append(String(localized: "\(casks) casks", bundle: L10n.bundle)) }
        if already > 0 { parts.append(String(localized: "\(already) already up to date")) }
        let line = parts.joined(separator: " · ")
        // 0.8.8 (gauntlet 15): with failures, the line is what was done,
        // which read as the whole run ("1 cask" under a Brewfile install of
        // a cask and a formula). Say so.
        if isFinished && !failedItems.isEmpty && !line.isEmpty { return String(localized: "Done: \(line)") }
        return line
    }

    /// "Upgrading python@3.15…" / "Done: 4 upgraded, 1 failed"
    public var statusLine: String { statusLine(behindBrewUpdate: false) }

    public func statusLine(behindBrewUpdate: Bool) -> String { statusLine(behindBrewUpdate: behindBrewUpdate, at: now()) }

    /// Nothing has started yet: the queue is still running something else.
    public var notStarted: Bool {
        !isFinished && items.allSatisfy { $0.state == .waiting } && fetchStates.values.allSatisfy { $0 == .waiting }
    }

    /// 0.8: `behindBrewUpdate` (AppStore.sessionWaitsForBrewUpdate): the
    /// first step is queued behind a background `brew update`, which can take
    /// a minute or two; say so instead of a bare "Waiting for brew…".
    /// 0.9.4: `date` (the sheet's TimelineView) is when the download's speed
    /// and time left are read; a download that stops still updates.
    public func statusLine(behindBrewUpdate: Bool, at date: Date) -> String {
        if behindBrewUpdate && notStarted { return String(localized: "Waiting for brew update to finish…") }
        if !isFinished, stoppingNow, let c = current { return stoppingLine(c.package.name, at: date) }
        if !isFinished, stoppingNow, isFetching { return String(localized: "Stopping download…") }
        if checkingStopped { return String(localized: "Checking what the stop left…") }
        if !isFinished, stoppingNow { return String(localized: "Stopping…") }
        if lockWait != nil, current != nil { return String(localized: "Waiting for another Homebrew command to finish…") }
        if action == .cleanup, current != nil { return String(localized: "Running brew cleanup…") }
        if isFetching {
            // 0.8.3: "Downloading 4 of 9 · 120.0 of 410.0 MB (29%)"
            let head = String(localized: "Downloading \(fetchedCount) of \(fetchTotal)")
            // 0.9.4: "… (29%) · 4.2 MB/s · about 1 min left"
            return download.map { head + " · " + $0.detail + rateSuffix(at: date) } ?? head + "…"
        }
        if let c = current, let d = download {
            // 0.8: "Downloading font-inter… 12.3 of 33.7 MB (36%)"; a
            // dependency's bottle by its own name.
            return String(localized: "Downloading \(d.name ?? c.package.name)…") + " " + d.detail + rateSuffix(at: date)
        }
        if let c = current { return String(localized: "\(action.gerund) \(c.package.name)…") }
        if checkingNewApp { return String(localized: "Checking the new app…") }
        if checkingUpgraded { return String(localized: "Checking what brew upgraded…") }
        if checkingStaleApps { return String(localized: "Checking the running app…") }
        if isFinished {
            // 0.8.4: an uninstall counts packages (all of its steps done), not steps.
            let succeeded = action == .uninstall
                ? packages.filter { p in items.allSatisfy { $0.package.id != p.id || $0.state == .done } && stillInstalled[p.name] == nil }.count
                : succeededCount
            // 0.8.5: with one step per version, both counts, in words.
            let versions = items.filter { $0.state == .done }.count
            var parts = [countsVersions ? (versions == 1 ? String(localized: "\(succeeded) uninstalled (\(versions) version)")
                                                        : String(localized: "\(succeeded) uninstalled (\(versions) versions)"))
                                        : String(localized: "\(succeeded) \(action.past)")]
            if !stillInstalled.isEmpty {
                parts.append(stillInstalled.keys.sorted().map { n in
                    String(localized: "\(n) \(stillInstalled[n, default: []].joined(separator: ", ")) still installed")
                }.joined(separator: ", "))
            }
            if !unchanged.isEmpty { parts.append(String(localized: "\(unchanged.count) already up to date")) }
            if !needsRestart.isEmpty {
                let n = needsRestart.count
                parts.append(n == 1 ? String(localized: "1 needs a restart") : String(localized: "\(n) need a restart"))
            }
            if !failedItems.isEmpty { parts.append(String(localized: "\(failedItems.count) failed")) }
            let skipped = items.filter { $0.state == .cancelled }.count
            if skipped > 0 { parts.append(String(localized: "\(skipped) stopped")) }
            let kept = items.filter { $0.state == .skipped }.count
            if kept > 0 { parts.append(String(localized: "\(kept) skipped")) }
            return parts.joined(separator: ", ")
        }
        return String(localized: "Waiting for brew…")
    }

    /// 0.8.8 (gauntlet 15): offline, `brew install` sat at "Downloading
    /// bottle manifests" and 0% for about five minutes while brew retried,
    /// with nothing on screen saying why. After `networkHintAfter` seconds
    /// with no output and no download progress during a download, this
    /// says so; nil otherwise.
    public func networkHint(at date: Date) -> String? {
        guard !isFinished, current != nil, lockWait == nil, !stoppingNow,
              let last = lastActivityAt, date.timeIntervalSince(last) >= Self.networkHintAfter else { return nil }
        let line = commandLines.last { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? ""
        guard download != nil || line.hasPrefix("==> Downloading") || line.hasPrefix("==> Fetching") else { return nil }
        return String(localized: "Can't reach the network yet: brew keeps retrying. Check the connection, or use Stop Now.")
    }

    /// Seconds without progress before `networkHint` speaks.
    public static let networkHintAfter: TimeInterval = 30

    /// "2 of 5"
    public var countLine: String {
        let n = current.map { c in (items.firstIndex { $0.id == c.id } ?? 0) + 1 } ?? completedCount
        // 0.8.5: "3 of 4 versions" beside "2 uninstalled (4 versions)".
        if countsVersions { return String(localized: "\(n) of \(total) versions") }
        return String(localized: "\(n) of \(total)")
    }

    // MARK: controls

    /// Lets the running command finish, then skips the rest.
    public func stopAfterCurrent() {
        stopRequested = true
        // 0.9.2: only what the queue hasn't started. A step shown as
        // waiting may be running already (its `.started` not applied yet).
        // 0.9.4: one call for the downloads and the steps, so the queue is
        // read at one instant: what it runs then finishes, nothing after
        // it starts. In two calls it could end the download and start a
        // step between them, and that step would be left to run too.
        let waiting = prefetchIDs.filter { fetchStates[$0] == .waiting }
            + items.filter { $0.state == .waiting }.map(\.id) + groupJobIDs
        // 0.9.15: a restore's rollback chain that has
        // already begun finishes (uninstall, then link, then pin).
        if action == .restore, let chainKey {
            var chains: [[UUID]] = []
            var index: [String: Int] = [:]
            for item in items {
                guard let key = chainKey(item.package) else { continue }
                if let i = index[key] {
                    chains[i].append(item.id)
                } else {
                    index[key] = chains.count
                    chains.append([item.id])
                }
            }
            queue.cancelIfWaiting(waiting, sparingBegun: chains)
        } else {
            queue.cancelIfWaiting(waiting)
        }
    }

    /// Stops the running command too (its whole process group). A second
    /// click is a no-op: the first already cancelled the queue.
    public func stopNow() {
        guard !stopNowRequested else { return }
        stopNowRequested = true
        stopRequested = true
        stoppingNow = true
        // 0.9.4: one call for the downloads and the steps. In two calls the
        // queue could start a step between them, after the download's stop.
        queue.cancel(prefetchIDs.filter { fetchStates[$0]?.isTerminal == false }
            + items.filter { !$0.state.isTerminal }.map(\.id) + groupJobIDs)
    }

    // MARK: events

    /// `cancels`: the password dialog's cancel count when a `.started` or
    /// `.finished` event arrived (0.8.9); nil for other events.
    private func apply(_ event: CommandEvent, to itemID: UUID, cancels: Int? = nil) {
        if let s = prefetchIDs.firstIndex(of: itemID) { return applyFetch(event, step: s) }
        if let g = group, g.id == itemID { return applyGroup(event, cancels: cancels) }
        guard let i = items.firstIndex(where: { $0.id == itemID }) else { return }
        // The running command ended: its downloads are over too. (A waiting
        // item's cancel must not stop the running one's watcher.)
        switch event {
        case .started, .output, .stopProgress: break
        default:
            if items[i].state == .running {
                stopWatchingDownloads()
                stopWatchingPassword()
            }
        }
        switch event {
        case .started:
            items[i].state = .running
            itemStartedAt[itemID] = now()
            lastActivityAt = now()
            watchDownloads(of: items[i].package)
            if items[i].command.environment[Askpass.askpassKey] != nil { watchPassword() }
            cancelsAtStart = cancels
            commandLines = []
            if !rollbackChains.isEmpty { onItemsChanged?(self) }
            let header = "$ \(items[i].command.display)"
            log.feed(header + "\n")
            logFile?.append(["", "=== \(ISO8601DateFormatter().string(from: Date())) \(header)"])
            // 0.8.3: say up front that a password may be asked for, and how.
            if let f = foreignAskpass, AdminPassword.mayNeedSudo(items[i].command.arguments) {
                note("brew.env sets its own password helper (\(f.helper), in \(f.source)). Tankard won't use its password dialog, and tells brew not to run sudo for this step (HOMEBREW_NO_SUDO).")
            }
            // 0.8.4: only for a cask that needs it (the plan's and the
            // dialog's rule, AdminPassword.required); every cask step used to
            // get an orange "If brew needs sudo…" line. Any other step gets
            // the note only once brew says it runs sudo (below).
            passwordNoted = false
            if items[i].command.environment[Askpass.askpassKey] != nil, AdminPassword.required(items[i].package) {
                note(AdminPassword.onlyRemovalNeedsSudo(items[i].package)
                     ? "brew removes this cask's background service or system files with sudo: Tankard will ask for your administrator password in a dialog (SUDO_ASKPASS)."
                     : "brew runs this installer with sudo: Tankard will ask for your administrator password in a dialog (SUDO_ASKPASS).")
                passwordNoted = true
            }
        case .output(let data):
            let lines = log.feed(data)
            commandLines += lines
            logFile?.append(lines)
            lastActivityAt = now()
            // 0.8.5: "==> Pouring xz--5.8.1…": a bottle after all, no build.
            if compilingItems.contains(itemID), !pouringItems.contains(itemID),
               lines.contains(where: { $0.hasPrefix("==> Pouring ") }) {
                pouringItems.insert(itemID)
            }
            if !passwordNoted, items[i].command.environment[Askpass.askpassKey] != nil, AdminPassword.announcesSudo(lines) {
                note("brew runs sudo for this step: Tankard will ask for your administrator password in a dialog (SUDO_ASKPASS).")
                passwordNoted = true
            }
        case .finished(let code):
            flush()
            lockWait = nil
            // 0.8: brew refuses a pinned package with exit 0; nothing changed.
            let refused = code == 0 && BrewRefusal.pinned(commandLines)
            items[i].state = code == 0 && !refused ? .done : .failed(code)
            // 0.9.12: an app Tankard closed for this step stays closed.
            if let n = appNoticeAfter?(items[i].package, code == 0 && !refused) {
                appNotices.append(n)
                note(n)
            }
            if action == .uninstall, code == 0, !refused, items[i].package.kind == .cask {
                noteCouldNotRemove(UninstallWarnings.parse(commandLines), items[i].package)
            }
            if refused {
                note("brew didn't do it: \(items[i].package.name) is pinned (brew still exited 0). Unpin it first.")
            }
            // 0.8.8 (gauntlet 3, B2): done, but the password was cancelled on
            // the way: brew went on without what needed sudo (hiddenbar's
            // launchctl service stays). Not a plain ✓.
            if code == 0, !refused, items[i].command.environment[Askpass.askpassKey] != nil,
               let before = cancelsAtStart, let after = cancels, after > before {
                let services = Self.launchctlServices(commandLines)
                sudoSkipped[items[i].id] = services
                sudoSkippedWhy[items[i].id] = cancelReason(since: before)
                // Uninstalled, but not all of it: not a plain success.
                if action == .uninstall { leftBehind = true }
                if cancelReason(since: before) == .helperRefused {
                    // 0.9.11 (hardening): the helper refused; nobody cancelled.
                    // Refused because Tankard was replaced: named with the held
                    // steps (the same rule as a non-zero exit).
                    if refinedRefusal(.helperRefused) == .tankardReplaced { needsRelaunch(i) }
                    note("Tankard's password dialog refused the request (no dialog was shown), so brew skipped the part of this step that needed sudo.")
                } else if lockCancelReason(since: before) {
                    note("The password request was cancelled because the screen locked, so brew skipped the part of this step that needed sudo.")
                } else {
                    note(services.isEmpty
                         ? "The password dialog was cancelled, so brew skipped the part of this step that needed sudo."
                         : "The password dialog was cancelled, so brew couldn't remove the background service \(services.joined(separator: ", ")); it may still be installed.")
                }
            }
            if code == 0, !refused, action == .upgrade || action == .install, BrewRefusal.alreadyInstalled(commandLines) {
                let name = items[i].package.name
                if let by = Self.earlierStep(upgradedThisRun, name: name) {
                    // 0.8.8: brew upgraded it a moment ago, for an earlier step.
                    doneByEarlierStep[items[i].id] = by
                    note("Already upgraded by this run: brew upgraded \(name) while upgrading \(by) (as a dependency or dependent), so this step had nothing left to do.")
                } else {
                    doneElsewhere.insert(items[i].id)
                    note("Already up to date: brew says \(name) is already installed, so another Homebrew command (in Terminal, perhaps) did it. Tankard changed nothing.")
                }
            }
            if code == 0, !refused, action == .upgrade || action == .install, BrewRefusal.appUpdatedItself(commandLines) {
                appUpdatedItself.insert(items[i].id)
                note("Already up to date: brew did not upgrade \(items[i].package.name) because the app already updated itself. Tankard changed nothing.")
            }
            if action == .upgrade || action == .install {
                for n in BrewRefusal.upgradedNames(commandLines) where upgradedThisRun[n] == nil {
                    upgradedThisRun[n] = items[i].package.name
                }
            }
            if action == .uninstall, code == 0, !refused,
               let v = Self.removedVersion(commandLines, name: items[i].package.name) {
                removedVersions[items[i].id] = v
            }
            // 0.8.4: the package's last step and brew still has versions of it.
            if action == .uninstall, code == 0, !refused,
               !items.dropFirst(i + 1).contains(where: { $0.package.id == items[i].package.id }),
               let left = BrewRefusal.stillInstalled(commandLines, name: items[i].package.name) {
                markStillInstalled(items[i].package.name, versions: left)
            } else if action == .uninstall, code == 0, !refused,
                      BrewRefusal.stillInstalled(commandLines, name: items[i].package.name) != nil {
                note("The next step removes the next installed version (plain brew uninstall again, with its checks; not --force).")
            }
            if code != 0 {
                // 0.9.11 (hardening): the helper's refusal mark, not brew's output.
                let helperRefused = cancelReason(since: cancelsAtStart) == .helperRefused
                if SudoDetector.needsSudo(commandLines) || helperRefused {
                    sudoCommand = items[i].command.display
                    sudoOutcome = refinedRefusal(SudoOutcome.classify(commandLines, helperRefused: helperRefused) ?? .noPrompt)
                    if sudoOutcome == .tankardReplaced { needsRelaunch(i) }
                    if let f = foreignAskpass, sudoOutcome == .sudoDisabled { sudoOutcome = .foreignHelper(f.helper) }
                    switch sudoOutcome {
                    case .cancelled:
                        cancelledByScreenLock = lockCancelReason(since: cancelsAtStart)
                        note(cancelledByScreenLock ? "The password request was cancelled because the screen locked; sudo didn't run." : "The password dialog was cancelled; sudo didn't run.")
                    case .wrongPassword: note("macOS didn't accept the password.")
                    case .helperRefused: note("Tankard's password dialog refused the request (no dialog was shown); sudo didn't run.")
                    case .tankardReplaced: note("Tankard was replaced on disk during this run, so its password dialog refused the request; sudo didn't run. Relaunch Tankard, then retry.")
                    default: break
                    }
                }
                // 0.8.1: every action that writes into /Applications (a
                // restore's cask reinstall too); the failure kind says why.
                if AppManagement.isCaskChange(action, items[i].package) || AppManagement.isCaskCommand(items[i].command.arguments),
                   AppManagement.isPermissionBlock(commandLines) {
                    appManagementBlocked.append(items[i].id)
                }
                // 0.6: say why in words when brew's output shows it; the raw log stays above.
                if let kind = BrewFailure.classify(commandLines) {
                    failureKinds.append(kind)
                    failureKindByItem[items[i].id] = kind
                    // Replace writes this after finishLive. A run that left
                    // the cask's version is a warning and does not get it.
                    if action != .replaceApp {
                        note("\(kind.title). \(kind.explanation)")
                    }
                    if kind == .untrustedTap, let r = UntrustedTapRefusal.parse(lines: commandLines) {
                        untrustedTap = r
                        note(r.trustCommand)
                    }
                }
                note("brew exited with status \(code)")
                if action == .upgrade { failedStepOutput[items[i].id] = commandLines }
                if action == .upgrade, items[i].package.kind == .cask {
                    caskUpgradeOutput[items[i].id] = commandLines
                }
                noteChainSkipped(after: i)
            }
        case .cancelled:
            let wasRunning = items[i].state == .running
            // Stop Now waited and brew ran to its own end: that end is the
            // step's result, as in History. An upgrade or an install is read
            // again instead (`startStopCheck`).
            if action != .upgrade, action != .install, let end = stopEnded[itemID], !end.signalled, !stopActed.contains(itemID),
               end.code == 0 || !stopClosedTheDialog(itemID, since: cancelsAtStart) {
                apply(.finished(exitCode: end.code), to: itemID)
                return
            }
            flush()
            if action == .upgrade, items[i].package.kind == .cask, spawnedItems.contains(itemID), stopEnded[itemID]?.code != 0 {
                caskUpgradeOutput[itemID] = commandLines
            }
            if wasRunning { lockWait = nil }
            items[i].state = .cancelled
            // 0.9.12: a Stop leaves an app Tankard closed for this step closed.
            if let n = appNoticeAfter?(items[i].package, false) {
                appNotices.append(n)
                note(n)
            }
            // Round 2b: "it ran" is the runner's `.spawned`, never `.started`
            // (a cancel between the two leaves nothing spawned).
            if spawnedItems.contains(itemID) { stoppedWhileRunning.insert(itemID) }
            // Re-gate H1: the stop's own reason first (see stopClosedTheDialog).
            if spawnedItems.contains(itemID) { _ = stopClosedTheDialog(itemID, since: cancelsAtStart) }
            if wasRunning {
                finishingBeforeStop = false
                note("Stopped.")
            }
        case .stopProgress(let progress):
            applyStopProgress(progress, item: i)
        case .skipped(let reason):
            flush()
            items[i].state = .skipped
            note(reason)
            if action == .restore { noteChainSkipped(after: i) }
        case .lockWait(let holder):
            flush()
            // 0.9.4 (bug hunt): the locked attempt's output stays until
            // brew runs again, so a wait that runs out fails as locked.
            if holder == nil { commandLines = [] }
            if let holder {
                lockWait = holder
                note(holder.isEmpty ? "Another Homebrew command holds brew's lock. Waiting for it to finish, then running this again."
                     : "Another Homebrew command holds brew's lock (pid \(holder)). Waiting for it to finish, then running this again.")
            } else {
                lockWait = nil
                note("brew's lock is free: running it again.")
                log.feed("$ \(items[i].command.display)\n")
                watchDownloads(of: items[i].package)
            }
        case .failed(let message):
            flush()
            items[i].state = .failed(-1)
            if let n = appNoticeAfter?(items[i].package, false) {
                appNotices.append(n)
                note(n)
            }
            // 0.8.4: refused before it started: brew.env's own password helper.
            if let f = foreignAskpass ?? Self.foreignHelper(in: message), message == f.message {
                sudoCommand = items[i].command.display
                sudoOutcome = .foreignHelper(f.helper)
            }
            // 0.9.11: held before it started: Tankard was replaced on disk
            // (AdminPassword.selfReplacedHold).
            if message == AdminPassword.selfReplacedMessage {
                sudoCommand = items[i].command.display
                sudoOutcome = .tankardReplaced
                heldForRelaunch = true
                needsRelaunch(i)
                note("Not started: Tankard was replaced on disk during this run, so its password dialog can't be used until Tankard is relaunched.")
            } else if message == AdminPassword.selfCheckUnreadableMessage {
                // 0.9.11 (hardening): held because Tankard couldn't read its
                // own app on disk (one failed read). Not "replaced": no
                // relaunch line, not in the held-for-relaunch list.
                sudoCommand = items[i].command.display
                sudoOutcome = .selfCheckUnreadable
                note("Not started: Tankard couldn't read its own app on disk right before this step, so it didn't ask for the password. Try the upgrade again.")
            } else {
                note("Couldn't run brew: \(message)")
            }
            noteChainSkipped(after: i)
        }
        switch event {
        case .finished, .cancelled, .failed, .skipped:
            onItemsChanged?(self)
        default:
            break
        }
        finishIfDone()
    }

    /// 0.8.8: "==> Removing launchctl service com.x.Helper" lines' service names.
    nonisolated static func launchctlServices(_ lines: [String]) -> [String] {
        let prefix = "==> Removing launchctl service "
        var out: [String] = []
        for line in lines where line.hasPrefix(prefix) {
            let name = line.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
            if !name.isEmpty, !out.contains(name) { out.append(name) }
        }
        return out
    }

    /// 0.8.8 (gauntlet 3, B2): the sheet's line for a step brew finished
    /// without its sudo part; nil for any other step.
    /// "Updated. Restart Maccy to finish updating." nil when this step
    /// doesn't need one.
    public func restartLine(_ item: Item) -> String? {
        guard needsRestart.contains(item.id) else { return nil }
        return restartMarks[item.id]?.restartLine
    }

    func restartName(for id: UUID) -> String? { restartMarks[id]?.appName }

    func restartBundleID(for id: UUID) -> String? { restartMarks[id]?.bundleID }

    func clearNeedsRestart(_ id: UUID) { needsRestart.remove(id) }

    /// 0.9.16: cask upgrade steps that exited 0, read before the run counts
    /// as finished. true: the read started (or is still running). A nil hook
    /// returns false at once, so a run that doesn't check isn't delayed.
    private func startStaleChecks() -> Bool {
        guard action == .upgrade else { return false }
        if checkingStaleApps { return true }
        if staleChecked { return false }
        guard let hook = staleAfterStep else { return false }
        let pending = items.filter { $0.state == .done && $0.package.kind == .cask && !unchanged.contains($0.id) }
        guard !pending.isEmpty else { return false }
        staleChecked = true
        checkingStaleApps = true
        let pairs = pending.map { ($0.id, $0.package) }
        Task { @MainActor [weak self] in
            guard let self else { return }
            for (id, package) in pairs {
                // Tankard's own cask: this process is the old one, and the
                // sheet's Relaunch Tankard line says so. A Restart here would
                // quit the only process that could open it again. Its bundle
                // can't be read: no Relaunch line either, so say that.
                if AdminPassword.isSelfCask(package) {
                    if self.selfReplacedCheck?() == .unreadable {
                        self.markRestartUnverified(id, name: StaleRunningApp.displayName(package))
                    }
                    continue
                }
                guard let mark = await hook(package) else { continue }
                if mark.unverified {
                    self.markRestartUnverified(id, name: mark.appName)
                }
                if mark.stale {
                    self.needsRestart.insert(id)
                    self.restartMarks[id] = mark
                    if !mark.note.isEmpty { self.setRestartNote(mark.note, for: id) }
                }
                if let ext = mark.extensionNote, !ext.isEmpty { self.addNote(ext) }
            }
            if let line = self.restartUnverifiedLine { self.logFile?.append(["tankard: \(line)"]) }
            self.checkingStaleApps = false
            self.finishIfDone()
        }
        return true
    }

    public func sudoSkippedLine(_ item: Item) -> String? {
        guard let services = sudoSkipped[item.id] else { return nil }
        let name = item.package.name
        let verb: String
        switch action {
        case .uninstall: verb = String(localized: "\(name) uninstalled")
        case .install: verb = String(localized: "\(name) installed")
        case .reinstall, .replaceBottle: verb = String(localized: "\(name) reinstalled")
        default: verb = String(localized: "\(name) upgraded")
        }
        let list = services.joined(separator: ", ")
        switch sudoSkippedWhy[item.id] {
        case .screenLocked:
            return services.isEmpty ? String(localized: "\(verb), but brew skipped a step that needed your password (the screen locked).")
                : String(localized: "\(verb), but brew couldn't remove its background service (\(list)) because the screen locked.")
        case .helperRefused:
            return services.isEmpty ? String(localized: "\(verb), but brew skipped a step that needed your password (Tankard's password dialog didn't open).")
                : String(localized: "\(verb), but brew couldn't remove its background service (\(list)) because Tankard's password dialog didn't open.")
        default: break
        }
        if services.isEmpty {
            return String(localized: "\(verb), but brew skipped a step that needed your password (the password dialog was cancelled).")
        }
        return String(localized: "\(verb), but brew couldn't remove its background service (\(services.joined(separator: ", "))) because the password dialog was cancelled.")
    }

    // MARK: what an uninstall left (0.8.4)

    func markStillInstalled(_ name: String, versions: [String]) {
        guard stillInstalled[name] != versions else { return }
        stillInstalled[name] = versions
        note(versions.isEmpty ? "\(name) is still installed."
             : "\(name) \(versions.joined(separator: ", ")) still installed: the uninstall didn't remove every version.")
    }

    /// 0.8.6 (VM test M1): the steps brew exited non-zero for (it ran),
    /// read again before the run counts as finished. true: the read started.
    private func startUpgradeCheck() -> Bool {
        guard action == .upgrade, !upgradeChecked, !checkingUpgraded, let check = upgradeCheck else { return false }
        let failed = items.filter { if case .failed(let code) = $0.state { code > 0 } else { false } }
        guard !failed.isEmpty else { return false }
        checkingUpgraded = true
        onUpgradeCheckStarted?(self)
        let packages = failed.map(\.package)
        Task { @MainActor [weak self] in
            let found = await check(packages)
            self?.finishUpgradeCheck(found)
        }
        return true
    }

    /// 0.8.6: a step counts as upgraded only when the new
    /// version is installed and linked (keg-only formulae, and formulae that
    /// weren't linked before, need no link), and its output shows no link
    /// or post-install failure of this package (or one it doesn't tie to a
    /// package). "Over another package" only when brew's error names one.
    private func finishUpgradeCheck(_ found: [String: InstalledNow]?) {
        upgradeChecked = true
        checkingUpgraded = false
        if let found {
            for i in items.indices {
                let p = items[i].package
                guard case .failed(let code) = items[i].state, code > 0,
                      let now = found[p.id], !now.version.isEmpty else { continue }
                let before = p.installedVersion
                guard now.version != before,
                      before.isEmpty || PkgVersion(parsing: now.version) > PkgVersion(parsing: before) else { continue }
                let linkExpected = p.kind == .formula && !now.kegOnly && p.linked != false
                if linkExpected && now.linkedVersion != now.version { continue }
                let lines = failedStepOutput[items[i].id] ?? []
                let failedHere = UpgradeEvidence.linkOrPostInstallFailures(lines).contains { name in
                    name.map { UpgradeEvidence.names($0, p) } ?? true
                }
                if failedHere { continue }
                let other = UpgradeEvidence.namesAnotherPackage(lines, p)
                items[i].state = .done
                upgradedAnyway.insert(items[i].id)
                if other { upgradedOverAnotherPackage.insert(items[i].id) }
                failureKindByItem[items[i].id] = nil
                appManagementBlocked.removeAll { $0 == items[i].id }
                missingAppBackups[items[i].id] = nil
                caskUpgradeOutput[items[i].id] = nil
                let state = !linkExpected ? "" : p.kind == .formula ? " and linked" : ""
                note(other
                     ? "\(p.name) is now \(now.version)\(state): brew upgraded it, then exited with status \(code) over another package (the log above says which)."
                     : "\(p.name) is now \(now.version)\(state): brew upgraded it, then exited with status \(code) (the log above says why).")
            }
            failureKinds = items.compactMap { failureKindByItem[$0.id] }
        } else {
            note("Couldn't read the installed versions again; the results above are brew's exit codes.")
        }
        finishIfDone()
    }

    /// Called from onFinish: the sheet waits for `finishInstalledCheck`.
    func beginInstalledCheck() { checkingInstalled = true }

    /// What a fresh read found still installed (name → versions) of this
    /// session's packages; nil: the read failed (said in the log).
    func finishInstalledCheck(_ found: [String: [String]]?, error: String? = nil) {
        if let found {
            for name in found.keys.sorted() { markStillInstalled(name, versions: found[name] ?? []) }
            if found.isEmpty && stillInstalled.isEmpty { note("Checked: nothing it uninstalled is still installed.") }
        } else {
            note("Couldn't check what is still installed: \(error ?? "the read failed").")
        }
        checkingInstalled = false
    }

    func endInstalledCheck() { checkingInstalled = false }

    /// The store's Replace bookkeeping (the copy, and the new app's
    /// signature). Called before the session is finished.
    func setReplaceCheck(_ check: @escaping @MainActor (UpgradeSession) async -> Void) {
        replaceCheck = check
    }

    /// Awaits the replace check before the sheet says the run is finished.
    /// While it runs, another pass through here must not finish the session
    /// out from under it. Returns true when the session should stay unfinished.
    private func startReplaceCheck() -> Bool {
        guard action == .replaceApp else { return false }
        if replaceCheckStarted { return checkingNewApp }
        guard let hook = replaceCheck else { return false }
        replaceCheckStarted = true
        replaceCheck = nil
        checkingNewApp = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            await hook(self)
            self.checkingNewApp = false
            self.finishIfDone()
        }
        return true
    }

    private func finishIfDone() {
        if !isFinished && !checkingGroup && items.allSatisfy({ $0.state.isTerminal }) && fetchStates.values.allSatisfy(\.isTerminal) {
            if startGroupReset() { return }
            if startStopCheck() { return }
            if startUpgradeCheck() { return }
            if startReplaceCheck() { return }
            if startStaleChecks() { return }
            recordMissingAppWarnings()
            isFinished = true
            logFile?.close()
            let done = onFinish
            onFinish = nil
            done?(self)
        }
    }

    /// 0.8.3: a `brew fetch` step's events. Its output goes to the log like
    /// any step's; it never fails a package (each step downloads again what
    /// is missing, and fails with brew's own error if it still can't).
    private func applyFetch(_ event: CommandEvent, step s: Int) {
        let id = prefetchIDs[s]
        let n = prefetch[s].targets.count
        switch event {
        case .started:
            fetchStates[id] = .running
            fetchFinished[id] = 0
            watchDownloads(of: prefetch[s].targets)
            commandLines = []
            let header = "$ \(prefetch[s].command.display)"
            log.feed(header + "\n")
            logFile?.append(["", "=== \(ISO8601DateFormatter().string(from: Date())) \(header)"])
        case .output(let data):
            let lines = log.feed(data)
            commandLines += lines
            logFile?.append(lines)
            fetchFinished[id] = FetchOutput.finished(commandLines)
        case .finished(let code):
            stopWatchingDownloads()
            flush()
            fetchStates[id] = code == 0 ? .done : .failed(code)
            fetchFinished[id] = code == 0 ? n : FetchOutput.finished(commandLines)
            if code != 0 {
                note("brew fetch exited with status \(code). Each package's own step downloads what's missing and shows brew's error if it fails again.")
            }
        case .cancelled:
            let wasRunning = fetchStates[id] == .running
            stopWatchingDownloads()
            flush()
            fetchStates[id] = .cancelled
            if wasRunning { note("Stopped.") }
        case .skipped(let reason):
            fetchStates[id] = .skipped
            note(reason)
        case .failed(let message):
            stopWatchingDownloads()
            flush()
            fetchStates[id] = .failed(-1)
            note("Couldn't run brew fetch: \(message). Each package's own step downloads it instead.")
        case .lockWait, .stopProgress:
            // Fetch steps are enqueued without a lock wait, and a fetch
            // stops at once (it installs nothing); nothing to show.
            break
        }
        switch event {
        case .finished, .cancelled, .failed, .skipped:
            onItemsChanged?(self)
        default:
            break
        }
        finishIfDone()
    }

    // MARK: download progress (0.8)

    /// Polls brew's downloads folder while this command runs. Stopped by
    /// the command's end (any of finished, cancelled, failed).
    /// 0.8.3: a fetch step's packages are watched together (their files summed).
    private func watchDownloads(of package: Package) { watchDownloads(of: [package]) }

    private func watchDownloads(of packages: [Package]) {
        stopWatchingDownloads()
        downloadSpeed.reset()
        guard let m = downloads else { return }
        let since = m.now()
        downloadTask = Task { [weak self] in
            guard let dir = await m.directory(), !Task.isCancelled else { return }
            let watcher = DownloadWatcher(directory: dir, reader: m.reader, lengths: m.lengths, since: since)
            let hints = Task { await watcher.addURLs(await m.urlsFor(packages)) }
            defer { hints.cancel() }
            while !Task.isCancelled {
                let p = await watcher.sample()
                guard !Task.isCancelled, let self else { return }
                self.showDownload(p)
                try? await Task.sleep(for: m.interval)
            }
        }
    }

    /// One poll's result. The poll loop above calls this; the 0.9.4 speed
    /// tests call it directly to deliver each poll themselves (internal,
    /// not public: the app has no other caller).
    func showDownload(_ poll: DownloadPoll) {
        let p = poll.progress
        if p != nil { downloadObservations += 1 }
        // 0.9.4: every poll counts, also one with the same bytes (that is
        // how the speed falls and a stall shows). 0.9.4 (review): the
        // tracker gets the bytes written (`traffic`), not the bytes shown:
        // those fall when a partial file is deleted, and a fall restarted
        // the tracker and kept a stall although another file grew on that
        // poll. The bar and the line still show `bytes`.
        if p != nil { downloadSpeed.record(bytes: poll.traffic, at: now()) } else { downloadSpeed.reset() }
        if download != p {
            download = p
            lastActivityAt = now()
        }
    }

    /// 0.8.3: while a command that may run sudo is running, look for the
    /// password helper. When it appears: `awaitingPassword`, and Tankard
    /// yields focus to it (macOS 14+ activation is cooperative, so the
    /// helper can't take focus by itself). When it goes: not awaiting.
    private func watchPassword() {
        stopWatchingPassword()
        guard let focus = passwordFocus else { return }
        passwordTask = Task { @MainActor [weak self] in
            var yielded: pid_t?
            while !Task.isCancelled {
                // The process table walk happens off the main actor.
                let pid = await Task.detached(priority: .userInitiated) { focus.find() }.value
                guard !Task.isCancelled, let self else { return }
                if let pid {
                    if yielded != pid {
                        yielded = pid
                        focus.yield(pid)
                        self.note("The password dialog is open (process \(pid)); Tankard handed it the focus.")
                    }
                    if !self.awaitingPassword {
                        self.awaitingPassword = true
                        // 0.9.8: a "Stop now?" asked before the dialog came
                        // would now sit under it; withdraw it. Stop Now
                        // asks no more while the dialog is up.
                        if self.confirmingStop {
                            self.confirmingStop = false
                            self.note("The password dialog opened over the Stop confirmation, so Tankard withdrew it. Press Stop Now again to stop.")
                        }
                    }
                } else if self.awaitingPassword {
                    self.awaitingPassword = false
                }
                try? await Task.sleep(for: focus.interval)
            }
        }
    }

    private func stopWatchingPassword() {
        passwordTask?.cancel()
        passwordTask = nil
        if awaitingPassword { awaitingPassword = false }
    }

    private func stopWatchingDownloads() {
        downloadTask?.cancel()
        downloadTask = nil
        download = nil
        downloadSpeed.reset()
    }

    private func noteChainSkipped(after i: Int) {
        if let failureCancels {
            let later = items.dropFirst(i + 1).filter { failureCancels(items[i].package, $0.package) }
            if !later.isEmpty {
                blockedRestoreSteps = (failed: items[i].package.name, steps: later.map(\.package.name))
                note("Skipped the rollback steps: a package could not be put back first")
                return
            }
        }
        guard let key = chainKey?(items[i].package),
              items.dropFirst(i + 1).contains(where: { chainKey?($0.package) == key }) else { return }
        if action == .autoremove, let kept = items[i].package.autoremoveKeptNames {
            note("Nothing was removed because keeping \(kept.joined(separator: ", ")) failed")
            return
        }
        note("Skipped the next steps for this package")
    }

    /// 0.8.5: Remove Unused's keep step failed (or couldn't
    /// run): the formulae it was keeping ("python@3.14, libyaml"), else nil.
    var keepStepFailed: String? {
        guard isFinished, let keep = items.first(where: { $0.package.autoremoveKeptNames != nil }),
              failedItems.contains(where: { $0.id == keep.id }) else { return nil }
        return keep.package.autoremoveKeptNames?.joined(separator: ", ")
    }

    private func flush() {
        let rest = log.finish()
        commandLines += rest
        logFile?.append(rest)
    }

    /// The helper named in a refusal (a session that started before brew.env
    /// got it), or nil.
    nonisolated static func foreignHelper(in message: String) -> ForeignAskpass? {
        // 0.8.5: the sentence no longer names the helper (plain words; the
        // log's note does), so it is recognised whole.
        let plain = ForeignAskpass(helper: "", source: "", unstoppable: false)
        return message == plain.message ? plain : nil
    }

    /// 0.8.10: brew exited non-zero, but the app is a whole bundle of the
    /// cask's version. The step counts as replaced. The failure kind goes,
    /// so the sheet does not show brew's error title or the retry advice.
    /// 0.9.0: Stop Now can arrive after brew has already laid the app down.
    /// That item is `.cancelled`, not `.failed`, and counts the same way.
    /// The chip is the warning, and the title is not "Replace stopped".
    func markReplacedDespiteError(_ id: UUID) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        switch items[i].state {
        case .failed, .cancelled: break
        default: return
        }
        items[i].state = .done
        replacedDespiteError.insert(id)
        failureKindByItem[id] = nil
        appManagementBlocked.removeAll { $0 == id }
        missingAppBackups[id] = nil
        failureKinds = items.compactMap { failureKindByItem[$0.id] }
    }

    /// 0.8.10: a line from the store after the run (Replace with
    /// Homebrew's Version: whether the app was put back). Also one of
    /// `sessionNotes`, so the sheet can show it in full: the log draws
    /// each line on one row and cuts it off. The sentence is literal:
    /// a backtick in an app name or a path is not a command.
    func addNote(_ s: String) {
        note(s)
        sessionNotes.append(SessionNote(id: nextNoteID, literal: s))
        nextNoteID += 1
    }

    /// The note about one item's restart state (still old, couldn't check,
    /// didn't quit, restarted). The latest replaces that item's earlier one,
    /// so the sheet never shows "still running the old version" above
    /// "restarted." Notes for other items stay. The log keeps every line.
    func setRestartNote(_ s: String, for id: UUID) {
        if let old = restartNoteIDs[id] { sessionNotes.removeAll { $0.id == old } }
        note(s)
        let noteID = nextNoteID
        nextNoteID += 1
        sessionNotes.append(SessionNote(id: noteID, literal: s))
        restartNoteIDs[id] = noteID
    }

    /// Same as `addNote(_:)`, and `command` is what Copy pastes. Copy does
    /// not scan `s`, so a backtick in the sentence cannot retarget it.
    func addNote(_ s: String, command: String) {
        note(s)
        sessionNotes.append(SessionNote(id: nextNoteID, text: s, command: command))
        nextNoteID += 1
    }

    private func note(_ s: String) {
        log.feed("tankard: \(s)\n")
        logFile?.append(["tankard: \(s)"])
    }

    /// After the upgrade check: a failed cask whose log backed up or
    /// removed an App and never reverted. The sheet shows the warning in
    /// full; Retry is not offered for that step.
    private func recordMissingAppWarnings() {
        guard action == .upgrade else { return }
        // A stopped one too: brew may have ended with an error after the app was moved.
        let stopped = items.filter { $0.state == .cancelled && stoppedWhileRunning.contains($0.id) }
        for item in failedItems + stopped where item.package.kind == .cask {
            let lines = caskUpgradeOutput[item.id] ?? failedStepOutput[item.id] ?? []
            guard let backup = CaskUpgradeAppBackupParser.leftover(in: lines, caskName: item.package.name) else { continue }
            missingAppBackups[item.id] = backup
            addNote(backup.warning(for: item.package.name))
        }
    }
}

// MARK: 0.9.7 (option A): one password dialog for a group of casks
//
// The casks that need the administrator password run as ONE `brew upgrade
// --cask a b c` (one brew process: sudo's per-process record covers them
// all, one dialog; scratch S0-a). Only from a confirmed plan page that names
// every member, and only with Settings' "Ask for my password once" on.
// Every member keeps its own row. Outcomes come from reading the installed
// versions again after the group's brew has exited, not from its output
// (stdout is block-buffered on a pipe); `Error: <cask>:` lines only give
// reasons. Stop Now during the group follows the safe-point rules: the
// password dialog can be cancelled before the password is given, after it
// the group runs to its end. After the group: `sudo -k` (never -K). Members
// whose outcome can't be told (brew aborted the whole group, the read
// failed) run again one by one, as without grouping.

/// What the store hands a session: the members and the group's command.
public struct PasswordGroupPlan: Sendable, Equatable {
    public var packageIDs: Set<Package.ID>
    public var command: QueuedCommand
    public init(packageIDs: Set<Package.ID>, command: QueuedCommand) {
        self.packageIDs = packageIDs
        self.command = command
    }
}

/// The session's group: one queue job for its member items.
public struct PasswordGroup: Sendable, Equatable {
    public var id: UUID
    public var memberIDs: [UUID]
    public var command: QueuedCommand
    public var state: UpgradeSession.ItemState = .waiting
    /// Members run again one by one (the fallback).
    public var fallback: [UUID] = []
    /// Review round 2: the group's brew was spawned (it printed, or a stop
    /// reported its process). Attribution applies only then.
    public var brewRan = false
    /// `sudo -k` still to run once the fallback steps have ended.
    public var resetPending = false
    public var resetDone = false
    /// Gate S3/B5: Stop Now cancelled the group's password dialog.
    public var stopCancelledPassword = false
    /// Members brew reached ("==> Upgrading <token>", or the first at the
    /// start): only these may have been changed.
    public var reached: Set<UUID> = []
}

extension UpgradeSession {
    /// The group's queue job while it hasn't ended.
    var groupJobIDs: [UUID] { group.map { $0.state.isTerminal ? [] : [$0.id] } ?? [] }

    /// The steps whose brew is running now. For a password group that is
    /// every member: one brew upgrades them all, those already done and
    /// those it hasn't come to yet.
    var itemsBrewHolds: [Item] {
        let held = group.map { $0.state == .running && $0.brewRan ? Set($0.memberIDs) : [] } ?? []
        return items.filter { held.contains($0.id) || ($0.state == .running && spawnedItems.contains($0.id)) }
    }

    /// "==> Upgrading <token>": a member's start (not "N outdated packages:").
    /// A token may start with a digit ("1password"). The plan line is more
    /// than one word ("3 outdated packages:"), so word count excludes it.
    nonisolated static func groupMarker(_ line: String) -> String? {
        guard line.hasPrefix("==> Upgrading ") else { return nil }
        let words = line.dropFirst("==> Upgrading ".count).split(separator: " ")
        guard words.count == 1, let w = words.first else { return nil }
        return String(w)
    }

    /// The `Error: <name>: …` lines that name `p`.
    nonisolated static func errorLines(_ lines: [String], naming p: Package) -> [String] {
        lines.filter { raw in
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("Error: ") else { return false }
            let rest = line.dropFirst("Error: ".count)
            guard let colon = rest.range(of: ": ") else { return false }
            // A core cask's full name is its token, a tap's "user/tap/token".
            let name = String(rest[..<colon.lowerBound])
            return UpgradeEvidence.names(name, p) || UpgradeEvidence.names((name as NSString).lastPathComponent, p)
        }
    }

    /// 0.9.7 (gate): each member's outcome for the group's History entry
    /// (its queue id), once the run is finished; nil without a group whose
    /// brew ran.
    public var groupHistoryMembers: (UUID, [HistoryEntry.Member])? {
        guard isFinished, let g = group, g.brewRan else { return nil }
        let members = g.memberIDs.compactMap { id in items.first { $0.id == id } }.map { item -> HistoryEntry.Member in
            let outcome: HistoryEntry.Outcome
            switch item.state {
            case .done: outcome = .succeeded
            case .failed: outcome = .failed
            case .cancelled: outcome = stoppedWhileRunning.contains(item.id) ? .cancelled : .notStarted
            case .skipped, .waiting: outcome = .notStarted
            case .running: outcome = .unknown
            }
            return HistoryEntry.Member(name: item.package.name, outcome: outcome)
        }
        return (g.id, members)
    }

    /// Gate S3/B5: every `Error:` line naming `p` is a sudo that got no
    /// password: brew prints sudo's own words right after it ("…exited with
    /// 1. Here's the output:", "sudo: no password was provided", "sudo: a
    /// password is required"; gate s3.txt). An installer that failed has
    /// its own output there instead. No error naming `p`: true.
    nonisolated static func onlyRefusedSudo(_ lines: [String], naming p: Package) -> Bool {
        for (i, line) in lines.enumerated() where !errorLines([line], naming: p).isEmpty {
            let after = lines[(i + 1)..<min(lines.count, i + 4)].map { $0.lowercased() }
            guard after.contains(where: { $0.contains("sudo: no password was provided") || $0.contains("sudo: a password is required") })
            else { return false }
        }
        return true
    }

    /// The read says `p` is now newer than it was.
    nonisolated static func advanced(_ p: Package, _ found: [String: InstalledNow]?) -> Bool? {
        guard let found else { return nil }
        guard let now = found[p.id]?.version, !now.isEmpty else { return false }
        let before = p.installedVersion
        return now != before && (before.isEmpty || PkgVersion(parsing: now) > PkgVersion(parsing: before))
    }

    fileprivate func applyGroup(_ event: CommandEvent, cancels: Int?) {
        guard var g = group else { return }
        let members = g.memberIDs.compactMap { id in items.firstIndex { $0.id == id } }
        switch event {
        case .started:
            g.state = .running
            group = g
            for i in members { itemStartedAt[items[i].id] = now() }
            if let first = members.first {
                items[first].state = .running
                g.reached.insert(items[first].id)
                group = g
            }
            lastActivityAt = now()
            groupCancelsAtStart = cancels
            commandLines = []
            if g.command.environment[Askpass.askpassKey] != nil { watchPassword() }
            let header = "$ \(g.command.display)"
            log.feed(header + "\n")
            logFile?.append(["", "=== \(ISO8601DateFormatter().string(from: Date())) \(header)"])
            note("One password dialog for \(members.count) apps (\(members.map { items[$0].package.name }.joined(separator: ", "))). Once started, this group runs to its end; Tankard then checks each app.")
        case .output(let data):
            let lines = log.feed(data)
            commandLines += lines
            logFile?.append(lines)
            lastActivityAt = now()
            for line in lines {
                guard let token = Self.groupMarker(line),
                      let j = members.first(where: { UpgradeEvidence.names(token, items[$0].package) }),
                      items[j].state != .running else { continue }
                // Provisional: the read after the group decides.
                for k in members where items[k].state == .running { items[k].state = .done }
                items[j].state = .running
                itemStartedAt[items[j].id] = now()
                if var g = group {
                    g.reached.insert(items[j].id)
                    group = g
                }
            }
        case .stopProgress(let progress):
            // Round 2b: the group's brew ran only once it was spawned.
            if case .spawned = progress, !g.brewRan {
                g.brewRan = true
                group = g
            }
            // Gate S3/B5: Stop Now closed the group's dialog: the rest of
            // the group gets no password (the helper's mark refuses it).
            if case .interrupted(.passwordDialog) = progress {
                g.stopCancelledPassword = true
                group = g
                stoppedAtPasswordDialog.insert(g.id)
            }
            if let i = members.first(where: { items[$0].state == .running }) ?? members.first {
                applyStopProgress(progress, item: i, inGroup: true)
            }
        case .lockWait(let holder):
            // 0.9.12 (g44 #1): the group waits for brew's lock as a single
            // step does (its words, its output started over on the retry).
            flush()
            if let holder {
                lockWait = holder
                note(holder.isEmpty ? "Another Homebrew command holds brew's lock. Waiting for it to finish, then running this again."
                     : "Another Homebrew command holds brew's lock (pid \(holder)). Waiting for it to finish, then running this again.")
            } else {
                commandLines = []
                lockWait = nil
                note("brew's lock is free: running it again.")
                log.feed("$ \(g.command.display)\n")
            }
        case .finished, .cancelled, .failed, .skipped:
            flush()
            stopWatchingPassword()
            stopWatchingDownloads()
            lockWait = nil
            // Review round 2: attribution only for a group whose brew ran.
            // `.finished` means it ran; a cancel or a refusal ran it only if
            // it printed or a stop saw its process. Never spawned: no read
            // (a version changed by something else must not count as this
            // run's), no sudo -k; its members are "not run".
            // An exit code exists only for a process that ran (the runner's
            // contract; runners without the stop context, the demo's, send
            // no `.spawned`).
            if case .finished = event, !g.brewRan { g.brewRan = true }
            g.state = event == .cancelled ? .cancelled : .done
            group = g
            guard g.brewRan else {
                // 0.9.12 (g44 #1): refused before brew ran (its precondition):
                // the outcome and the Terminal command, as for a single step.
                var explained = false
                if case .failed(let message) = event {
                    explained = noteGroupRefusal(message, command: g.command.display,
                                                 members: members.filter { !items[$0].state.isTerminal })
                }
                for i in members where !items[i].state.isTerminal {
                    switch event {
                    case .failed(let message):
                        items[i].state = .failed(-1)
                        if !explained { note("Couldn't run brew for \(items[i].package.name): \(message)") }
                    case .skipped(let reason):
                        items[i].state = .skipped
                        note(reason)
                    default:
                        items[i].state = .cancelled
                    }
                }
                onItemsChanged?(self)
                finishIfDone()
                return
            }
            checkingGroup = true
            let wasRunning = members.filter { items[$0].state == .running }.map { items[$0].id }
            let lines = commandLines
            let packages = members.map { items[$0].package }
            let check = upgradeCheck
            Task { @MainActor [weak self] in
                // After brew (and everything it started) has exited: the
                // queue's event comes only then.
                let found = await check?(packages)
                self?.finishGroup(event, found: found, lines: lines, cancels: cancels, wasRunning: Set(wasRunning))
            }
        }
    }

    /// 0.9.12 (g44 #1): a group refused before brew started (its
    /// precondition): the single step's `.failed` outcomes, with the group's
    /// command for Terminal. true: the note says why (no per-member
    /// "Couldn't run brew" lines).
    fileprivate func noteGroupRefusal(_ message: String, command: String, members: [Int]) -> Bool {
        if let f = foreignAskpass ?? Self.foreignHelper(in: message), message == f.message {
            sudoCommand = command
            sudoOutcome = .foreignHelper(f.helper)
            return false
        }
        if message == AdminPassword.selfReplacedMessage {
            sudoCommand = command
            sudoOutcome = .tankardReplaced
            heldForRelaunch = true
            for i in members { needsRelaunch(i) }
            note("Not started: Tankard was replaced on disk during this run, so its password dialog can't be used until Tankard is relaunched.")
            return true
        }
        if message == AdminPassword.selfCheckUnreadableMessage {
            sudoCommand = command
            sudoOutcome = .selfCheckUnreadable
            note("Not started: Tankard couldn't read its own app on disk right before this step, so it didn't ask for the password. Try the upgrade again.")
            return true
        }
        return false
    }

    /// 0.9.12 (g44 #1): every check in order; the first refusal wins. nil: none.
    nonisolated static func allOf(_ checks: [CommandQueue.Precondition]) -> CommandQueue.Precondition? {
        guard !checks.isEmpty else { return nil }
        return {
            for check in checks {
                if let refusal = check() { return refusal }
            }
            return nil
        }
    }

    fileprivate func finishGroup(_ event: CommandEvent, found: [String: InstalledNow]?, lines: [String], cancels: Int?,
                                 wasRunning: Set<UUID>) {
        guard var g = group else { return }
        let members = g.memberIDs.compactMap { id in items.firstIndex { $0.id == id } }
        let code: Int32? = { if case .finished(let c) = event { return c }; return nil }()
        let stopped = event == .cancelled
        let cancelRose = (groupCancelsAtStart.flatMap { b in cancels.map { $0 > b } }) ?? false
        // 0.9.11 (hardening): a refusal only from the helper's mark, never
        // from the group's output.
        let sudo = SudoOutcome.classify(lines, helperRefused: cancelRose && cancelReason(since: groupCancelsAtStart) == .helperRefused)
        // Re-gate H2: the stop's own reason first, whatever the runner saw
        // before brew ended.
        if stopped, g.brewRan, !g.stopCancelledPassword, stopClosedTheDialog(g.id, since: groupCancelsAtStart) {
            g.stopCancelledPassword = true
        }
        var unknown: [Int] = []
        var failedMembers: [Int] = []
        // A `.failed` event's members (not advanced): brew couldn't run them.
        var refusedMembers: [Int] = []
        // 0.9.11: the members that failed for want of the password only.
        var passwordFailed: [Int] = []
        for i in members {
            let p = items[i].package
            let named = Self.errorLines(lines, naming: p)
            let advanced = Self.advanced(p, found)
            if advanced == true {
                items[i].state = .done
                if !named.isEmpty {
                    upgradedAnyway.insert(items[i].id)
                    note("\(p.name) is now upgraded: brew reported an error for it after the upgrade (the log above says which).")
                }
                // As for a step of its own: upgraded, but without what needed sudo.
                if code == 0, cancelRose {
                    let services = Self.launchctlServices(CaskUpgradeAppBackupParser.section(lines, caskName: p.name))
                    if !services.isEmpty {
                        sudoSkipped[items[i].id] = services
                        sudoSkippedWhy[items[i].id] = cancelReason(since: groupCancelsAtStart)
                        note("\(p.name): no password was given, so brew couldn't remove the background service \(services.joined(separator: ", ")); it may still be installed.")
                    }
                }
                continue
            }
            if case .skipped(let reason) = event {
                items[i].state = .skipped
                note(reason)
                continue
            }
            if case .failed = event {
                // Noted after the loop (a refusal reports as one).
                items[i].state = .failed(-1)
                failedMembers.append(i)
                refusedMembers.append(i)
                continue
            }
            // Gate S3/B5: Stop Now closed the group's dialog. A member that
            // didn't advance and whose only errors are the refused sudo was
            // stopped, not failed: the one brew reached it (re-read like any
            // stopped step) or never got to it ("not run"). A member with an
            // error of its own (an installer failure) stays failed.
            if stopped, g.stopCancelledPassword, Self.onlyRefusedSudo(lines, naming: p) {
                items[i].state = .cancelled
                if g.reached.contains(items[i].id) {
                    stoppedWhileRunning.insert(items[i].id)
                    if p.kind == .cask { caskUpgradeOutput[items[i].id] = lines }
                }
                continue
            }
            if !named.isEmpty {
                items[i].state = .failed(max(1, code ?? 1))
                if let kind = BrewFailure.classify(named) ?? BrewFailure.classify(lines) { failureKindByItem[items[i].id] = kind }
                failedStepOutput[items[i].id] = named
                if items[i].package.kind == .cask { caskUpgradeOutput[items[i].id] = lines }
                failedMembers.append(i)
                continue
            }
            if stopped {
                items[i].state = .cancelled
                if wasRunning.contains(items[i].id) {
                    stoppedWhileRunning.insert(items[i].id)
                    if p.kind == .cask { caskUpgradeOutput[items[i].id] = lines }
                }
                continue
            }
            // 0.9.11: or the helper refused (no dialog): running the members
            // one at a time would be refused the same way.
            if sudo == .cancelled || sudo == .wrongPassword || sudo == .helperRefused || sudo == .tankardReplaced || cancelRose {
                items[i].state = .failed(max(1, code ?? 1))
                if items[i].package.kind == .cask { caskUpgradeOutput[items[i].id] = lines }
                failedMembers.append(i)
                passwordFailed.append(i)
                continue
            }
            if code == 0 {
                // brew succeeded and changed nothing for it (up to date).
                items[i].state = .done
                continue
            }
            unknown.append(i)
        }
        // 0.9.12 (lock-wait precondition): brew ran once, found its lock
        // held, and the retry was refused by the group's precondition
        // checked again after the wait: reported as a refusal before brew
        // ran (the outcome, the group's command for Terminal, the relaunch
        // list), not as a failure of brew's.
        var checkRefused = false
        if case .failed(let message) = event, !refusedMembers.isEmpty {
            let before = (sudoCommand, sudoOutcome)
            let explained = noteGroupRefusal(message, command: g.command.display, members: refusedMembers)
            checkRefused = before.0 != sudoCommand || before.1 != sudoOutcome
            if !explained {
                for i in refusedMembers { note("Couldn't run brew for \(items[i].package.name): \(message)") }
            }
        }
        // Re-gate H2: after Stop Now closed the dialog, the refused sudos are
        // the stop, not the user's cancel: no Terminal command, no cancel text.
        if !checkRefused, !failedMembers.isEmpty, !g.stopCancelledPassword,
           SudoDetector.needsSudo(lines) || sudo != nil || cancelRose {
            sudoCommand = BrewCommands.display(AdminPassword.groupArguments(failedMembers.map { items[$0].package }))
            sudoOutcome = refinedRefusal(sudo ?? (cancelRose ? .cancelled : .noPrompt))
            switch sudoOutcome {
            case .cancelled:
                cancelledByScreenLock = lockCancelReason(since: groupCancelsAtStart)
                note(cancelledByScreenLock ? "The password request was cancelled because the screen locked; sudo didn't run." : "The password dialog was cancelled; sudo didn't run.")
            case .helperRefused: note("Tankard's password dialog refused the request (no dialog was shown); sudo didn't run.")
            case .tankardReplaced:
                note("Tankard was replaced on disk during this run, so its password dialog refused the request; sudo didn't run. Relaunch Tankard, then retry.")
                for i in passwordFailed { needsRelaunch(i) }
            default: break
            }
        }
        failureKinds = items.compactMap { failureKindByItem[$0.id] }
        // Review round 2: `sudo -k` after the LAST step of the group that
        // may use sudo: now, or once its fallback steps have ended.
        g.resetPending = sudoReset != nil
        if !unknown.isEmpty, stopRequested {
            // Stop After Current (or Stop Now, just after brew ended): nothing
            // more starts. Read again like any stopped step.
            note("Couldn't tell what happened to \(unknown.map { items[$0].package.name }.joined(separator: ", ")); not run again after the stop.")
            for i in unknown {
                items[i].state = .cancelled
                stoppedWhileRunning.insert(items[i].id)
                if items[i].package.kind == .cask { caskUpgradeOutput[items[i].id] = lines }
            }
        } else if !unknown.isEmpty, let send = sendEvent {
            note("Couldn't tell what happened to \(unknown.map { items[$0].package.name }.joined(separator: ", ")); running them one at a time.")
            for i in unknown {
                items[i].state = .waiting
                g.fallback.append(items[i].id)
                let id = items[i].id
                // 0.9.12 (g44 #1): as a single step: its precondition, its lock wait.
                queue.enqueue(items[i].command, id: id, precondition: stepPrecondition?(items[i].package),
                              lockWait: stepLockWait) { event in send(id, event) }
            }
        }
        group = g
        checkingGroup = false
        onItemsChanged?(self)
        finishIfDone()
    }

    /// `sudo -k` once nothing of the group (its brew, its fallback steps)
    /// can use sudo any more. true: it started (the run waits for it).
    fileprivate func startGroupReset() -> Bool {
        guard var g = group, g.resetPending, !g.resetDone, let reset = sudoReset else { return false }
        let fallbackEnded = g.fallback.allSatisfy { id in items.first { $0.id == id }?.state.isTerminal ?? true }
        guard fallbackEnded else { return false }
        g.resetPending = false
        g.resetDone = true
        group = g
        checkingGroup = true
        Task { @MainActor [weak self] in
            let ok = await reset()
            guard let self else { return }
            self.note(ok ? "sudo -k: the password's sudo access ended with the group."
                      : "sudo -k failed; the password's sudo access ends with brew's exit or after 5 minutes.")
            self.checkingGroup = false
            self.finishIfDone()
        }
        return true
    }
}

// MARK: 0.9.7: Stop Now at safe points, and what a stop left

extension UpgradeSession {
    /// The runner's report on a running step's stop (StopSafety.swift).
    fileprivate func applyStopProgress(_ progress: StopProgress, item i: Int, inGroup: Bool = false) {
        let name = items[i].package.name
        switch progress {
        case .holding(let reason):
            finishingBeforeStop = true
            if finishingSince == nil { finishingSince = now() }
            let why: String
            switch reason {
            case .rootWorker: why = "the macOS installer (or another step brew runs as root) is running"
            case .installing: why = "brew is changing it on disk"
            case .unknownPhase: why = "brew may already be changing it"
            }
            // Gate (Stop wording): a group's one brew goes on by itself.
            note(inGroup
                 ? "Stop Now: \(why), so Tankard lets \(name) finish. The password group is one brew command, so it may go on to the group's other apps; Tankard closes any password dialog it shows. Nothing was sent to brew."
                 : "Stop Now: \(why), so Tankard lets \(name) finish and starts nothing after it. Nothing was sent to brew.")
        case .interrupted(let point):
            finishingBeforeStop = false
            stopActed.insert(items[i].id)
            switch point {
            case .passwordDialog:
                if !inGroup { stoppedAtPasswordDialog.insert(items[i].id) }
                note(inGroup
                     ? "Stop Now: Tankard cancelled the password dialog, so sudo fails and brew handles it as an ordinary error, with its own rollback; the group's other apps get no password. No signal was sent; Tankard checks each app afterwards."
                     : "Stop Now: Tankard cancelled the password dialog, so sudo fails and brew handles it as an ordinary error, with its own rollback. No signal was sent; Tankard checks the result afterwards.")
            case .sourceBuild:
                note("Stop Now: \(name) was building from source, so Tankard interrupted the build (SIGINT); brew removes the unfinished build.")
            }
        case .waitingForGroup(let names):
            finishingBeforeStop = true
            if finishingSince == nil { finishingSince = now() }
            note(names.isEmpty ? "Waiting for what brew started to finish before stopping."
                 : "Waiting for what brew started to finish before stopping: \(names.joined(separator: ", ")).")
        case .stillRunning:
            stillRunningAfterStop = true
            stopOutcomes[items[i].id] = .stillRunning
            note("\(name) is still running after 10 minutes. Tankard won't interrupt it, and keeps watching.")
        case .brewProcess:
            break
        case .spawned:
            spawnedItems.insert(items[i].id)
        case .ended(let code, let signalled):
            stopEnded[items[i].id] = (code, signalled)
            finishingBeforeStop = false
            if stopOutcomes[items[i].id] == .stillRunning { stopOutcomes[items[i].id] = nil }
            note(signalled ? "brew exited with status \(code) after Stop Now."
                 : "brew finished on its own (status \(code)); Tankard sent it no signal.")
        }
    }

    /// Re-reads every stopped step once all steps have ended, when a step
    /// was running at the stop. true: the read started.
    fileprivate func startStopCheck() -> Bool {
        guard stopRequested, !stopChecked, !checkingStopped, action == .upgrade || action == .install,
              let check = upgradeCheck else { return false }
        // Review round 2 (batching): only steps whose brew ran are read; a
        // step that never started is "not run", whatever its version does.
        let stopped = items.filter { $0.state == .cancelled && stoppedWhileRunning.contains($0.id) }
        guard !stopped.isEmpty else { return false }
        checkingStopped = true
        let packages = stopped.map(\.package)
        let ids = stopped.filter { stoppedWhileRunning.contains($0.id) }.flatMap { Self.receiptIDs($0.package) }
        let receipts = receiptCheck
        Task { @MainActor [weak self] in
            let found = await check(packages)
            let states = ids.isEmpty ? [:] : (await receipts?(ids) ?? [:])
            self?.finishStopCheck(found, receipts: states)
        }
        return true
    }

    /// A cask's plain receipt ids (`uninstall pkgutil:`), none for a formula.
    nonisolated static func receiptIDs(_ p: Package) -> [String] {
        p.kind == .cask ? (p.caskOwnership?.plainReceiptIDs ?? []) : []
    }

    /// What a stopped step's package is now, from the read.
    nonisolated static func stopEvidence(_ p: Package, started: Bool, receipts: [String: ReceiptState]) -> ReceiptEvidence {
        guard started else { return .notStarted }
        guard p.kind == .cask else { return .notApplicable }
        let ids = receiptIDs(p)
        if ids.isEmpty { return .noIDs }
        var mine: [String: ReceiptState] = [:]
        for id in ids { mine[id] = receipts[id] ?? .unreadable }
        return .receipts(mine)
    }

    fileprivate func finishStopCheck(_ found: [String: InstalledNow]?, receipts: [String: ReceiptState]) {
        stopChecked = true
        checkingStopped = false
        for i in items.indices where items[i].state == .cancelled && stoppedWhileRunning.contains(items[i].id) {
            let id = items[i].id
            let p = items[i].package
            let started = stoppedWhileRunning.contains(id)
            let now: String? = found.map { $0[p.id]?.version ?? "" }
            var outcome = StopTruth.classify(before: p.installedVersion, now: now,
                                             evidence: Self.stopEvidence(p, started: started, receipts: receipts),
                                             runStart: itemStartedAt[id] ?? .distantPast, stillRunning: false)
            // As in `finishUpgradeCheck`: installed isn't enough.
            if case .finished(let v) = outcome, let now = found?[p.id], !v.isEmpty,
               p.kind == .formula, !now.kegOnly, p.linked != false, now.linkedVersion != v {
                outcome = .notLinked(version: v)
            }
            stopOutcomes[id] = outcome
            switch outcome {
            case .notLinked(let v):
                items[i].state = .failed(1)
                note("\(p.name) \(v) is installed, but brew didn't link it.")
            case .finished(let v):
                items[i].state = .done
                note("\(p.name) is now \(v): brew finished it before the stop took effect.")
            case .unchanged(let v):
                if started { note(v.isEmpty ? "Checked: \(p.name) isn't installed; nothing changed." : "Checked: \(p.name) is still \(v); nothing changed.") }
            case .partlyInstalled(let v, let receipt):
                note(receipt == .missing
                     ? "\(p.name) is partly installed: Homebrew lists \(v.isEmpty ? "nothing" : v), but the macOS installer's record is missing. Run it again to finish it."
                     : "\(p.name) is partly installed: Homebrew lists \(v.isEmpty ? "nothing" : v), but the macOS installer wrote a newer record during this run. Run it again to finish it.")
            case .unknown(let v):
                if started { note("\(p.name): Homebrew lists \(v.isEmpty ? "nothing" : v). Tankard can't confirm what the installer did; run it again if the app misbehaves.") }
            case .stillRunning:
                break
            }
        }
        if found == nil { note("Couldn't read the installed versions again after the stop.") }
        finishIfDone()
    }

    /// A stop left a package partly installed, or unknown, or running.
    public var stopLeftProblems: Bool {
        stopOutcomes.values.contains { o in
            switch o {
            case .partlyInstalled, .stillRunning, .notLinked: return true
            case .unknown: return true
            case .finished, .unchanged: return false
            }
        }
    }

    /// "Finishing xz before stopping…", with the time once it takes a while.
    func stoppingLine(_ name: String, at date: Date) -> String {
        guard finishingBeforeStop || stillRunningAfterStop else { return String(localized: "Stopping \(name)…") }
        if stillRunningAfterStop { return Self.stillRunningText(name) }
        let elapsed = finishingSince.map { date.timeIntervalSince($0) } ?? 0
        if elapsed >= 30 { return String(localized: "Finishing \(name) before stopping (\(Self.clock(elapsed)))") }
        return String(localized: "Finishing \(name) before stopping…")
    }

    nonisolated static func stillRunningText(_ name: String) -> String {
        String(localized: "\(name) is still running after 10 minutes. Tankard did not interrupt it and reports what it left when it ends.")
    }

    /// "1:20", "12:05".
    nonisolated static func clock(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds))
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}

/// 0.8.6 (UI details M4): the plan's compile sentence, whole per count (the
/// translations used to get the English "has"/"have" in a placeholder).
public enum PlanText {
    public static func compiles(_ n: Int) -> String {
        String(localized: "\(n) packages have no bottle for this Mac and will compile from source, which can take a long time.", bundle: L10n.bundle)
    }
}
