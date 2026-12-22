import Foundation
import TankardCore

// v0.7 demo: restore points over the demo packages, with one upgrade of each
// kind (can roll back, cleaned up, cask, needed by others), a removed and an
// added package. Memory only; nothing runs until Restore is confirmed, and
// then only through the demo's fake brew.

extension Demo {
    /// FNV-1a of `path`, as a fake device/inode pair. Demo mode never
    /// reads this Mac's Cellar, so identities are hashes of the paths.
    nonisolated static func demoIdentity(_ path: String) -> FileIdentity {
        var hash: UInt64 = 1_469_598_103_934_665_6037
        for b in path.utf8 {
            hash ^= UInt64(b)
            hash = hash &* 1_099_511_628_211
        }
        return FileIdentity(device: 1, inode: hash == 0 ? 1 : hash)
    }

    /// Installed keg versions for `name` in demo `brew info` JSON, plus the
    /// older keg a demo rollback restores. Empty when the formula is absent.
    nonisolated static func demoKegVersions(_ info: Data, name: String) -> [String] {
        guard let root = (try? JSONSerialization.jsonObject(with: info)) as? [String: Any],
              let formulae = root["formulae"] as? [[String: Any]] else { return [] }
        for f in formulae {
            guard f["name"] as? String == name else { continue }
            var versions = (f["installed"] as? [[String: Any]] ?? []).compactMap { $0["version"] as? String }
            if let newest = versions.max(by: { RollbackPolicy.isOlder($0, than: $1) }) {
                let older = olderVersion(newest)
                if older != newest, !versions.contains(older) { versions.append(older) }
            }
            return versions.sorted { RollbackPolicy.isOlder($0, than: $1) }
        }
        return []
    }

    /// Formula name → newest installed version, from demo `brew info` JSON.
    nonisolated static func demoNewestVersions(_ info: Data) -> [String: String] {
        guard let root = (try? JSONSerialization.jsonObject(with: info)) as? [String: Any],
              let formulae = root["formulae"] as? [[String: Any]] else { return [:] }
        var out: [String: String] = [:]
        for f in formulae {
            guard let name = f["name"] as? String else { continue }
            let versions = (f["installed"] as? [[String: Any]] ?? []).compactMap { $0["version"] as? String }
            guard let newest = versions.max(by: { RollbackPolicy.isOlder($0, than: $1) }) else { continue }
            out[name] = newest
        }
        return out
    }

    /// "5.8.3" → "5.8.2" (a plausible older version for the demo).
    nonisolated static func olderVersion(_ v: String) -> String {
        var parts = v.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        for i in parts.indices.reversed() {
            let digits = parts[i].prefix { $0.isNumber }
            if let n = Int(digits), n > 0 {
                parts[i] = String(n - 1) + parts[i].dropFirst(digits.count)
                return parts.joined(separator: ".")
            }
        }
        return v + "-old"
    }

    @MainActor public static func seedRestorePoints(_ store: AppStore, now: Date = Date()) {
        guard var report = store.report else { return }
        let pkgs = report.packages
        let leaves = pkgs.filter { p in
            p.kind == .formula && !p.pinned && p.kegOnly != true && !p.installedVersion.hasPrefix("HEAD")
                && Dependents.of(p, among: pkgs).isEmpty
        }
        let rollBack = leaves.first
        let cleaned = leaves.dropFirst().first
        let cask = pkgs.first { $0.kind == .cask }
        let needed = pkgs.first { $0.kind == .formula && !Dependents.of($0, among: pkgs).isEmpty }
        let added = leaves.dropFirst(2).first

        // The kept old keg (as if "Keep the previous version" was on).
        if let r = rollBack, let i = report.packages.firstIndex(where: { $0.id == r.id }) {
            report.packages[i].installedVersions = [olderVersion(r.installedVersion), r.installedVersion]
            store.report = report
        }

        var point = RestorePoint.capture(pkgs, at: now.addingTimeInterval(-2 * 3600), reason: .upgrade,
                                         note: [rollBack, cleaned, cask, needed].compactMap { $0?.name }.joined(separator: ", "))
        for target in [rollBack, cleaned, cask, needed].compactMap({ $0 }) {
            if let i = point.packages.firstIndex(where: { $0.id == target.id }) {
                point.packages[i].version = olderVersion(target.installedVersion)
            }
        }
        if let a = added { point.packages.removeAll { $0.id == a.id } }
        point.packages.append(RestorePointPackage(id: "formula:homebrew/core/wget", name: "wget", fullName: "wget",
                                                  tap: "homebrew/core", kind: .formula, version: "1.25.0",
                                                  pinned: false, requested: true))
        let older = RestorePoint.capture(pkgs, at: now.addingTimeInterval(-3 * 86400), reason: .autoUpdate, note: "git, sqlite")
        let manual = RestorePoint.capture(pkgs, at: now.addingTimeInterval(-9 * 86400), reason: .manual)
        store.restorePoints.seed([point, older, manual])
    }
}
