import Foundation
import TankardCore

// 0.9.7 (round 3): Quit Anyway while Stop Now holds, and the next launch.
//
// A held stop can last long (a pkg's postinstall, a big build). Quitting
// must stay possible: Quit Anyway leaves the install running. brew leads
// its own session (POSIX_SPAWN_SETSID), so Tankard's exit sends it no
// signal, and nothing on this path signals it; its output pipe is handed to
// a reader of its own (`StreamingProcessRunner.detachForQuit`), so brew's
// next write doesn't fail with EPIPE. A marker in Tankard's own state (its
// defaults, beside the run journal) names that brew (pid + start time) and
// the packages. At the next launch, while that brew still runs (same pid and
// start time) or Homebrew's lock is held, Tankard starts nothing: no read,
// no automatic update, no queue. Then it reads those packages again and
// reports each one's truth (StopTruth), never assuming it finished, and
// clears the marker.

/// What the last session left running when it quit.
public struct HeldInstallMarker: Codable, Equatable, Sendable {
    public struct Entry: Codable, Equatable, Sendable {
        public var id: String
        public var name: String
        public var isCask: Bool
        /// The version before the step ("" when it wasn't installed).
        public var before: String
        public var receiptIDs: [String]
        /// When the step started (a receipt written after it is this run's).
        public var startedAt: Date
        /// This step is one that asks for the admin password
        /// (`AdminPassword.required`), so its `sudo` ticket must be ended
        /// once it is over. nil in a marker an older build wrote.
        public var needsPassword: Bool? = nil
        /// What the step does, and its brew arguments. nil in a marker an
        /// older build wrote: an install or an upgrade.
        public var action: String? = nil
        public var arguments: [String]? = nil

        var sessionAction: SessionAction { action.flatMap(SessionAction.init) ?? (before.isEmpty ? .install : .upgrade) }

        /// What the package is now, from brew's list and the macOS receipts.
        func outcome(now: String?, receipts: [String: ReceiptState]) -> StopOutcome {
            let evidence: ReceiptEvidence
            switch sessionAction {
            case .upgrade, .install, .adopt, .replaceApp:
                if !isCask { evidence = .notApplicable }
                else if receiptIDs.isEmpty { evidence = .noIDs }
                else { evidence = .receipts(Dictionary(receiptIDs.map { ($0, receipts[$0] ?? .unreadable) }, uniquingKeysWith: { a, _ in a })) }
            case .uninstall:
                evidence = isCask && now?.isEmpty == false ? .noIDs : .notApplicable
            // The version is the same before and after.
            case .reinstall, .replaceBottle, .cleanup, .autoremove, .tap, .untap, .restore:
                return .unknown(version: now ?? before)
            }
            return StopTruth.classify(before: before, now: now, evidence: evidence, runStart: startedAt, stillRunning: false)
        }

        func line(_ outcome: StopOutcome) -> String {
            if sessionAction == .uninstall, case .finished(let v) = outcome, v.isEmpty {
                return String(localized: "\(name) is uninstalled: it was already being removed, so Tankard let it finish.")
            }
            return UpgradeSession.stopOutcomeLine(name: name, outcome: outcome)
        }

        /// The step as History shows it. When brew ended isn't known, so it
        /// has no duration.
        func historyEntry(_ result: StopOutcome, line: String) -> HistoryEntry {
            var p = Package.command(name)
            p.id = id
            p.kind = isCask ? .cask : .formula
            let args = arguments ?? BrewCommands.arguments(sessionAction, for: p)
            let outcome: HistoryEntry.Outcome
            switch result {
            case .finished: outcome = .succeeded
            case .unchanged: outcome = .cancelled
            case .partlyInstalled, .notLinked: outcome = .failed
            case .unknown, .stillRunning: outcome = .unknown
            }
            return HistoryEntry(startedAt: startedAt, duration: 0, command: BrewCommands.display(args), arguments: args,
                                outcome: outcome, outputTail: [line])
        }
    }

    public var brew: HeldBrew
    public var packages: [Entry]
    public var savedAt: Date

