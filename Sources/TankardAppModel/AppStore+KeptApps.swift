import Foundation
import TankardCore

// Apps' previous versions: the copy before a cask's upgrade, and Put Back in
// Restore Points. The copies themselves are in KeptApps.swift.

/// The kept copies, as the views and the restore plan read them.
public struct KeptAppsStatus: Sendable, Equatable {
    public var copies: [KeptApp] = []
    /// Casks (package ids) whose app can't be found or read.
    public var unreadable: Set<String> = []

    public init(copies: [KeptApp] = [], unreadable: Set<String> = []) {
        self.copies = copies
        self.unreadable = unreadable
    }

    /// The newest copy of `p`, of `version` when one is given. Never one
    /// whose upgrade isn't settled.
    public func copy(of p: Package, version: String? = nil) -> KeptApp? {
        copies.last { $0.record.packageID == p.id && $0.record.state != .pending && (version == nil || $0.record.version == version) }
    }

    /// Why no copy of this cask is kept, from what brew says about it.
    static func block(_ p: Package) -> RollbackBlock? {
        if AdminPassword.isSelfCask(p) { return .caskTankard }
        if p.isUnreadable { return .caskUnreadable }
        // brew didn't say what the cask installs (an old saved list): no copy, no claim why.
        if p.caskArtifacts == nil, p.appPaths == nil { return .cask }
        let kinds = p.caskArtifacts ?? []
        if p.installsPkg == true || kinds.contains("pkg") || kinds.contains("installer") { return .caskInstaller }
        let apps = p.appPaths ?? []
        if apps.count > 1 || !(p.suitePaths ?? []).isEmpty || kinds.contains(where: { $0 != "app" }) { return .caskSeveral }
        if apps.isEmpty || kinds.isEmpty { return .caskUnreadable }
        if [p.installedVersion, p.currentVersion].contains(where: { $0?.lowercased() == "latest" }) || p.installedVersion.isEmpty { return .caskNoVersion }
        return nil
    }
}

/// Put Back, waiting for its confirmation.
public struct PutBackRequest: Sendable, Equatable {
    public var package: Package
    public var copy: KeptApp
    /// The app is open: it has to be quit first.
    public var isOpen = false
    /// Why the last try changed nothing.
    public var problem: String?

    public var title: String { String(localized: "Put \(copy.appName) \(copy.displayVersion) back?") }
    public var lines: [String] {
        [String(localized: "\(copy.appName) \(package.installedVersion) is replaced by the copy Tankard kept of \(copy.displayVersion), and the newer app is deleted."),
         String(localized: "An older app may not be able to open data that the newer version changed. Back up anything important first."),
         String(localized: "Homebrew's record keeps saying \(package.installedVersion). Tankard pins the app so it isn't upgraded again; Reinstall gets the newer version back.")]
    }
    /// The same words as Replace's sheet.
    public var runningNote: String {
        String(localized: "\(copy.appName) is open. Quit it first, then click Check Again. Tankard doesn't quit it for you.")
    }
}

// MARK: before and after an upgrade

extension AppStore {
    /// The setting is on and this cask is one Tankard copies.
    func keepsCopy(of p: Package) -> Bool {
        deps.keptApps != nil && restorePoints.settings.keepPreviousVersion && p.kind == .cask && KeptAppsStatus.block(p) == nil
    }

    /// The step's last look: the app is copied, or the step is held.
    func keptAppSkipCheck(_ action: SessionAction, then other: ((Package) -> CommandQueue.SkipCheck?)?)
        -> ((Package) -> CommandQueue.SkipCheck?)? {
        guard action == .upgrade else { return other }
        return { [weak self] p in
            guard let self, self.keepsCopy(of: p) else { return other?(p) }
            let first = other?(p)
            return { [weak self] in
                if let reason = await first?() { return reason }
                guard let self, let held = await self.keepCopyBeforeUpgrade(p) else { return nil }
                await self.noteHeldForCopy(p, held)
                return held
            }
        }
    }

    private func noteHeldForCopy(_ p: Package, _ held: String) {
        upgrade?.appNotices.append(held)
        // Tankard may have closed the app for this step.
        if let closed = inputHookNotice(p, succeeded: false) { upgrade?.appNotices.append(closed) }
    }

