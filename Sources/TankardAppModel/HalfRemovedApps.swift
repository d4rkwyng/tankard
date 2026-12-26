import Darwin
import Foundation
import TankardCore

// What Tankard does about an uninstall that stopped partway
// (HalfRemovedCask): "Put Back in Applications" and "Finish Uninstalling".
//
// Rules:
// - Nothing here deletes an app. Every move is one rename that can't
//   replace anything (`RENAME_EXCL`): it happened or it didn't.
// - What is on disk is read again right before a move, and must be what was
//   shown.
// - Put Back moves only an app whose signature checks out and whose version
//   can be read.
// - Before Homebrew finishes, the app is set aside next to its place. A
//   plain uninstall then works. `--force` is never used: it deletes the
//   kept app before it asks for the password, so a second Cancel would
//   have lost it, and it also deletes parts of the cask Tankard didn't see.
// - Reinstall uses force inside Homebrew, so it is held in that state.

/// The steps that touch the disk (tests make each one fail).
public struct HalfRemovedFiles: Sendable {
    /// Renames, and never over anything.
    public var move: @Sendable (_ from: String, _ to: String) throws -> Void
    public var link: @Sendable (_ path: String, _ target: String) throws -> Void
    public var makeFolder: @Sendable (_ path: String) throws -> Void
    /// Off the main thread only.
    public var signature: @Sendable (_ path: String) -> AppReplaceSafety.CodeSignature

    public static let live = HalfRemovedFiles(
        move: { a, b in
            guard renamex_np(a, b, UInt32(RENAME_EXCL)) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        },
        link: { try FileManager.default.createSymbolicLink(atPath: $0, withDestinationPath: $1) },
        makeFolder: { try FileManager.default.createDirectory(atPath: $0, withIntermediateDirectories: true) },
        signature: { AppReplaceSafety.codeSignature(at: $0) })
}

public struct HalfRemovedApps: Sendable {
    public enum Failure: Error, Equatable, Sendable {
        /// The disk is not what was shown.
        case changed
        case unreadable(HalfRemovedApp)
        case unsigned(HalfRemovedApp)
        case damaged(HalfRemovedApp)
        /// The rename didn't happen.
        case move(HalfRemovedApp, String, denied: Bool)
    }
    public struct Outcome: Equatable, Sendable {
        public var back: [HalfRemovedApp] = []
        /// Back, but without Homebrew's link to it (which a later uninstall
        /// or upgrade doesn't need).
        public var unlinked: [HalfRemovedApp] = []
        public var failure: Failure?
    }

    public var find: @Sendable (_ token: String, _ prefix: String, _ appPaths: [String]) -> HalfRemovedCask?
    public var files: HalfRemovedFiles

    public init(files: HalfRemovedFiles = .live,
                find: @escaping @Sendable (String, String, [String]) -> HalfRemovedCask? = {
                    HalfRemovedCask.find(caskroom: $1 + "/Caskroom", token: $0, appPaths: $2)
                }) {
        self.find = find
        self.files = files
    }

    func look(_ p: Package, _ prefix: String) async -> HalfRemovedCask? {
        guard p.kind == .cask, let paths = p.appPaths, !paths.isEmpty else { return nil }
        return await Task.detached(priority: .userInitiated) { find(p.name, prefix, paths) }.value
    }

    /// Moves the cask's apps back to Applications. Blocking: off the main thread.
    func putBack(_ shown: HalfRemovedCask, _ p: Package, prefix: String) -> Outcome {
        var out = Outcome()
        guard shown.canRecover, find(p.name, prefix, p.appPaths ?? []) == shown else { return Outcome(failure: .changed) }
        for a in shown.apps {
            guard let info = AppReplaceSafety.info(at: a.kept),
                  [info.shortVersion, info.bundleVersion].contains(where: { $0?.isEmpty == false }) else { return Outcome(failure: .unreadable(a)) }
            switch files.signature(a.kept) {
            case .valid: break
            case .unsigned: return Outcome(failure: .unsigned(a))
            case .invalid: return Outcome(failure: .damaged(a))
            }
        }
        for a in shown.apps {
            do {
                try files.move(a.kept, a.target)
            } catch {
                out.failure = Self.moveFailure(a, error)
                return out
            }
            out.back.append(a)
            do { try files.link(a.link, a.target) } catch { out.unlinked.append(a) }
            if a.kept != a.link { rmdir((a.kept as NSString).deletingLastPathComponent) }
        }
        return out
    }

