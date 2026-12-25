import Foundation
import OSLog
import TankardCore

// Tankard ▸ Check for Tankard Updates… (see SelfUpdate.swift).
extension AppStore {
    /// The menu item works only with a feed (not in demo mode or tests).
    public var canCheckForTankardUpdates: Bool { deps.updateFeed != nil && selfUpdate != .checking }

    /// The tankard cask from d4rkwyng/tap that installed this app, if any.
    public var tankardCask: Package? {
        deps.selfCaskOverride ?? SelfInstall.brewPackage(in: packages, bundlePath: deps.bundlePath)
    }

    /// One GET to GitHub, then the sheet shows the result. 0.8.3: when the
    /// list on screen doesn't show the tankard cask but brew's Caskroom has
    /// one (the cask was installed after the status cache was written, and
    /// the cache is under an hour old), the list is re-read first, so the
    /// sheet offers Upgrade with Homebrew rather than Download.
    public func checkForTankardUpdates() {
        guard let feed = deps.updateFeed, selfUpdate != .checking, !selfReplaced else { return }
        selfUpdate = .checking
        showSelfUpdate = true
        let reread = needsSelfCaskRead
        Task {
            async let result = feed.check(current: TankardVersion.string)
            if reread { await refresh(manual: false) }
            self.selfUpdate = await result
        }
    }

    /// No tankard cask in the list, but `<prefix>/Caskroom/tankard` exists.
    var needsSelfCaskRead: Bool {
        guard tankardCask == nil, let client = try? resolvedClient() else { return false }
        let room = (client.installation.prefix as NSString).appendingPathComponent("Caskroom/tankard")
        return deps.selfCaskroomExists(room)
    }

    public func closeSelfUpdate() {
        showSelfUpdate = false
        if selfUpdate != .checking { selfUpdate = nil }
    }

    /// 0.9.17: whether the tap's version is at least the one the sheet
    /// offered. true when either can't be compared.
    nonisolated static func tapReaches(_ offered: String, offers tap: String?) -> Bool {
        guard let want = SemanticVersion(offered), let have = tap.flatMap(SemanticVersion.init) else { return true }
        return have >= want
    }

    /// Upgrade with Homebrew: `brew update` first (Tankard's runs skip
    /// brew's auto-update, and the tap must know the new version), then
    /// the normal upgrade of the cask through the queue and sheet.
    public func upgradeTankardWithBrew(to version: String) {
        guard tankardCask != nil, !isBusy, !selfReplaced else { return }
        showSelfUpdate = false
        Task {
            await refresh(manual: true)
            if let p = tankardCask, p.upgradeAvailable, Self.tapReaches(version, offers: p.currentVersion) {
                selfUpdate = nil
                await requestUpgrade([p])
            } else {
                selfUpdate = .failed(String(localized: "Homebrew doesn't list Tankard \(version) yet: the tap can take a little while after a release. Try again later, or download it."))
                showSelfUpdate = true
            }
        }
    }

    /// After a run: the tankard cask upgraded, so the app on disk is new
    /// and this process is the old one.
    /// 0.9.11: also when a step was held or refused because Tankard had
    /// been replaced on disk during the run (by this run or by brew in
    /// Terminal): this process is the old one either way.
    /// 0.9.11 (hardening): decided by the bundle on disk only
    /// (SelfBundleIdentity, `bundleReplacedOnDisk`), never by brew's output
    /// or a sheet outcome: a cask can print the helper's words, and this
    /// latch stops refreshes, runs and background updates for the rest of
    /// the process. Without the identity check (tests, `swift run`, demo),
    /// the tankard cask's own step finishing, as before 0.9.11.
    func selfUpgradeFinished(_ session: UpgradeSession) {
        guard session.action == .upgrade else { return }
        let replaced = session.selfReplacedCheck != nil
            ? session.bundleReplacedOnDisk
            : session.items.contains(where: { $0.state == .done && SelfInstall.isTankardCask($0.package) })
        if replaced {
            selfReplaced = true
            offerRelaunch = true
        }
    }

    /// The "Tankard was upgraded" alert's Relaunch: the same quit-then-open
    /// helper as the App Management relaunch (deps.relaunch). It closes
    /// every sheet, quits this process, and the helper opens the new bundle
    /// only once this pid has exited, so two Tankards never run. Without a
    /// relaunch (a build run outside an app bundle) or if the helper can't
    /// start: say to quit and reopen.
    public func relaunchAfterSelfUpgrade() {
        offerRelaunch = false
        dismissPresentations()
        if relaunchRefused() { return }
        if let relaunch = deps.relaunch, relaunch() { return }
        error = StoreError(title: String(localized: "Couldn't relaunch Tankard"),
                           detail: Self.quitAndReopen)
    }