    /// Copies the app of `p` when its previous version is kept. nil: the
    /// upgrade may start. Else why it is held.
    func keepCopyBeforeUpgrade(_ p: Package) async -> String? {
        guard keepsCopy(of: p), let kept = deps.keptApps, let path = p.appPaths?.first else { return nil }
        let name = KeptApps.appName(path)
        guard let prefix = (try? resolvedClient())?.installation.prefix else { return nil }
        let request = KeptApps.Request(packageID: p.id, token: p.name, appPath: path, prefix: prefix, version: p.installedVersion)
        let why: String
        do {
            _ = try await Task.detached(priority: .userInitiated) { try kept.prepare(request) }.value
            return nil
        } catch AppReplaceSafety.BackupError.tooLarge {
            why = String(localized: "the app has too many files to check")
        } catch is AppReplaceSafety.BackupError {
            why = String(localized: "the copy didn't match the app")
        } catch {
            why = error.localizedDescription
        }
        return String(localized: "\(name) upgrade held: Tankard couldn't keep a copy of the current version (\(why)). Upgrade it again, or turn off \"Keep the previous version after upgrades\" first.")
    }

    /// A run is over for `packages`; the next status read settles their copies.
    func releaseKeptApps(_ packages: [Package]) {
        let ids = Set(packages.filter { $0.kind == .cask }.map(\.id))
        guard let kept = deps.keptApps, !ids.isEmpty else { return }
        let before = keptAppsTask
        keptAppsTask = Task {
            await before?.value
            await Task.detached { kept.release(ids) }.value
        }
    }

    /// After a status read: decides on the copies of finished upgrades, and
    /// looks at what is kept. Not from a read older than the last change.
    func settleKeptApps() {
        guard !statusStale, !inventoryUnsettled else { return reloadKeptApps() }
        updateKeptApps(settle: true)
    }

    /// Looks at the kept copies again (Restore Points opens, a put-back ends).
    func reloadKeptApps() { updateKeptApps(settle: false) }

    private func updateKeptApps(settle: Bool) {
        guard let kept = deps.keptApps, let prefix = (try? resolvedClient())?.installation.prefix else { return }
        let casks = packages.filter { $0.kind == .cask }
        let installed = Dictionary(casks.map { ($0.id, $0.installedVersion) }, uniquingKeysWith: { a, _ in a })
        // A list that may miss casks says nothing about one that isn't on it.
        let settle = settle && report?.inventoryComplete == true
        let apps = casks.filter { KeptAppsStatus.block($0) == nil }.compactMap { p in p.appPaths?.first.map { (p.id, $0) } }
        let before = keptAppsTask
        keptAppsTask = Task {
            await before?.value
            let (stranded, status) = await Task.detached { () -> ([KeptApp], KeptAppsStatus) in
                let stranded = settle ? kept.settle(installed: installed, prefix: prefix) : []
                let unreadable = Set(apps.filter { AppReplaceSafety.info(at: $0.1) == nil }.map(\.0))
                return (stranded, KeptAppsStatus(copies: kept.list().filter { $0.record.prefix == prefix }, unreadable: unreadable))
            }.value
            if keptApps != status { keptApps = status }
            for c in stranded {
                keptAppNotices.append(ReplaceLeftoverNotice(
                    message: String(localized: "The upgrade of \(c.appName) didn't finish cleanly. Tankard kept its copy of \(c.displayVersion)."),
                    paths: [c.path]))
            }
            await reportUnpinnedPutBacks(kept)
        }
    }

    func hasUnfinishedKeptApps() async -> Bool {
        guard let kept = deps.keptApps else { return false }
        return await Task.detached { kept.hasUnfinishedWork }.value
    }

    public func dismissKeptAppNotice(_ notice: ReplaceLeftoverNotice) {
        keptAppNotices.removeAll { $0 == notice }
    }
}

// MARK: Put Back

extension AppStore {
    /// `p`'s app was put back: the copy it came from. Homebrew's record
    /// (`installedVersion`) says a newer version than the app on disk.
    public func putBackCopy(_ p: Package) -> KeptApp? {
        guard p.kind == .cask, let c = keptApps.copy(of: p), c.isPutBack(recorded: p.installedVersion) else { return nil }
        return c
    }

    /// The version of the app on disk, alone: where both versions don't fit
    /// (the Installed column) or only this one is true ("Pinned at").
    public func versionOnDisk(_ p: Package) -> String {
        putBackCopy(p)?.displayVersion ?? p.installedVersion
    }

    /// The Installed version, with what is really on disk after a put-back.
    public func installedVersionText(_ p: Package) -> String {
        guard let c = putBackCopy(p) else { return p.installedVersionDisplay }
        return String(localized: "\(c.displayVersion) (Homebrew record: \(p.installedVersion))")
    }

