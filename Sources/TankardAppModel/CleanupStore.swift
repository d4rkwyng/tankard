import Foundation
import Observation
import TankardCore

/// The Cleanup sheet: `brew cleanup -n` (dry run, read-only, off the queue),
/// brew's download cache size (`brew --cache`, `du -sk`), then the real
/// `brew cleanup` through the queue when the user clicks Clean up.
@Observable @MainActor
public final class CleanupStore {
    public enum Phase: Equatable, Sendable {
        case idle, running, ready
        case failed(String)
    }

    public private(set) var phase: Phase = .idle
    public private(set) var dryRun: CleanupDryRun?
    /// brew's exit code for the dry run (it can be non-zero and still list items).
    public private(set) var exitCode: Int32 = 0
    public private(set) var cachePath: String?
    public private(set) var cacheBytes: Int64?
    public private(set) var measuringCache = false

    @ObservationIgnored let client: BrewClient
    @ObservationIgnored let env: [String: String]
    /// 0.8.5 (bug hunt M1): the formulae whose old versions Clean Up leaves
    /// alone, because "Keep the previous version after upgrades" is on and
    /// Restore Points rolls back to them. Empty when the setting is off.
    public let kept: [String]
    /// Whether "Keep the previous version after upgrades" is on.
    public let keepPrevious: Bool
    /// brew's own variable for "don't touch these formulae", on the dry run
    /// and on the real `brew cleanup` alike (so the preview is what runs).
    public let extraEnvironment: [String: String]
    /// 0.8.5: brew.env sets HOMEBREW_NO_CLEANUP_FORMULAE
    /// itself, and bin/brew exports it over Tankard's, so its list decides
    /// what is kept. Tankard then adds nothing and says so (only when it
    /// would have kept something).
    public let brewEnvDecides: Bool
    /// 0.9.4 (QA hold A1): why Clean Up cannot run from this sheet (plain
    /// text for the sheet); nil when it can.
    public let autoremoveRefusal: String?

    /// `brewEnvSetsKeep`: a brew.env file sets HOMEBREW_NO_CLEANUP_FORMULAE.
    public init(client: BrewClient, env: [String: String], kept: [String] = [], keepPrevious: Bool = false,
                brewEnvSetsKeep: Bool = false, autoremoveRefusal: String? = nil) {
        self.autoremoveRefusal = autoremoveRefusal
        self.client = client
        self.env = env
        self.kept = brewEnvSetsKeep ? [] : kept
        self.keepPrevious = keepPrevious
        brewEnvDecides = brewEnvSetsKeep && !kept.isEmpty
        extraEnvironment = CleanupKeep.environment(self.kept, existing: env[CleanupKeep.key])
    }

    // 0.9.4 (QA hold A1): no copyable `brew cleanup` here. Pasted into a
    // terminal it runs under that shell's environment and brew.env, where
    // brew's autoremove may be on, and uninstalls formulae no preview listed.
    public var dryRunCommand: String { BrewCommands.display(BrewCommands.cleanupDryRunArguments) }

    /// 0.8.5 (M1): old versions this Clean Up would remove, as "xz 5.8.1".
    /// Restore Points can roll back to an old version only while it is on
    /// disk, so these are listed apart and Clean Up isn't the Return default.
    public var removesRollbackVersions: [String] {
        (dryRun?.items ?? []).filter { $0.kind == .oldVersion }.compactMap { CleanupKeep.kegLabel($0.path) }
    }

    /// Whether Return runs Clean Up: not while it would remove versions
    /// you could roll back to.
    public var cleanUpIsDefault: Bool { removesRollbackVersions.isEmpty }

    /// "Keeps the old versions of xz and 2 more for Restore Points …"
    public var keptNote: String? {
        if brewEnvDecides {
            return String(localized: "Your Homebrew settings (brew.env) decide which old versions Clean Up keeps.")
        }
        guard !kept.isEmpty else { return nil }
        let names = kept.prefix(3).joined(separator: ", ") + (kept.count > 3 ? String(localized: " and \(kept.count - 3) more") : "")
        return String(localized: "Keeps the old versions of \(names) for Restore Points, because “Keep the previous version after upgrades” is on.")
    }

