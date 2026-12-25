import Foundation
import TankardCore

// "Also remove its settings and data" in the uninstall sheet: the list of
// what `brew uninstall --zap` would remove (CaskZap.swift), confirmed by the
// user, and looked at again on the click and right before brew starts.

/// Reads the installed cask's definition and the disk. Changes nothing.
public struct LeftoverReader: Sendable {
    /// Its `uninstall` and `zap`, by token and Homebrew prefix.
    public var definition: @Sendable (_ token: String, _ prefix: String) throws -> CaskRemoval
    public var scan: @Sendable (_ removal: CaskRemoval, _ prefix: String) throws -> ZapPlan
    public var exists: @Sendable (_ path: String) -> Bool

    public init(definition: @escaping @Sendable (String, String) throws -> CaskRemoval,
                scan: @escaping @Sendable (CaskRemoval, String) throws -> ZapPlan,
                exists: @escaping @Sendable (String) -> Bool) {
        self.definition = definition
        self.scan = scan
        self.exists = exists
    }
}

/// What the sheet shows about them.
public struct LeftoverReview: Equatable, Sendable {
    public enum State: Equatable, Sendable {
        /// The box is offered; nothing was looked for yet.
        case offered
        case looking
        case ready(ZapPlan)
        case unavailable(ZapUnavailable)
    }
    public var packageID: Package.ID
    public var state: State
    /// The list is not the one the user clicked Uninstall for.
    public var changed = false
    /// This app of the cask was open at the click.
    public var openApp: String?
    /// The click is looking again.
    public var checkingAgain = false

    public init(packageID: Package.ID, state: State, changed: Bool = false, openApp: String? = nil) {
        self.packageID = packageID
        self.state = state
        self.changed = changed
        self.openApp = openApp
    }

    public var plan: ZapPlan? { if case .ready(let p) = state { p } else { nil } }
}

extension LeftoverReader {
    public static func live() -> LeftoverReader {
        let home = NSHomeDirectory(), library = home + "/Library/", id = AppPaths.bundleID
        // Tankard's own files, with the previous versions and safety copies it keeps.
        let own = [library + "Application Support/" + id, library + "Preferences/" + id + ".plist", library + "Caches/" + id, Bundle.main.bundlePath]
        return LeftoverReader(
            definition: { token, prefix in
                try CaskRemoval.installed(caskroom: prefix + "/Caskroom", token: token, prefix: prefix, home: home,
                                          macOSMajor: ProcessInfo.processInfo.operatingSystemVersion.majorVersion)
            },
            scan: { try $0.scan(home: home, prefix: $1, protected: own) },
            exists: { path in
                var st = stat()
                return lstat(path, &st) == 0
            })
    }

    /// The definition and the files, read now.
    func look(_ token: String, _ prefix: String) async -> Result<ZapPlan, ZapUnavailable> {
        await Task.detached(priority: .userInitiated) {
            do {
                let removal = try definition(token, prefix)
                guard removal.hasZap else { return .failure(.noRecord) }
                return .success(try scan(removal, prefix))
            } catch {
                return .failure(error as? ZapUnavailable ?? .unreadableRecord)
            }
        }.value
    }
}

extension AppStore {
    /// One installed app Homebrew would let go of. Never Tankard: a zap
    /// takes its settings, restore points and the previous versions it keeps.
    nonisolated static func offersLeftovers(_ p: Package) -> Bool {
        p.kind == .cask && !p.pinned && p.unreadable == nil && p.name.lowercased() != "tankard" && !AutoUpdateSafeMode.isTankard(p)
            && !SelfInstall.isTankardCask(p)
    }

    /// The sheet opened: whether its cask has settings and data to offer.
    /// Reads the definition only; the files are looked for once the box is on.
    func prepareLeftovers(for p: Package) {
        clearLeftovers()
        guard let reader = deps.leftovers, Self.offersLeftovers(p), dependents(of: p).isEmpty,
              let prefix = try? resolvedClient().installation.prefix else { return }
        leftoverTask = Task { [weak self] in
            let found = await Task.detached { Result { try reader.definition(p.name, prefix) } }.value
            guard let self, !Task.isCancelled else { return }
            self.leftoverTask = nil
            switch found {
            case .success(let r):
                if r.hasZap { self.leftoverReview = LeftoverReview(packageID: p.id, state: .offered) }
            case .failure(let e):
                self.leftoverReview = LeftoverReview(packageID: p.id, state: .unavailable(e as? ZapUnavailable ?? .unreadableRecord))
            }
        }
    }

