import Foundation
import TankardCore

// 0.8.3: quitting while brew runs, and the run it interrupted.
//
// Quitting Tankard mid-step does NOT leave brew finishing in the
// background: brew writes its progress into Tankard's pipe, and once
// Tankard is gone its next write fails (EPIPE) and brew aborts the step,
// rolling it back (checked on brew 7.0.14: an upgrade whose reader quit
// mid-install left the old version installed and linked). So the quit guard
// offers to wait for the current step, or to stop it as Stop Now does
// (0.9.7: at a safe point only) before quitting.
//
// 0.9.7 (round 3): while Stop Now holds (brew finishes a package), Quit
// Anyway leaves that install running: brew's pipe is handed to a reader of
// its own first, so no EPIPE, and nothing is signalled. The next launch
// waits for it and reports what it left (AppStore+LastSession.swift).
//
// After Stop After Current and Quit (or Quit Now), Tankard waits for
// `prepareToQuit` before it terminates. A second Quit during that wait
// keeps waiting: it does not skip the guard and it does not terminate
// immediately. Quit Anyway stays available if Stop Now is holding.
//
// The run journal: the packages an upgrade run set out to upgrade, saved
// when it starts and kept when it doesn't end normally (quit mid-run, a
// crash, a logout). At the next launch, the ones brew still lists as
// upgradable are offered: "Upgrade the remaining N packages", through
// requestUpgrade (the compile plan, pins and rules apply again). A run that
// ends in Tankard, even stopped, clears it.
//
// 0.8.4: an automatic run (AutoUpdate.swift) asks the same way while it is
// on an upgrade step. The download/prefetch phase asks too: Cmd-Q during
// `brew fetch` used to terminate at once. It writes no run journal and the
// next launch offers nothing: the automatic run is unattended, so a sheet
// at the next launch would ask about a run nobody started. Its own log
// records the stop (each step not run: "Tankard quit; the next automatic
// run upgrades it"), and the interrupted slot opens again, so the
// scheduler runs it at the next launch once its conditions hold (startup
// delay, AC power, idle), with a fresh brew update and safe-mode plan.

/// The upgrade run a quit interrupted (JSON in the settings' defaults).
public struct RunJournal: Codable, Equatable, Sendable {
    /// Full names (tap-qualified where brew gives one) of the run's packages.
    /// Kept for the offer's total and for journals written before `targetIDs`.
    public var targets: [String]
    /// How many of them had finished when Tankard quit (nil: unknown, a crash).
    public var finished: Int?
    public var savedAt: Date
    /// Older journals omit this flag and follow Upgrade All's rules.
    public var handPicked: Bool? = nil
    /// Package ids (`formula:<tap>/<name>` or `cask:<tap>/<token>`). A short
    /// name, and even `fullName`, can belong to a formula and a cask at once.
    /// A hand-picked journal without ids offers nothing. Older Upgrade All
    /// journals omit this field and match by `fullName` only.
    public var targetIDs: [Package.ID]? = nil

    static let key = "interruptedRunJournal"

    enum CodingKeys: String, CodingKey {
        case targets, finished, savedAt, handPicked, targetIDs
    }

    public init(targets: [String], finished: Int?, savedAt: Date, handPicked: Bool? = nil, targetIDs: [Package.ID]? = nil) {
        self.targets = targets
        self.finished = finished
        self.savedAt = savedAt
        self.handPicked = handPicked
        self.targetIDs = targetIDs
    }

