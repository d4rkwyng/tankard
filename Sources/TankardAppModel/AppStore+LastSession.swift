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

    /// Quit Anyway: write the marker and hand brew's output on; send nothing.
    /// true: a held install was left running.
    @discardableResult
    func leaveHeldInstallRunning() -> Bool {
        guard let brew = queue.heldBrew else { return false }
        let running = upgrade?.items.filter { $0.state == .running } ?? []
        let entries = running.map { item in
            HeldInstallMarker.Entry(id: item.package.id, name: item.package.name, isCask: item.package.kind == .cask,
                                    before: item.package.installedVersion,
                                    receiptIDs: UpgradeSession.receiptIDs(item.package),
                                    startedAt: upgrade?.itemStartedAt[item.id] ?? deps.now())
        }
        let marker = HeldInstallMarker(brew: brew, packages: entries, savedAt: deps.now())
        settings.defaults.set(marker.encoded(), forKey: HeldInstallMarker.key)
        StreamingProcessRunner.detachForQuit(pids: [brew.pid], log: deps.logURL?.path)
        return true
    }

    /// Tankard waits for the last session's install (starts nothing).
    public var lastSessionInstallBlocks: Bool {
        switch lastSessionInstall {
        case .running, .checking: return true
        case .report, .none: return false
        }
    }

    /// At launch, before anything runs: while the last session's install
    /// still runs (that brew by pid + start time, or Homebrew's lock is
    /// held), wait. Returns the marker to report on once read.
    func waitForLastSessionInstall() async -> HeldInstallMarker? {
        guard let data = settings.defaults.data(forKey: HeldInstallMarker.key) else { return nil }
        guard let marker = HeldInstallMarker.decode(data) else {
            settings.defaults.removeObject(forKey: HeldInstallMarker.key)
            return nil
        }
        let names = marker.packages.map(\.name)
        lastSessionInstall = .running(names)
        let client = try? resolvedClient()
        while marker.brew.isAlive(in: deps.processTable) || (client.flatMap { c in deps.brewLockHeld.map { $0(c) } } ?? false) {
            try? await Task.sleep(for: deps.lastSessionPoll)
        }
        lastSessionInstall = .checking(names)
        return marker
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
            let evidence: ReceiptEvidence
            if !e.isCask { evidence = .notApplicable }
            else if e.receiptIDs.isEmpty { evidence = .noIDs }
            else {
                var mine: [String: ReceiptState] = [:]
                for id in e.receiptIDs { mine[id] = receipts[id] ?? .unreadable }
                evidence = .receipts(mine)
            }
            let outcome = StopTruth.classify(before: e.before, now: found.map { $0[e.id]?.version ?? "" },
                                             evidence: evidence, runStart: e.startedAt, stillRunning: false)
            return UpgradeSession.stopOutcomeLine(name: e.name, outcome: outcome)
        }
        settings.defaults.removeObject(forKey: HeldInstallMarker.key)
        lastSessionInstall = .report(lines)
    }

    public func dismissLastSessionInstall() {
        if case .report = lastSessionInstall { lastSessionInstall = nil }
    }
}
