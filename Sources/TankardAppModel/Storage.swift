import Foundation
import Observation
import os
import TankardCore

// Homebrew ▸ Storage…: what uses the space, and what can go. The numbers come
// from `brew info --sizes` (the Size column) for packages and from the disk
// for everything else. What can't be read is said, never counted as zero.

/// One line in a group.
public struct StorageItem: Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var detail = ""
    /// nil: it couldn't be measured.
    public var bytes: Int64?
    /// Part of it couldn't be read, so `bytes` is too low.
    public var partial = false
    /// Clicking selects this package in Installed.
    public var packageID: String?
    /// Show in Finder.
    public var path: String?
    /// The kept copy (`KeptApp.id`), and why it can't be removed now.
    public var keptID: String?
    public var refusal: KeptApps.RemovalRefusal?
    /// No whole app is where this copy came from.
    public var appMissing = false

    public init(id: String, name: String, detail: String = "", bytes: Int64?, partial: Bool = false, packageID: String? = nil,
                path: String? = nil, keptID: String? = nil, refusal: KeptApps.RemovalRefusal? = nil, appMissing: Bool = false) {
        self.id = id
        self.name = name
        self.detail = detail
        self.bytes = bytes
        self.partial = partial
        self.packageID = packageID
        self.path = path
        self.keptID = keptID
        self.refusal = refusal
        self.appMissing = appMissing
    }
}

public struct StorageGroup: Sendable, Equatable, Identifiable {
    public enum Kind: String, Sendable, CaseIterable { case apps, packages, cache, kept, safety }

    public var kind: Kind
    /// Biggest first; what couldn't be measured last.
    public var items: [StorageItem]
    /// Command-line packages: the older versions still installed.
    public var oldVersions: [StorageItem]
    /// The group's own folder couldn't be read.
    public var folderUnreadable: Bool
    public var id: Kind { kind }

    public init(kind: Kind, items: [StorageItem], oldVersions: [StorageItem] = [], folderUnreadable: Bool = false) {
        self.kind = kind
        self.items = items
        self.oldVersions = oldVersions
        self.folderUnreadable = folderUnreadable
    }

    /// nil: nothing in it could be measured.
    public var bytes: Int64? {
        let known = (items + oldVersions).compactMap(\.bytes)
        return known.isEmpty && isPartial ? nil : known.reduce(0, +)
    }
    public var oldBytes: Int64 { oldVersions.compactMap(\.bytes).reduce(0, +) }
    /// Something is missing from `bytes`.
    public var isPartial: Bool { folderUnreadable || (items + oldVersions).contains { $0.bytes == nil || $0.partial } }
}

/// Reads the sizes, off the main actor. Cancelling the caller stops it.
struct StorageMeter: Sendable {
    typealias Measure = @Sendable (_ path: String) throws -> FolderSize?

    var packages: [Package]
    var cellar: String
    var cachePath: @Sendable () async -> String?
    var kept: KeptApps?
    var safetyRoots: [URL]
    var measure: Measure

    func group(_ kind: StorageGroup.Kind) async throws -> StorageGroup {
        switch kind {
        case .apps:
            return StorageGroup(kind: .apps, items: Self.sorted(packages.filter { $0.kind == .cask }.map { Self.item($0, $0.diskBytes) }))
        case .packages:
            return try await Self.offMain { try formulae() }
        case .cache:
            let path = await cachePath()
            return try await Self.offMain { try cache(path) }
        case .kept:
            return try await Self.offMain { try keptCopies() }
        case .safety:
            return try await Self.offMain { try safetyCopies() }
        }
    }

    static func total(_ groups: [StorageGroup]) -> (bytes: Int64, partial: Bool) {
        (groups.compactMap(\.bytes).reduce(0, +), groups.contains(where: \.isPartial))
    }

    private static func offMain(_ work: @escaping @Sendable () throws -> StorageGroup) async throws -> StorageGroup {
        let t = Task.detached(priority: .utility) { try work() }
        return try await withTaskCancellationHandler { try await t.value } onCancel: { t.cancel() }
    }

