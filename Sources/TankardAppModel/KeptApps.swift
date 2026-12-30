import Darwin
import Foundation
import os
import TankardCore

// "Keep the previous version after upgrades" for apps (casks).
//
// brew replaces an app in place and keeps nothing of the old one. With the
// setting on, Tankard copies the installed app right before its cask's
// upgrade, checks the copy (`AppReplaceSafety`), and Restore Points can put
// it back. One folder per copy, in Application Support/
// net.mindtricks.tankard/previous-apps/<uuid>/: the app and `copy.json`.
//
// Rules, for every step here:
// - brew starts only after the copy is whole, checked, and its record is on
//   disk. Otherwise that cask's upgrade is held.
// - An older copy is deleted only once the new one is recorded as kept, and
//   that happens only when brew's record moved on and the app on disk is
//   whole and not the copied one. What is on disk decides, not an exit code.
// - Putting back swaps the two apps in one step (`renamex_np`), so the app's
//   place is never empty, and the newer app is deleted last.
// - A put-back in progress has a journal. One that was cut off is reported at
//   the next launch; neither app is deleted then.

private let keptLog = Logger(subsystem: AppPaths.bundleID, category: "previous-apps")

/// What `copy.json` says about a copy.
public struct KeptAppRecord: Codable, Sendable, Equatable, Hashable {
    public enum State: String, Codable, Sendable {
        /// Made for an upgrade whose result isn't known yet.
        case pending
        /// The upgrade didn't clearly work. The copy stays, next to an older one.
        case stranded
        /// The upgrade worked: this is the cask's previous version.
        case kept
    }

    /// `Package.id`: "cask:homebrew/cask/firefox".
    public var packageID: String
    public var token: String
    public var appPath: String
    /// The Homebrew it belongs to.
    public var prefix: String
    /// The version Homebrew had recorded when the copy was made (what a
    /// restore point records too).
    public var version: String
    public var bundleID: String?
    public var shortVersion: String?
    public var bundleVersion: String?
    /// The copy's code signature verified when it was made.
    public var signed: Bool
    public var madeAt: Date
    public var state: State
    /// The Tankard that made it: another one still running settles its own.
    public var owner: ProcessMark
    /// Put back while Homebrew's record said this version.
    public var putBackOver: String?
    /// Put back, and the pin that keeps it hasn't been tried yet.
    public var pinPending: Bool?
}

/// A process, told apart from a later one with the same number.
public struct ProcessMark: Codable, Sendable, Equatable, Hashable {
    public var pid: Int32
    /// Start time, in seconds since 1970 (nil: it couldn't be read).
    public var started: UInt64?

    public static func current() -> ProcessMark { ProcessMark(pid: getpid(), started: startTime(getpid())) }

    /// Another process that is still running.
    var isOtherLiveProcess: Bool {
        guard pid != getpid(), let now = Self.startTime(pid) else { return false }
        return started == nil || started == now
    }

    static func startTime(_ pid: pid_t) -> UInt64? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return info.pbi_start_tvsec
    }
}

/// One copy on disk.
public struct KeptApp: Sendable, Equatable, Hashable, Identifiable {
    /// The folder's name.
    public var id: String
    public var path: String
    public var record: KeptAppRecord
    /// The app in its place now has this copy's identifier and versions.
    public var onDisk = false

    /// "Firefox"
    public var appName: String { KeptApps.appName(record.appPath) }

    /// The version to show: Homebrew's, with the app's own when that says
    /// something else (an app that had updated itself).
    public var displayVersion: String {
        guard let own = record.shortVersion, !own.isEmpty, own != record.bundleVersion || own != record.version else { return record.version }
        let recorded = record.version.split(separator: ",").first.map(String.init) ?? record.version
        if own == recorded || record.bundleVersion == recorded { return record.version }
        if BrewVersion(own).compare(to: BrewVersion(recorded)) == 0 { return record.version }
        return own
    }

    /// Put back, and still the app in place, while Homebrew's record says
    /// `recorded`.
    public func isPutBack(recorded: String) -> Bool {
        onDisk && record.putBackOver == recorded && record.version != recorded
    }
}

