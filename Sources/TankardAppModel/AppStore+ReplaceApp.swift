import AskpassSupport
import Foundation
import os
import Security
import TankardCore

// 0.8.10: Adopt Apps' "Replace with Homebrew's Version". brew's --adopt
// refuses an app whose version differs from the cask's (moved.rb: "the
// existing app is different from the one being installed"). For an app
// OLDER than the cask (`AdoptReplace`), with a sure match
// (`AdoptStore.offersReplace`), Tankard offers `brew install --cask --force
// <token>`: brew deletes the app that is there and installs the cask's
// version in its place. Nothing in ~/Library is touched.
//
// The app must be closed: Tankard asks the user to quit it and checks again
// right before starting; it never quits or kills it. brew --force deletes
// the old app before moving the new one in and, when a later step fails,
// takes the new one away again (cask/installer.rb's revert), so a failure
// past that point would leave no app at all. So Tankard first copies the
// app aside (`AppReplaceSafety`; a clone on APFS) and, when brew fails and
// the app is gone or only partly there, puts the copy back. A run that
// reaches the end deletes the `.origin` record. A copy that is kept is made
// in Application Support. At the next launch, copies there, and any older
// copies still under Caches, are only listed (one notice); nothing is moved.

/// What the plan sheet shows and the run uses.
public struct ReplaceAppPlan: Sendable, Equatable, Identifiable {
    public var token: String
    public var qualifiedName: String
    public var appName: String
    public var appPath: String
    public var bundleID: String?
    public var installedVersion: String
    public var caskVersion: String
    /// The app's CFBundleVersion at the scan (nil: none).
    public var bundleVersion: String?
    public var id: String { appPath }

    public init(token: String, qualifiedName: String, appName: String, appPath: String, bundleID: String?,
                installedVersion: String, caskVersion: String, bundleVersion: String? = nil) {
        self.token = token
        self.qualifiedName = qualifiedName
        self.appName = appName
        self.appPath = appPath
        self.bundleID = bundleID
        self.installedVersion = installedVersion
        self.caskVersion = caskVersion
        self.bundleVersion = bundleVersion
    }

    /// 0.8.10: why the app on disk, read again right before the copy, is no
    /// longer the one the plan was made for (nil: it still is). `now` nil:
    /// its Info.plist can't be read.
    public func changedNote(now: AppReplaceSafety.BundleInfo?) -> String? {
        guard let now else {
            return String(localized: "Tankard couldn't read \(appName)'s version at \(appPath), so it didn't replace it.")
        }
        func same(_ a: String?, _ b: String?) -> Bool {
            (a?.trimmingCharacters(in: .whitespaces) ?? "") == (b?.trimmingCharacters(in: .whitespaces) ?? "")
        }
        let unchanged = same(now.shortVersion, installedVersion) && same(now.bundleVersion, bundleVersion)
            && (bundleID == nil || same(now.bundleID?.lowercased(), bundleID?.lowercased()))
        let still: Bool
        if case .update = AdoptReplace.eligibility(installed: now.shortVersion ?? "", cask: caskVersion,
                                                   bundleVersion: now.bundleVersion) {
            still = true
        } else {
            still = false
        }
        if unchanged && still { return nil }
        let v = now.shortVersion ?? now.bundleVersion ?? "?"
        return String(localized: "\(appName) changed since the scan (it is now version \(v)), so Tankard didn't replace it. Scan Again to see what Homebrew can do with it.")
    }

    public var arguments: [String] { AdoptCommands.replaceArguments(qualifiedName: qualifiedName) }
    public var command: String { BrewCommands.display(arguments) }

    /// The session row: the cask, as it will be once installed.
    public func asPackage() -> Package {
        var p = Package.command(token)
        p.id = "cask:\(qualifiedName)"
        p.kind = .cask
        p.name = token
        p.fullName = token
        p.tap = qualifiedName.split(separator: "/").count == 3 ? qualifiedName.split(separator: "/").prefix(2).joined(separator: "/") : nil
        p.status = .cask
        p.desc = appPath
        p.installedVersion = installedVersion
        p.currentVersion = caskVersion
        return p
    }

    /// Whether the app is open: the same path, or the same bundle id.
    public func isRunning(in running: [RunningApp]) -> Bool {
        let path = (appPath as NSString).standardizingPath
        let id = bundleID?.lowercased()
        return running.contains { r in
            if let p = r.path, (p as NSString).standardizingPath == path { return true }
            if let id, !id.isEmpty, r.bundleID?.lowercased() == id { return true }
            return false
        }
    }

    /// The sheet's lines, in order.
    public var planLines: [String] {
        [
            String(localized: "Homebrew downloads \(token) \(caskVersion) and puts it in place of the app at \(appPath)."),
            String(localized: "Your settings and data in ~/Library are not touched."),
            String(localized: "From now on Homebrew manages this app: brew upgrade updates it, and uninstalling the cask deletes it."),
            String(localized: "If brew fails, the app is left as it was."),
        ]
    }

    /// "Quit it first", while it is open.
    public var runningNote: String {
        String(localized: "\(appName) is open. Quit it first, then click Check Again. Tankard doesn't quit it for you.")
    }
}

