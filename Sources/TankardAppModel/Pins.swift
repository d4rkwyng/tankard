import Foundation
import TankardCore

// v0.4 (part A): pin and unpin, dependency links, and the one-command
// runner that pin, unpin and the service actions share. Everything that
// changes Homebrew still goes through the strict FIFO queue.

/// `brew pin` / `brew unpin`, as literal argv.
public enum PinCommands {
    /// `brew pin --formula homebrew/core/xz` (or `unpin`, or `--cask`).
    /// brew 7.0.14 accepts both kinds (`brew pin --help`, on the arm64 Mac
    /// and the Intel VM).
    public static func arguments(pin: Bool, for p: Package) -> [String] {
        [pin ? "pin" : "unpin", p.kind == .cask ? "--cask" : "--formula", p.qualifiedName]
    }

    public static func display(pin: Bool, for p: Package) -> String {
        BrewCommands.display(arguments(pin: pin, for: p))
    }

    /// 0.8.6 (VM test L2): Pin and Unpin are offered only for a package
    /// brew can read: for one it can't (an untrusted tap), `brew pin`
    /// fails with "Refusing to load formula…".
    public static func offered(for p: Package) -> Bool { !p.isUnreadable }
}

/// One-shot upgrade of a pinned formula or cask: unpin, run the normal
/// upgrade, then pin again. Upgrade All, Upgrade Selected and automatic
/// updates still leave pinned packages out (`Package.isHeld`).
public enum PinnedUpgradeAnyway {
    /// A pinned package with an upgrade this Mac can install, that brew
    /// can pin. A Linux-only update is not offered: unpinning would not
    /// make it installable.
    public static func offered(for p: Package) -> Bool {
        p.pinned && p.upgradeAvailable && !p.upgradeUnsupportedHere
            && (p.kind == .formula || p.kind == .cask) && PinCommands.offered(for: p)
    }

    /// Whether the row menu and the detail pane show **Upgrade Anyway…**.
    /// Hidden when this account cannot change Homebrew, or when a standard
    /// user cannot run the `sudo` a cask upgrade needs.
    @MainActor
    public static func visible(for p: Package, store: AppStore) -> Bool {
        guard offered(for: p), !store.homebrewMutationsBlocked else { return false }
        if store.sudoOperationsBlocked && AdminPassword.required(p) { return false }
        return true
    }

    public static var actionTitle: String { String(localized: "Upgrade Anyway…") }

    public static func confirmationTitle(for p: Package) -> String {
        String(localized: "Upgrade \(p.name) anyway?")
    }

    public static func confirmationBody(for p: Package) -> String {
        String(localized: "Tankard will unpin \(p.name), upgrade it, and pin it again at the new version. Upgrade All, Upgrade Selected, and automatic updates will keep leaving it out.")
    }

    public static func commands(for p: Package, upgrade: String) -> [String] {
        [PinCommands.display(pin: false, for: p), upgrade, PinCommands.display(pin: true, for: p)]
    }
}

/// What a queued one-off command (pin, unpin, a service action) did.
public struct QuickResult: Equatable, Sendable {
    public var exitCode: Int32
    public var lines: [String]
    /// brew's arguments, so a refused stop (exit 0) can be told from success.
    public var arguments: [String]
    /// Tankard stopped the command because it ran past `quickActionTimeout`.
    public var timedOut: Bool
    /// The user clicked Stop while the command was queued or running.
    public var stopped: Bool
    /// A non-zero exit, a timeout, or `brew services stop` / `restart`
    /// that printed `Warning: Unable to stop ...` and still exited 0.
    /// A user Stop is not a failure.
    public var failed: Bool {
        if stopped { return false }
        if timedOut { return true }
        return exitCode != 0 || BrewRefusal.refusedServiceStop(arguments: arguments, exitCode: exitCode, lines: lines)
    }

    public init(exitCode: Int32, lines: [String], arguments: [String] = [], timedOut: Bool = false, stopped: Bool = false) {
        self.exitCode = exitCode
        self.lines = lines
        self.arguments = arguments
        self.timedOut = timedOut
        self.stopped = stopped
    }
}

/// The running quick action's time limit, from the queue's thread.
final class QuickActionFlags: @unchecked Sendable {
    private let lock = NSLock()
    private var finished = false
    private var _timedOut = false
    private var timer: Task<Void, Never>?

    /// Starts the limit when brew starts, not while the command waits in
    /// the queue. Uses the suspending clock so a sleeping Mac does not
    /// consume the limit.
    func startTimer(_ seconds: TimeInterval, onTimeout: @escaping @Sendable () -> Void) {
        guard seconds > 0 else { return }
        let t = Task {
            try? await Task.sleep(for: .seconds(seconds), tolerance: nil, clock: .suspending)
            guard !Task.isCancelled, self.markTimedOut() else { return }
            onTimeout()
        }
        lock.withLock { timer = t }
    }

