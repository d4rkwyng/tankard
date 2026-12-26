import Foundation
import Observation
import TankardCore

// "Wait before upgrading": a new version is held for some days after Tankard
// first saw it. Held as "Skip this version" holds one, so Upgrade All, the
// counts, notifications and auto-update leave it out and a manual upgrade
// still works (`Package.isUpgradeTarget`).

/// When Tankard first saw a version of a package on offer.
public struct FirstSeenVersion: Codable, Sendable, Equatable {
    /// The Homebrew it was offered by: two on one Mac don't share.
    public var prefix: String
    public var id: Package.ID
    public var version: String
    public var seen: Date
}

/// The record of first-seen versions, kept whether or not the setting is on.
@Observable @MainActor
public final class FirstSeenVersions {
    public enum Problem: Equatable, Sendable {
        /// The file can't be read or written: this session's dates are in memory only.
        case notSaved
        /// (Part of) the file was damaged, so those waits started again.
        case restarted
    }
    enum Key {
        static let notSavedSince = "firstSeenNotSavedSince"
        static let restartedAt = "firstSeenRestartedAt"
    }
    /// Versions kept per package, so one that is offered again keeps its date.
    static let maxVersions = 5

    public private(set) var problem: Problem?
    @ObservationIgnored public private(set) var entries: [FirstSeenVersion] = []
    /// The first record of a launch always saves: it replaces what was
    /// damaged, and shows early that the file can't be written.
    @ObservationIgnored private var saved = false
    /// `waitingUntil` added a date that isn't saved yet.
    @ObservationIgnored private var added = false
    @ObservationIgnored private let url: URL?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let write: (Data, URL) throws -> Void

    /// `url` nil: memory only (tests, demo).
    public init(url: URL?, defaults: UserDefaults,
                write: @escaping (Data, URL) throws -> Void = { try $0.write(to: $1, options: .atomic) }, now: Date = Date()) {
        self.url = url
        self.defaults = defaults
        self.write = write
        guard let url else { return }
        var damaged = false
        if case .data(let data) = SafeJSONList.readBytes(url) {
            damaged = (try? StatusReport.jsonDecoder().decode([FirstSeenVersion].self, from: data)) == nil
        }
        let file = SafeJSONList.load(FirstSeenVersion.self, from: url, now: now)
        entries = file.items
        if damaged {
            // What could be read goes back now, or the next launch would find
            // the damage again.
            defaults.set(now, forKey: Key.restartedAt)
            if !file.readFailed { saved = save(to: url) }
        }
        problem = savedProblem(now)
    }

    public nonisolated static var defaultURL: URL {
        HistoryLog.defaultURL.deletingLastPathComponent().appendingPathComponent("first-seen-versions.json")
    }

    /// The version a wait can apply to: nil when none is on offer, or it has
    /// no number to tell a newer one by.
    static func version(_ p: Package) -> String? {
        guard p.upgradeAvailable, let v = p.currentVersion, !v.isEmpty, v != "latest" else { return nil }
        return v
    }

    /// Demo: these dates, without saving.
    public func seed(_ list: [FirstSeenVersion]) { entries = list }

    // MARK: recording

    /// Notes what `packages` (a read of `prefix`'s Homebrew) offers.
    /// `complete`: the read is current and saw every installed package, so
    /// one that isn't in it is gone, and starts again if it comes back.
    public func record(_ packages: [Package], prefix: String, complete: Bool, now: Date) {
        let next = Self.updated(entries, with: packages, prefix: prefix, complete: complete, now: now)
        guard let url, next != entries || !saved else { entries = next; return }
        entries = next
        persist(to: url, now: now) { Self.updated($0, with: packages, prefix: prefix, complete: complete, now: now) }
    }

    /// Saves what `waitingUntil` had to add. A launch from the saved list may
    /// read no Homebrew, and the next launch would start those waits again.
    func saveAdded(now: Date) {
        guard added else { return }
        added = false
        guard let url else { return }
        persist(to: url, now: now) { Self.updated($0, with: [], prefix: "", complete: false, now: now) }
    }