    /// Journals on disk may omit later fields. A missing or mistyped optional
    /// field is treated as absent so a damaged value cannot crash the launch
    /// read; `targets` and `savedAt` stay required.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        targets = try c.decode([String].self, forKey: .targets)
        finished = (try? c.decodeIfPresent(Int.self, forKey: .finished)) ?? nil
        savedAt = try c.decode(Date.self, forKey: .savedAt)
        handPicked = (try? c.decodeIfPresent(Bool.self, forKey: .handPicked)) ?? nil
        targetIDs = (try? c.decodeIfPresent([Package.ID].self, forKey: .targetIDs)) ?? nil
    }

    func encoded() -> Data? { try? JSONEncoder().encode(self) }
    static func decode(_ data: Data) -> RunJournal? { try? JSONDecoder().decode(RunJournal.self, from: data) }

    /// The journal's packages that `upgradable` still lists, in its order.
    /// Matching uses package ids when the journal has them, so a formula
    /// never matches a same-named cask. A hand-picked journal without
    /// package ids matches nothing. A journal that recorded only `fullName`
    /// matches that full name, never the short `name`.
    func remaining(in upgradable: [Package]) -> [Package] {
        if let targetIDs {
            let ids = Set(targetIDs)
            return upgradable.filter { ids.contains($0.id) }
        }
        if handPicked == true { return [] }
        return remainingByLegacyFullName(in: upgradable)
    }

    /// Older journals stored only `fullName`. Match that, not the short name.
    /// A formula and a cask can share a full name: if both are still listed
    /// and the journal named that full name once, the kind is unknown, so
    /// neither is offered. Upgrade All of both wrote the name twice.
    private func remainingByLegacyFullName(in upgradable: [Package]) -> [Package] {
        var listed: [String: Int] = [:]
        for name in targets { listed[name, default: 0] += 1 }
        var kindsByFullName: [String: Set<PackageKind>] = [:]
        for p in upgradable where listed[p.fullName] != nil {
            kindsByFullName[p.fullName, default: []].insert(p.kind)
        }
        return upgradable.filter { p in
            guard let count = listed[p.fullName], count > 0 else { return false }
            let kinds = kindsByFullName[p.fullName] ?? []
            if kinds.count > 1 && count < 2 { return false }
            return true
        }
    }
}

/// "Upgrade the remaining N packages" after an interrupted run.
public struct InterruptedRunOffer: Equatable, Sendable {
    public var packages: [Package]
    /// How many the run had in all.
    public var total: Int
    /// Which of `packages` were already skipped, or left to
    /// their own updater, when the offer opened. Confirm drops only a
    /// package whose state changed since (the user's latest intent), not one
    /// that was already skipped and picked by hand.
    var skippedWhenOpened: Set<Package.ID> = []
    var heldWhenOpened: Set<Package.ID> = []
    var waitingWhenOpened: Set<Package.ID> = []
}

/// 0.9.8: whether a sheet may bring Tankard to the front. A sheet a
/// background read opened (the interrupted-run offer, after the launch read)
/// appears where it is and takes no focus from the app in use; a sheet the
/// user asked for keeps the old behavior.
public enum SheetFocusPolicy {
    public static func bringsToFront(openedByBackground: Bool) -> Bool { !openedByBackground }
}

/// What the quit alert says: "Homebrew is still upgrading xz (3 of 7)."
public struct QuitPrompt: Equatable, Sendable {
    public var name: String
    public var index: Int
    public var total: Int

    public var isUpgrade: Bool
    /// 0.8.4: an automatic update's step.
    public var isAutomatic = false
    /// An automatic run's download/prefetch (`brew fetch`), before any
    /// upgrade step. `total` is the number of packages being downloaded.
    public var isAutomaticDownload = false
    /// 0.9.7 (round 3): Stop Now holds now: the alert offers Quit Anyway.
    public var held = false
    public var message: String {
        if isAutomaticDownload {
            return total > 1 ? String(localized: "Tankard is downloading \(total) packages automatically.")
                : String(localized: "Tankard is downloading a package automatically.")
        }
        if isAutomatic {
            return total > 1 ? String(localized: "Tankard is upgrading \(name) automatically (\(index) of \(total)).")
                : String(localized: "Tankard is upgrading \(name) automatically.")
        }
        if isUpgrade {
            return total > 1 ? String(localized: "Homebrew is still upgrading \(name) (\(index) of \(total)).")
                : String(localized: "Homebrew is still upgrading \(name).")
        }
        return total > 1 ? String(localized: "Homebrew is still working on \(name) (\(index) of \(total)).")
            : String(localized: "Homebrew is still working on \(name).")
    }
    /// 0.9.7: no longer "Homebrew undoes the unfinished step" (not true for
    /// a cask or a pkg): Quit Now stops at a safe point, as Stop Now does.
    public var detail: String {
        isAutomatic ? String(localized: "Quitting now cancels a download at once; a package being installed finishes first. The next automatic run upgrades what's left.")
            : total > 1 && isUpgrade ? String(localized: "Quitting now cancels a download at once; a package being installed finishes first, and the rest won't run. Tankard offers to upgrade what's left next time.")
            : total > 1 ? String(localized: "Quitting now cancels a download at once; a package being installed finishes first, and the rest won't run.")
            : String(localized: "Quitting now cancels a download at once; a package being installed finishes first.")
    }
}