    /// Right before `brew uninstall`. Blocking.
    func setAside(_ cask: HalfRemovedCask) -> Failure? {
        for a in cask.apps where a.kept != a.setAside {
            do {
                try files.makeFolder((a.setAside as NSString).deletingLastPathComponent)
                try files.move(a.kept, a.setAside)
            } catch {
                return Self.moveFailure(a, error)
            }
        }
        return nil
    }

    private static func moveFailure(_ a: HalfRemovedApp, _ error: Error) -> Failure {
        let e = error as NSError
        let posix = e.domain == NSPOSIXErrorDomain ? e : e.userInfo[NSUnderlyingErrorKey] as? NSError ?? e
        return .move(a, e.localizedDescription, denied: posix.domain == NSPOSIXErrorDomain && [Int(EPERM), Int(EACCES)].contains(posix.code))
    }
}

/// What a finished uninstall left of a cask, for its sheet.
public struct HalfRemovedNote: Equatable, Sendable {
    public var package: Package
    /// Of the confirmed settings and data, what is no longer there. nil:
    /// none were to be removed.
    public var gone: [String]?
}

extension AppStore {
    /// Every cask on the list, after a refresh.
    func reloadHalfRemoved() {
        guard let reader = deps.halfRemoved, let client = try? resolvedClient() else { return }
        let casks = packages.filter { $0.kind == .cask && $0.appPaths?.isEmpty == false }
        halfRemovedTask?.cancel()
        halfRemovedTask = Task { [weak self] in
            for _ in 0..<120 {
                var found: [Package.ID: HalfRemovedCask] = [:]
                let looks = self?.halfRemovedLooks ?? [:]
                for p in casks {
                    guard !Task.isCancelled else { return }
                    if let h = await reader.look(p, client.installation.prefix) { found[p.id] = h }
                }
                // An upgrade in Terminal passes through the same state, so a
                // new find counts only when no brew runs. The refresh's own
                // checks (vulnerabilities) are brew too: look again after them.
                let nothing = found.isEmpty && self?.halfRemoved.isEmpty != false
                let busy = nothing ? false : await self?.anotherHomebrewRuns() ?? false
                guard let self, !Task.isCancelled, !self.isUpgrading else { return }
                if busy { found = found.filter { self.halfRemoved[$0.key] == $0.value } }
                // A cask looked at meanwhile (Put Back, an uninstall): that look is newer.
                for (id, n) in self.halfRemovedLooks where looks[id] != n { found[id] = self.halfRemoved[id] }
                if self.halfRemoved != found { self.halfRemoved = found }
                guard busy else { return }
                try? await Task.sleep(for: self.halfRemovedRetry)
            }
        }
    }

    private func anotherHomebrewRuns() async -> Bool {
        await HomebrewBusyProbe(heldBrew: nil, table: deps.processTable, client: try? resolvedClient(),
                                processesBusy: deps.homebrewBusy, lockHeld: deps.brewLockHeld).check()
    }

    /// One cask's state, just read.
    private func setHalfRemoved(_ id: Package.ID, _ now: HalfRemovedCask?) {
        halfRemoved[id] = now
        halfRemovedLooks[id, default: 0] += 1
    }

    /// Reads one cask's state again. True: it is what was shown.
    func halfRemovedStillAsShown(_ p: Package) async -> Bool {
        guard let reader = deps.halfRemoved, let prefix = try? resolvedClient().installation.prefix else { return true }
        let shown = halfRemoved[p.id], now = await reader.look(p, prefix)
        setHalfRemoved(p.id, now)
        return now == shown
    }

    /// Put Back in Applications.
    public func putBackHalfRemoved(_ p: Package) async {
        guard let reader = deps.halfRemoved, let shown = halfRemoved[p.id],
              let prefix = try? resolvedClient().installation.prefix else { return }
        guard !refuseIfAccountCannotMutate() else { return }
        guard !isBusy else { return busyForHalfRemoved(p) }
        halfRemovedMessage[p.id] = nil
        putBackRunning = true
        defer { putBackRunning = false }
        guard await !anotherHomebrewRuns() else { return busyForHalfRemoved(p) }
        let outcome = await Task.detached(priority: .userInitiated) { reader.putBack(shown, p, prefix: prefix) }.value
        setHalfRemoved(p.id, await reader.look(p, prefix))
        halfRemovedMessage[p.id] = HalfRemovedText.outcome(outcome)
        if outcome.failure == nil { showBusyNotice(HalfRemovedText.outcome(outcome)) }
    }

