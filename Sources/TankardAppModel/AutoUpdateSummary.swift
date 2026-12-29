import Foundation
import TankardCore

// The window's card after automatic upgrades: what changed since the user
// last closed it. The Auto-update log keeps every run; this is the one glance.

public struct AutoUpdateSummary: Equatable, Sendable {
    /// The newest run it covers: closing the card marks it, and those before it, as seen.
    public var newest: Date
    /// Names, each once, by its last result.
    public var upgraded: [String]
    public var failed: [String]
    /// What the newest run left out.
    public var skipped: Int

    /// The runs after `seen` (newest first, as the log keeps them). nil when
    /// they upgraded nothing and nothing failed.
    public init?(runs: [AutoUpdateRun], seen: Date) {
        let new = runs.filter { $0.startedAt > seen && !$0.dryRun }.sorted { $0.startedAt < $1.startedAt }
        guard let last = new.last else { return nil }
        // A package that failed one night and worked the next is upgraded.
        var order: [String] = [], result: [String: (name: String, ok: Bool)] = [:]
        for run in new {
            for (items, ok) in [(run.upgraded, true), (run.failed, false)] {
                for i in items {
                    let key = "\(i.isCask)|\(i.name)"
                    if result[key] == nil { order.append(key) }
                    result[key] = (i.name, ok)
                }
            }
        }
        let all = order.compactMap { result[$0] }
        guard !all.isEmpty else { return nil }
        newest = last.startedAt
        upgraded = all.filter(\.ok).map(\.name)
        failed = all.filter { !$0.ok }.map(\.name)
        skipped = last.skipped.count
    }

    public var title: String {
        upgraded.isEmpty ? String(localized: "Auto-update failed")
            : String(localized: "Tankard upgraded \(upgraded.count) packages", bundle: L10n.bundle)
    }

    /// "git, curl and 3 more", "Failed: wireshark-app", "2 skipped (see …)".
    public var lines: [String] {
        var out: [String] = []
        if !upgraded.isEmpty { out.append(Self.names(upgraded, 8)) }
        if !failed.isEmpty { out.append(String(localized: "Failed: ") + Self.names(failed, 8)) }
        if skipped > 0 { out.append(String(localized: "\(skipped) skipped (see the Auto-update log)")) }
        return out
    }

    private static func names(_ list: [String], _ limit: Int) -> String {
        // "and 1 more" takes as much room as the name.
        guard list.count > limit + 1 else { return list.joined(separator: ", ") }
        return list.prefix(limit).joined(separator: ", ") + String(localized: " and \(list.count - limit) more")
    }
}

extension AutoUpdater {
    /// The card, or nil. Not while a run is on: it would change under the reader.
    public var summary: AutoUpdateSummary? {
        guard !isRunning, let seen = settings.summarySeen else { return nil }
        return AutoUpdateSummary(runs: log.runs, seen: seen)
    }

    public func dismissSummary() {
        guard let s = summary else { return }
        settings.summarySeen = s.newest
    }
}
