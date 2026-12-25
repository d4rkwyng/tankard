import Foundation
import TankardCore

// The Storage view's demo: made-up sizes; no folder of this Mac is read.

extension Demo {
    static func folderSize(_ path: String) -> FolderSize? {
        FolderSize(bytes: path.contains("/Cellar/") ? 18_400_000 : 1_310_000_000)
    }

    /// TANKARD_DEMO_STORAGE: an old version, kept copies, a safety copy and a history.
    @MainActor public static func seedStorage(_ store: AppStore, history: Bool = true, now: Date = Date()) {
        if var r = store.report, let i = r.packages.firstIndex(where: { $0.kind == .formula && !$0.installedVersion.hasPrefix("HEAD") }) {
            r.packages[i].installedVersions = [olderVersion(r.packages[i].installedVersion), r.packages[i].installedVersion]
            store.report = r
        }
        func item(_ name: String, _ version: String, _ bytes: Int64?, kept: Bool, _ why: KeptApps.RemovalRefusal? = nil) -> StorageItem {
            StorageItem(id: name, name: name, detail: version, bytes: bytes, path: "/Users/you/\(name).app", keptID: kept ? name : nil, refusal: why)
        }
        store.storage.demoGroups = [
            StorageGroup(kind: .kept, items: [item("Firefox", "144.0.1", 412_000_000, kept: true), item("Signal", "8.38.0", 343_700_000, kept: true, .putBack)]),
            StorageGroup(kind: .safety, items: [item("Rectangle", olderVersion("0.92"), 12_300_000, kept: false)]),
        ]
        store.storage.history.seed((0..<(history ? 14 : 0)).map { n in
            StorageRecord(date: now.addingTimeInterval(Double(n - 14) * 5 * 86400), bytes: 5_230_000_000 + Int64([0, 40, 65, 30, 90, 160, 150, 210, 60, 95, 130, 190, 240, 265][n]) * 1_000_000, automatic: n % 3 == 0)
        })
    }
}
