import Foundation
import TankardCore

/// A rollback that removed the newer version and may not have linked the
/// older one (JSON in the settings' defaults while the restore runs, and
/// after a quit or a crash in the middle of it).
struct UnlinkedRollback: Codable, Equatable, Sendable {
    var packageID: String
    var name: String
    var version: String
    var removed: String

    static let key = "rollbackNotLinked"
}

/// One rollback of a restore: its uninstall and link rows in the session.
struct RollbackChain: Equatable, Sendable {
    var uninstall: UUID
    var link: UUID
    var rollback: UnlinkedRollback
}

extension UnlinkedRollback {
    var line: String {
        String(localized: "\(name) \(version) is installed but not linked, so its commands may not work in Terminal. To link it, run: brew link \(name)")
    }
}

extension AppStore {
    /// Each rollback of `steps` with its rows in the session. `rows` are the
    /// session's packages, one per step, in the steps' order.
    static func rollbackChains(_ steps: [RestoreStep], items: [UpgradeSession.Item]) -> [RollbackChain] {
        let ids = Dictionary(items.map { ($0.package.id, $0.id) }, uniquingKeysWith: { a, _ in a })
        func row(_ s: RestoreStep) -> UUID? { ids[Package.command(s.display).id] }
        return steps.compactMap { s in
            guard s.kind == .rollbackUninstall, let keg = s.keg, let removing = s.removing,
                  let link = steps.first(where: { $0.kind == .rollbackLink && $0.package == s.package }),
                  let u = row(s), let l = row(link) else { return nil }
            return RollbackChain(uninstall: u, link: l,
                                 rollback: UnlinkedRollback(packageID: s.package, name: keg.name, version: keg.version,
                                                            removed: removing))
        }
    }

    /// The session's rollbacks whose newer version is gone and whose older
    /// one isn't linked. `includingRunning`: also one whose uninstall runs
    /// now (what the saved record must hold if Tankard goes away).
    func unlinkedRollbacks(_ session: UpgradeSession, includingRunning: Bool) -> [UnlinkedRollback] {
        let states = Dictionary(session.items.map { ($0.id, $0.state) }, uniquingKeysWith: { a, _ in a })
        let client = try? resolvedClient()
        return session.rollbackChains.filter { c in
            guard states[c.link] != .done else { return false }
            switch states[c.uninstall] {
            case .done: return true
            case .running: return includingRunning
            case .failed, .cancelled:
                // brew may have removed the version before it stopped: the
                // Cellar says. Unreadable: nothing is claimed.
                guard let client, let kegs = client.listKegs?(c.rollback.name) else { return false }
                return kegs.contains(c.rollback.version) && !kegs.contains(c.rollback.removed)
            default: return false
            }
        }.map(\.rollback)
    }

    /// Saved from the moment a rollback's uninstall starts until its link is
    /// done, so a quit or a crash in between is told at the next launch.
    func saveUnlinkedRollbacks(_ session: UpgradeSession) {
        let open = unlinkedRollbacks(session, includingRunning: true)
        if !open.isEmpty, let data = try? JSONEncoder().encode(open) {
            settings.defaults.set(data, forKey: UnlinkedRollback.key)
        } else {
            settings.defaults.removeObject(forKey: UnlinkedRollback.key)
        }
    }

    /// A restore ended: the sheet names what it left unlinked. The record
    /// stays only when Tankard is quitting (nobody reads the sheet).
    func restoreSessionFinished(_ session: UpgradeSession) {
        guard session.action == .restore, !session.rollbackChains.isEmpty else { return }
        session.unlinkedLines = unlinkedRollbacks(session, includingRunning: false).map(\.line)
        if quittingMidRun {
            saveUnlinkedRollbacks(session)
        } else {
            settings.defaults.removeObject(forKey: UnlinkedRollback.key)
        }
    }

    /// After the launch read: what a rollback of the last session left
    /// unlinked and brew still lists that way. A failed read keeps the
    /// record for the next launch, and a partial one what it doesn't list.
    func reportUnlinkedRollbacks() {
        guard let data = settings.defaults.data(forKey: UnlinkedRollback.key) else { return }
        guard let saved = try? JSONDecoder().decode([UnlinkedRollback].self, from: data) else {
            settings.defaults.removeObject(forKey: UnlinkedRollback.key)
            return
        }
        guard let report, error == nil else { return }
        let unread = report.inventoryComplete ? [] : saved.filter { r in !packages.contains { $0.id == r.packageID } }
        if unread.isEmpty {
            settings.defaults.removeObject(forKey: UnlinkedRollback.key)
        } else if unread.count < saved.count, let data = try? JSONEncoder().encode(unread) {
            settings.defaults.set(data, forKey: UnlinkedRollback.key)
        }
        unlinkedRollbackLines = saved.filter { r in
            packages.contains {
                $0.id == r.packageID && $0.installedVersions.contains(r.version) && $0.linked == false && $0.kegOnly != true
            }
        }.map(\.line)
    }

    public func dismissUnlinkedRollbacks() { unlinkedRollbackLines = [] }
}