    private func persist(to url: URL, now: Date, merged: ([FirstSeenVersion]) -> [FirstSeenVersion]) {
        // From the file, so another running Tankard's entries stay. A file
        // that can't be read isn't written over.
        saved = false
        if let disk = SafeJSONList.recover(FirstSeenVersion.self, from: url, now: now) {
            entries = merged(entries + disk)
            saved = save(to: url)
        }
        if saved {
            defaults.removeObject(forKey: Key.notSavedSince)
        } else if notSavedSince(now) == nil {
            defaults.set(now, forKey: Key.notSavedSince)
        }
        let p = savedProblem(now)
        if p != problem { problem = p }
    }

    private func save(to url: URL) -> Bool {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let data = try? StatusReport.jsonEncoder().encode(entries) else { return false }
        return (try? write(data, url)) != nil
    }

    /// One entry per version, with its earliest date. A date in the future
    /// (the clock was set back) becomes now, so no wait outlasts its days.
    static func updated(_ entries: [FirstSeenVersion], with packages: [Package], prefix: String, complete: Bool, now: Date) -> [FirstSeenVersion] {
        struct ID: Hashable { var prefix, id: String }
        var seen: [ID: [String: Date]] = [:]
        func note(_ key: ID, _ version: String, _ date: Date) {
            seen[key, default: [:]][version] = min(seen[key]?[version] ?? now, date, now)
        }
        for e in entries { note(ID(prefix: e.prefix, id: e.id), e.version, e.seen) }
        let installed = Set(packages.map(\.id))
        for p in packages {
            // A renamed package takes its dates along.
            for old in p.formerIDs ?? [] where !installed.contains(old) {
                for (v, d) in seen.removeValue(forKey: ID(prefix: prefix, id: old)) ?? [:] { note(ID(prefix: prefix, id: p.id), v, d) }
            }
            if let v = version(p) { note(ID(prefix: prefix, id: p.id), v, now) }
        }
        if complete {
            // One brew couldn't read may be listed under another id.
            let unreadable = Set(packages.filter { $0.unreadable != nil }.map(\.kind.rawValue))
            seen = seen.filter { key, _ in
                key.prefix != prefix || installed.contains(key.id) || unreadable.contains(String(key.id.prefix { $0 != ":" }))
            }
        }
        return seen.flatMap { key, versions in
            versions.map { FirstSeenVersion(prefix: key.prefix, id: key.id, version: $0.key, seen: $0.value) }
                .sorted { ($1.seen, $1.version) < ($0.seen, $0.version) }.prefix(maxVersions)
        }.sorted { ($0.prefix, $0.id, $0.seen, $0.version) < ($1.prefix, $1.id, $1.seen, $1.version) }
    }

    // MARK: waiting

    /// When `p`'s version stops waiting; nil when it doesn't wait. A known
    /// vulnerability in the installed version ends a formula's wait (scans
    /// don't cover casks).
    public func waitingUntil(_ p: Package, prefix: String, days: Int, now: Date) -> Date? {
        guard days > 0, let v = Self.version(p), !(p.kind == .formula && p.isVulnerable) else { return nil }
        var seen = now
        if let i = entries.firstIndex(where: { $0.prefix == prefix && $0.id == p.id && $0.version == v }) {
            if entries[i].seen > now { entries[i].seen = now; added = true; saved = false }
            seen = entries[i].seen
        } else {
            // A saved list, before the first read.
            entries.append(FirstSeenVersion(prefix: prefix, id: p.id, version: v, seen: now))
            added = true
            saved = false
        }
        // Dates that can't be saved start again at each launch. They count
        // from when saving first failed, or a wait would never end.
        if let since = notSavedSince(now) { seen = min(seen, since) }
        let end = seen.addingTimeInterval(Double(days) * 86_400)
        return end > now ? end : nil
    }

    private func notSavedSince(_ now: Date) -> Date? {
        (defaults.object(forKey: Key.notSavedSince) as? Date).map { min($0, now) }
    }