    /// Every sheet the store presents, closed in its own state, so SwiftUI
    /// doesn't put one back after the relaunch ends it in AppKit (AppKit
    /// refuses to terminate under a sheet; the first e2e run saw the first
    /// terminate refused with the History sheet's state still set).
    /// The same set as `isSheetPresented` (Pins.swift); a test keeps them
    /// in step.
    func dismissPresentations() {
        if upgrade.map(\.isFinished) ?? true { showUpgradeSheet = false }
        showSelfUpdate = false
        uninstallCandidate = nil
        uninstallPackages = []
        pinnedUpgradeConfirmation = nil
        reinstallConfirmation = nil
        cancelUninstallAutoremoveReview()
        showCleanupSheet = false
        closeStorage()
        managementSheet = nil
        showAutoUpdateLog = false
        toolSheet = nil
        // 0.8.10: Adopt Apps' Replace plan sits on its sheet.
        adopt.pendingReplace = nil
        restorePoints.isShowing = false
        insights.postInstallNotes = nil
        // Counted by isSheetPresented but missing here before 0.8.5.
        brewfile.dismiss()
        discover?.confirmInstall = nil
    }

    /// 0.9.11: the finished run sheet's line next to Relaunch Tankard.
    public static var selfReplacedSheetLine: String {
        String(localized: "Tankard was upgraded during this run. The new version isn't running until you relaunch Tankard.")
    }

    /// 0.9.11 (hardening): under that line, the steps that didn't run because
    /// they needed the password after Tankard was replaced
    /// (UpgradeSession.waitingForRelaunch). After the relaunch nothing offers
    /// them again on its own (the run is over, its journal gone), so the
    /// sheet names them. nil: none.
    public static func selfReplacedHeldLine(_ packages: [Package]) -> String? {
        guard !packages.isEmpty else { return nil }
        let names = ListFormatter.localizedString(byJoining: packages.map(\.name))
        return String(localized: "Not run: \(names). They need your password, which Tankard can ask for only after it relaunches. Relaunch Tankard, then upgrade them again.")
    }

    /// 0.9.11 (hardening): the bundle at Tankard's path isn't signed the way
    /// this Tankard is (RelaunchTrust): it is not opened, Tankard keeps
    /// running, and the user is told to reopen it themselves. true: refused
    /// (the alert is set).
    func relaunchRefused() -> Bool {
        guard let check = deps.relaunchVerdict, case .refuse(let why) = check() else { return false }
        Self.relaunchLog.error("relaunch: not reopening: \(why, privacy: .private)")
        error = StoreError(title: Self.reopenYourselfTitle, detail: Self.reopenYourself)
        return true
    }

    static let relaunchLog = Logger(subsystem: AppPaths.bundleID, category: "relaunch")

    public static var reopenYourselfTitle: String { String(localized: "Reopen Tankard yourself") }

    public static var reopenYourself: String {
        String(localized: "The Tankard app on disk isn't signed the way this copy is (another developer, or no valid signature), so Tankard didn't open it. Quit Tankard, then open a copy you trust yourself.")
    }

    /// The relaunch couldn't quit this copy (or couldn't start).
    public static var quitAndReopen: String {
        String(localized: "Quit Tankard and open it again to use the new version.")
    }

    /// The relaunch started but this process is still running: something
    /// refused to let it quit. The helper opens nothing; the user quits.
    public func relaunchGaveUp() {
        terminationCancelled()
        error = StoreError(title: String(localized: "Couldn't relaunch Tankard"), detail: Self.quitAndReopen)
    }

    /// A stand-in tankard cask for screenshots of the brew-installed sheet.
    public nonisolated static func demoTankardCask(bundlePath: String, version: String = TankardVersion.string) -> Package {
        var p = Package.command("tankard")
        p.id = "cask:d4rkwyng/tap/tankard"
        p.kind = .cask
        p.name = "tankard"
        p.fullName = UpdateFeed.tapCask
        p.tap = "d4rkwyng/tap"
        p.installedVersion = version
        p.installedVersions = [version]
        p.appPaths = [bundlePath]
        return p
    }
}