/// The steps that touch the disk (tests make each one fail).
public struct KeptAppFiles: Sendable {
    public var copy: @Sendable (_ src: String, _ dest: String, _ clone: Bool) throws -> Void
    /// Exchanges two paths in one step.
    public var swap: @Sendable (_ a: String, _ b: String) throws -> Void
    public var remove: @Sendable (_ path: String) throws -> Void
    /// Replaces the file in one step.
    public var write: @Sendable (_ data: Data, _ url: URL) throws -> Void
    /// Off the main thread only.
    public var signature: @Sendable (_ path: String) -> AppReplaceSafety.CodeSignature
    /// Renames within one folder: needs no space, and is done or not done.
    public var move: @Sendable (_ from: String, _ to: String) throws -> Void = { a, b in
        guard rename(a, b) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
    }

    public static let live = KeptAppFiles(
        copy: { try AppReplaceSafety.copyApp(from: $0, to: $1, clone: $2) },
        swap: { a, b in
            guard renamex_np(a, b, UInt32(RENAME_SWAP)) == 0 else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
        },
        remove: { try FileManager.default.removeItem(atPath: $0) },
        write: { try $0.write(to: $1, options: .atomic) },
        signature: { AppReplaceSafety.codeSignature(at: $0) })
}

public final class KeptApps: Sendable {
    /// What an upgrade asks a copy of.
    public struct Request: Sendable, Equatable {
        public var packageID: String
        public var token: String
        public var appPath: String
        public var prefix: String
        public var version: String
    }

    public enum Prepared: Sendable, Equatable {
        case copied(KeptApp)
        /// A copy of exactly this app was there already (an app that was
        /// put back, or a step that starts again).
        case reused(KeptApp)
        /// No whole app at the path: nothing to copy, the upgrade runs as before.
        case unreadable
    }

    /// Why nothing was put back. The newer app is in its place, untouched.
    public enum PutBackFailure: Error, Sendable, Equatable {
        case appOpen
        case copyDamaged
        case appMissing
        case appChanged
        /// Another app is in its place now (a different bundle ID).
        case otherApp
        case journal(String)
        case stage(String)
        case swap(String)
        /// The older app didn't check out in its place.
        case check
    }

    public enum PutBackOutcome: Sendable, Equatable {
        /// `newerLeftAt`: the newer app couldn't be deleted and is there.
        case done(newerLeftAt: String?)
        case unchanged(PutBackFailure)
        /// The older app is in place but didn't check out, and swapping back
        /// failed. The newer app is at `newerAt`.
        case stuck(newerAt: String, error: String)
    }

    /// A put-back the last Tankard didn't finish.
    public struct Interrupted: Sendable, Equatable {
        public var appName: String
        public var appPath: String
        /// The version in place now (nil: no whole app there).
        public var versionInPlace: String?
        /// The app in place is the older one.
        public var olderInPlace: Bool
        /// The other app, and its version (nil: it isn't whole, or with the
        /// older app in place, its delete had begun).
        public var otherPath: String?
        public var otherVersion: String?
        public var copyPath: String
    }

    struct Journal: Codable, Sendable, Equatable {
        var id: String
        var copyID: String
        var appPath: String
        var newer: Version
        var recorded: String
        var owner: ProcessMark
        /// The older app checked out, and the newer one is being deleted.
        var deleting: Bool?

        struct Version: Codable, Sendable, Equatable {
            var bundleID: String?
            var short: String?
            var build: String?
            init(_ i: AppReplaceSafety.BundleInfo) { (bundleID, short, build) = (i.bundleID, i.shortVersion, i.bundleVersion) }
        }
    }