/// The copy of the app kept while brew replaces it.
public struct AppReplaceSafety: Sendable {
    /// What happened to the app after the run.
    public enum Outcome: Sendable, Equatable {
        /// brew finished and the app at the path is the cask's version (or
        /// brew never started): the copy is deleted.
        case discarded
        /// brew failed and the app was gone: the copy is back in its place.
        case restored
        /// brew failed and left something at the path that isn't the app
        /// (a half-deleted bundle, another app): that was moved to
        /// `partial` and the copy put back.
        case restoredMovingAside(partial: String)
        /// brew failed (or, after exit 0, its app isn't the cask's version)
        /// and the app at the path is whole but is not the cask's version:
        /// it stays, and so does the copy, at `backup`.
        case kept(backup: String)
        /// brew failed and the app at the path is a whole app of the cask's
        /// version, and its signature verifies (or both it and the copy are
        /// unsigned): brew did replace it. The copy stays, because the run
        /// failed. Not deleted.
        case replacedDespiteError(backup: String)
        /// brew failed and the app looks like the cask's version, but its
        /// signature does not verify, or it is unsigned and the copy was
        /// signed. The copy stays. The run stays a failure.
        case incomplete(backup: String)
        /// The copy couldn't be put back; it is still at this path.
        case restoreFailed(backup: String, error: String)
    }

    /// An app's Info.plist, as far as the replace checks need it.
    public struct BundleInfo: Sendable, Equatable {
        public var bundleID: String?
        public var shortVersion: String?
        public var bundleVersion: String?
        public init(bundleID: String?, shortVersion: String?, bundleVersion: String?) {
            self.bundleID = bundleID
            self.shortVersion = shortVersion
            self.bundleVersion = bundleVersion
        }
    }

    /// Copies the app aside. Returns the copy's path.
    public var backup: @Sendable (_ appPath: String) throws -> String
    /// After the run: `succeeded` is brew's exit, `caskVersion` the version
    /// the cask installs. The signature read, when there is one, is awaited
    /// off the main actor.
    public var finish: @Sendable (_ appPath: String, _ backup: String, _ succeeded: Bool, _ caskVersion: String) async -> Outcome
    /// brew never started: the copy is deleted (the app wasn't touched).
    public var discard: @Sendable (_ backup: String) -> Void
    /// Copies an earlier run left behind (Tankard quit or crashed while brew
    /// ran, or a finished run kept the copy). Only listed: never moved or
    /// deleted. Each may be the only copy of the user's app.
    public var leftovers: @Sendable () -> [String]
    /// Reads the app's Info.plist (nil: it can't be read). nil: no check
    /// (tests, demo).
    public var readApp: (@Sendable (_ appPath: String) -> BundleInfo?)?
    /// The folders the copies are in, for the Storage view.
    public var roots: [URL] = []

    public init(backup: @escaping @Sendable (String) throws -> String,
                finish: @escaping @Sendable (String, String, Bool, String) async -> Outcome,
                discard: @escaping @Sendable (String) -> Void = { _ in },
                leftovers: @escaping @Sendable () -> [String] = { [] },
                readApp: (@Sendable (String) -> BundleInfo?)? = nil) {
        self.backup = backup
        self.finish = finish
        self.discard = discard
        self.leftovers = leftovers
        self.readApp = readApp
    }

