import Foundation
import TankardCore

// 0.8.3: Stop Now for every running sheet, one package or many.
//
// 0.9.7: Stop Now interrupts brew only at a safe point: while the password
// dialog is up, or while it downloads (StopSafety.swift). Anywhere else the
// package in progress finishes, nothing after it starts, and once brew and
// everything it started have ended, Tankard reads what each stopped package
// really is (StopTruth). Before 0.9.7 the comment here said an upgrade
// stopped mid-install kept the old version: true for a formula's pour and
// link (brew rolls those back under Utils::Interrupts.ignore), not for a
// cask, whose rollback is in `rescue => e` and so skipped by an Interrupt
// (cask/upgrade.rb:527-534), nor for a pkg, whose root installer runs on
// after brew has gone (scratch S0-e).
extension UpgradeSession {
    /// Whether Stop Now should ask first: only while brew may be changing a
    /// package on disk. Not while it downloads (nothing is installed yet),
    /// waits for brew's lock, or hasn't started; not for clean up or taps.
    public var stopNowNeedsConfirmation: Bool {
        Self.stopNeedsConfirmation(action: action, running: current != nil && !isFinished,
                                   downloading: download != nil, waitingForLock: lockWait != nil)
    }

    /// 0.9.7 (round 2): a download inside an install step no longer
    /// exempts it: Stop Now there holds until the package is done (the
    /// downloads that stop at once are the `brew fetch` steps, which aren't
    /// a running package). `downloading` is kept for the callers.
    nonisolated static func stopNeedsConfirmation(action: SessionAction, running: Bool, downloading: Bool,
                                                  waitingForLock: Bool) -> Bool {
        guard running, !waitingForLock else { return false }
        switch action {
        case .upgrade, .install, .reinstall, .uninstall, .replaceBottle, .restore, .adopt, .replaceApp, .autoremove: return true
        case .cleanup, .tap, .untap: return false
        }
    }

    /// 0.9.7: what Stop Now would do to the running step, as far as the
    /// sheet can tell; it picks the confirmation's text. The runner decides
    /// for itself from the process table.
    public enum StopKind: Sendable, Equatable {
        /// Hold: the package in progress finishes first.
        case hold
        /// The password dialog is up: cancel it (gate S3/B5: also after brew
        /// started a package; brew waits on sudo until the dialog ends).
        case cancelPassword
        /// A formula's build from source: interrupted (StopSafety.interruptSourceBuilds).
        case interruptBuild
        /// A formula's build from source with that switch off: waits.
        case waitForBuild
    }

    public var stopKind: StopKind {
        var phase = PhaseDetector()
        for line in commandLines { phase.see(line) }
        let building = current.map { compilingItems.contains($0.id) && $0.package.kind == .formula } ?? false
        return Self.stopKind(phase: phase.phase, awaitingPassword: awaitingPassword, compilingFormula: building)
    }

    nonisolated static func stopKind(phase: BrewPhase, awaitingPassword: Bool, compilingFormula: Bool,
                                     buildsMayStop: Bool = StopSafety.interruptSourceBuilds) -> StopKind {
        // Gate S3/B5: the dialog first, whatever the phase (the runner's
        // rule, StopSafety.decide).
        if awaitingPassword { return .cancelPassword }
        if compilingFormula { return buildsMayStop ? .interruptBuild : .waitForBuild }
        return .hold
    }

    /// 0.9.7 (gate, Stop wording): the running step is the password group:
    /// one brew for several apps, which goes on to the next member by itself.
    public var stoppingAGroup: Bool { group?.state == .running }

    /// The confirmation's text, for the running package. Neither version
    /// says Homebrew undoes the step (it doesn't for a cask or a pkg).
    public var stopNowWarning: String {
        let name = current?.package.name ?? items.first?.package.name ?? ""
        return Self.stopNowWarning(name: name, kind: stopKind, inGroup: stoppingAGroup)
    }

