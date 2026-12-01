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
    /// waits for brew's lock, or hasn't started; not for actions brew
    /// itself finishes before it stops (an uninstall removes its keg with
    /// interrupts deferred), nor clean up or taps.
    public var stopNowNeedsConfirmation: Bool {
        Self.stopNeedsConfirmation(action: action, running: current != nil && !isFinished,
                                   downloading: download != nil, waitingForLock: lockWait != nil)
    }

    nonisolated static func stopNeedsConfirmation(action: SessionAction, running: Bool, downloading: Bool,
                                                  waitingForLock: Bool) -> Bool {
        guard running, !downloading, !waitingForLock else { return false }
        switch action {
        case .upgrade, .install, .replaceBottle, .restore, .adopt, .replaceApp: return true
        case .uninstall, .cleanup, .autoremove, .tap, .untap: return false
        }
    }

    /// 0.9.7: as far as the sheet can tell, Stop Now would interrupt brew
    /// now (the password dialog is up, or a download runs, and brew's
    /// output hasn't started a package). The runner decides for itself
    /// with the process table; this only picks the confirmation's text.
    public var stopWouldInterrupt: Bool {
        var phase = PhaseDetector()
        for line in commandLines { phase.see(line) }
        return Self.stopWouldInterrupt(phase: phase.phase, awaitingPassword: awaitingPassword, downloading: download != nil)
    }

    nonisolated static func stopWouldInterrupt(phase: BrewPhase, awaitingPassword: Bool, downloading: Bool) -> Bool {
        phase != .installing && (awaitingPassword || downloading)
    }

    /// The confirmation's text, for the running package. 0.9.7: two
    /// versions; neither says Homebrew undoes the step (it doesn't for a
    /// cask or a pkg).
    public var stopNowWarning: String {
        let name = current?.package.name ?? items.first?.package.name ?? ""
        return Self.stopNowWarning(name: name, interrupts: stopWouldInterrupt)
    }

    nonisolated static func stopNowWarning(name: String, interrupts: Bool) -> String {
        interrupts
            ? String(localized: "Nothing has been changed for \(name) yet. Stopping now cancels the download or the password request, and nothing after it starts.")
            : String(localized: "\(name) is being changed now and can't be interrupted safely. If you stop, it finishes first, then nothing after it starts. Tankard then checks what is installed.")
    }

    /// The sheet's Stop Now: at once, or after "Stop now?" when brew may be
    /// changing a package.
    public func requestStopNow() {
        if stopNowNeedsConfirmation { confirmingStop = true } else { stopNow() }
    }

    /// Stop Now has something to stop: a running or waiting step.
    public var canStopNow: Bool { !isFinished && !stoppingNow }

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