    /// ~/Library/Application Support/net.mindtricks.tankard/replace-backup.
    /// Kept copies live here: cleaner apps empty ~/Library/Caches.
    public static var defaultRoot: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(AppPaths.bundleID)
            .appendingPathComponent("replace-backup")
    }

    /// Where copies lived before 0.8.10. Listed at launch. Never moved or deleted.
    public static var legacyCachesRoot: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(AppPaths.bundleID)
            .appendingPathComponent("replace-backup")
    }

    /// Next to each copy: the path it was copied from. Deleted when the run
    /// reaches finishLive. A crash before that leaves the file; launch may
    /// log its text and never uses it as a path.
    static let originFile = ".origin"
    /// Beside a copy while it is being made and checked; removed once it is
    /// whole. Still there at a launch: the copy was cut short.
    static let copyingFile = ".copying"

    /// The copies under `root` (<uuid>/<name>.app), sorted. Reads only.
    public static func leftoverCopies(root: URL) -> [String] {
        leftoverCopies(roots: [root])
    }

    /// The copies under each root, sorted together. Reads only. A missing
    /// folder contributes nothing.
    public static func leftoverCopies(roots: [URL]) -> [String] {
        let fm = FileManager.default
        var found: [String] = []
        for root in roots {
            guard let dirs = try? fm.contentsOfDirectory(atPath: root.path) else { continue }
            for d in dirs where !d.hasPrefix(".") {
                let dir = root.appendingPathComponent(d)
                guard let items = try? fm.contentsOfDirectory(atPath: dir.path) else { continue }
                found += items.filter { !$0.hasPrefix(".") }.map { dir.appendingPathComponent($0).path }
            }
        }
        return found.sorted()
    }

    /// True when both paths are on one volume, so an APFS clone can share
    /// the app's data. False when either path cannot be read: the caller
    /// then makes a plain copy.
    static func sameVolume(_ a: String, _ b: String) -> Bool {
        var sa = statfs()
        var sb = statfs()
        guard statfs(a, &sa) == 0, statfs(b, &sb) == 0 else { return false }
        return sa.f_fsid.val.0 == sb.f_fsid.val.0 && sa.f_fsid.val.1 == sb.f_fsid.val.1
    }

    /// Copies an app bundle. `clone` asks APFS to share the data (same
    /// volume only). Without it, the bytes are copied.
    ///
    /// `COPYFILE_NOFOLLOW_SRC` is always on. `COPYFILE_CLONE` implies it,
    /// and the plain copy must have it too: a framework's `Versions/Current`
    /// (and `Headers`, `Resources`) are symlinks. Following them writes a
    /// different tree, and the copy no longer matches the signature.
    static func copyApp(from src: String, to dest: String, clone: Bool) throws {
        var flags = copyfile_flags_t(COPYFILE_ALL | COPYFILE_RECURSIVE | COPYFILE_NOFOLLOW_SRC)
        if clone { flags |= copyfile_flags_t(COPYFILE_CLONE) }
        guard copyfile(src, dest, nil, flags) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
    }

    /// The copy is not a whole bundle matching the source. Brew does not run.
    enum BackupError: Error, Sendable, Equatable {
        case unreliable
        /// More than `maxTreeEntries` files, directories or symlinks. The
        /// copy was not compared, so it is not trusted.
        case tooLarge
    }

    /// How many files, directories and symlinks the safety-copy check will
    /// compare. Past this the copy is not trusted and brew does not run.
    public static let maxTreeEntries = 200_000

    /// A copy can stand in for the app. Both paths are whole bundles
    /// (`found(at:)`) with the same bundle id and versions, and the same
    /// tree. The walk uses `lstat` and does not follow symlinks: the same
    /// relative paths, the same type at each path, the same size for a
    /// regular file, and the same target for a symlink. When the source's
    /// code signature verifies, the copy's must verify too.
    ///
    /// `entryLimit` defaults to `maxTreeEntries`. A larger tree is not
    /// reliable (`BackupError.tooLarge` from `backup`): brew does not run.
    ///
    /// The comparison runs off the main thread. `startReplace` already
    /// calls `backup` on a detached task. A caller that is on the main
    /// thread is hopped off before the walk and the signature check.
    static func isReliableCopy(_ dest: String, of src: String, entryLimit: Int = maxTreeEntries) -> Bool {
        copyVerdict(dest, of: src, entryLimit: entryLimit) == .reliable
    }

    private enum CopyVerdict: Sendable, Equatable {
        case reliable
        case unreliable
        case tooLarge
    }

    private static func copyVerdict(_ dest: String, of src: String, entryLimit: Int) -> CopyVerdict {
        if !Thread.isMainThread {
            return copyVerdictOffMain(dest, of: src, entryLimit: entryLimit)
        }
        return OffMain.run { copyVerdictOffMain(dest, of: src, entryLimit: entryLimit) }
    }

    private static func copyVerdictOffMain(_ dest: String, of src: String, entryLimit: Int) -> CopyVerdict {
        OffMain.assertOffMain("AppReplaceSafety.copyVerdict")
        guard case .bundle(let srcInfo, _) = found(at: src),
              case .bundle(let dstInfo, _) = found(at: dest) else { return .unreliable }
        guard (srcInfo.bundleID ?? "").lowercased() == (dstInfo.bundleID ?? "").lowercased(),
              srcInfo.shortVersion == dstInfo.shortVersion,
              srcInfo.bundleVersion == dstInfo.bundleVersion else { return .unreliable }
        switch walkedTree(src, limit: entryLimit) {
        case .tooLarge: return .tooLarge
        case .unreadable: return .unreliable
        case .entries(let srcEntries):
            switch walkedTree(dest, limit: entryLimit) {
            case .tooLarge: return .tooLarge
            case .unreadable: return .unreliable
            case .entries(let dstEntries):
                guard srcEntries == dstEntries else { return .unreliable }
            }
        }
        // Same paths and sizes. A same-size edit still has to keep a
        // signature that verifies: an unsigned source does not require one.
        if codeSignature(at: src) == .valid {
            guard codeSignature(at: dest) == .valid else { return .unreliable }
        }
        return .reliable
    }

    private enum TreeNode: Equatable {
        case file(UInt64)
        case directory
        case symlink(String)
    }

    private enum TreeWalk {
        case entries([String: TreeNode])
        case tooLarge
        case unreadable
    }

    /// Every relative path under `root`. `lstat` decides the type, so a
    /// symlink is recorded and not descended into. Nil-sized or unreadable
    /// entries, and anything that is not a file, directory or symlink, are
    /// unreadable: the copy is not trusted.
    private static func walkedTree(_ root: String, limit: Int) -> TreeWalk {
        var entries: [String: TreeNode] = [:]
        var pending = [""]
        while let rel = pending.popLast() {
            let dir = rel.isEmpty ? root : (root as NSString).appendingPathComponent(rel)
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir) else { return .unreadable }
            for name in names {
                if entries.count >= limit { return .tooLarge }
                let childRel = rel.isEmpty ? name : (rel as NSString).appendingPathComponent(name)
                let child = (root as NSString).appendingPathComponent(childRel)
                guard let node = treeNode(at: child) else { return .unreadable }
                entries[childRel] = node
                if case .directory = node { pending.append(childRel) }
            }
        }
        return .entries(entries)
    }

    private static func treeNode(at path: String) -> TreeNode? {
        var st = stat()
        guard lstat(path, &st) == 0 else { return nil }
        let mode = st.st_mode & S_IFMT
        if mode == S_IFREG {
            guard st.st_size >= 0 else { return nil }
            return .file(UInt64(st.st_size))
        }
        if mode == S_IFDIR { return .directory }
        if mode == S_IFLNK {
            guard let target = symlinkTarget(path) else { return nil }
            return .symlink(target)
        }
        return nil
    }

    /// The link's own text, not the file it names. Nil when it cannot be read.
    private static func symlinkTarget(_ path: String) -> String? {
        var capacity = 256
        while capacity <= 1 << 20 {
            var buffer = [CChar](repeating: 0, count: capacity)
            let count = buffer.withUnsafeMutableBufferPointer { raw -> Int in
                path.withCString { cPath in
                    guard let base = raw.baseAddress else { return -1 }
                    return readlink(cPath, base, capacity)
                }
            }
            if count < 0 { return nil }
            if count < capacity {
                let bytes = buffer.prefix(count).map { UInt8(bitPattern: $0) }
                return String(bytes: bytes, encoding: .utf8)
            }
            capacity *= 2
        }
        return nil
    }

    /// The real one: ~/Library/Application Support/<bundle id>/replace-backup/<uuid>/<name>.app.
    /// `legacyRoots` nil with the default root also lists the old Caches
    /// folder. Any other root lists only itself, so a test root does not
    /// read the user's Caches.
    ///
    /// `sameVolume` nil asks `statfs`. A test passes `{ _, _ in false }` to
    /// force the plain copy while both paths are still on one volume.
    ///
    /// What `SecStaticCodeCheckValidity` says, with the default flags.
    public enum CodeSignature: Sendable, Equatable {
        /// The signature verifies.
        case valid
        /// The bundle is unsigned (`errSecCSUnsigned`).
        case unsigned
        /// The signature does not verify, or it could not be read.
        case invalid
    }

    /// `SecStaticCodeCreateWithPath` and `SecStaticCodeCheckValidity` with
    /// the default flags. Call only off the main thread (`OffMain`).
    static func codeSignature(at path: String) -> CodeSignature {
        OffMain.assertOffMain("AppReplaceSafety.codeSignature")
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, [], &code) == errSecSuccess,
              let code else { return .invalid }
        let status = SecStaticCodeCheckValidity(code, [], nil)
        if status == errSecSuccess { return .valid }
        if status == errSecCSUnsigned { return .unsigned }
        return .invalid
    }

    /// A whole app of the cask's version counts as replaced only when its
    /// signature verifies. Unsigned is accepted when the copy is unsigned
    /// too. Unsigned over a signed copy, or a signature that does not
    /// verify, is a real failure.
    static func signatureAllowsReplace(appPath: String, backup: String,
                                      check: (String) -> CodeSignature) -> Bool {
        switch check(appPath) {
        case .valid:
            return true
        case .unsigned:
            return check(backup) == .unsigned
        case .invalid:
            return false
        }
    }

    /// `copy` nil uses `copyApp`. A test passes one that writes a bad tree.
    /// `signature` nil reads the real signature, off the main thread.
    public static func live(root: URL = AppReplaceSafety.defaultRoot, legacyRoots: [URL]? = nil,
                            sameVolume: (@Sendable (String, String) -> Bool)? = nil,
                            copy: (@Sendable (_ src: String, _ dest: String, _ clone: Bool) throws -> Void)? = nil,
                            signature: (@Sendable (String) -> CodeSignature)? = nil,
                            entryLimit: Int = maxTreeEntries) -> AppReplaceSafety {
        let extras: [URL]
        if let legacyRoots {
            extras = legacyRoots
        } else if root.standardizedFileURL.path == defaultRoot.standardizedFileURL.path {
            extras = [legacyCachesRoot]
        } else {
            extras = []
        }
        let roots = [root] + extras
        // Called from `finishLive`'s detached task, so this is already off
        // the main thread. `codeSignature` checks that.
        let sign: @Sendable (String) -> CodeSignature = signature ?? { path in
            codeSignature(at: path)
        }
        var safety = AppReplaceSafety(
            backup: { appPath in
                let fm = FileManager.default
                let dir = root.appendingPathComponent(UUID().uuidString)
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                let dest = dir.appendingPathComponent((appPath as NSString).lastPathComponent)
                let copying = dir.appendingPathComponent(copyingFile)
                do {
                    try Data().write(to: copying)
                    // Same volume: an APFS clone. Otherwise a plain copy.
                    let clone = sameVolume?(appPath, dir.path) ?? AppReplaceSafety.sameVolume(appPath, dir.path)
                    if let copy {
                        try copy(appPath, dest.path, clone)
                    } else {
                        try copyApp(from: appPath, to: dest.path, clone: clone)
                    }
                } catch {
                    try? fm.removeItem(at: dir)
                    throw error
                }
                // copyfile can return 0 for a tree that is not this app.
                // A bad copy is deleted. Brew is not started.
                switch copyVerdict(dest.path, of: appPath, entryLimit: entryLimit) {
                case .reliable:
                    break
                case .unreliable:
                    try? fm.removeItem(at: dir)
                    throw BackupError.unreliable
                case .tooLarge:
                    try? fm.removeItem(at: dir)
                    throw BackupError.tooLarge
                }
                do {
                    try fm.removeItem(at: copying)
                } catch {
                    try? fm.removeItem(at: dir)
                    throw error
                }
                // Written once the copy is whole: a copy cut short by a
                // crash has no origin and is never put back by itself.
                try? Data(appPath.utf8).write(to: dir.appendingPathComponent(originFile))
                return dest.path
            },
            finish: { appPath, backup, succeeded, caskVersion in
                await finishLive(appPath: appPath, backup: backup, succeeded: succeeded, caskVersion: caskVersion,
                                 signature: sign)
            },
            discard: { backup in
                try? FileManager.default.removeItem(atPath: (backup as NSString).deletingLastPathComponent)
            },
            leftovers: { leftoverCopies(roots: roots) },
            readApp: { info(at: $0) })
        safety.roots = roots
        return safety
    }

    /// What is at a path, for deciding what to do with the copy.
    enum Found: Equatable {
        /// Nothing (not even a link).
        case nothing
        /// A whole bundle: Info.plist is a regular file, CFBundleExecutable
        /// is present, and Contents/MacOS/<exe> is a regular file inside the
        /// bundle (lstat, not a symlink).
        case bundle(BundleInfo, executable: String?)
        /// Anything else: a file, a link, a symlink Info.plist, a missing or
        /// linked executable, or an executable outside the bundle.
        case broken
    }

    static func found(at path: String) -> Found {
        let fm = FileManager.default
        guard let attrs = try? fm.attributesOfItem(atPath: path) else { return .nothing }
        let plistPath = (path as NSString).appendingPathComponent("Contents/Info.plist")
        guard attrs[.type] as? FileAttributeType == .typeDirectory,
              regularFileInside(plistPath, bundle: path),
              let d = try? Data(contentsOf: URL(fileURLWithPath: plistPath)),
              let p = try? PropertyListSerialization.propertyList(from: d, format: nil) as? [String: Any] else { return .broken }
        func str(_ k: String) -> String? {
            if let s = p[k] as? String { return s.trimmingCharacters(in: .whitespaces) }
            if let n = p[k] as? NSNumber { return n.stringValue }
            return nil
        }
        // Absent, empty, or not a single file name (a slash or ".." would
        // leave Contents/MacOS): not whole.
        guard let exe = str("CFBundleExecutable"), singlePathComponent(exe) else { return .broken }
        let exePath = (path as NSString).appendingPathComponent("Contents/MacOS/\(exe)")
        guard regularFileInside(exePath, bundle: path) else { return .broken }
        return .bundle(BundleInfo(bundleID: str("CFBundleIdentifier"), shortVersion: str("CFBundleShortVersionString"),
                                  bundleVersion: str("CFBundleVersion")), executable: exe)
    }

    /// One path component: the executable's file name, not a path.
    static func singlePathComponent(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains("\0")
    }

    /// `path` is a regular file (lstat, so a symlink does not count) and its
    /// real path stays inside `bundle` (a linked Contents or MacOS does not).
    static func regularFileInside(_ path: String, bundle: String) -> Bool {
        var st = stat()
        guard lstat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { return false }
        guard let file = canonicalPath(path), let root = canonicalPath(bundle) else { return false }
        let prefix = root.hasSuffix("/") ? root : root + "/"
        return file.hasPrefix(prefix)
    }

    static func canonicalPath(_ path: String) -> String? {
        guard let r = realpath(path, nil) else { return nil }
        defer { free(r) }
        return String(cString: r)
    }

    static func info(at path: String) -> BundleInfo? {
        if case .bundle(let i, _) = found(at: path) { return i }
        return nil
    }

    /// Whether `info` is the cask's version, as text or by brew's ordering
    /// ("2.1" and "2.1.0"). Same rule as the offer: a dotted cask version is
    /// the short version only; a bare-integer one may be the build number.
    static func isVersion(_ info: BundleInfo, _ caskVersion: String) -> Bool {
        let c = caskVersion.trimmingCharacters(in: .whitespaces)
        guard !c.isEmpty else { return false }
        let integerCask = c.allSatisfy(\.isNumber)
        let candidates = integerCask ? [info.shortVersion, info.bundleVersion] : [info.shortVersion]
        return candidates.contains { v in
            guard let v, !v.isEmpty else { return false }
            return v == c || BrewVersion(v).compare(to: BrewVersion(c)) == 0
        }
    }

    /// After the run. The copy is deleted only when brew's exit is 0, the
    /// app is whole, and its version matches the cask. Otherwise the copy
    /// is kept, unless it has been put back:
    /// - nothing at the path: the copy goes back;
    /// - a failed run whose whole app is the cask's version (`isVersion`,
    ///   the same rule as the offer) and whose signature verifies (or both
    ///   it and the copy are unsigned): it stays, and the copy is kept
    ///   (`.replacedDespiteError`). brew can exit 1 after installing;
    /// - the same, but the signature does not verify, or the app is
    ///   unsigned and the copy was signed: both stay (`.incomplete`). The
    ///   run stays a failure;
    /// - a whole bundle of the same app that is not the cask's version (the
    ///   same bundle id; after brew's exit 0, any whole bundle that is not
    ///   the cask's version): it stays, and the copy is kept;
    /// - anything else (a bundle brew stopped deleting halfway, one without
    ///   its Info.plist or executable, a symlink plist or executable,
    ///   another app): that is moved into the copy's folder as
    ///   "<name>.partial" and the copy goes back.
    /// Every outcome deletes `.origin`. Only a crash before this runs still
    /// has one.
    static func finishLive(appPath: String, backup: String, succeeded: Bool, caskVersion: String,
                           signature: @escaping @Sendable (String) -> CodeSignature) async -> Outcome {
        let fm = FileManager.default
        let dir = (backup as NSString).deletingLastPathComponent
        try? fm.removeItem(atPath: (dir as NSString).appendingPathComponent(originFile))
        let now = found(at: appPath)
        if succeeded, case .bundle(let i, _) = now, isVersion(i, caskVersion) {
            try? fm.removeItem(atPath: dir)
            return .discarded
        }
        var partial: String?
        switch now {
        case .nothing:
            break
        case .bundle(let i, let exe):
            // brew's exit 0 with a whole bundle, but not the cask's
            // version: both stay.
            if succeeded { return .kept(backup: backup) }
            // brew's exit was not 0, but the app is whole and is the cask's
            // version (brew 7 can wait out the download lock, install from
            // its cache, and still exit 1). The copy stays when the
            // signature verifies. Otherwise the run stays a failure.
            if isVersion(i, caskVersion) {
                // SecStaticCodeCheckValidity can take a long time on a large
                // bundle. Await it off the main actor; don't block that
                // thread on a semaphore.
                let allows = await Task.detached(priority: .userInitiated) {
                    signatureAllowsReplace(appPath: appPath, backup: backup, check: signature)
                }.value
                if allows {
                    return .replacedDespiteError(backup: backup)
                }
                return .incomplete(backup: backup)
            }
            // The copy itself isn't a whole bundle: nothing better to put back.
            guard case .bundle(let o, let oExe) = found(at: backup) else { return .kept(backup: backup) }
            if (i.bundleID ?? "").lowercased() == (o.bundleID ?? "").lowercased(), exe != nil || oExe == nil {
                return .kept(backup: backup)
            }
            fallthrough
        case .broken:
            let name = (appPath as NSString).lastPathComponent
            var dest = (dir as NSString).appendingPathComponent("\(name).partial")
            var n = 2
            while (try? fm.attributesOfItem(atPath: dest)) != nil {
                dest = (dir as NSString).appendingPathComponent("\(name).partial-\(n)")
                n += 1
            }
            do {
                try fm.moveItem(atPath: appPath, toPath: dest)
            } catch {
                return .restoreFailed(backup: backup, error: error.localizedDescription)
            }
            partial = dest
        }
        do {
            try fm.moveItem(atPath: backup, toPath: appPath)
        } catch {
            return .restoreFailed(backup: backup, error: error.localizedDescription)
        }
        if let partial { return .restoredMovingAside(partial: partial) }
        try? fm.removeItem(atPath: dir)
        return .restored
    }

    /// One leftover, for the launch log and the notice. `recordedPath` is
    /// the text of `.origin` when it reads as text. Display only: never a
    /// path for a move, a delete, or Show in Finder.
    struct DescribedLeftover: Sendable, Equatable {
        var path: String
        var appName: String
        var made: Date
        var recordedPath: String?
        /// `<name>.app.partial` or `<name>.app.partial-<n>`: what brew left
        /// behind and Tankard moved aside. Not a safety copy of the app.
        var partial: Bool
        /// Tankard quit or crashed while making this copy (`copyingFile`).
        var incomplete = false
    }

    /// The app name inside `<name>.app.partial` or `<name>.app.partial-<n>`,
    /// or nil when `base` is not one of those.
    static func partialAppName(_ base: String) -> String? {
        guard let range = base.range(of: ".app.partial", options: [.caseInsensitive]) else { return nil }
        let rest = base[range.upperBound...]
        if !rest.isEmpty {
            guard rest.first == "-", rest.dropFirst().allSatisfy(\.isNumber), rest.count > 1 else { return nil }
        }
        return String(base[..<range.lowerBound])
    }

    static func describe(_ path: String) -> DescribedLeftover {
        let fm = FileManager.default
        let base = (path as NSString).lastPathComponent
        let stripped = partialAppName(base)
        let partial = stripped != nil
        let named = stripped ?? (base.lowercased().hasSuffix(".app") && base.count > 4 ? String(base.dropLast(4)) : base)
        let appName = named.isEmpty ? base : named
        let dir = (path as NSString).deletingLastPathComponent
        let made = directoryDate(dir) ?? directoryDate(path) ?? Date()
        var recorded: String?
        if let data = fm.contents(atPath: (dir as NSString).appendingPathComponent(originFile)),
           let text = String(data: data, encoding: .utf8) {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { recorded = String(trimmed.prefix(500)) }
        }
        return DescribedLeftover(path: path, appName: appName, made: made, recordedPath: recorded, partial: partial,
                                 incomplete: !partial && fm.fileExists(atPath: (dir as NSString).appendingPathComponent(copyingFile)))
    }

    static func directoryDate(_ path: String) -> Date? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path) else { return nil }
        return (attrs[.creationDate] as? Date) ?? (attrs[.modificationDate] as? Date)
    }
}

