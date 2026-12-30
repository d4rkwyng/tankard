import Foundation

/// 0.9.7: what a stopped package really is afterwards (scratch
/// tankard-stopnow-design.md section 4). Read once brew and its whole
/// process group are gone: brew's installed version (a fresh `brew info`)
/// and, for a cask with `uninstall pkgutil:` ids, the macOS installer's
/// receipts. Receipt-based: the files a pkg lays down are not compared, so a
/// pkg cask without receipt ids is never called clean.
public enum StopOutcome: Sendable, Equatable {
    /// brew records the new version.
    case finished(version: String)
    /// The new version is installed, but brew didn't link it.
    case notLinked(version: String)
    /// brew records what was there before, and no receipt says otherwise.
    /// `version` is empty when the package isn't installed.
    case unchanged(version: String)
    /// brew's record and the installer's disagree.
    case partlyInstalled(version: String, receipt: ReceiptMismatch)
    /// Can't tell (no receipt ids for a cask brew still lists at its old
    /// version, or a read failed).
    case unknown(version: String)
    /// Something brew started still runs (the soft limit passed).
    case stillRunning
}

public enum ReceiptMismatch: Sendable, Equatable {
    /// A receipt the cask names is gone (S0-c3, the S0-e window).
    case missing
    /// The installer wrote a receipt during this run, but brew still lists
    /// the old version.
    case newer
}

/// One receipt, from `pkgutil --pkg-info <id>`.
public enum ReceiptState: Sendable, Equatable {
    case absent
    case present(installTime: Date?)
    case unreadable
}

/// What there is besides brew's version to judge a package by.
public enum ReceiptEvidence: Sendable, Equatable {
    /// A formula: brew's version is the whole record.
    case notApplicable
    /// The step never started: nothing could have changed.
    case notStarted
    /// A cask whose `uninstall` stanza names no plain receipt id.
    case noIDs
    /// Receipt id -> state.
    case receipts([String: ReceiptState])
}

public enum StopTruth {
    /// The outcome. `before`: the version when the run began ("" when not
    /// installed); `now`: brew's version after the stop ("" when not
    /// installed; nil when the read failed); `runStart`: when the step
    /// started (a receipt written at or after it is this run's).
    public static func classify(before: String, now: String?, evidence: ReceiptEvidence,
                                runStart: Date, stillRunning: Bool) -> StopOutcome {
        if stillRunning { return .stillRunning }
        guard let now else { return .unknown(version: before) }
        let changed = now != before
        switch evidence {
        case .notApplicable, .notStarted:
            return changed ? .finished(version: now) : .unchanged(version: now)
        case .noIDs:
            // brew writes the new version only once the upgrade succeeded
            // (cask/upgrade.rb:548, Tab.write after finalize_upgrade). The
            // old version can mean unchanged or half upgraded (an Interrupt
            // skips the rollback): without receipts, unknown.
            return changed ? .finished(version: now) : .unknown(version: now)
        case .receipts(let receipts):
            let states = Array(receipts.values)
            if states.contains(.unreadable) { return .unknown(version: now) }
            let start = floor(runStart.timeIntervalSince1970)
            let fresh = states.contains { state in
                if case .present(let t?) = state { return t.timeIntervalSince1970 >= start }
                return false
            }
            if before.isEmpty && now.isEmpty {
                // Wasn't installed and still isn't: only a receipt from
                // this run says the installer got somewhere.
                return fresh ? .partlyInstalled(version: now, receipt: .newer) : .unchanged(version: now)
            }
            if states.contains(.absent) { return .partlyInstalled(version: now, receipt: .missing) }
            if !changed && fresh { return .partlyInstalled(version: now, receipt: .newer) }
            return changed ? .finished(version: now) : .unchanged(version: now)
        }
    }

    /// `pkgutil --pkg-info <id>`'s answer: exit 1 with "No receipt for …"
    /// is absent; exit 0 is present, with `install-time:` (epoch seconds)
    /// when it is there; anything else can't be read.
    public static func receipt(exitCode: Int32, output: String) -> ReceiptState {
        if exitCode == 1 && output.contains("No receipt") { return .absent }
        guard exitCode == 0 else { return .unreadable }
        for line in output.split(whereSeparator: \.isNewline) where line.hasPrefix("install-time:") {
            let v = line.dropFirst("install-time:".count).trimmingCharacters(in: .whitespaces)
            if let secs = TimeInterval(v) { return .present(installTime: Date(timeIntervalSince1970: secs)) }
        }
        return .present(installTime: nil)
    }

    /// Reads each receipt (`pkgutil --pkg-info`, unprivileged, tens of ms).
    public static func readReceipts(_ ids: [String], runner: CommandRunning = ProcessRunner()) async -> [String: ReceiptState] {
        var out: [String: ReceiptState] = [:]
        for id in Set(ids) {
            guard let r = try? await runner.run(PkgReceipts.pkgutil, ["--pkg-info", id], environment: [:]) else {
                out[id] = .unreadable
                continue
            }
            out[id] = receipt(exitCode: r.exitCode, output: r.stdoutString + r.stderrString)
        }
        return out
    }
}