    static let key = "heldInstallFromLastSession"

    func encoded() -> Data? { try? JSONEncoder().encode(self) }
    static func decode(_ data: Data) -> HeldInstallMarker? { try? JSONDecoder().decode(HeldInstallMarker.self, from: data) }
}

/// The launch's state for an install the last session left running.
public enum LastSessionInstall: Equatable, Sendable {
    /// It still runs: Tankard waits and starts nothing (package names).
    case running([String])
    /// It ended; its packages are being read again.
    case checking([String])
    /// What each package is now (the sheet's stop outcome lines).
    case report([String])
}

extension AppStore {
    /// Quit Anyway is offered: a stop is held (Stop Now waits for brew).
    public var quitAnywayOffered: Bool { queue.isHoldingStop }

    public static var quitAnywayExplanation: String {
        String(localized: "The install keeps running, and Tankard checks it next launch.")
    }

    /// 0.9.7 (4c): the launch gate's banner: why brew actions wait, and that
    /// the window still works.
    public static var homebrewBusyText: String {
        String(localized: "Homebrew is busy (for example a Terminal brew or an install from your last session). You can keep browsing; refresh, upgrades, installs and removals wait until it's done.")
    }

    public static var handoffFailedText: String {
        String(localized: "Tankard couldn't hand the install off, so it will stay open until the install finishes.")
    }

    /// Quit Anyway: hand brew's output on and, only once that provably
    /// worked, write the marker; send nothing. true: the install was handed
    /// off and Tankard may quit. false (round 4): no handoff (or nothing
    /// held); Tankard must not quit while it holds, or brew hits EPIPE.
    @discardableResult
    func leaveHeldInstallRunning() -> Bool {
        guard let brew = queue.heldBrew else { return false }
        // Round 4: the reader must be spawned and running (it owns the
        // pipe's read end) before Tankard may go.
        guard deps.handOffHeldRun(brew.pid, deps.logURL?.path) else {
            handoffFailed = true
            return false
        }
        // Round 2b: the steps whose brew was spawned, not merely started.
        let running = upgrade?.itemsBrewHolds ?? []
        let entries = running.map { item in
            HeldInstallMarker.Entry(id: item.package.id, name: item.package.name, isCask: item.package.kind == .cask,
                                    before: item.package.installedVersion,
                                    receiptIDs: UpgradeSession.receiptIDs(item.package),
                                    startedAt: upgrade?.itemStartedAt[item.id] ?? deps.now(),
                                    needsPassword: AdminPassword.required(item.package),
                                    action: upgrade?.action.rawValue, arguments: item.command.arguments)
        }
        let marker = HeldInstallMarker(brew: brew, packages: entries, savedAt: deps.now())
        settings.defaults.set(marker.encoded(), forKey: HeldInstallMarker.key)
        return true
    }

    /// Tankard waits for the last session's install (starts nothing).
    public var lastSessionInstallBlocks: Bool {
        switch lastSessionInstall {
        case .running, .checking: return true
        case .report, .none: return false
        }
    }

    /// At every launch, before anything that may take brew's lock: wait
    /// while the last session's install still runs (the marker's brew by
    /// pid + start time), or (round 4, with or without a marker) Homebrew
    /// is busy: its lock is held, or a brew of this user runs
    /// (`deps.homebrewBusy`, which never takes the lock). Returns the
    /// marker to report on once read; a missing or corrupt marker means
    /// "packages unknown": the launch read re-reads everything.
    func waitForLastSessionInstall() async -> LaunchGate {
        let data = settings.defaults.data(forKey: HeldInstallMarker.key)
        let marker = data.flatMap(HeldInstallMarker.decode)
        let corrupt = data != nil && marker == nil
        if corrupt { settings.defaults.removeObject(forKey: HeldInstallMarker.key) }
        let names = marker?.packages.map(\.name) ?? []
        // Gate F1: every look runs off the main actor (lsof and the process
        // scan block for a while); the window keeps working meanwhile, and
        // the answer comes back here.
        let probe = HomebrewBusyProbe(heldBrew: marker?.brew, table: deps.processTable, client: try? resolvedClient(),
                                      processesBusy: deps.homebrewBusy, lockHeld: deps.brewLockHeld)
        guard await probe.check() else {
            if marker != nil { lastSessionInstall = .checking(names) }
            await endLastSessionSudo(marker)
            return LaunchGate(marker: marker, mustReread: marker != nil || corrupt)
        }
        lastSessionInstall = .running(names)
        while await probe.check() { try? await Task.sleep(for: deps.lastSessionPoll) }
        lastSessionInstall = marker == nil ? nil : .checking(names)
        await endLastSessionSudo(marker)
        // Round 4b: something ran while Tankard waited: the cached list is
        // not to be trusted, whatever its age.
        return LaunchGate(marker: marker, mustReread: true)
    }