    /// Restore Points ▸ Put Back…: asks first.
    public func requestPutBack(_ copy: KeptApp, of p: Package) {
        guard !putBackRunning else { return }
        restorePoints.pendingPlan = nil
        pendingPutBack = PutBackRequest(package: p, copy: copy)
        checkPutBackAppOpen()
    }

    /// The confirmation's Check Again.
    public func checkPutBackAppOpen() {
        guard let r = pendingPutBack else { return }
        let open = isAppOpen(r.copy)
        if r.isOpen != open { pendingPutBack?.isOpen = open }
    }

    public func cancelPutBack() {
        if !putBackRunning, pendingPutBack != nil { pendingPutBack = nil }
    }

    private func isAppOpen(_ c: KeptApp) -> Bool {
        let path = (c.record.appPath as NSString).standardizingPath, id = c.record.bundleID?.lowercased()
        return autoUpdate.conditions.runningApps().contains { r in
            if let p = r.path.map({ ($0 as NSString).standardizingPath }), p == path || p.hasPrefix(path + "/") { return true }
            return id?.isEmpty == false && r.bundleID?.lowercased() == id
        }
    }

    /// The confirmation's Put Back: swaps the apps, then pins the cask.
    public func confirmPutBack() async {
        checkPutBackAppOpen()
        guard let r = pendingPutBack, !r.isOpen, let kept = deps.keptApps else { return }
        guard !refuseIfAccountCannotMutate() else { return }
        guard !isBusy, let p = packages.first(where: { $0.id == r.package.id }), p.installedVersion == r.package.installedVersion else {
            pendingPutBack?.problem = String(localized: "Homebrew is busy, or \(r.copy.appName) changed. Nothing was changed. Try again in a moment.")
            return
        }
        pendingPutBack?.problem = nil
        putBackRunning = true
        let outcome = await kept.putBack(r.copy, recorded: p.installedVersion) { [weak self] in
            await self?.isAppOpen(r.copy) ?? true
        }
        putBackRunning = false
        switch outcome {
        case .unchanged(let failure):
            pendingPutBack?.isOpen = failure == .appOpen
            pendingPutBack?.problem = failure == .appOpen ? nil : Self.putBackProblem(failure, name: r.copy.appName)
            reloadKeptApps()
            return
        case .stuck(let newer, let why):
            keptAppNotices.append(ReplaceLeftoverNotice(
                message: String(localized: "\(r.copy.appName) \(r.copy.displayVersion) is in place but didn't check out, and Tankard couldn't switch back (\(why)). The newer app is next to it, as \((newer as NSString).lastPathComponent)."),
                paths: [r.copy.record.appPath, newer]))
        case .done(let left):
            if let left {
                keptAppNotices.append(ReplaceLeftoverNotice(
                    message: String(localized: "\(r.copy.appName) \(r.copy.displayVersion) is back. The newer app couldn't be deleted; it is next to it, as \((left as NSString).lastPathComponent)."),
                    paths: [left]))
            }
        }
        pendingPutBack = nil
        restorePoints.isShowing = false
        if case .stuck = outcome {
            // A pin would only keep the next upgrade from repairing it.
            markStatusStale()
            await refreshAfterChange()
            reloadKeptApps()
            return
        }
        // No suspension since `putBackRunning` went off: nothing gets in between.
        var pin: QuickResult?
        let args = PinCommands.arguments(pin: true, for: p)
        if !p.pinned { pin = await runQuick(args) }
        await Task.detached { kept.pinSettled(r.copy.id) }.value
        markStatusStale()
        await refreshAfterChange()
        reloadKeptApps()
        await keptAppsTask?.value
        if !p.pinned, pin?.failed ?? true || pin?.stopped == true {
            let detail = Self.notPinnedText(r.copy)
            error = StoreError(title: String(localized: "\(r.copy.appName) isn't pinned"),
                               detail: ([detail] + (pin?.lines.suffix(6) ?? [])).joined(separator: "\n"), terminalCommand: BrewCommands.display(args))
        } else if case .done(nil) = outcome {
            showBusyNotice(String(localized: "\(r.copy.appName) \(r.copy.displayVersion) is back and pinned."))
        }
    }

    static func notPinnedText(_ c: KeptApp) -> String {
        String(localized: "\(c.appName) \(c.displayVersion) is back, but it isn't pinned, so the next upgrade can replace it. Pin it from its details.")
    }