/// 0.8.9 (batch 1 VM pass on 15, polish): the "Quit anyway?" alert kept the
/// step it opened on ("still upgrading lz4 (9 of 17)") after the run had
/// moved on, and after it had finished. The alert now follows the run
/// (QuitGuard's timer in the alert's modal loop asks this every quarter
/// second): new text for a new step, and once nothing would be
/// interrupted, the alert closes and asks a plain "Quit Tankard?" instead.
public enum QuitAlertUpdate: Equatable, Sendable {
    /// The alert still says what is running.
    case unchanged
    /// Another step (or another count): the alert shows this prompt.
    case text(QuitPrompt)
    /// Nothing is running any more: quitting interrupts nothing.
    case finished

    /// `shown`: the prompt the alert says now; `current`: the store's
    /// `quitPrompt` (nil once the run has ended).
    public static func next(shown: QuitPrompt, current: QuitPrompt?) -> QuitAlertUpdate {
        guard let current else { return .finished }
        if current.message == shown.message, current.detail == shown.detail { return .unchanged }
        return .text(current)
    }

    /// The alert's title for a prompt ("Homebrew is still upgrading xz (3
    /// of 7). Quit anyway?").
    public static func title(_ prompt: QuitPrompt) -> String {
        prompt.message + " " + String(localized: "Quit anyway?")
    }

    /// The question after the run finished with the alert open.
    public static var finishedTitle: String { String(localized: "Homebrew has finished. Quit Tankard?") }
    public static var finishedDetail: String { String(localized: "Nothing is running now, so quitting won't interrupt anything.") }
    public static var finishedQuit: String { String(localized: "Quit") }
    public static var finishedStay: String { String(localized: "Don't Quit") }
}

public enum QuitChoice: Sendable {
    /// Let the running step finish, skip the rest, then quit.
    case afterCurrent
    /// Stop brew now (as Stop Now), then quit once it has stopped.
    case now
    /// 0.9.7 (round 3): Stop Now holds (brew finishes a package): quit and
    /// leave that install running; the next launch checks it. Nothing is
    /// signalled (AppStore+LastSession.swift).
    case anyway
}

extension AppStore {
    /// Non-nil when quitting would interrupt brew: the sheet's run is going,
    /// an automatic run is on an upgrade step (0.8.4), or an automatic run
    /// is downloading packages.
    public var quitPrompt: QuitPrompt? {
        if autoUpdate.isRunning, !autoUpdate.quitRequested, let step = autoUpdate.step {
            return QuitPrompt(name: step.name, index: step.index, total: step.total, isUpgrade: true, isAutomatic: true,
                              held: queue.isHoldingStop)
        }
        if autoUpdate.isRunning, !autoUpdate.quitRequested, autoUpdate.isDownloading {
            return QuitPrompt(name: "", index: 1, total: max(autoUpdate.downloadCount, 1), isUpgrade: false,
                              isAutomatic: true, isAutomaticDownload: true)
        }
        guard let s = upgrade, !s.isFinished else { return nil }
        let c = s.current ?? s.items.first { $0.state == .waiting }
        guard let c else { return nil }
        let index = (s.items.firstIndex { $0.id == c.id } ?? 0) + 1
        return QuitPrompt(name: c.package.name, index: index, total: s.total, isUpgrade: s.action == .upgrade,
                          held: queue.isHoldingStop)
    }