    private func busyForHalfRemoved(_ p: Package) {
        halfRemovedMessage[p.id] = String(localized: "Homebrew is busy. Nothing was changed. Try again in a moment.")
    }

    /// Finish Uninstalling…: the uninstall sheet, which says what it deletes.
    public func finishUninstalling(_ p: Package) async {
        if upgrade?.isFinished == true, showUpgradeSheet {
            closeUpgrade()
            // The activity sheet closes first; the confirmation follows.
            try? await Task.sleep(for: .milliseconds(450))
        }
        guard let now = packages.first(where: { $0.id == p.id }) else { return }
        requestUninstall(now)
    }

    /// The last look before a cask's uninstall starts, after every other
    /// check: the state is the one confirmed, nothing is at the app's place
    /// (Homebrew would remove it), and the kept app is out of the way.
    /// Reinstall deletes the kept app first, and Upgrade fails: both wait.
    func halfRemovedSkipCheck(_ action: SessionAction, then other: ((Package) -> CommandQueue.SkipCheck?)?)
        -> ((Package) -> CommandQueue.SkipCheck?)? {
        guard [.uninstall, .reinstall, .upgrade].contains(action), let reader = deps.halfRemoved, let prefix = try? resolvedClient().installation.prefix else { return other }
        return { [weak self] p in
            let first = other?(p)
            guard p.kind == .cask else { return first }
            return { [weak self] in
                if let reason = await first?() { return reason }
                let now = await reader.look(p, prefix)
                var reason: String?
                if action != .uninstall {
                    reason = now.map { _ in HalfRemovedText.held(p) }
                } else if now != p.confirmedFinish || now?.canRecover == false {
                    reason = now == nil ? String(localized: "\(p.name) was not uninstalled: it changed since you confirmed. Uninstall it again.")
                        : String(localized: "\(p.name) was not uninstalled: an earlier uninstall of it stopped partway. Its details say what you can do.")
                } else if let now, let failure = await Task.detached(operation: { reader.setAside(now) }).value {
                    reason = String(localized: "\(p.name) was not uninstalled.") + " " + HalfRemovedText.failure(failure)
                }
                if let reason { await self?.noteUninstallHeld(reason) }
                return reason
            }
        }
    }

    private func noteUninstallHeld(_ reason: String) { upgrade?.appNotices.append(reason) }

    /// After an uninstall, whatever its result: whether the app is out of
    /// Applications and still with Homebrew.
    func noteHalfRemoved(_ session: UpgradeSession) async {
        guard let reader = deps.halfRemoved, let prefix = try? resolvedClient().installation.prefix else { return }
        for item in session.items where item.package.kind == .cask {
            let p = item.package, now = await reader.look(p, prefix)
            setHalfRemoved(p.id, now)
            halfRemovedMessage[p.id] = nil
            guard now != nil else { continue }
            var note = HalfRemovedNote(package: p)
            if let zap = p.confirmedZap, let exists = deps.leftovers?.exists {
                let paths = zap.items.filter { $0.fate != .ifEmpty }.map(\.path)
                note.gone = await Task.detached { paths.filter { !exists($0) } }.value
            }
            session.halfRemoved.append(note)
        }
    }
}

/// The words of it.
public enum HalfRemovedText {
    public static func names(_ c: HalfRemovedCask) -> String { ListFormatter.localizedString(byJoining: c.apps.map(\.name)) }
    static func path(_ s: String) -> String { LeftoverText.short(s) }

    public static func title(_ c: HalfRemovedCask) -> String {
        let twice = c.apps.filter(\.occupied).map(\.name)
        return twice.isEmpty ? String(localized: "\(names(c)) is no longer in Applications, but it isn't uninstalled")
            : String(localized: "There are two copies of \(ListFormatter.localizedString(byJoining: twice))")
    }