    /// The demo's tick waits for the box.
    public func waitForLeftovers() async { await leftoverTask?.value }

    func clearLeftovers() {
        leftoverTask?.cancel()
        leftoverTask = nil
        leftoverReview = nil
        removesLeftovers = false
    }

    /// The box. On: makes the list.
    public func setRemovesLeftovers(_ on: Bool) {
        guard var review = leftoverReview, let reader = deps.leftovers, let p = uninstallCandidate, p.id == review.packageID,
              let prefix = try? resolvedClient().installation.prefix else { return }
        if case .unavailable = review.state { return }
        leftoverTask?.cancel()
        leftoverTask = nil
        removesLeftovers = on
        review = LeftoverReview(packageID: p.id, state: on ? .looking : .offered)
        leftoverReview = review
        guard on else { return }
        leftoverTask = Task { [weak self] in
            let found = await reader.look(p.name, prefix)
            guard let self, !Task.isCancelled else { return }
            self.leftoverTask = nil
            self.showLeftovers(found)
        }
    }

    private func showLeftovers(_ found: Result<ZapPlan, ZapUnavailable>) {
        switch found {
        case .success(let plan):
            leftoverReview?.state = .ready(plan)
        case .failure(let why):
            leftoverReview?.state = .unavailable(why)
            removesLeftovers = false
        }
    }

    /// The package as its uninstall step would run it: with the list on
    /// screen when the box is on. What the sheet's command is made from.
    public func uninstallAsConfirmed(_ p: Package) -> Package {
        guard removesLeftovers, leftoverReview?.packageID == p.id, let plan = leftoverReview?.plan else { return p }
        var out = p
        out.confirmedZap = plan
        return out
    }

    /// The box is on and there is no list to confirm yet.
    public var leftoversPending: Bool {
        removesLeftovers && (leftoverReview?.plan == nil || leftoverReview?.checkingAgain == true)
    }

    /// The box is on in this package's sheet.
    func removesLeftovers(of p: Package) -> Bool {
        removesLeftovers && leftoverReview?.packageID == p.id && uninstallCandidate?.id == p.id
    }

    /// The click on Uninstall with the box on: looks again. nil: nothing may
    /// run (the sheet stays and shows why, or it was closed meanwhile).
    func confirmLeftovers(_ p: Package) async -> ZapPlan? {
        guard let shown = leftoverReview?.plan, leftoverReview?.checkingAgain == false, let reader = deps.leftovers,
              let prefix = try? resolvedClient().installation.prefix else { return nil }
        leftoverReview?.openApp = openAppName(p)
        guard leftoverReview?.openApp == nil else { return nil }
        leftoverReview?.checkingAgain = true
        let found = await reader.look(p.name, prefix)
        // Closed, cleared, or ticked again since the click.
        guard removesLeftovers(of: p), leftoverReview?.checkingAgain == true else { return nil }
        leftoverReview?.checkingAgain = false
        guard let now = packages.first(where: { $0.id == p.id }), Self.offersLeftovers(now) else {
            clearLeftovers()
            return nil
        }
        if case .success(let plan) = found, !plan.needsNewConsent(after: shown) { return shown }
        showLeftovers(found)
        leftoverReview?.changed = true
        return nil
    }

    private func openAppName(_ p: Package) -> String? {
        AutoUpdateSafeMode.runningApps(p, running: autoUpdate.conditions.runningApps()).first?.name
    }