    /// The quit alert's choice: keep the journal, stop, and call `done` once
    /// the run has ended (Tankard then quits). Quit Now gives brew up to
    /// `stopLimit` to wind down (its own SIGTERM/SIGKILL steps are within it).
    /// 0.9.7: not while the stop is held (brew finishes a package, or what
    /// it started still runs, `CommandQueue.isHoldingStop`): quitting then
    /// would close brew's pipe and end it mid-install. The wait goes on.
    public func prepareToQuit(_ choice: QuitChoice, stopLimit: Duration = .seconds(35),
                              done: @escaping @MainActor () -> Void) {
        // 0.9.7 (round 3): Quit Anyway: leave the held install running (the
        // marker for the next launch, brew's output handed on), signal
        // nothing, and quit now.
        if choice == .anyway {
            if autoUpdate.isRunning { autoUpdate.stopForQuit(.anyway, queue: queue) }
            if upgrade.map({ !$0.isFinished }) == true { quittingMidRun = true }
            if leaveHeldInstallRunning() || !queue.isHoldingStop {
                done()
                return
            }
            // Round 4: no handoff: stay open (the sheet says so) until the
            // held install has finished, then quit. No deadline.
            Task { @MainActor in
                while self.queue.isHoldingStop || self.upgrade.map({ !$0.isFinished }) == true || self.autoUpdate.isRunning {
                    try? await Task.sleep(for: .milliseconds(100))
                }
                done()
            }
            return
        }
        let deadline: ContinuousClock.Instant? = choice == .now ? .now + stopLimit : nil
        // 0.8.4: an automatic run: no journal (see the top of this file).
        // The download phase counts too: Quit Now cancels `brew fetch`.
        if autoUpdate.isRunning, autoUpdate.step != nil || autoUpdate.isDownloading {
            autoUpdate.stopForQuit(choice, queue: queue)
            Task { @MainActor in
                while self.autoUpdate.isRunning {
                    if let deadline, ContinuousClock.now > deadline, !self.queue.isHoldingStop { break }
                    try? await Task.sleep(for: .milliseconds(100))
                }
                done()
            }
            return
        }
        guard let s = upgrade, !s.isFinished else { done(); return }
        quittingMidRun = true
        switch choice {
        case .afterCurrent: s.stopAfterCurrent()
        case .now: s.stopNow()
        case .anyway: break
        }
        Task { @MainActor in
            while !s.isFinished {
                if let deadline, ContinuousClock.now > deadline, !self.queue.isHoldingStop { break }
                try? await Task.sleep(for: .milliseconds(100))
            }
            done()
        }
    }

    // MARK: the journal

    func saveRunJournal(_ targets: [Package], origin: PlanOrigin) {
        quittingMidRun = false
        writeRunJournal(targets, finished: nil, origin: origin)
    }

    private func writeRunJournal(_ targets: [Package], finished: Int?, origin: PlanOrigin) {
        let j = RunJournal(targets: targets.map(\.fullName), finished: finished, savedAt: deps.now(),
                           handPicked: !origin.isUpgradeAll, targetIDs: targets.map(\.id))
        settings.defaults.set(j.encoded(), forKey: RunJournal.key)
    }

    /// A run ended in Tankard: clear the journal, unless it ended because
    /// Tankard is quitting (then it keeps the packages not upgraded).
    /// 0.8.6: also when its steps have all run and the
    /// check of what brew upgraded starts (⌘Q doesn't ask during it); the
    /// end of the run settles it again.
    func runJournalSessionFinished(_ session: UpgradeSession) {
        guard session.action == .upgrade else { return }
        guard quittingMidRun else {
            settings.defaults.removeObject(forKey: RunJournal.key)
            return
        }
        writeRemainingRunJournal(session)
    }