    /// brew's problem lines, when it exited non-zero.
    public var problem: String? {
        guard let d = dryRun, exitCode != 0 || !d.errors.isEmpty else { return nil }
        let lines = d.errors.isEmpty ? [String(localized: "brew cleanup -n exited \(exitCode).")] : d.errors
        return lines.prefix(3).joined(separator: "\n")
    }

    /// What the dry run gets: the keep list, and HOMEBREW_NO_AUTOREMOVE=1
    /// as the real run has it (over an inherited value), so the preview is
    /// what runs.
    var dryRunEnvironment: [String: String] {
        env.merging(extraEnvironment) { $1 }.merging(AppStore.cleanupEnvironment(.cleanup)) { $1 }
    }

    public func load() async {
        guard phase != .running else { return }
        phase = .running
        let client = self.client, env = self.env, dryRunEnvironment = self.dryRunEnvironment
        let cache = await client.cachePath(env: env)
        cachePath = cache
        measuringCache = cache != nil
        async let size: Int64? = cache == nil ? nil : client.diskUsage(cache!)
        do {
            let (d, code) = try await client.cleanupDryRun(env: dryRunEnvironment, cachePath: cache)
            dryRun = d
            exitCode = code
            phase = .ready
        } catch {
            phase = .failed(String(describing: error))
        }
        cacheBytes = await size
        measuringCache = false
    }
}

/// 0.8.5: a cask in an upgrade whose app is open now.
public struct RunningCaskApp: Hashable, Sendable {
    public var packageID: String
    /// The app's name as Finder shows it ("Google Chrome").
    public var name: String
    /// 0.9.4 (bug hunt R4): which running app this is (its path, else its
    /// bundle id): a cask with two apps has one of these for each open one.
    public var identity: String
    /// 0.9.12: an input-hook app that "Don't quit running apps during
    /// upgrades" holds (the run leaves it open), so the plan must not say
    /// Tankard will quit it.
    public var held: Bool
    public init(packageID: String, name: String, identity: String? = nil, held: Bool = false) {
        self.packageID = packageID
        self.name = name
        self.identity = identity ?? name
        self.held = held
    }
}

/// 0.8.5 (bug hunt M1): Clean Up used to remove the old versions "Keep the
/// previous version after upgrades" keeps for Restore Points. brew's
/// HOMEBREW_NO_CLEANUP_FORMULAE makes `brew cleanup` (and its `-n` preview)
/// skip the listed formulae's old versions; the rest is cleaned as before
/// (brew 7.0.14, Homebrew/cleanup.rb `clean!`, checked against a probe tap:
/// the kept keg leaves the preview, its old download stays in it).
public enum CleanupKeep {
    public static let key = "HOMEBREW_NO_CLEANUP_FORMULAE"

    /// The formulae with more than one version installed, when the setting
    /// is on (by short name: brew matches the name or an alias).
    public static func keptFormulae(_ packages: [Package], keepPrevious: Bool) -> [String] {
        guard keepPrevious else { return [] }
        let names = packages.filter { $0.kind == .formula && Set($0.installedVersions).count > 1 }.map(\.name)
        return Array(Set(names)).sorted()
    }

    /// The variable with `kept` added to what brew.env already lists.
    public static func environment(_ kept: [String], existing: String?) -> [String: String] {
        guard !kept.isEmpty else { return [:] }
        var list = split(existing)
        for name in kept where !list.contains(name) { list.append(name) }
        return [key: list.joined(separator: ",")]
    }

    static func names(_ value: String?) -> Set<String> { Set(split(value)) }