    private func markTimedOut() -> Bool {
        lock.withLock {
            guard !finished else { return false }
            _timedOut = true
            return true
        }
    }

    func finish() {
        let t: Task<Void, Never>? = lock.withLock {
            finished = true
            return timer
        }
        t?.cancel()
    }

    var timedOut: Bool { lock.withLock { _timedOut } }
}

public extension Package {
    /// 0.4: held back from upgrades. A pinned package: `brew upgrade` skips
    /// it, so Tankard does too. The one rule every "upgrade everything"
    /// path uses (Upgrade all, the menu-bar count, upgrade notifications,
    /// Upgrade vulnerable packages through `InsightsStore.isHeld`).
    var isHeld: Bool { pinned }

    /// 0.4: an upgrade that Upgrade all, the menu-bar count and
    /// notifications include: one is waiting and it isn't held. With
    /// "Include self-updating apps" on, the casks `brew outdated --greedy`
    /// adds have `upgradeAvailable` set, so they count too, unless pinned.
    /// 0.8: a self-updating cask left to its own updater is out too.
    /// 0.9.8: an upgrade whose new version needs another OS is not a target:
    /// it would fail ("Linux is required for this software").
    var isUpgradeTarget: Bool { upgradeAvailable && !isHeld && versionSkipped != true && selfUpdateHeld != true && waitingUntil == nil && !upgradeUnsupportedHere }

    /// 0.6: what a manual Upgrade of this one package takes: a skipped
    /// version still upgrades by hand.
    var isManualUpgradeTarget: Bool { upgradeAvailable && !isHeld && !upgradeUnsupportedHere }
}

public extension AppStore {
    /// A new run or a pin/service command would conflict with current activity.
    var isBusy: Bool { newRunBlocked || quickAction != nil }

    /// The controls that call startSession wait for an active run or a
    /// pending App Management check. They also wait after self-replacement.
    var newRunBlocked: Bool {
        isUpgrading || autoUpdate.isRunning || putBackRunning || selfReplaced || appManagementGrantCheck != nil || lastSessionInstallBlocks
    }

    /// 0.9.4 (bug hunt R1 review): the menu-bar row's Upgrade is off while
    /// brew runs, an automatic update among them (as Upgrade All).
    var menuBarRowBusy: Bool { isUpgrading || autoUpdate.isRunning || isRefreshing || appManagementGrantCheck != nil }

    /// 0.8.4: a sheet is up in the main window (each `.sheet` ContentView,
    /// DiscoverView and selfUpdateSheets attach), so it is modal and a menu
    /// item that opens another sheet or starts brew must wait.
    var isSheetPresented: Bool {
        showUpgradeSheet || uninstallCandidate != nil || pinnedUpgradeConfirmation != nil || reinstallConfirmation != nil || uninstallAutoremoveReview != nil || showCleanupSheet || storage.isShowing || managementSheet != nil
            || brewfile.isPresented || showAutoUpdateLog || restorePoints.isShowing || toolSheet != nil
            || insights.postInstallNotes != nil || showSelfUpdate || discover?.confirmInstall != nil
    }

    /// 0.8.4: the gate for the Homebrew and File menu items that start brew
    /// or open a sheet: off while a run is going (its sheet shown or
    /// hidden) or any sheet is up. The toolbar needs no such gate for
    /// sheets: AppKit disables a window's toolbar while a sheet is up.
    /// 0.8.5: and while the progress panel holds the
    /// activity (a hidden, failed run nobody has read among them).
    var menuActionsBlocked: Bool { isBusy || isSheetPresented || progressPanelHoldsActivity }

    /// Upgrades that Upgrade all leaves out because they are pinned.
    var pinnedUpgrades: [Package] { packages.filter { $0.upgradeAvailable && $0.isHeld } }

    /// 0.9.8: updates whose new version needs another OS (the summary and
    /// Upgrade All leave them out; the Upgrades tab lists them).
    var unsupportedUpgradeCount: Int { packages.filter(\.upgradeUnsupportedHere).count }

    /// "1 pinned upgrade not included (sqlite)", or nil.
    var pinnedUpgradeNote: String? {
        let p = pinnedUpgrades
        guard !p.isEmpty else { return nil }
        let names = p.prefix(3).map(\.name).joined(separator: ", ") + (p.count > 3 ? " +\(p.count - 3)" : "")
        return String(localized: "\(p.count) pinned upgrades not included (\(names))", bundle: L10n.bundle)
    }