    /// Quit Anyway leaves the install running and so never
    /// reaches the `sudo -k` a finished password group gets (SudoReset). Once
    /// that install is seen to be over (the next launch, or after waiting
    /// for it), the same `sudo -k` runs, so a `timestamp_type=global`
    /// sudoers does not keep the ticket for its timeout. Only after a
    /// Quit Anyway whose held run had a password step (`needsPassword`); never
    /// while the install may still need it.
    func endLastSessionSudo(_ marker: HeldInstallMarker?) async {
        // Only when a step of the held run asked for the password (a
        // formula's run never called sudo, nor does a cask with no pkg, sudo
        // installer or sudo uninstall; under a global sudoers a needless
        // `-k` would end the Terminal's ticket).
        guard let marker, marker.packages.contains(where: { $0.needsPassword == true }), let reset = deps.sudoReset else { return }
        _ = await reset()
    }

    /// What the launch gate found (round 4b).
    struct LaunchGate {
        /// The last session's marker, to report on.
        var marker: HeldInstallMarker?
        /// The launch read must run, however fresh the cached list: the
        /// gate waited (brew ran meanwhile), or a marker was there (valid or
        /// corrupt).
        var mustReread: Bool
    }

    /// Reads the marker's packages again and reports what each one is, then
    /// clears the marker.
    func finishLastSessionInstall(_ marker: HeldInstallMarker) async {
        var found: [String: InstalledNow]?
        if let client = try? resolvedClient(), let detection = report?.intelbrew {
            let packages = marker.packages.map { e -> Package in
                var p = Package.command(e.name)
                p.id = e.id
                p.kind = e.isCask ? .cask : .formula
                return p
            }
            found = await upgradedVersionsCheck(client, env: client.environment(for: detection),
                                                intelbrewMode: detection.detected)(packages)
        }
        let ids = marker.packages.flatMap(\.receiptIDs)
        let receipts = ids.isEmpty ? [:] : await deps.receiptReader(ids)
        let lines = marker.packages.map { e -> String in
            let outcome = e.outcome(now: found.map { $0[e.id]?.version ?? "" }, receipts: receipts)
            let line = e.line(outcome)
            // tank-astra-100: Tankard quit before brew ended, so the queue
            // never recorded this command.
            history.record(e.historyEntry(outcome, line: line))
            return line
        }
        settings.defaults.removeObject(forKey: HeldInstallMarker.key)
        lastSessionInstall = .report(lines)
    }

    public func dismissLastSessionInstall() {
        if case .report = lastSessionInstall { lastSessionInstall = nil }
    }
}

/// 0.9.7 (gate F1): the launch gate's look at Homebrew, one per poll.
/// `check()` runs it on a GCD queue, never on the main actor: the
/// marker's brew (sysctl), then a brew of this user (`processesBusy`, the
/// process table), and only when neither, Homebrew's lock files
/// (`lockHeld`, one lsof). None of them takes brew's lock.
struct HomebrewBusyProbe: Sendable {
    var heldBrew: HeldBrew?
    var table: ProcessTable
    var client: BrewClient?
    var processesBusy: (@Sendable (BrewClient) -> Bool)?
    var lockHeld: (@Sendable (BrewClient) -> Bool)?