    nonisolated static func stopNowWarning(name: String, kind: StopKind, inGroup: Bool = false) -> String {
        // Gate (Stop wording): a password group is one brew that goes on to
        // its next member by itself; "nothing after it starts" isn't so.
        if inGroup {
            switch kind {
            case .cancelPassword:
                return String(localized: "Stopping now closes the password dialog, so Homebrew stops \(name) with its own rollback, and the group's other apps don't get the password. Tankard then checks each app.")
            case .hold, .interruptBuild, .waitForBuild:
                return String(localized: "\(name) is being changed now and can't be interrupted safely. The password group is one Homebrew command, so it may go on to the group's other apps; Tankard closes any password dialog it shows. Tankard then checks each app.")
            }
        }
        switch kind {
        case .cancelPassword:
            return String(localized: "Stopping now closes the password dialog, so Homebrew stops \(name) with its own rollback, and nothing after it starts. Tankard then checks what is installed.")
        case .interruptBuild:
            return String(localized: "\(name) is building from source. Stopping now interrupts the build, Homebrew removes the unfinished build, and nothing after it starts.")
        case .waitForBuild:
            return String(localized: "Stop will wait for this build of \(name) to finish, then nothing after it starts. Tankard then checks what is installed.")
        case .hold:
            return String(localized: "\(name) is being changed now and can't be interrupted safely. If you stop, it finishes first, then nothing after it starts. Tankard then checks what is installed.")
        }
    }

    /// The sheet's Stop Now: at once, or after "Stop now?" when brew may be
    /// changing a package.
    ///
    /// 0.9.8: not while the password dialog is up. The dialog is another
    /// process's window at a higher level, so Tankard's confirmation would
    /// sit under it, out of reach. Stop Now there only closes the dialog
    /// (as its own Cancel does; Homebrew rolls the step back), so it goes
    /// straight through.
    public func requestStopNow() {
        if awaitingPassword { confirmingStop = false; stopNow(); return }
        if stopNowNeedsConfirmation { confirmingStop = true } else { stopNow() }
    }

    /// Stop Now has something to stop: a running or waiting step, and
    /// Stop Now has not already been clicked.
    public var canStopNow: Bool { !isFinished && !stopNowRequested }

    /// 0.9.7: the sheet's line for what a stopped step left; nil for a step
    /// that wasn't running at the stop and changed nothing.
    public func stopOutcomeLine(_ item: Item) -> String? {
        guard let outcome = stopOutcomes[item.id] else { return nil }
        if case .unchanged = outcome, !stoppedWhileRunning.contains(item.id) { return nil }
        return Self.stopOutcomeLine(name: item.package.name, outcome: outcome)
    }

    nonisolated static func stopOutcomeLine(name: String, outcome: StopOutcome) -> String {
        switch outcome {
        case .finished(let v):
            return String(localized: "\(name) is now \(v): it was already being changed, so Tankard let it finish.")
        case .notLinked(let v):
            return UnlinkedRollback(packageID: "", name: name, version: v, removed: "").line
        case .unchanged(let v):
            return v.isEmpty ? String(localized: "Stopped before anything changed. \(name) isn't installed.")
                : String(localized: "Stopped before anything changed. \(name) is still \(v).")
        case .partlyInstalled(let v, let receipt):
            if v.isEmpty {
                return String(localized: "\(name) is partly installed: the macOS installer ran, but Homebrew doesn't list it. Run it again to finish it.")
            }
            return receipt == .missing
                ? String(localized: "\(name) is partly installed: Homebrew lists \(v), but the macOS installer's record is missing. Run it again to finish it.")
                : String(localized: "\(name) is partly installed: Homebrew lists \(v), but the macOS installer's record is newer. Run it again to finish it.")
        case .unknown(let v):
            return v.isEmpty ? String(localized: "Tankard couldn't check \(name) after the stop. Run it again if it misbehaves.")
                : String(localized: "\(name): Homebrew lists \(v). Tankard can't confirm the installer finished; run it again if the app misbehaves.")
        case .stillRunning:
            return stillRunningText(name)
        }
    }

    /// The sheet's lines for every stopped step that has one.
    public var stopOutcomeLines: [String] { items.compactMap { stopOutcomeLine($0) } }
}