/// One launch notice for copies an earlier Replace left behind: safety
/// copies, and `<name>.app.partial` entries (what Homebrew left, moved
/// aside). Those are named separately, never as a safety copy. `paths`
/// are the folder listing, never a path read from `.origin`. Show in
/// Finder selects every one. Nothing is moved or deleted.
public struct ReplaceLeftoverNotice: Equatable, Sendable {
    public var message: String
    public var paths: [String]
    public init(message: String, paths: [String]) {
        self.message = message
        self.paths = paths
    }
}

private let replaceLog = Logger(subsystem: AppPaths.bundleID, category: "replace")

extension AppStore {
    /// At launch: copies a run left behind are logged, with their paths, and
    /// one notice is shown. Nothing is moved or deleted. `.origin`, when a
    /// crash mid-run left one, is read for the log only. Returns the copy
    /// paths (tests).
    @discardableResult
    func noteReplaceLeftovers() async -> [String] {
        guard let safety = deps.appReplaceSafety else { return [] }
        let found = await Task.detached { safety.leftovers().map { AppReplaceSafety.describe($0) } }.value
        for item in found {
            if item.partial {
                // What brew left behind, moved aside. Not a safety copy.
                if let recorded = item.recordedPath {
                    replaceLog.notice("Replace with Homebrew's Version: what Homebrew left of \(item.appName, privacy: .private) is at \(item.path, privacy: .private); recorded path \(recorded, privacy: .private) is display only; kept, not moved or deleted")
                } else {
                    replaceLog.notice("Replace with Homebrew's Version: what Homebrew left of \(item.appName, privacy: .private) is at \(item.path, privacy: .private); kept, not moved or deleted")
                }
            } else if item.incomplete {
                replaceLog.notice("Replace with Homebrew's Version: a safety copy of \(item.appName, privacy: .private) at \(item.path, privacy: .private) was cut short; kept, not moved or deleted")
            } else if let recorded = item.recordedPath {
                replaceLog.notice("Replace with Homebrew's Version: an earlier run left a safety copy of \(item.appName, privacy: .private) at \(item.path, privacy: .private); recorded path \(recorded, privacy: .private) is display only; kept, not moved or deleted")
            } else {
                replaceLog.notice("Replace with Homebrew's Version: an earlier run left a safety copy of \(item.appName, privacy: .private) at \(item.path, privacy: .private); kept, not moved or deleted")
            }
        }
        // One notice. A safety copy and a .partial are named separately:
        // the partial is what Homebrew left, not a copy of the old app.
        // Show in Finder still selects every path. Nothing is moved.
        var sentences: [String] = []
        if let newest = found.filter({ !$0.partial && !$0.incomplete }).max(by: { $0.made < $1.made }) {
            let when = newest.made.formatted(date: .abbreviated, time: .shortened)
            let name = newest.appName
            sentences.append(String(localized: "Tankard kept a safety copy of \(name) from \(when)."))
        }
        // brew starts only after a whole copy, so the app is as it was.
        if let newest = found.filter(\.incomplete).max(by: { $0.made < $1.made }) {
            let when = newest.made.formatted(date: .abbreviated, time: .shortened)
            let name = newest.appName
            sentences.append(String(localized: "Tankard was interrupted while copying \(name) on \(when), so that copy isn't complete. The app itself wasn't changed."))
        }
        if let newest = found.filter(\.partial).max(by: { $0.made < $1.made }) {
            let when = newest.made.formatted(date: .abbreviated, time: .shortened)
            let name = newest.appName
            sentences.append(String(localized: "Tankard kept what Homebrew left of \(name) from \(when)."))
        }
        if !sentences.isEmpty {
            replaceLeftoverNotice = ReplaceLeftoverNotice(
                message: sentences.joined(separator: " "),
                paths: found.map(\.path))
        }
        return found.map(\.path)
    }