    static func sorted(_ items: [StorageItem]) -> [StorageItem] {
        items.sorted { a, b in
            let x = a.bytes ?? -1, y = b.bytes ?? -1
            return x == y ? a.name.localizedStandardCompare(b.name) == .orderedAscending : x > y
        }
    }

    private static func item(_ p: Package, _ bytes: Int64?) -> StorageItem {
        StorageItem(id: p.id, name: p.name, detail: p.installedVersion, bytes: bytes, packageID: p.id)
    }

    private func formulae() throws -> StorageGroup {
        var items: [StorageItem] = [], old: [StorageItem] = []
        for p in packages where p.kind == .formula {
            var current = p.diskBytes
            for v in Set(p.installedVersions).subtracting([p.installedVersion]).sorted() {
                // Gone since the list was read: nothing to show.
                guard let s = try measure("\(cellar)/\(p.name)/\(v)") else { continue }
                old.append(StorageItem(id: "\(p.id)@\(v)", name: p.name, detail: v, bytes: s.known, partial: s.unreadable > 0, packageID: p.id))
                current = current.map { max(0, $0 - s.bytes) }
            }
            items.append(Self.item(p, current))
        }
        return StorageGroup(kind: .packages, items: Self.sorted(items), oldVersions: Self.sorted(old))
    }

    private func cache(_ path: String?) throws -> StorageGroup {
        guard let path else { return StorageGroup(kind: .cache, items: [], folderUnreadable: true) }
        guard let s = try measure(path) else { return StorageGroup(kind: .cache, items: []) }
        return StorageGroup(kind: .cache, items: [StorageItem(id: path, name: AppPaths.tildePath(path), bytes: s.known, partial: s.unreadable > 0, path: path)])
    }

    private func keptCopies() throws -> StorageGroup {
        guard let kept else { return StorageGroup(kind: .kept, items: []) }
        let recorded = Dictionary(packages.map { ($0.id, $0.installedVersion) }, uniquingKeysWith: { a, _ in a })
        guard let stored = try? kept.stored(recorded: recorded) else { return StorageGroup(kind: .kept, items: [], folderUnreadable: true) }
        return StorageGroup(kind: .kept, items: Self.sorted(try stored.compactMap { c in
            let folder = c.app == nil ? c.path : (c.path as NSString).deletingLastPathComponent
            guard let s = try measure(folder) else { return nil }
            let name = c.app?.appName ?? (c.isRemnant ? String(localized: "Left from a removal") : String(localized: "A copy Tankard can't read"))
            return StorageItem(id: folder, name: name, detail: c.app?.displayVersion ?? "", bytes: s.known, partial: s.unreadable > 0,
                               path: c.path, keptID: c.app?.id, refusal: c.refusal,
                               appMissing: c.app.map { AppReplaceSafety.info(at: $0.record.appPath) == nil } ?? false)
        }))
    }

    private func safetyCopies() throws -> StorageGroup {
        var items: [StorageItem] = [], unreadable = false
        for root in safetyRoots {
            let names: [String]
            do {
                names = try FileManager.default.contentsOfDirectory(atPath: root.path).filter { !$0.hasPrefix(".") }
            } catch {
                if !SafeJSONList.isMissingFileError(error) { unreadable = true }
                continue
            }
            for name in names {
                let dir = root.appendingPathComponent(name).path
                guard let s = try measure(dir) else { continue }
                let inside = ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).sorted().first { !$0.hasPrefix(".") }
                let path = inside.map { dir + "/" + $0 } ?? dir
                let made = AppReplaceSafety.describe(path)
                items.append(StorageItem(id: dir, name: inside == nil ? String(localized: "An empty copy") : made.appName,
                                         detail: made.made.formatted(date: .abbreviated, time: .omitted), bytes: s.known, partial: s.unreadable > 0, path: path))
            }
        }
        return StorageGroup(kind: .safety, items: Self.sorted(items), folderUnreadable: unreadable)
    }
}

// MARK: size over time