    public static func body(_ c: HalfRemovedCask) -> String {
        if let a = c.apps.first(where: \.occupied) {
            return String(localized: "An uninstall stopped partway. Homebrew kept \(a.name) at \(path(a.kept)), and there is another one at \(path(a.target)). Tankard won't touch either. Move the one you don't want to the Trash, then refresh.")
        }
        return String(localized: "The uninstall stopped partway, after Homebrew had moved it to its own folder: \(c.apps.map { path($0.kept) }.joined(separator: ", ")). Put it back, or finish uninstalling it.")
    }

    /// About its settings and data. `note` nil: seen without the run (after
    /// a relaunch).
    public static func data(_ note: HalfRemovedNote?) -> String? {
        guard let note else { return String(localized: "Some of its settings, data or background services may already be removed. Putting it back doesn't bring those back.") }
        guard let gone = note.gone else { return String(localized: "Its background services may already be removed. Putting it back doesn't bring those back.") }
        if gone.isEmpty { return String(localized: "None of the settings and data on your list were removed. Its background services may be.") }
        let shown = gone.prefix(5).map(path).joined(separator: "\n")
        return gone.count <= 5 ? String(localized: "Already removed, and putting it back doesn't bring these back:\n\(shown)")
            : String(localized: "Already removed, and putting it back doesn't bring these back:\n\(shown)\nand \(gone.count - 5) more")
    }

    static func outcome(_ o: HalfRemovedApps.Outcome) -> String {
        let back = ListFormatter.localizedString(byJoining: o.back.map(\.name))
        guard let f = o.failure else {
            return String(localized: "\(back) is back in Applications. If something in it doesn't work, reinstall it.")
        }
        return (o.back.isEmpty ? "" : String(localized: "\(back) is back in Applications.") + " ") + failure(f)
    }

    static func failure(_ f: HalfRemovedApps.Failure) -> String {
        switch f {
        case .changed:
            return String(localized: "Something changed on disk since you looked. Nothing was moved.")
        case .unreadable(let a):
            return String(localized: "Tankard can't read which version \(a.name) is, so it didn't move it. It is still at \(path(a.kept)).")
        case .unsigned(let a):
            return String(localized: "\(a.name) isn't signed, so Tankard can't check that it is whole and didn't move it. It is still at \(path(a.kept)).")
        case .damaged(let a):
            return String(localized: "\(a.name)'s signature doesn't check out, so Tankard didn't move it. It is still at \(path(a.kept)).")
        case .move(let a, let why, let denied):
            let text = String(localized: "\(a.name) couldn't be moved: \(why). It is still at \(path(a.kept)).")
            return denied ? text + " " + String(localized: "If macOS blocked it, allow Tankard in System Settings ▸ Privacy & Security ▸ App Management.") : text
        }
    }

    static func held(_ p: Package) -> String {
        String(localized: "\(p.name) was not changed: an earlier uninstall of it stopped partway. Its details say what you can do.")
    }

    /// What a Cancel does depends on the step Homebrew asks for: it goes on
    /// without stopping a service (and can finish, which deletes the app),
    /// but fails at a file, before or after it moved the app.
    public static func passwordLine(_ p: Package) -> String? {
        guard p.confirmedZap?.removal.needsPassword == true || (p.confirmedFinish != nil && AdminPassword.required(p)) else { return nil }
        return String(localized: "If you cancel the password, Homebrew may still uninstall the app, or stop partway. Tankard then says what is left.")
    }

    /// The uninstall sheet's line in place of "Deletes Foo from Applications".
    static func summary(_ p: Package, _ c: HalfRemovedCask) -> String {
        let place = c.apps.map { path($0.kept) }.joined(separator: ", ")
        // Still in Applications: an uninstall that stopped between two apps.
        let kept = Set(c.apps.map(\.target)), others = (p.appPaths ?? []).filter { !kept.contains($0) }
            .map { (($0 as NSString).lastPathComponent as NSString).deletingPathExtension }
        let also = others.isEmpty ? "" : " " + String(localized: "It also deletes \(ListFormatter.localizedString(byJoining: others)) from Applications.")
        return (p.confirmedZap != nil
            ? String(localized: "An earlier uninstall stopped partway. This deletes the copy Homebrew kept, at \(place), and its settings and data listed below.")
            : String(localized: "An earlier uninstall stopped partway. This deletes the copy Homebrew kept, at \(place).")) + also
    }
}