    /// Keep the journal in step with the run: packages already done drop
    /// out, so a crash or quit mid-stop offers only what is left.
    func updateRunJournal(_ session: UpgradeSession) {
        guard session.action == .upgrade, !session.isFinished else { return }
        writeRemainingRunJournal(session)
    }

    private func writeRemainingRunJournal(_ session: UpgradeSession) {
        let left = session.items.filter { $0.state != .done }.map(\.package)
        guard !left.isEmpty else {
            settings.defaults.removeObject(forKey: RunJournal.key)
            return
        }
        writeRunJournal(left, finished: session.succeededCount, origin: session.origin)
    }

    /// After the first fresh read at launch: offer the interrupted run's
    /// packages brew still lists as upgradable. Read once.
    @discardableResult
    func offerInterruptedRun() -> Bool {
        // This process's own run keeps its journal until it ends (and when
        // it ends for a quit, the journal is for the next launch).
        guard !quittingMidRun, !terminating, !isUpgrading, let data = settings.defaults.data(forKey: RunJournal.key) else { return false }
        settings.defaults.removeObject(forKey: RunJournal.key)
        guard upgradePlan == nil, appManagementPrompt == nil, appManagementResume == nil,
              let j = RunJournal.decode(data) else { return false }
        // A hand-picked journal without package ids offers nothing. Only an
        // unpushed dev build could write one, and a short name can match a
        // skipped or held package the user did not choose.
        if j.handPicked == true, j.targetIDs == nil { return false }
        let left = j.remaining(in: j.handPicked == true ? packages.filter(\.isManualUpgradeTarget) : upgradable)
        guard !left.isEmpty else {
            Task { await self.restorePendingPinAfterLaunch() }
            return false
        }
        interruptedRun = InterruptedRunOffer(
            packages: left, total: j.targets.count + (j.finished ?? 0),
            skippedWhenOpened: Set(left.filter { $0.versionSkipped == true }.map(\.id)),
            heldWhenOpened: Set(left.filter { $0.selfUpdateHeld == true }.map(\.id)),
            waitingWhenOpened: Set(left.filter { $0.waitingUntil != nil }.map(\.id)))
        showUpgradeSheet = true
        return true
    }

    /// 0.9.8: the sheet on screen was opened by a background refresh, not by
    /// the user (only the interrupted-run offer is: it comes from the
    /// launch read). Nothing then activates the app or orders a window front.
    public var sheetOpenedByBackground: Bool { interruptedRun != nil }

    /// "Upgrade the Remaining N": the Upgrade button's path, gates on.
    public func interruptedRunConfirm() async {
        guard let offer = interruptedRun else { return }
        interruptedRun = nil
        showUpgradeSheet = false
        // The offer was built when it opened. A package that
        // is skipped or left to its own updater NOW but was not when the
        // offer opened gained it while the sheet was up: the latest intent
        // wins, so it is dropped. One that already had the flag then stays
        // (a hand-picked upgrade may run a skipped version).
        let now = Dictionary(packages.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let keep = offer.packages.filter { p in
            guard let c = now[p.id] else { return true }
            if c.versionSkipped == true, !offer.skippedWhenOpened.contains(p.id) { return false }
            if c.selfUpdateHeld == true, !offer.heldWhenOpened.contains(p.id) { return false }
            if c.waitingUntil != nil, !offer.waitingWhenOpened.contains(p.id) { return false }
            return true
        }
        guard !keep.isEmpty else {
            Task { await settlePinnedUpgradeIfIdle() }
            return
        }
        let confirmedLeftOut = UpgradePlan.leftOutKeys(offer.packages)
        await requestUpgrade(keep, confirmedLeftOut: confirmedLeftOut)
        await settlePinnedUpgradeIfIdle()
    }

    public func interruptedRunDismiss() {
        interruptedRun = nil
        if upgrade == nil || upgrade?.isFinished == true { showUpgradeSheet = false }
        Task { await settlePinnedUpgradeIfIdle() }
    }
}