    /// The launch notice's close. The copies stay where they are.
    public func dismissReplaceLeftoverNotice() {
        replaceLeftoverNotice = nil
    }
}

public extension AppStore {
    /// The row's "Replace with Homebrew's Version…": the plan sheet.
    func requestReplace(_ row: AdoptRow) {
        guard let plan = adopt.replacePlan(row), !isBusy else { return }
        if adopt.pendingReplace != plan { adopt.pendingReplace = plan }
        refreshReplaceRunning()
    }

    /// Whether the plan's app is open now.
    func replaceAppIsRunning(_ plan: ReplaceAppPlan) -> Bool {
        plan.isRunning(in: autoUpdate.conditions.runningApps())
    }

    /// The sheet's Check Again (and the check right before starting).
    func refreshReplaceRunning() {
        let open = adopt.pendingReplace.map(replaceAppIsRunning) ?? false
        if adopt.replaceAppOpen != open { adopt.replaceAppOpen = open }
    }

    func cancelReplace() {
        if adopt.pendingReplace != nil { adopt.pendingReplace = nil }
        if adopt.replaceAppOpen { adopt.replaceAppOpen = false }
    }

    /// The plan sheet's Replace: checks again that the app is closed, then
    /// closes the sheets, copies the app aside and runs brew through the
    /// queue and the activity sheet. Returns false when it stayed (the app
    /// is open).
    @discardableResult
    func confirmReplace() -> Bool {
        guard let plan = adopt.pendingReplace else { return false }
        refreshReplaceRunning()
        guard !adopt.replaceAppOpen else { return false }
        adopt.pendingReplace = nil
        closeToolSheet()
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(450))
            await self.startReplace(plan)
        }
        return true
    }

    /// The app folder brew.env's HOMEBREW_CASK_OPTS sets, when it isn't
    /// /Applications (the only folder a replace is offered in).
    internal func otherAppFolder() -> String? {
        guard let client = try? resolvedClient(),
              let options = EnvironmentSources.brewEnvSetting(CaskOptions.key, files: deps.brewEnvFiles(client)),
              let folder = CaskOptions.appFolder(options.value) else { return nil }
        let real = (folder as NSString).resolvingSymlinksInPath
        return real.lowercased() == AppScanner.systemApplications.lowercased() ? nil : folder
    }

    /// The run itself, without the sheets (scripted runs, tests). Returns
    /// false when it didn't start.
    @discardableResult
    func startReplace(_ plan: ReplaceAppPlan) async -> Bool {
        guard !isUpgrading, !autoUpdate.isRunning, report != nil else {
            showBusyNotice(Self.notStartedNotice(plan.command, running: quickAction,
                                                 upgrading: isUpgrading || autoUpdate.isRunning))
            return false
        }
        // Opened again in the meantime: don't start.
        if replaceAppIsRunning(plan) {
            showBusyNotice(plan.runningNote)
            return false
        }
        // 0.9.17: brew.env can send apps to another folder (nothing Tankard
        // passes can). Brew would then overwrite a copy there, not the one
        // copied aside below.
        if let folder = otherAppFolder() {
            showBusyNotice(String(localized: "brew.env tells Homebrew to install apps in \(folder), not in Applications, so Tankard didn't replace \(plan.appName)."), seconds: 12)
            return false
        }
        var backup: String?
        if let safety = deps.appReplaceSafety {
            // 0.8.10: the app on disk, read again: it may have updated
            // itself since the scan (the copy would then be the newer one,
            // and brew would put the older cask in its place).
            if let read = safety.readApp {
                let now = await Task.detached { read(plan.appPath) }.value
                if let note = plan.changedNote(now: now) {
                    showBusyNotice(note, seconds: 12)
                    return false
                }
            }
            do {
                backup = try await Task.detached { try safety.backup(plan.appPath) }.value
            } catch AppReplaceSafety.BackupError.tooLarge {
                showBusyNotice(String(localized: "Tankard couldn't check the safety copy of \(plan.appName) (it has too many files), so it didn't replace it."), seconds: 12)
                return false
            } catch is AppReplaceSafety.BackupError {
                showBusyNotice(String(localized: "Tankard couldn't make a reliable safety copy of \(plan.appName), so it didn't replace it."), seconds: 12)
                return false
            } catch {
                showBusyNotice(String(localized: "Tankard couldn't make a safety copy of \(plan.appName), so it didn't replace it: \(error.localizedDescription)"), seconds: 12)
                return false
            }
            // And once more after the copy: it may have updated itself while
            // the copy was made.
            if let read = safety.readApp {
                let now = await Task.detached { read(plan.appPath) }.value
                if let note = plan.changedNote(now: now) {
                    if let backup { safety.discard(backup) }
                    showBusyNotice(note, seconds: 12)
                    return false
                }
            }
        }
        // 0.8.10: opened while the copy was made: brew would delete a
        // running app. Checked again right before brew starts.
        if replaceAppIsRunning(plan) {
            if let backup, let safety = deps.appReplaceSafety { safety.discard(backup) }
            showBusyNotice(plan.runningNote)
            return false
        }
        // Something took brew while copying.
        guard !isUpgrading, !autoUpdate.isRunning else {
            if let backup, let safety = deps.appReplaceSafety { safety.discard(backup) }
            showBusyNotice(Self.notStartedNotice(plan.command, running: quickAction, upgrading: true))
            return false
        }
        let package = plan.asPackage()
        await startSession(.replaceApp, packages: [package])
        guard isUpgrading, upgrade?.action == .replaceApp else {
            if let backup, let safety = deps.appReplaceSafety { safety.discard(backup) }
            showBusyNotice(Self.notStartedNotice(plan.command, running: quickAction, upgrading: false))
            return false
        }
        replaceBackups[package.id] = ReplaceBackup(plan: plan, backup: backup)
        return true
    }

    /// After the run: the copy is deleted, or put back when brew failed and
    /// the app is gone. The log says which.
    internal func replaceSessionFinished(_ session: UpgradeSession) async {
        let pending = replaceBackups
        replaceBackups = [:]
        for item in session.items {
            guard let r = pending[item.package.id] else { continue }
            let ok = item.state == .done
            let locked = session.failureKindByItem[item.id] == .locked
            // Brew's lock error. Often brew has not changed the app. It can
            // also wait out the download lock, install from its cache, and
            // still exit 1: that case is `.replacedDespiteError` below, and
            // does not get this note.
            func noteBusy() {
                if locked { session.addNote(String(localized: "Homebrew is busy; try again in a moment.")) }
            }
            // The classifier sentence is written here, once finishLive has
            // said whether the app is the cask's version. That outcome does
            // not get it: the sheet counts the step as replaced, with a warning.
            func explainFailure() {
                if let kind = session.failureKindByItem[item.id] {
                    session.addNote("\(kind.title). \(kind.explanation)")
                }
            }
            // Stop Now during brew's removal puts the old app back and leaves
            // brew's Caskroom record. Say the safe recovery. Do not run it:
            // `brew uninstall --cask --force` also deletes the app.
            // The name is the qualified cask, quoted the way other copyable
            // commands are (`BrewCommands.shellQuoted`). A token with a
            // space or `;` must not be pasted raw.
            func noteClearRecord() {
                guard item.state == .cancelled else { return }
                let name = r.plan.appName
                let cask = BrewCommands.shellQuoted(r.plan.qualifiedName)
                // Copy pastes `command` directly. The sentence is still the
                // one localized string (the sheet styles the command where
                // that string quotes it). A backtick in the app name must
                // not become the thing Copy pastes.
                let command = "brew uninstall --cask --force \(cask)"
                session.addNote(String(localized: "Copy \(name) aside first, then run `brew uninstall --cask --force \(cask)`, then put the app back."),
                                command: command)
            }
            guard let backup = r.backup, let safety = deps.appReplaceSafety else {
                explainFailure()
                noteBusy()
                if !ok { session.addNote(String(localized: "\(r.plan.appName) wasn't replaced.")) }
                continue
            }
            switch await safety.finish(r.plan.appPath, backup, ok, r.plan.caskVersion) {
            case .discarded:
                explainFailure()
                noteBusy()
                if !ok { session.addNote(String(localized: "\(r.plan.appName) wasn't replaced; it is as it was.")) }
            case .restored:
                explainFailure()
                noteBusy()
                session.addNote(String(localized: "brew stopped after removing \(r.plan.appName); Tankard put the old version back at \(r.plan.appPath)."))
                noteClearRecord()
            case .restoredMovingAside(let partial):
                explainFailure()
                noteBusy()
                session.addNote(String(localized: "brew stopped partway through replacing \(r.plan.appName); Tankard put the old version back at \(r.plan.appPath). What brew left there is at \(partial)."))
                noteClearRecord()
            case .kept(let copy):
                explainFailure()
                noteBusy()
                session.addNote(ok
                    ? String(localized: "The app at \(r.plan.appPath) isn't \(r.plan.appName) \(r.plan.caskVersion), so Tankard kept the copy of the old version at \(copy).")
                    : String(localized: "\(r.plan.appName) wasn't replaced; it is as it was. Tankard kept a copy of it at \(copy)."))
            case .replacedDespiteError(let copy):
                // Read this before the mark: Stop Now leaves `.cancelled`,
                // and the mark turns it into `.done`.
                let stopped = item.state == .cancelled
                session.markReplacedDespiteError(item.id)
                if stopped {
                    session.addNote(String(localized: "Stop came too late: \(r.plan.appName) was updated to \(r.plan.caskVersion). Tankard kept a copy of the old version at \(copy)."))
                } else {
                    session.addNote(String(localized: "\(r.plan.appName) was updated to \(r.plan.caskVersion), but Homebrew reported an error. Tankard kept a copy of the old version at \(copy)."))
                }
            case .incomplete(let copy):
                explainFailure()
                noteBusy()
                session.addNote(String(localized: "Homebrew reported an error and \(r.plan.appName) may be incomplete. Tankard kept a copy of the old version at \(copy)."))
            case .restoreFailed(let copy, let error):
                explainFailure()
                noteBusy()
                session.addNote(String(localized: "Tankard couldn't put \(r.plan.appName) back (\(error)). A copy of the old version is at \(copy)."))
            }
        }
    }
}

/// A running replacement's safety copy.
struct ReplaceBackup: Sendable {
    var plan: ReplaceAppPlan
    /// nil: no copy (tests, demo).
    var backup: String?
}