/// The total after one upgrade run.
public struct StorageRecord: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var date: Date
    public var bytes: Int64
    public var automatic: Bool
    /// Something couldn't be read, so `bytes` is too low.
    public var partial: Bool

    public init(id: UUID = UUID(), date: Date, bytes: Int64, automatic: Bool, partial: Bool = false) {
        self.id = id
        self.date = date
        self.bytes = bytes
        self.automatic = automatic
        self.partial = partial
    }
}

/// The last 50 totals, oldest first, in Application Support.
@Observable @MainActor
public final class StorageHistory {
    public nonisolated static let maxRecords = 50
    public private(set) var records: [StorageRecord] = []
    @ObservationIgnored let url: URL?
    @ObservationIgnored let write: (Data, URL) throws -> Void

    /// `url` nil: memory only (tests, demo).
    public init(url: URL?, write: @escaping (Data, URL) throws -> Void = { try $0.write(to: $1, options: .atomic) }) {
        self.url = url
        self.write = write
        if let url { records = Self.trimmed(SafeJSONList.load(StorageRecord.self, from: url).items) }
    }

    private static func trimmed(_ list: [StorageRecord]) -> [StorageRecord] {
        Array(list.sorted { ($0.date, $0.id.uuidString) < ($1.date, $1.id.uuidString) }.suffix(maxRecords))
    }

    public nonisolated static var defaultURL: URL {
        HistoryLog.defaultURL.deletingLastPathComponent().appendingPathComponent("storage-history.json")
    }

    /// Every save starts from the file, so another running Tankard's records
    /// stay, and one that failed to save goes in with the next. A file that
    /// can't be read isn't written over.
    public func record(_ r: StorageRecord) {
        records = Self.trimmed(records + [r])
        guard let url, let disk = SafeJSONList.recover(StorageRecord.self, from: url) else { return }
        let known = Set(records.map(\.id))
        records = Self.trimmed(records + disk.filter { !known.contains($0.id) })
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? StatusReport.jsonEncoder().encode(records) { try? write(data, url) }
    }

    /// Demo: show these without saving.
    public func seed(_ list: [StorageRecord]) { records = Self.trimmed(list) }
}

// MARK: the sheet

@Observable @MainActor
public final class StorageStore {
    /// What Clean Up would free.
    public enum CleanUp: Sendable, Equatable {
        case measuring, nothing, unknown
        /// `oldStay`: "Keep the previous version" is on, so old versions
        /// aren't in it.
        case frees(Int64, oldStay: Bool)
    }

    public internal(set) var isShowing = false
    public internal(set) var isMeasuring = false
    /// What has been measured so far; biggest first once all of it is.
    public internal(set) var groups: [StorageGroup] = []
    public internal(set) var cleanUp: CleanUp = .measuring
    /// The kept copy whose removal waits for a yes.
    public internal(set) var pendingRemoval: StorageItem?
    public internal(set) var isRemoving = false
    public internal(set) var problem: String?
    public let history: StorageHistory

    /// The groups shown with their items.
    public var open: Set<StorageGroup.Kind> = []
    /// Demo mode's copies.
    @ObservationIgnored var demoGroups: [StorageGroup] = []
    /// A finished upgrade run whose total isn't recorded yet.
    struct Run: Equatable { var id = UUID(); var finished: Date; var automatic: Bool }
    @ObservationIgnored var pendingRun: Run?
    @ObservationIgnored var task: Task<Void, Never>?
    @ObservationIgnored var recording: Task<Void, Never>?
    /// Clean Up… was clicked: its sheet opens once this one has closed.
    @ObservationIgnored var opensCleanUp = false

    public init(history: StorageHistory) { self.history = history }

    public var total: (bytes: Int64, partial: Bool) { StorageMeter.total(groups) }

    func stop() {
        task?.cancel()
        recording?.cancel()
    }

    /// Biggest first; a group nothing is known of last.
    func sortGroups() { groups.sort { ($0.bytes ?? -1) > ($1.bytes ?? -1) } }

    func set(_ g: StorageGroup) {
        if let i = groups.firstIndex(where: { $0.kind == g.kind }) { groups[i] = g } else { groups.append(g) }
    }
}