    private static func split(_ value: String?) -> [String] {
        (value ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// "/opt/homebrew/Cellar/xz/5.8.1" → "xz 5.8.1".
    public static func kegLabel(_ path: String) -> String? {
        guard let r = path.range(of: "/Cellar/") else { return nil }
        let parts = path[r.upperBound...].split(separator: "/")
        guard parts.count >= 2 else { return parts.first.map(String.init) }
        return "\(parts[0]) \(parts[1])"
    }
}

/// Upgrade All's flag and the skip/hold baseline, carried
/// from Confirm through App Management. A rebuilt plan copies these, so a
/// skip or hold gained after Upgrade All opened still leaves. A hand-picked
/// request uses `handPicked` (not Upgrade All, empty baselines).
struct PlanOrigin: Equatable, Sendable {
    var isUpgradeAll: Bool
    var skippedWhenOpened: Set<Package.ID>
    var heldWhenOpened: Set<Package.ID>
    /// The connection-critical casks the plan named as running while someone
    /// is connected remotely (`UpgradePlan.remoteSafe`).
    var remoteNamed: Set<Package.ID> = []
    var waitingWhenOpened: Set<Package.ID> = []

    /// Not Upgrade All, and nothing was already skipped or held.
    static let handPicked = PlanOrigin(isUpgradeAll: false, skippedWhenOpened: [], heldWhenOpened: [])
}

/// The upgrade sheet's first page when something would compile: every
/// package with its bottle-or-compile mark, and "Skip packages that would
/// compile".
public struct UpgradePlan: Equatable, Sendable, Identifiable {
    public struct Row: Equatable, Sendable, Identifiable {
        public var package: Package
        public var warning: CompileWarning?
        /// The waiting packages brew upgrades along with it.
        public var waitingAlong: [Package] = []
        public var id: String { package.id }

        public init(package: Package, warning: CompileWarning?, waitingAlong: [Package] = []) {
            self.package = package
            self.warning = warning
            self.waitingAlong = waitingAlong
        }
    }

    public var id = UUID()
    public var rows: [Row]
    public var skipCompiling = false
    /// 0.8.5 (newbie review H2): the apps of casks in this plan that are
    /// open now ("Google Chrome"). brew closes a running app to upgrade its
    /// cask, so the plan page says so before starting. Empty when nothing is
    /// open or "Don't quit running apps during upgrades" is on.
    public var runningApps: [RunningCaskApp] = []
    /// 0.9.16: apps that stay open because "Don't quit running apps" is on.
    /// Not the close-apps list: brew will not quit these.
    public var keepsRunningApps: [RunningCaskApp] = []
    /// Apps set to Skip that are open: Upgrade All left them out.
    public var openSkipped: [Package] = []
    /// 0.9.16: class A apps open during a remote upgrade (`--no-quit`).
    public var classARunningNames: [String] = []
    /// 0.9.4 (bug hunt R1 review): set when a read while the plan was open
    /// changed what it runs (an automatic update upgraded some of it).
    public var changedNote: String?
    /// 0.9.4 (QA hold, R3): the packages in this plan that were selected
    /// while the filter or the search hid their rows.
    public var hiddenIDs: Set<Package.ID> = []
    /// 0.9.10: while the Mac is connected remotely. `remoteSafe`: class A
    /// casks in this plan, run with brew's `--no-quit`. `remoteDeferred`:
    /// class B casks asked for by name, which can't run now (offered
    /// "Upgrade when at this Mac"). `remoteLeftOut`: casks Upgrade All left
    /// out. Empty when no remote session was seen.
    public var remoteSafe: [Package] = []
    public var remoteDeferred: [Package] = []
    public var remoteLeftOut: [Package] = []
    /// 0.9.11: the left-out casks a single-package upgrade can still run
    /// while remote (class A, with `--no-quit`). The rest can't run from here.
    public var remoteLeftOutRunnable: [Package] = []
    /// 0.9.11: whether the plan was built for an explicit selection (else
    /// Upgrade All), so Confirm can split it again the same way.
    public var remoteExplicit = false
    /// True only for Upgrade All (`makeUpgradePlan` with
    /// `explicit == false`), and for a plan App Management rebuilt from
    /// that origin. A hand-picked plan stays false. `remoteExplicit` is
    /// separate and stays false on an App Management rebuild.
    /// Only an Upgrade All plan drops a package that gained a skip or a
    /// self-update hold after it opened.
    public var isUpgradeAll = false
    /// Ids already version-skipped when the plan opened.
    /// Kept across revalidation and a remote resplit. Those replace the
    /// row's package, so the flag on that copy is not the baseline.
    public var skippedWhenOpened: Set<Package.ID> = []
    /// Ids already left to their own updater when the plan opened.
    public var heldWhenOpened: Set<Package.ID> = []
    /// Ids whose version was already waiting when the plan opened.
    public var waitingWhenOpened: Set<Package.ID> = []
    /// Resume and Retry only cover the versions in the original run.
    public struct LeftOutKey: Hashable, Sendable {
        let id: Package.ID
        let targetVersion: String?
    }
    var confirmedLeftOut: Set<LeftOutKey> = []

    /// What Confirm passes into the run, so App Management can rebuild
    /// this plan as the same Upgrade All request.
    var origin: PlanOrigin {
        PlanOrigin(isUpgradeAll: isUpgradeAll, skippedWhenOpened: skippedWhenOpened, heldWhenOpened: heldWhenOpened,
                   remoteNamed: Set(remoteSafe.map(\.id)), waitingWhenOpened: waitingWhenOpened)
    }
    /// 0.9.10: nothing here can run now: the only thing on offer is
    /// "Upgrade when at this Mac".
    public var waitsForThisMac: Bool { rows.isEmpty && !remoteDeferred.isEmpty }
    /// 0.9.11: Upgrade All left every candidate out (remote): there is
    /// nothing to confirm, so the sheet only explains and offers OK.
    public var nothingFromHere: Bool { rows.isEmpty && remoteDeferred.isEmpty && !(remoteLeftOut.isEmpty && openSkipped.isEmpty) }
    /// That sheet's title.
    public var nothingTitle: String {
        remoteLeftOut.isEmpty ? String(localized: "Nothing to upgrade while these apps are open") : RemoteUpgrade.nothingFromHereTitle
    }
    /// The open apps Upgrade All leaves out, because they are set to Skip.
    public var openSkippedNote: String? {
        guard !openSkipped.isEmpty else { return nil }
        let list = ListFormatter.localizedString(byJoining: openSkipped.map(AppStore.inputHookHeldName))
        return openSkipped.count == 1
            ? String(localized: "\(list) is open, so it is left out, as you chose for it. Quit it first, or upgrade it by itself.")
            : String(localized: "\(list) are open, so they are left out, as you chose for them. Quit them first, or upgrade them by themselves.")
    }
    static var openedMeanwhileNote: String {
        String(localized: "An app you chose to skip while it's open was opened, so it left this plan.")
    }

    public init(packages: [Package], classifier: CompileClassifier, among inventory: [Package]? = nil) {
        // 0.8.5: in the order the run takes (password casks last).
        // 0.9.11: and Tankard's own cask after them (`runOrder`).
        // The inventory is every installed package, so a bottled upgrade
        // that would compile a dependency is marked like one with no bottle.
        let graph = inventory ?? packages
        let waits = graph.contains { $0.waitingUntil != nil } ? DependencyGraph(graph) : nil
        rows = AdminPassword.runOrder(packages).map { p in
            Row(package: p, warning: classifier.upgradeWarning(p, among: graph),
                waitingAlong: waits.map { Self.waitingAlong(p, graph: $0) } ?? [])
        }
    }

    public var compiling: [Package] { rows.filter { $0.warning != nil }.map(\.package) }
    public var hasCompiling: Bool { rows.contains { $0.warning != nil } }
    /// 0.8.3: casks whose installer brew runs with sudo: the dialog will
    /// ask for the administrator password.
    public var needingPassword: [Package] { rows.map(\.package).filter(AdminPassword.required) }
    /// Whether the plan page is shown before starting (else it starts at once).
    public var needsConfirmation: Bool {
        hasCompiling || !needingPassword.isEmpty || !runningAppsToRun.isEmpty || !inputHookCaskAppsToRun.isEmpty || selfUpgradeNote != nil
            || !remoteSafe.isEmpty || !remoteDeferred.isEmpty || !remoteLeftOut.isEmpty || !openSkipped.isEmpty
            || upgradeAllLeftOut.contains { !confirmedLeftOut.contains(Self.leftOutKey($0)) }
            || keepsRunningNote != nil || classARestartNote != nil || !waitingAlong.isEmpty
    }

    private static func isLeftOut(_ package: Package) -> Bool {
        package.isManualUpgradeTarget && !package.isUpgradeTarget
    }

    static func leftOutKey(_ package: Package) -> LeftOutKey {
        LeftOutKey(id: package.id, targetVersion: package.currentVersion)
    }

    static func leftOutKeys(_ packages: [Package]) -> Set<LeftOutKey> {
        Set(packages.filter(isLeftOut).map(leftOutKey))
    }

    /// Explicit picks that Upgrade All skips, in the order Start will run them.
    public var upgradeAllLeftOut: [Package] {
        guard remoteExplicit else { return [] }
        return toRun.filter(Self.isLeftOut)
    }

    /// Waiting packages that aren't in this run, but that brew upgrades along
    /// with something that is (an outdated dependency or dependent).
    public var waitingAlong: [Package] {
        let run = toRun
        var seen = Set(run.map(\.id))
        let ids = seen
        return rows.filter { ids.contains($0.id) }.flatMap(\.waitingAlong).filter { seen.insert($0.id).inserted }
    }
    public var waitingAlongNote: String? {
        let names = waitingAlong.map(\.name)
        guard !names.isEmpty else { return nil }
        return String(localized: "Homebrew may also upgrade \(UpgradeMenu.limitedNameList(names)), still waiting under Wait before upgrading, because something in this plan needs it or is needed by it.",
                      bundle: L10n.bundle)
    }
    static var waitStartedNote: String {
        String(localized: "Some packages have a new version that is waiting, so they left this plan. The plan now shows what is still outdated.")
    }

    public var upgradeAllLeftOutNote: String? {
        let names = upgradeAllLeftOut.map(\.name)
        guard !names.isEmpty else { return nil }
        if upgradeAllLeftOut.contains(where: { $0.waitingUntil != nil }) {
            return String(localized: "Upgrade All leaves out versions that are waiting or skipped, and self-updating apps. You selected \(UpgradeMenu.limitedNameList(names)) for this upgrade.",
                          bundle: L10n.bundle)
        }
        return String(localized: "Upgrade All leaves out skipped versions and self-updating apps. You selected \(UpgradeMenu.limitedNameList(names)) for this upgrade.",
                      bundle: L10n.bundle)
    }

    /// The open apps among what Start runs (a skipped package's app isn't
    /// touched).
    /// 0.8.9 (confirm run on 26, polish): not Tankard itself. brew replaces
    /// it on disk while it keeps running, and Tankard then offers to
    /// relaunch (`selfUpgradeNote`); the sheet said it would be "closed
    /// during the upgrade and opened again afterwards".
    public var runningAppsToRun: [String] { runningCaskAppsToRun.map(\.name) }

    /// 0.9.4 (bug hunt R4): the same, each app with its identity.
    public var runningCaskAppsToRun: [RunningCaskApp] {
        let run = Set(toRun.filter { !SelfInstall.isTankardCask($0) && !AppStore.isInputHook($0) }.map(\.id))
        return runningApps.filter { run.contains($0.packageID) }
    }

    /// 0.9.12: the open apps of input-hook casks among what Start runs:
    /// Tankard quits them itself first and doesn't reopen them.
    public var inputHookCaskAppsToRun: [RunningCaskApp] {
        let hooks = Set(toRun.filter(AppStore.isInputHook).map(\.id))
        return runningApps.filter { hooks.contains($0.packageID) }
    }

    /// "Tankard will quit Wispr Flow first, …" nil when none is open.
    public var inputHookNote: String? {
        let names = inputHookCaskAppsToRun.filter { !$0.held }.map(\.name)
        guard !names.isEmpty else { return nil }
        let list = ListFormatter.localizedString(byJoining: names)
        return names.count == 1
            ? String(localized: "Tankard will quit \(list) before upgrading it, because it watches your keyboard, and won't reopen it. Save your work in it first. macOS may ask you to allow it again in Privacy & Security.")
            : String(localized: "Tankard will quit \(list) before upgrading them, because they watch your keyboard, and won't reopen them. Save your work in them first. macOS may ask you to allow them again in Privacy & Security.")
    }

    /// The open input-hook apps whose step the run will hold. nil when none.
    public var inputHookHeldNote: String? {
        var names: [String] = []
        for app in inputHookCaskAppsToRun where app.held && !names.contains(app.name) { names.append(app.name) }
        guard !names.isEmpty else { return nil }
        let list = ListFormatter.localizedString(byJoining: names)
        return names.count == 1
            ? String(localized: "\(list) is open, so its upgrade will be held. The result will say how to upgrade it.")
            : String(localized: "\(list) are open, so their upgrades will be held. The result will say how to upgrade them.")
    }

    /// 0.8.9: what happens to Tankard when the plan upgrades its own cask
    /// while it is open. nil otherwise.
    public var selfUpgradeNote: String? {
        let ids = Set(runningApps.map(\.packageID))
        guard toRun.contains(where: { SelfInstall.isTankardCask($0) && ids.contains($0.id) }) else { return nil }
        return String(localized: "Tankard stays open while Homebrew replaces it, then offers to relaunch into the new version.")
    }

    /// 0.9.16: "Don't quit running apps" is on and a target's app is open.
    /// nil when nothing stays open, and for a class A cask while remote
    /// (that one uses `classARestartNote`).
    public var keepsRunningNote: String? {
        let names = keepsRunningApps.map(\.name)
        guard !names.isEmpty else { return nil }
        let list = ListFormatter.localizedString(byJoining: names)
        return names.count == 1
            ? String(localized: "\(list) keeps running during the upgrade and will keep running the old version until you restart it.")
            : String(localized: "\(list) keep running during the upgrade and will keep running the old version until you restart them.")
    }

    /// 0.9.16: a class A cask upgraded while remote, whose app is open.
    /// The upgrade does not quit it, so it may still be the old one after.
    public var classARestartNote: String? {
        guard !classARunningNames.isEmpty else { return nil }
        let list = ListFormatter.localizedString(byJoining: classARunningNames)
        return String(localized: "\(list) may need a restart afterward.")
    }

    /// The mark on the row of a cask whose app the upgrade closes: the
    /// icon's tooltip and VoiceOver label. nil: no mark.
    public func closingMark(_ id: Package.ID) -> String? {
        let names = runningCaskAppsToRun.filter { $0.packageID == id }.map(\.name)
        return names.isEmpty ? nil : String(localized: "Closed during the upgrade: \(ListFormatter.localizedString(byJoining: names))")
    }

    /// The one line that explains that icon. The count tells about a marked
    /// row the list has scrolled out of view.
    public var closingIconNote: String? {
        let n = Set(runningCaskAppsToRun.map(\.packageID)).count
        guard n > 0 else { return nil }
        return n == 1
            ? String(localized: "The app with this icon will be closed during the upgrade and opened again afterwards. Save your work in it first.")
            : String(localized: "The \(n) apps with this icon will be closed during the upgrade and opened again afterwards. Save your work in them first.")
    }

    /// The same with the names, for VoiceOver: "These apps will be closed
    /// during the upgrade: Google Chrome, Visual Studio Code." nil when
    /// none is open.
    public var runningAppsNote: String? {
        let names = runningAppsToRun
        guard !names.isEmpty else { return nil }
        let list = ListFormatter.localizedString(byJoining: names)
        return names.count == 1
            ? String(localized: "This app will be closed during the upgrade and opened again afterwards: \(list). Save your work in it first.")
            : String(localized: "These apps will be closed during the upgrade and opened again afterwards: \(list). Save your work in them first.")
    }

    /// 0.9.4 (QA hold, R3): the plan page's line naming the packages the
    /// list does not show ("wget (hidden by filter)"). nil when none.
    public var hiddenNote: String? {
        let names = rows.map(\.package).filter { hiddenIDs.contains($0.id) }.map(\.name)
        guard !names.isEmpty else { return nil }
        return String(localized: "Selected but not shown in the list: \(UpgradeMenu.hiddenMarked(names))", bundle: L10n.bundle)
    }

    /// 0.9.4 (bug hunt R1 review): the same packages, versions, bottles and
    /// compile marks (the brew commands Start runs), whatever the rest of
    /// the snapshots (sizes, vulnerabilities) say.
    public func sameTargets(as other: UpgradePlan) -> Bool {
        guard rows.count == other.rows.count else { return false }
        return zip(rows, other.rows).allSatisfy { a, b in
            a.package.id == b.package.id && a.package.installedVersion == b.package.installedVersion
                && a.package.currentVersion == b.package.currentVersion
                && a.package.upgradeHasBottle == b.package.upgradeHasBottle
                && (a.warning == nil) == (b.warning == nil)
        }
    }

    /// What Start runs.
    public var toRun: [Package] {
        rows.filter { !(skipCompiling && $0.warning != nil) }.map(\.package)
    }

    /// "Upgrade 5" / "Upgrade 4 (skip 1)"
    public var startTitle: String {
        let n = toRun.count
        let skipped = rows.count - n
        return skipped > 0 ? String(localized: "Upgrade \(n) (skip \(skipped))") : String(localized: "Upgrade \(n)")
    }
}