    /// Blocking; `check()` is the caller's way in.
    func checkNow() -> Bool {
        if heldBrew?.isAlive(in: table) == true { return true }
        guard let client else { return false }
        if processesBusy?(client) == true { return true }
        return lockHeld?(client) == true
    }

    /// On a GCD queue, not the Swift concurrency pool: lsof blocks, and a
    /// blocked pool thread would hold up other tasks.
    func check() async -> Bool {
        let probe = self
        return await withCheckedContinuation { c in
            DispatchQueue.global(qos: .userInitiated).async { c.resume(returning: probe.checkNow()) }
        }
    }
}

/// 0.9.7 (round 4): a Homebrew command of this user running now (brew's
/// own Ruby, or the `brew` script, under its prefix). Read from the
/// process table only.
enum HomebrewProcesses {
    /// On an Intel Mac brew's Ruby is under `/usr/local/Homebrew`, not
    /// under the prefix, so both folders count.
    static func running(_ installation: BrewInstallation, table: ProcessTable, uid: uid_t = getuid(), me: pid_t = getpid()) -> Bool {
        Set([installation.prefix, installation.repository]).contains { running(prefix: $0, table: table, uid: uid, me: me) }
    }

    static func running(prefix: String, table: ProcessTable, uid: uid_t = getuid(), me: pid_t = getpid()) -> Bool {
        let brewDir = prefix + "/Library/Homebrew/", script = prefix + "/bin/brew"
        return table.allPids().contains { pid in
            guard pid != me, let p = table.info(pid), p.uid == uid, let path = p.path else { return false }
            return path == script || path.hasPrefix(brewDir)
        }
    }
}

// MARK: 0.9.7 (option A): the password group

extension AppStore {
    /// The plan page's password group: what Start would run as one brew
    /// (empty: none, or the setting is off).
    public func planPasswordGroup(_ plan: UpgradePlan) -> [Package] {
        insights.settings.askPasswordOnce && deps.askpassHelper != nil ? AdminPassword.passwordGroup(plan.toRun.filter(joinsPasswordGroup)) : []
    }

    /// The group for a session: every cask that needs the password, when
    /// at least two do, they get the same environment, and Tankard's own
    /// dialog can ask (no foreign helper). nil: steps as before.
    func passwordGroupPlan(_ action: SessionAction, _ ordered: [Package], env: [String: String], brew: String,
                           foreign: ForeignAskpass?, remote: RemotePolicy = .off) -> PasswordGroupPlan? {
        guard action == .upgrade, insights.settings.askPasswordOnce, foreign == nil,
              let helper = deps.askpassHelper else { return nil }
        // Nor one to copy an app before, or with its own choice for an open app: those run as steps of their own too.
        let members = AdminPassword.passwordGroup(ordered.filter(joinsPasswordGroup))
        guard members.count >= 2 else { return nil }
        // 0.9.12: one brew for the group has no step of its own to quit an
        // input-hook app before: such a cask runs as a single step.
        guard !members.contains(where: Self.isInputHook) else { return nil }
        let dontQuit = insights.settings.dontQuitAppsDuringUpgrade, keep = restorePoints.settings.keepPreviousVersion
        let extras = members.map {
            InsightSettings.extraEnvironment(action, $0, dontQuitApps: dontQuit)
                .merging(RemoteUpgrade.environment(action, $0, policy: remote)) { $1 }
                .merging(RollbackSettings.extraEnvironment(action, $0, keep: keep)) { $1 }
        }
        guard let extra = extras.first, extras.allSatisfy({ $0 == extra }) else { return nil }
        let args = AdminPassword.groupArguments(members)
        let display = BrewCommands.display(args, environment: extra)
        let password = AdminPassword.environment(helper: helper, arguments: args, display: display)
        return PasswordGroupPlan(packageIDs: Set(members.map(\.id)),
                                 command: QueuedCommand(executable: brew, arguments: args,
                                                        environment: env.merging(extra) { $1 }.merging(password) { $1 },
                                                        display: display))
    }
}