    /// `restarted` is said for as long as the longest wait it can have caused.
    private func savedProblem(_ now: Date) -> Problem? {
        if notSavedSince(now) != nil { return .notSaved }
        guard let at = defaults.object(forKey: Key.restartedAt) as? Date,
              now.timeIntervalSince(at) < Double(UpgradeRulesSettings.waitChoices.max() ?? 0) * 86_400 else { return nil }
        return .restarted
    }
}

/// The words for a wait.
public enum WaitText {
    /// "December 28"
    public static func day(_ d: Date, locale: Locale = .current) -> String {
        d.formatted(Date.FormatStyle(locale: locale).month(.wide).day())
    }

    /// Settings ▸ Upgrades: one choice.
    public static func choice(_ days: Int) -> String {
        days == 0 ? String(localized: "Off") : String(localized: "\(days) days", bundle: L10n.bundle)
    }

    public static func problem(_ p: FirstSeenVersions.Problem) -> String {
        switch p {
        case .notSaved:
            return String(localized: "Tankard can't save when it first saw each version. Waits count from when that began, so some versions may not wait.")
        case .restarted:
            return String(localized: "The record of when each version was first seen was damaged, so some waits started again.")
        }
    }
}

extension AppStore {
    /// Marks the versions still waiting: only what nothing else holds.
    func markWaiting(_ report: StatusReport) -> StatusReport {
        var r = report
        let days = upgradeRules.waitDays, now = deps.now()
        for i in r.packages.indices {
            r.packages[i].waitingUntil = nil
            guard days > 0, r.packages[i].isUpgradeTarget else { continue }
            r.packages[i].waitingUntil = firstSeen.waitingUntil(r.packages[i], prefix: r.host.prefix, days: days, now: now)
        }
        firstSeen.saveAdded(now: now)
        return r
    }

    /// When the first waiting version is due.
    var nextWaitEnd: Date? { packages.compactMap(\.waitingUntil).min() }

    /// Looks again when a wait ends (at least hourly: the clock may be set),
    /// so the counts, the menu bar and the next notification have it.
    func scheduleWaitEnd() {
        waitEndTask?.cancel()
        waitEndTask = nil
        guard let next = nextWaitEnd else { return }
        let seconds = min(max(next.timeIntervalSince(deps.now()), 1), 3600)
        waitEndTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.applyInsights()
        }
    }

    /// Details ▸ Upgrade Now: this one, waiting or not. The plan still shows
    /// for anything else it has to ask.
    public func upgradeNow(_ p: Package) async {
        await requestUpgrade([p], confirmedLeftOut: UpgradePlan.leftOutKeys(packages.filter { $0.id == p.id }))
    }
}

extension UpgradePlan {
    /// Waiting packages `brew upgrade` takes along with `p`: its outdated
    /// dependencies, its outdated dependents, and their dependencies. brew
    /// looks for dependents once, of what it was asked to upgrade, so the
    /// other users of a dependency stay as they are. (An automatic run holds
    /// back for the whole chain: `AutoUpdateSafeMode.dependentHeldByRules`.)
    static func waitingAlong(_ p: Package, graph: DependencyGraph) -> [Package] {
        let users = p.kind == .formula ? graph.dependents(of: p).filter { $0.kind == .formula && $0.upgradeAvailable && !$0.pinned } : []
        var seen: Set<Package.ID> = [p.id]
        return ([p] + users).flatMap { [$0] + UpgradeCompileGraph.dependencyClosure($0, graph: graph).packages }
            .filter { $0.waitingUntil != nil && seen.insert($0.id).inserted }
    }
}

extension Demo {
    /// Demo: the wait is on; every other upgrade was first seen a day ago,
    /// the rest long before.
    @MainActor public static func seedWaiting(_ store: AppStore, days: Int) {
        guard let report = store.report else { return }
        let now = Date()
        store.firstSeen.seed(store.upgradable.enumerated().compactMap { i, p in
            FirstSeenVersions.version(p).map {
                FirstSeenVersion(prefix: report.host.prefix, id: p.id, version: $0, seen: now.addingTimeInterval(i % 2 == 0 ? -86_400 : -90 * 86_400))
            }
        })
        store.upgradeRules.waitDays = days
    }
}