    /// Tankard ended between a put-back and its pin: say so, once.
    private func reportUnpinnedPutBacks(_ kept: KeptApps) async {
        guard !putBackRunning, quickAction == nil, !statusStale, report?.inventoryComplete == true else { return }
        for p in packages where p.kind == .cask {
            guard let c = putBackCopy(p), c.record.pinPending == true else { continue }
            if !p.pinned { keptAppNotices.append(ReplaceLeftoverNotice(message: Self.notPinnedText(c), paths: [c.record.appPath])) }
            await Task.detached { kept.pinSettled(c.id) }.value
        }
    }

    static func putBackProblem(_ f: KeptApps.PutBackFailure, name: String) -> String {
        let same = String(localized: "Nothing was changed.")
        switch f {
        case .appOpen:
            return String(localized: "\(name) is open.") + " " + same
        case .copyDamaged:
            return String(localized: "The copy Tankard kept of \(name) isn't whole any more, so it can't be put back.") + " " + same
        case .appMissing:
            return String(localized: "\(name) isn't where Homebrew installed it, or it can't be read. Reinstall it instead.") + " " + same
        case .appChanged:
            return String(localized: "\(name) changed while Tankard was getting ready.") + " " + same
        case .otherApp:
            return String(localized: "Another app is now where \(name) was, and Put Back would delete it. Move that app somewhere else first.") + " " + same
        case .journal(let why), .stage(let why):
            return String(localized: "Tankard couldn't get ready to put \(name) back: \(why)") + " " + same
        case .swap(let why):
            return String(localized: "Tankard couldn't replace \(name): \(why). If macOS blocked it, allow Tankard in System Settings ▸ Privacy & Security ▸ App Management.") + " " + same
        case .check:
            return String(localized: "The older \(name) didn't check out once it was in place, so Tankard put the newer one back.")
        }
    }

    /// The newer version again: brew refuses to reinstall a pinned cask, so
    /// it is unpinned first.
    public func reinstallAfterPutBack(_ p: Package) async {
        guard putBackCopy(p) != nil else { return }
        restorePoints.isShowing = false
        cancelPutBack()
        if p.pinned {
            let args = PinCommands.arguments(pin: false, for: p)
            guard let r = await runQuick(args) else { return }
            markStatusStale()
            await refreshAfterChange()
            if r.failed {
                error = Self.quickError(verb: String(localized: "Unpin"), name: p.name, args: args, result: r)
                return
            }
        }
        guard let now = packages.first(where: { $0.id == p.id }), !now.pinned else { return }
        await requestReinstall([now])
    }

    /// At launch: put-backs the last Tankard didn't finish. Nothing is
    /// deleted, and each launch says so until the second app is gone.
    func reportInterruptedPutBacks() async {
        guard let kept = deps.keptApps else { return }
        let found = await Task.detached { kept.interrupted() }.value
        guard !found.isEmpty else { return }
        for i in found {
            keptAppNotices.append(ReplaceLeftoverNotice(message: Self.interruptedText(i),
                                                        paths: [i.versionInPlace == nil ? nil : i.appPath, i.otherPath ?? i.copyPath].compactMap { $0 }))
        }
        reloadKeptApps()
    }

    static func interruptedText(_ i: KeptApps.Interrupted) -> String {
        let deleting = i.olderInPlace && i.otherPath != nil && i.otherVersion == nil
        var parts = [deleting ? String(localized: "Putting \(i.appName) back was interrupted.")
            : String(localized: "Putting \(i.appName) back was interrupted. Nothing was deleted.")]
        if let v = i.versionInPlace {
            parts.append(String(localized: "Version \(v) is in place."))
        } else {
            parts.append(String(localized: "There is no working app in its place."))
        }
        if let other = i.otherPath {
            let file = (other as NSString).lastPathComponent
            if let v = i.otherVersion {
                parts.append(String(localized: "Version \(v) is next to it, as \(file)."))
                parts.append(String(localized: "Keep the one you want and move the other to the Trash."))
            } else {
                parts.append(deleting ? String(localized: "Tankard was deleting the newer app; what is left of it is \(file).")
                    : String(localized: "An unfinished copy is next to it, as \(file)."))
                // Never the choice between a whole app and half of one.
                parts.append(i.versionInPlace != nil ? String(localized: "Move that one to the Trash.")
                    : String(localized: "Tankard still has its copy of the older version."))
            }
        } else {
            parts.append(String(localized: "Tankard still has its copy of the older version."))
        }
        if i.olderInPlace { parts.append(String(localized: "Pin it if you want to stay on this version.")) }
        return parts.joined(separator: " ")
    }
}