    /// The installed packages' dependency graph (built per call; cheap).
    var dependencyGraph: DependencyGraph { DependencyGraph(packages) }

    /// `brew pin` or `brew unpin` through the queue, then a re-read.
    func setPinned(_ p: Package, _ pinned: Bool) {
        guard p.pinned != pinned, p.kind == .formula || p.kind == .cask, PinCommands.offered(for: p) else { return }
        let args = PinCommands.arguments(pin: pinned, for: p)
        Task {
            let r = await runQuick(args)
            guard let r else { return }
            // A read already running began before the change: it prunes nothing.
            markStatusStale()
            // Re-read first: a successful refresh clears `error`.
            let read = await refreshAfterChange()
            // 0.9.17: brew did it but the list couldn't be read again: show
            // what brew did, not the old pin.
            if !read, !r.failed, let i = report?.packages.firstIndex(where: { $0.id == p.id }) {
                report?.packages[i].pinned = pinned
            }
            if r.failed {
                error = Self.quickError(verb: pinned ? String(localized: "Pin") : String(localized: "Unpin"), name: p.name, args: args, result: r)
            }
        }
    }

    /// 0.8: the uninstall sheet's "Unpin and Uninstall" for a pinned
    /// package: `brew unpin` through the queue, the re-read, then the
    /// normal uninstall of the now-unpinned package. Stops, and says why,
    /// if the unpin fails, the re-read fails or brew still lists it as pinned.
    func unpinAndUninstall(_ p: Package) {
        uninstallCandidate = nil
        uninstallPackages = []
        reinstallConfirmation = nil
        guard p.pinned, dependents(of: p).isEmpty else { return }
        let args = PinCommands.arguments(pin: false, for: p)
        Task {
            guard let r = await runQuick(args) else { return }
            markStatusStale()
            let read = await refreshAfterChange()
            if r.failed {
                error = Self.quickError(verb: String(localized: "Unpin"), name: p.name, args: args, result: r)
                return
            }
            let title = String(localized: "\(p.name) wasn't uninstalled")
            guard read else {
                if let i = report?.packages.firstIndex(where: { $0.id == p.id }) { report?.packages[i].pinned = false }
                error = StoreError(title: title, detail: String(localized: "It is unpinned, but Tankard couldn't read your packages again. Refresh, then uninstall it."), fromRefresh: true)
                return
            }
            // Gone: something else uninstalled it meanwhile.
            guard let now = packages.first(where: { $0.id == p.id }) else { return }
            guard !now.pinned else {
                error = StoreError(title: title, detail: String(localized: "Homebrew still lists it as pinned."))
                return
            }
            await startUninstall(now)
        }
    }

    /// Selects a package from a dependency link, clearing a filter or
    /// search that would hide it (0.8.7: and scrolls to it; showInInstalled).
    func reveal(_ id: Package.ID) {
        guard packages.contains(where: { $0.id == id }) else { return }
        showInInstalled(id)
    }

    /// Runs one mutating brew command through the queue (the same queue as
    /// upgrades, so it waits its turn). nil when it couldn't start: brew
    /// not found, no status yet, or something else is already running;
    /// then `busyNotice` says so, so the click isn't silently lost.
    ///
    /// The command is stopped after `deps.quickActionTimeout` (the queue's
    /// cancel: SIGINT to brew's process group, then SIGTERM, then SIGKILL)
    /// or when the user clicks Stop, so a hung `brew services restart`
    /// cannot hold the queue.
    func runQuick(_ args: [String]) async -> QuickResult? {
        if refuseIfAccountCannotMutate() { return nil }
        guard !isBusy, let client = try? resolvedClient(), let detection = report?.intelbrew else {
            showBusyNotice(Self.notStartedNotice(BrewCommands.display(args), running: quickAction, upgrading: isUpgrading))
            return nil
        }
        var env = client.environment(for: detection, readOnly: false)
        env["HOMEBREW_NO_AUTO_UPDATE"] = "1"
        let cmd = QueuedCommand(executable: client.installation.brewPath, arguments: args,
                                environment: env, display: BrewCommands.display(args))
        let id = UUID()
        let flags = QuickActionFlags()
        let collector = OutputCollector()
        let timeout = deps.quickActionTimeout
        let queue = self.queue
        quickAction = cmd.display
        quickActionCommand = id
        defer {
            flags.finish()
            if quickActionCommand == id {
                quickAction = nil
                quickActionCommand = nil
                quickActionStopRequested = false
            }
        }
        // Stop can land after `quickAction` is set and before the id is stored.
        if quickActionStopRequested { queue.cancel(id) }
        let event: CommandEvent = await withCheckedContinuation { cont in
            queue.enqueue(cmd, id: id) { event in
                switch event {
                case .started:
                    flags.startTimer(timeout) { queue.cancel(id) }
                case .output(let d):
                    collector.add(d)
                case .lockWait, .stopProgress:
                    break
                case .finished, .cancelled, .failed, .skipped:
                    flags.finish()
                    cont.resume(returning: event)
                }
            }
        }
        let lines = collector.lines()
        switch event {
        case .finished(let code):
            return QuickResult(exitCode: code, lines: lines, arguments: args)
        case .cancelled, .skipped:
            if flags.timedOut {
                let message = Self.quickTimeoutMessage(cmd.display)
                markQuickTimedOut(id, message: message)
                return QuickResult(exitCode: -1, lines: [message], arguments: args, timedOut: true)
            }
            showBusyNotice(String(localized: "Stopped \(cmd.display)."))
            return QuickResult(exitCode: -1, lines: lines, arguments: args, stopped: true)
        case .failed(let message):
            return QuickResult(exitCode: -1, lines: [String(localized: "Couldn't run brew: \(message)")],
                               arguments: args)
        default:
            return QuickResult(exitCode: -1, lines: [String(localized: "Couldn't run brew: \(String(describing: event))")],
                               arguments: args)
        }
    }