    /// The last look, right before brew starts and after every other check:
    /// what was confirmed must still cover what a zap would remove.
    func leftoverSkipCheck(_ action: SessionAction, then other: ((Package) -> CommandQueue.SkipCheck?)?)
        -> ((Package) -> CommandQueue.SkipCheck?)? {
        guard action == .uninstall else { return other }
        return { [weak self] p in
            let first = other?(p)
            guard let confirmed = p.confirmedZap else { return first }
            return { [weak self] in
                if let reason = await first?() { return reason }
                return await self?.leftoverRefusal(p, confirmed) ?? nil
            }
        }
    }

    private func leftoverRefusal(_ p: Package, _ confirmed: ZapPlan) async -> String? {
        var reason: String?
        if let reader = deps.leftovers, let prefix = try? resolvedClient().installation.prefix,
           case .success(let plan) = await reader.look(p.name, prefix) {
            if plan.needsNewConsent(after: confirmed) {
                reason = String(localized: "\(p.name) was not uninstalled: what would be removed with it changed since you confirmed the list. Uninstall it again to see the new list.")
            }
        } else {
            reason = String(localized: "\(p.name) was not uninstalled: Tankard couldn't check again what would be removed with it.")
        }
        if reason == nil, let app = openAppName(p) {
            reason = String(localized: "\(p.name) was not uninstalled: \(app) was opened again. Quit it, then uninstall again.")
        }
        if let reason { upgrade?.appNotices.append(reason) }
        return reason
    }

    /// brew exits 0 even when it couldn't remove a file, so the confirmed
    /// list is looked at after the run.
    func noteLeftoversStillThere(_ session: UpgradeSession) {
        guard session.action == .uninstall, let reader = deps.leftovers else { return }
        let paths = session.items.filter { $0.state == .done }
            .flatMap { $0.package.confirmedZap?.items ?? [] }.filter { $0.fate != .ifEmpty }.map(\.path)
        guard !paths.isEmpty else { return }
        Task { [weak session] in
            let left = await Task.detached { paths.filter(reader.exists) }.value
            guard let session, !left.isEmpty else { return }
            session.appNotices.append(LeftoverText.stillThere(left))
        }
    }
}

/// The words of the list.
public enum LeftoverText {
    public static func short(_ path: String, home: String = NSHomeDirectory()) -> String {
        path == home || path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }

    static func stillThere(_ paths: [String]) -> String {
        let shown = paths.prefix(5).map { short($0) }.joined(separator: "\n")
        return paths.count <= 5 ? String(localized: "Homebrew was asked to remove these, but they are still on this Mac:\n\(shown)")
            : String(localized: "Homebrew was asked to remove these, but they are still on this Mac:\n\(shown)\nand \(paths.count - 5) more")
    }

    public static func heading(_ fate: ZapFate, count: Int) -> String {
        switch fate {
        case .trash: String(localized: "Moved to the Trash (\(count))")
        case .forGood: String(localized: "Deleted for good (\(count))")
        case .ifEmpty: String(localized: "Folders deleted if they are empty (\(count))")
        }
    }

    public static func step(_ s: ZapStep) -> String {
        let names = s.names.joined(separator: ", ")
        return switch s.kind {
        case .script: String(localized: "Runs a script: \(names)")
        case .launchctl: String(localized: "Stops and removes background services: \(names)")
        case .quit: String(localized: "Quits apps: \(names)")
        case .signal: String(localized: "Ends processes: \(names)")
        case .loginItem: String(localized: "Removes login items: \(names)")
        case .kext: String(localized: "Removes kernel extensions: \(names)")
        case .pkgutil: String(localized: "Deletes everything these installer packages put on this Mac: \(names)")
        case .caskCommands: String(localized: "Runs the cask's own uninstall commands")
        }
    }

    public static func unavailable(_ why: ZapUnavailable) -> String {
        switch why {
        case .noRecord:
            String(localized: "Its settings and data can't be removed from here: Homebrew has no record of which files belong to the version you installed.")
        case .unreadableRecord, .unknownStep, .unsupportedPattern, .otherMacOS:
            String(localized: "Its settings and data can't be removed from here: Tankard can't tell exactly which files Homebrew would remove.")
        case .tooBroad(let path):
            String(localized: "Its settings and data can't be removed from here: Homebrew would also remove \(path), which holds other things.")
        }
    }
}