    public static var defaultRoot: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(AppPaths.bundleID)
            .appendingPathComponent("previous-apps")
    }

    static let recordFile = "copy.json"
    static let journalPrefix = "putback-"
    /// A copy on its way out. Not a UUID, so nothing takes it for a copy.
    static let removedPrefix = "removed-"

    public let root: URL
    private let files: KeptAppFiles
    private let now: @Sendable () -> Date
    private struct Live { var active: Set<String> = []; var touched: Set<String> = []; var removing: Set<String> = [] }
    /// Copies in use by a run or a put-back of this process, and packages a
    /// finished run changed.
    private let live = OSAllocatedUnfairLock(initialState: Live())
    /// One of `prepare` and `settle` at a time.
    private let work = NSLock()

    public init(root: URL = KeptApps.defaultRoot, files: KeptAppFiles = .live, now: @escaping @Sendable () -> Date = { Date() }) {
        self.root = root
        self.files = files
        self.now = now
    }

    static func appName(_ path: String) -> String {
        let file = (path as NSString).lastPathComponent
        return file.lowercased().hasSuffix(".app") ? String(file.dropLast(4)) : file
    }

    // MARK: reading

    /// Every copy with a readable record and a whole app, oldest first.
    public func list() -> [KeptApp] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        return names.compactMap(read).sorted { ($0.record.madeAt, $0.id) < ($1.record.madeAt, $1.id) }
    }

    private func folder(_ id: String) -> URL { root.appendingPathComponent(id) }

    private func read(_ id: String) -> KeptApp? {
        guard UUID(uuidString: id) != nil,
              let data = try? Data(contentsOf: folder(id).appendingPathComponent(Self.recordFile)),
              let record = try? JSONDecoder().decode(KeptAppRecord.self, from: data),
              Self.isAppPath(record.appPath) else { return nil }
        let path = folder(id).appendingPathComponent((record.appPath as NSString).lastPathComponent).path
        guard let info = AppReplaceSafety.info(at: path) else { return nil }
        var app = KeptApp(id: id, path: path, record: record)
        app.onDisk = AppReplaceSafety.info(at: record.appPath) == info
        return app
    }

    static func isAppPath(_ path: String) -> Bool {
        path.hasPrefix("/") && path.lowercased().hasSuffix(".app") && !path.split(separator: "/").contains("..")
    }

    private func save(_ record: KeptAppRecord, in id: String) throws {
        try files.write(try JSONEncoder().encode(record), folder(id).appendingPathComponent(Self.recordFile))
    }

    /// Copies whose upgrade hasn't been settled, or a put-back's journal:
    /// the launch reads brew's status now.
    public var hasUnfinishedWork: Bool {
        list().contains { $0.record.state == .pending } || !journals().isEmpty
    }

    // MARK: before an upgrade

    /// Copies the app and records the copy. Throws when either fails; then
    /// nothing is left behind and the upgrade must not start.
    public func prepare(_ r: Request) throws -> Prepared {
        try work.withLock {
            guard AppReplaceSafety.info(at: r.appPath) != nil, Self.isAppPath(r.appPath) else { return .unreadable }
            sweepCutShortCopies()
            let there = list().filter { $0.record.packageID == r.packageID && $0.record.prefix == r.prefix && $0.record.appPath == r.appPath }
            // Not for a copy of the same app under an older label unless it was
            // put back: an app can keep its version while brew's record moves.
            if let same = there.last(where: { ($0.record.version == r.version || $0.isPutBack(recorded: r.version))
                && !$0.record.owner.isOtherLiveProcess && isWhole($0) && AppReplaceSafety.isReliableCopy($0.path, of: r.appPath) }) {
                _ = live.withLock { $0.active.insert(same.id) }
                return .reused(same)
            }
            let safety = AppReplaceSafety.live(root: root, copy: files.copy, signature: files.signature)
            let path = try safety.backup(r.appPath)
            let dir = (path as NSString).deletingLastPathComponent
            let id = (dir as NSString).lastPathComponent
            do {
                guard let info = AppReplaceSafety.info(at: path) else { throw AppReplaceSafety.BackupError.unreliable }
                let record = KeptAppRecord(packageID: r.packageID, token: r.token, appPath: r.appPath, prefix: r.prefix,
                                           version: r.version, bundleID: info.bundleID, shortVersion: info.shortVersion,
                                           bundleVersion: info.bundleVersion, signed: files.signature(path) == .valid,
                                           madeAt: now(), state: .pending, owner: .current())
                _ = live.withLock { $0.active.insert(id) }
                try save(record, in: id)
                return .copied(KeptApp(id: id, path: path, record: record, onDisk: true))
            } catch {
                _ = live.withLock { $0.active.remove(id) }
                try? files.remove(dir)
                throw error
            }
        }
    }

    /// The copy is what it was when it was made.
    private func isWhole(_ c: KeptApp) -> Bool {
        guard let i = AppReplaceSafety.info(at: c.path) else { return false }
        return i.bundleID == c.record.bundleID && i.shortVersion == c.record.shortVersion && i.bundleVersion == c.record.bundleVersion
            && (!c.record.signed || files.signature(c.path) == .valid)
    }

    /// Copies cut short by a crash a day or more ago (`.copying` is still
    /// there). brew never started for them, so the app itself is untouched.
    private func sweepCutShortCopies() {
        let fm = FileManager.default
        for id in (try? fm.contentsOfDirectory(atPath: root.path)) ?? [] where UUID(uuidString: id) != nil {
            let dir = folder(id), mark = dir.appendingPathComponent(AppReplaceSafety.copyingFile).path
            guard fm.fileExists(atPath: mark), !fm.fileExists(atPath: dir.appendingPathComponent(Self.recordFile).path),
                  let made = AppReplaceSafety.directoryDate(dir.path), now().timeIntervalSince(made) > 86_400 else { continue }
            try? files.remove(dir.path)
        }
    }

    // MARK: after an upgrade

    /// The run is over for these packages: `settle` may decide on their copies.
    public func release(_ packageIDs: Set<String>) {
        let ids = list().filter { packageIDs.contains($0.record.packageID) }.map(\.id)
        live.withLock {
            $0.active.subtract(ids)
            $0.touched.formUnion(packageIDs)
        }
    }

    /// Decides what each finished upgrade's copy is, from brew's record
    /// (`installed`: package id to version, read after the run) and the app
    /// on disk. Returns the copies newly left over from an upgrade that
    /// didn't clearly work.
    public func settle(installed: [String: String], prefix: String) -> [KeptApp] {
        work.withLock {
            var stranded: [KeptApp] = []
            sweepRemoved()
            let touched = live.withLock { l in defer { l.touched = [] }; return l.touched }
            for var c in list() where c.record.prefix == prefix && !isActive(c.id) && !c.record.owner.isOtherLiveProcess {
                if c.record.state == .kept {
                    // A run went over an app that was put back: the mark goes
                    // unless exactly that app is still there.
                    if c.record.putBackOver != nil, touched.contains(c.record.packageID),
                       !(c.onDisk && AppReplaceSafety.isReliableCopy(c.path, of: c.record.appPath)) {
                        c.record.putBackOver = nil
                        try? save(c.record, in: c.id)
                    }
                    continue
                }
                if c.onDisk, AppReplaceSafety.isReliableCopy(c.path, of: c.record.appPath) {
                    // Nothing replaced the app: this isn't a previous version.
                    discard(c)
                    continue
                }
                if upgraded(c, recorded: installed[c.record.packageID]) {
                    c.record.state = .kept
                    // Not recorded: every older copy stays too.
                    guard (try? save(c.record, in: c.id)) != nil else { continue }
                    for old in list() where old.id != c.id && old.record.packageID == c.record.packageID && old.record.prefix == prefix
                        && old.record.madeAt <= c.record.madeAt && !isActive(old.id) && !old.record.owner.isOtherLiveProcess {
                        discard(old)
                    }
                } else if c.record.state == .pending {
                    c.record.state = .stranded
                    if (try? save(c.record, in: c.id)) != nil { stranded.append(c) }
                }
            }
            return stranded
        }
    }

    private func isActive(_ id: String) -> Bool { live.withLock { $0.active.contains(id) } }

    /// brew's record moved on, and a whole app that isn't the copied one,
    /// with a signature as good as the copy's, is in place.
    private func upgraded(_ c: KeptApp, recorded: String?) -> Bool {
        guard let recorded, recorded != c.record.version, AppReplaceSafety.info(at: c.record.appPath) != nil else { return false }
        return AppReplaceSafety.signatureAllowsReplace(appPath: c.record.appPath, backup: c.path, check: files.signature)
    }

    /// The record goes last: a folder cut off halfway is still known.
    private func discard(_ c: KeptApp) {
        do {
            try files.remove(c.path)
            try files.remove(folder(c.id).path)
        } catch {
            keptLog.notice("A previous version of \(c.record.token, privacy: .private) could not be deleted: \(error.localizedDescription, privacy: .private)")
        }
    }

    // MARK: removing one

    /// Why a copy can't be removed now.
    public enum RemovalRefusal: Sendable, Equatable {
        /// An upgrade or a put-back is using it, or its result isn't known yet.
        case inUse
        /// A put-back was cut off, and both apps are still there.
        case unfinishedPutBack
        /// Its app was put back and is the one in place.
        case putBack
        /// It isn't there any more.
        case gone
    }

    public enum RemovalOutcome: Sendable, Equatable {
        case removed
        case refused(RemovalRefusal)
        /// Nothing changed.
        case failed(String)
        /// It is no longer kept, but some of its files are still at `leftAt`.
        case partly(leftAt: String, error: String)
    }

    /// A folder in `root`, for the Storage view. `app` nil: its record or its
    /// app can't be read, or it is what a removal left.
    public struct Stored: Sendable, Equatable {
        public var path: String
        public var app: KeptApp?
        public var refusal: RemovalRefusal?
        /// Left by a removal that couldn't delete everything.
        public var isRemnant = false
    }

    /// Throws when the folder is there and can't be read.
    public func stored(recorded: [String: String]) throws -> [Stored] {
        let names: [String]
        do {
            names = try FileManager.default.contentsOfDirectory(atPath: root.path)
        } catch where SafeJSONList.isMissingFileError(error) {
            return []
        }
        return names.sorted().compactMap { name in
            let path = folder(name).path
            if name.hasPrefix(Self.removedPrefix) { return Stored(path: path, app: nil, isRemnant: true) }
            guard UUID(uuidString: name) != nil else { return nil }
            guard let c = read(name) else { return Stored(path: path, app: nil) }
            return Stored(path: c.path, app: c, refusal: isActive(name) ? .inUse : refusal(c, recorded: recorded[c.record.packageID]))
        }
    }

    private func refusal(_ c: KeptApp, recorded: String?) -> RemovalRefusal? {
        if c.record.state == .pending || c.record.owner.isOtherLiveProcess { return .inUse }
        // The leftover app may have been moved away since the launch.
        let open = journals().contains { j in
            j.copyID == c.id && (j.owner == .current() || j.owner.isOtherLiveProcess || AppReplaceSafety.info(at: j.appPath) == nil
                || (try? FileManager.default.attributesOfItem(atPath: Self.stagedPath(appPath: j.appPath, id: j.id))) != nil)
        }
        if open { return .unfinishedPutBack }
        // The list says which version is really there from this copy. A record
        // that isn't known counts as moved on.
        return c.onDisk && c.record.putBackOver != nil && recorded != c.record.version ? .putBack : nil
    }

    public func remove(_ id: String, recorded: String?) -> RemovalOutcome {
        work.withLock {
            guard let c = read(id) else { return .refused(.gone) }
            // From here no put-back can start on it.
            let claimed = live.withLock { l in l.active.contains(id) ? false : l.removing.insert(id).inserted }
            guard claimed else { return .refused(.inUse) }
            defer { _ = live.withLock { $0.removing.remove(id) } }
            if let why = refusal(c, recorded: recorded) { return .refused(why) }
            // Renamed first: half a copy is never taken for one, and a full
            // disk doesn't matter.
            let gone = folder(Self.removedPrefix + id).path
            do {
                try files.move(folder(id).path, gone)
            } catch {
                return .failed(error.localizedDescription)
            }
            do {
                try files.remove(gone)
            } catch {
                return .partly(leftAt: gone, error: error.localizedDescription)
            }
            return .removed
        }
    }

    /// What a removal couldn't delete, or was cut off before.
    private func sweepRemoved() {
        for name in (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? [] where name.hasPrefix(Self.removedPrefix) {
            try? files.remove(folder(name).path)
        }
    }

    // MARK: putting back

    /// Where the older app is staged and the newer one waits: next to the
    /// app, with a name that says whose it is, visible in Finder.
    static func stagedPath(appPath: String, id: String) -> String {
        let dir = (appPath as NSString).deletingLastPathComponent
        return (dir as NSString).appendingPathComponent("\(appName(appPath)) (Tankard \(id.prefix(8))).app")
    }

    private func journalURL(_ id: String) -> URL { root.appendingPathComponent("\(Self.journalPrefix)\(id).json") }

    private func journals() -> [Journal] {
        ((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []).compactMap { name in
            guard name.hasPrefix(Self.journalPrefix), let d = try? Data(contentsOf: root.appendingPathComponent(name)),
                  let j = try? JSONDecoder().decode(Journal.self, from: d), UUID(uuidString: j.id) != nil,
                  journalURL(j.id).lastPathComponent == name, Self.isAppPath(j.appPath) else { return nil }
            return j
        }.sorted { $0.id < $1.id }
    }

    /// Puts `copy` in the place of the app Homebrew installed (`recorded`).
    /// `isOpen` is asked right before the apps change places, and after.
    public func putBack(_ copy: KeptApp, recorded: String, isOpen: @escaping @Sendable () async -> Bool) async -> PutBackOutcome {
        // `settle` deletes older copies: not one that is claimed here, and
        // none is claimed while it works.
        let claimed = work.withLock {
            live.withLock { l in
                guard !l.removing.contains(copy.id) else { return false }
                l.active.insert(copy.id)
                return true
            }
        }
        guard claimed else { return .unchanged(.copyDamaged) }
        defer { _ = live.withLock { $0.active.remove(copy.id) } }
        let appPath = copy.record.appPath
        guard isWhole(copy) else { return .unchanged(.copyDamaged) }
        guard let newer = AppReplaceSafety.info(at: appPath) else { return .unchanged(.appMissing) }
        // What is in place is deleted at the end: never an app that isn't this one.
        if let own = copy.record.bundleID, newer.bundleID?.caseInsensitiveCompare(own) != .orderedSame {
            return .unchanged(.otherApp)
        }
        if await isOpen() { return .unchanged(.appOpen) }

        let id = UUID().uuidString
        let staged = Self.stagedPath(appPath: appPath, id: id), journal = journalURL(id)
        // Undoes the preparation. The staged app is only another copy of the
        // kept one; the journal stays while it does, so it gets reported.
        @Sendable func undo() {
            if (try? FileManager.default.attributesOfItem(atPath: staged)) != nil {
                guard (try? files.remove(staged)) != nil else { return }
            }
            try? files.remove(journal.path)
        }
        var j = Journal(id: id, copyID: copy.id, appPath: appPath, newer: .init(newer), recorded: recorded, owner: .current())
        do {
            try files.write(try JSONEncoder().encode(j), journal)
        } catch {
            return .unchanged(.journal(error.localizedDescription))
        }
        do {
            let clone = AppReplaceSafety.sameVolume(copy.path, (appPath as NSString).deletingLastPathComponent)
            try files.copy(copy.path, staged, clone)
        } catch {
            undo()
            return .unchanged(.stage(error.localizedDescription))
        }
        guard AppReplaceSafety.isReliableCopy(staged, of: copy.path) else {
            undo()
            return .unchanged(.copyDamaged)
        }
        // Checking a big app takes a while: look again.
        guard AppReplaceSafety.info(at: appPath) == newer else {
            undo()
            return .unchanged(.appChanged)
        }
        if await isOpen() {
            undo()
            return .unchanged(.appOpen)
        }
        do {
            try files.swap(staged, appPath)
        } catch {
            undo()
            return .unchanged(.swap(error.localizedDescription))
        }
        // The older app is in place, the newer one at `staged`.
        var failure: PutBackFailure?
        if !AppReplaceSafety.isReliableCopy(appPath, of: copy.path) || (copy.record.signed && files.signature(appPath) != .valid) {
            failure = .check
        } else if await isOpen() {
            failure = .appOpen
        } else {
            var record = copy.record
            record.putBackOver = recorded
            record.pinPending = true
            // One left from an upgrade that went wrong: it is a previous
            // version now, and stays although the app in place equals it.
            if record.state == .stranded { record.state = .kept }
            do { try save(record, in: copy.id) } catch { failure = .journal(error.localizedDescription) }
        }
        if let failure {
            do {
                try files.swap(staged, appPath)
            } catch {
                return .stuck(newerAt: staged, error: error.localizedDescription)
            }
            // Only the staged copy goes, never what isn't one.
            if AppReplaceSafety.info(at: appPath) == newer, await !isOpen() { undo() }
            return .unchanged(failure)
        }
        do {
            // First, so what a cut-off delete leaves isn't taken for an app.
            j.deleting = true
            try files.write(try JSONEncoder().encode(j), journal)
            try files.remove(staged)
        } catch {
            return .done(newerLeftAt: staged)
        }
        try? files.remove(journal.path)
        return .done(newerLeftAt: nil)
    }

    /// The pin after a put-back was tried, or the user was told it is missing.
    public func pinSettled(_ id: String) {
        work.withLock {
            guard var c = read(id), c.record.pinPending != nil else { return }
            c.record.pinPending = nil
            try? save(c.record, in: id)
        }
    }

    /// Put-backs that were cut off, from what is on disk now. Deletes no
    /// app; a journal with nothing left to report goes.
    public func interrupted() -> [Interrupted] {
        journals().compactMap { j in
            guard j.owner != .current(), !j.owner.isOtherLiveProcess else { return nil }
            let staged = Self.stagedPath(appPath: j.appPath, id: j.id)
            let inPlace = AppReplaceSafety.info(at: j.appPath)
            let stagedThere = (try? FileManager.default.attributesOfItem(atPath: staged)) != nil
            var copy = read(j.copyID)
            if !stagedThere, inPlace != nil {
                try? files.remove(journalURL(j.id).path)
                return nil
            }
            // In place, but cut off before that was recorded.
            let older = copy?.onDisk == true && inPlace.map(Journal.Version.init) != j.newer
            if older, copy?.record.putBackOver == nil {
                copy?.record.putBackOver = j.recorded
                copy?.record.pinPending = true
                if copy?.record.state == .stranded { copy?.record.state = .kept }
                if let copy { try? save(copy.record, in: copy.id) }
            }
            let other = stagedThere ? AppReplaceSafety.info(at: staged).flatMap { isUsable($0, at: staged, j, copy) ? $0 : nil } : nil
            return Interrupted(appName: Self.appName(j.appPath), appPath: j.appPath,
                               versionInPlace: inPlace.map(Self.versionText), olderInPlace: older,
                               otherPath: stagedThere ? staged : nil, otherVersion: other.map(Self.versionText),
                               copyPath: copy?.path ?? folder(j.copyID).path)
        }
    }

    /// Half an app can still have its Info.plist and program. The older app
    /// counts when it is all of the copy, the newer one until its delete began.
    private func isUsable(_ info: AppReplaceSafety.BundleInfo, at staged: String, _ j: Journal, _ copy: KeptApp?) -> Bool {
        if j.deleting == true { return false }
        if let copy, AppReplaceSafety.isReliableCopy(staged, of: copy.path) { return true }
        // Of the same version, half of the copy can't be told from the newer app.
        return Journal.Version(info) == j.newer && copy.flatMap { AppReplaceSafety.info(at: $0.path) } != info
    }

    private static func versionText(_ i: AppReplaceSafety.BundleInfo) -> String { i.shortVersion ?? i.bundleVersion ?? "?" }
}