    /// Stops the pin, service, or other quick action that is queued or
    /// running, so the command queue can take the next Homebrew command.
    func stopQuickAction() {
        guard quickAction != nil else { return }
        quickActionStopRequested = true
        if let id = quickActionCommand { queue.cancel(id) }
    }

    /// Records a timed-out quick action in History as a failure the user
    /// can Retry, once the queue's observer has stored the entry.
    func markQuickTimedOut(_ id: UUID, message: String) {
        if !history.markTimedOut(id, message: message) { pendingTimedOut[id] = message }
    }

    /// "brew services restart -- php timed out. Tankard stopped it so
    /// other Homebrew commands can run."
    nonisolated static func quickTimeoutMessage(_ command: String) -> String {
        String(localized: "\(command) timed out. Tankard stopped it so other Homebrew commands can run.")
    }

    /// "brew pin --formula homebrew/core/xz didn't start: brew services stop
    /// -- php is still running. Try again when it finishes."
    nonisolated static func notStartedNotice(_ command: String, running: String?, upgrading: Bool) -> String {
        if let running { return String(localized: "\(command) didn't start: \(running) is still running. Try again when it finishes.") }
        if upgrading { return String(localized: "\(command) didn't start: an upgrade is still running. Try again when it finishes.") }
        return String(localized: "\(command) didn't start: Homebrew isn't ready yet. Refresh, then try again.")
    }

    /// Shows `text` in the status bar, then clears it after `seconds`
    /// unless a newer notice replaced it.
    func showBusyNotice(_ text: String, seconds: Double = 6) {
        busyNotice = text
        busyNoticeToken += 1
        let token = busyNoticeToken
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard let self, self.busyNoticeToken == token else { return }
            self.busyNotice = nil
        }
    }

    /// The banner for a failed one-off command: sudo gets the Terminal
    /// command; anything else gets brew's last lines.
    static func quickError(verb: String, name: String, args: [String], result: QuickResult, sudoCommand: String? = nil) -> StoreError {
        let display = BrewCommands.display(args)
        if SudoDetector.needsSudo(result.lines) || sudoCommand != nil {
            return StoreError(title: String(localized: "\(verb) \(name) needs administrator rights"),
                              detail: String(localized: "Tankard never runs sudo. Run this in Terminal:"),
                              terminalCommand: sudoCommand ?? "sudo " + display)
        }
        if result.timedOut {
            return StoreError(title: String(localized: "\(verb) \(name) timed out"),
                              detail: result.lines.isEmpty ? Self.quickTimeoutMessage(display) : result.lines.joined(separator: "\n"),
                              terminalCommand: display)
        }
        let tail = result.lines.suffix(6).joined(separator: "\n")
        // 0.6: brew's lock, no network, a full disk, permissions.
        if let kind = BrewFailure.classify(result.lines) {
            // 0.8.7: an untrusted tap: the command that fixes it, not the one that failed.
            let fix = kind == .untrustedTap ? UntrustedTapRefusal.parse(lines: result.lines)?.trustCommand : nil
            return StoreError(title: String(localized: "\(verb) \(name): \(kind.title)"), detail: kind.explanation + "\n\n" + tail,
                              terminalCommand: fix ?? display)
        }
        return StoreError(title: String(localized: "\(verb) \(name) failed (exit \(result.exitCode))"), detail: tail, terminalCommand: display)
    }
}
