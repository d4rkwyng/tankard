import AskpassSupport
import Foundation
import Observation
import TankardCore

/// A problem to show without throwing away the data on screen.
public struct StoreError: Equatable, Sendable, Codable {
    public var title: String
    public var detail: String
    /// When brew needed sudo (or the app can't do the step itself): the
    /// command for the user to run in Terminal.
    public var terminalCommand: String?
    /// 0.8.6 (VM test L2): reading brew's status failed (the status bar's
    /// "Last refresh failed", the banner's "Showing the last data Tankard
    /// read"); false for a failed action such as a pin.
    public var fromRefresh: Bool

    public init(title: String, detail: String, terminalCommand: String? = nil, fromRefresh: Bool = false) {
        self.title = title
        self.detail = detail
        self.terminalCommand = terminalCommand
        self.fromRefresh = fromRefresh
    }
}

/// The window's top-level switch.
public enum MainTab: String, CaseIterable, Identifiable, Sendable {
    case installed, discover
    /// 0.4: `brew services`.
    case services
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .installed: return String(localized: "Installed")
        case .discover: return String(localized: "Discover")
        case .services: return String(localized: "Services")
        }
    }
}

/// The app's state. One per window.
///
/// - Cache-first, stale-while-revalidate: `start()` shows the cached report
///   at once, then asks brew again if the cache is older than `ttl` (1 h).
/// - A refresh that fails keeps the current data and sets `error`.
/// - Manual refresh runs `brew update` first, through the command queue.
/// - Upgrades go through the same strict FIFO queue. After an upgrade run
///   the store re-reads status (no `brew update`) to reconcile.
/// - No network calls of its own and no telemetry: everything comes from
///   brew and git on this Mac.
@Observable @MainActor
public final class AppStore {
    public struct Dependencies: Sendable {
        /// Builds the brew client (locating brew). Called once, lazily.
        public var makeClient: @Sendable () throws -> BrewClient
        /// Runs queued commands (`brew update`, `brew upgrade`).
        public var streamRunner: StreamingCommandRunning
        public var cache: StatusCache?
        public var logURL: URL?
        public var ttl: TimeInterval
        public var now: @Sendable () -> Date
        /// Discover's data source for this brew. Called when Discover is
        /// first opened, never at launch.
        public var makeCatalog: @Sendable (BrewClient, IntelbrewDetection) -> CatalogProviding
        /// The Mac, for the welcome screen's install options.
        public var hardware: MacHardware
        /// 0.3: show the App Management explainer before the first cask
        /// upgrade or uninstall (the app and demo mode; tests opt in).
        public var appManagementGate: Bool = false
        /// 0.8.1: quits Tankard and starts it again (the app sets it, from
        /// a real bundle only). Nil: no "Relaunch Tankard" (tests, `swift run`).
        /// True when the relaunch helper started (Tankard quits right after).
        public var relaunch: (@MainActor @Sendable () -> Bool)?
        /// 0.9.11 (hardening): whether the bundle Relaunch would open is
        /// signed the way this Tankard is (RelaunchTrust); asked right
        /// before every relaunch. Nil: no check (tests, demo).
        public var relaunchVerdict: (@Sendable () -> RelaunchTrust.Verdict)?
        /// 0.8.1: the welcome sheet's App Management check (Onboarding.swift):
        /// the write test, and whether a candidate app exists. Demo fakes both.
        public var appManagementProbe: @Sendable (String) async -> AppManagementProbe.Result = { path in
            await Task.detached { AppManagementProbe.run(appPath: path) }.value
        }
        public var appManagementProbeExists: @Sendable (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
        /// 0.9.4: whether the probe also runs on a later launch and at the
        /// first-use gate (`live()`, outside e2e; never demo; tests opt in).
        public var refreshesAppManagementGrant = false
        /// 0.3: bottle-or-compile, shared with Discover.
        public var classifier = CompileClassifier()
        /// 0.3: Intelbrew's build times (Intelbrew mode only). When set,
        /// `classifier` should use it as its estimator.
        public var buildTimes: BuildTimeSource?
        /// 0.4: where the vulnerability scan and sizes are cached (nil: memory only).
        public var insightsCache: InsightsCache?
        /// 0.5: the Auto-update log file (nil: memory only).
        public var autoUpdateLogURL: URL?
        /// 0.6: the History file (nil: memory only).
        public var historyURL: URL?
        /// 0.7: the restore points folder (nil: memory only).
        public var restorePointsURL: URL?
        /// 0.8: Adopt Apps' scan (nil: the real cask.json and disk).
        public var adoptLoader: AdoptLoader?
        /// 0.8.10: Replace with Homebrew's Version's copy of the app while
        /// brew runs (nil: none, as in tests and demo mode; `live()` sets
        /// `.live()`).
        public var appReplaceSafety: AppReplaceSafety?
        /// Copies of apps from before their upgrade (nil: none are made, as
        /// in tests and demo mode; `live()` sets the real folder).
        public var keptApps: KeptApps?
        /// The names of macOS's crash reports (nil: tests and demo mode,
        /// where nothing is watched), and an app's program name.
        public var crashReports: (@Sendable () -> [String]?)?
        public var appExecutable: @Sendable (String) -> String? = { CrashWatch.executable(ofApp: $0) }
        public var appAddedAt: @Sendable (String) -> Date? = { CrashWatch.addedToFolder($0) }
        /// Reads a folder's size for the Storage view (nil: tests and demo
        /// mode, which never look at this Mac's folders).
        public var measureFolder: (@Sendable (String) throws -> FolderSize?)?
        /// The totals after each upgrade run (nil: memory only).
        public var storageHistoryURL: URL?
        /// When each offered version was first seen (nil: memory only).
        public var firstSeenURL: URL?
        /// 0.8: whether the background `brew update` may run at all. Only the
        /// real app (`live()`) turns it on: never demo mode, tests opt in.
        public var backgroundUpdates = false
        /// 0.8, e2e only: the background update's interval in seconds instead
        /// of Settings' hours (Scripts/e2e.sh's background scenario).
        public var backgroundUpdateInterval: TimeInterval?
        /// 0.8.5: a scheduled `brew update` (background update, the
        /// notification check, auto-update's) is stopped after this long.
        public var scheduledUpdateTimeout: TimeInterval = 15 * 60
        /// A pin, unpin, service action, or other `runQuick` command is
        /// stopped after this long so a hung brew (for example
        /// `brew services restart` of a service with `ExitTimeOut 0`)
        /// cannot hold the command queue. Tests set a short value.
        public var quickActionTimeout: TimeInterval = 60
        /// 0.8: download progress in the sheet: builds the watcher for a
        /// session's brew (nil: none, as in demo mode). `live()` sets
        /// `DownloadMonitor.live`.
        public var downloadMonitor: (@Sendable (BrewClient, [String: String]) -> DownloadMonitor?)?
        /// Check for Tankard Updates…: GitHub's latest release, fetched only
        /// when asked. nil: the item is disabled (demo mode, tests).
        public var updateFeed: UpdateFeed?
        /// "What's Changed": GitHub's release notes, fetched only on a
        /// click. nil: no button (tests); the demo has made-up ones.
        public var releaseNotes: ReleaseNotesFeed?
        /// "Also remove its settings and data" in the uninstall sheet. nil:
        /// never offered.
        public var leftovers: LeftoverReader?
        /// Finds and puts right an uninstall that stopped partway. nil: never looked for.
        public var halfRemoved: HalfRemovedApps?
        /// 0.8.3: a sheet step that fails on brew's lock waits for it and
        /// runs again (nil: it fails, as before; `live()` sets `.live`).
        public var lockWait: BrewLockWait?
        /// 0.9.7 (round 3): the process table, for the launch check of an
        /// install the last session left running (identity: pid + start).
        public var processTable: ProcessTable = SystemProcessTable()
        /// 0.9.7 (round 3): Homebrew's lock is held by some process now
        /// (nil: not checked; `live()` reads the lock files with lsof).
        public var brewLockHeld: (@Sendable (BrewClient) -> Bool)?
        /// 0.9.7 (round 4): at every launch, marker or not: Homebrew is busy
        /// (gate F1: a brew of this user running; the lock files are
        /// `brewLockHeld`), read without taking the lock and off the main
        /// actor. nil: not checked (tests); `live()` sets it.
        public var homebrewBusy: (@Sendable (BrewClient) -> Bool)?
        /// 0.9.7 (round 4): Quit Anyway's handoff of brew's output pipe.
        /// true only when the reader is spawned and running.
        public var handOffHeldRun: @Sendable (pid_t, String?) -> Bool = { pid, log in
            StreamingProcessRunner.handOff(pid: pid, log: log)
        }
        /// 0.9.7 (round 3): how often that launch check looks again.
        public var lastSessionPoll: Duration = .seconds(2)
        /// 0.9.7 (option A): `sudo -k` after a password group's brew has
        /// exited (nil: not run; `live()` sets it).
        public var sudoReset: (@Sendable () async -> Bool)?
        /// 0.9.7: reads pkg receipts (`pkgutil --pkg-info`) for a stop's check.
        public var receiptReader: @Sendable ([String]) async -> [String: ReceiptState] = { await StopTruth.readReceipts($0) }
        /// The running app, to tell a cask install from a zip download.
        public var bundlePath: String = Bundle.main.bundlePath
        /// 0.8.3: the sudo password dialog (0.8.8: Tankard.app/Contents/Helpers/TankardPassword.app/Contents/MacOS/
        /// tankard-askpass), set as SUDO_ASKPASS for cask changes. nil: none
        /// (tests, `swift run`, demo mode); brew's sudo then fails as before
        /// and the sheet offers the Terminal command.
        public var askpassHelper: String?
        /// 0.8.3: finds the running helper and yields focus to it (the app
        /// sets it with AppKit; nil: no watching).
        public var askpassFocus: AskpassFocus?
        /// 0.9.11: whether the running Tankard's bundle has been replaced on
        /// disk since launch (SelfBundleIdentity). Asked right before each
        /// step that needs the password: once `.replaced`, the password helper
        /// would refuse (the running code no longer matches the disk), so
        /// the step is held with "relaunch Tankard". 0.9.11 (hardening):
        /// `.unreadable` holds that one step too but latches nothing. nil
        /// (tests, demo, `swift run`): never replaced.
        public var selfBundleReplaced: (@Sendable () -> SelfBundleIdentity.State)?
        /// Screenshots only: act as if this cask installed the running app.
        public var selfCaskOverride: Package?
        /// 0.8.4: the brew.env files as brew reads them now (the live app
        /// re-reads them from disk; default: the client's, read at launch).
        /// Checked for a foreign SUDO_ASKPASS (ForeignAskpass) when a sheet
        /// starts and again right before each sudo-capable step.
        public var brewEnvFiles: @Sendable (BrewClient) -> [(String, [String: String])] = { $0.sources.brewEnvFiles }
        /// 0.9.4 (QA hold A1): one brew.env file, by path, as it is on disk
        /// now (the live app reads the disk; default, for tests and demo
        /// mode, which never read this Mac's files: no such file). Clean Up
        /// reads every brew.env bin/brew would with it, to be sure none
        /// turns brew's autoremove back on.
        public var readBrewEnvFile: @Sendable (String) -> BrewEnvFileRead = { _ in .missing }
        /// 0.9.4 (QA hold A1, round 2): a folder with every link in it
        /// resolved, as bin/brew's `pwd -P` gives it (bin/brew:79), nil when
        /// it cannot be. The live app asks the disk; default, for tests and
        /// demo mode: the folder as given (no links).
        public var resolveBrewDirectory: @Sendable (String) -> String? = { $0 }
        /// 0.8.8 (gauntlet 3, B6): reads brew's settings (shell profiles,
        /// brew.env) again, for a Refresh. The client kept the ones read at
        /// launch, so a proxy removed from ~/.zprofile still broke every
        /// Refresh until a relaunch. nil (tests, demo): the client's stay.
        public var reloadSources: (@Sendable (BrewClient) -> EnvironmentSources)?
        /// 0.8.3: whether brew's Caskroom has a tankard cask (path given).
        public var selfCaskroomExists: @Sendable (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
        /// 0.8.5: the Mac Pro 6,1 Electron check (ElectronGPU.swift). Off
        /// (reads nothing) unless set: `live()`, or the demo's hook.
        public var electronGPU: ElectronGPUProbe = .disabled
        /// 0.8.6 (walkthrough M4): when brew last changed what is installed
        /// (the newest modification time of the Cellar, Caskroom, opt and
        /// var/homebrew/linked folders), for a re-read when that is newer
        /// than the report. nil (tests, demo): never.
        public var homebrewChangedAt: (@Sendable (BrewClient) -> Date?)?
        /// 0.9.10: reads who is connected to this Mac (SSH, Screen Sharing);
        /// nil: unreadable, treated as not remote. Default: nobody (tests,
        /// demo); `live()` runs `netstat`.
        public var remoteProbe: @Sendable () -> RemoteSession? = { RemoteSession.none }
        /// 0.9.12: the probe automatic runs use: the FULL reading (SSH
        /// peers included, never `consoleDriven`). nil: unreadable, which an
        /// unattended run treats as connected. Default: nobody (tests, demo).
        public var autoRemoteProbe: @Sendable () -> RemoteSession? = { RemoteSession.none }
        /// 0.9.10: Tankard runs in the user's GUI session as the console
        /// user, not as root (`GUISession.allowsNoQuit`). Default false: the
        /// remote-safe `--no-quit` is passed only when this says so.
        public var guiSession: @Sendable () -> Bool = { false }
        /// 0.9.10: `open -b <bundle id>`; true when it started. Default fails.
        public var reopenApp: @Sendable (String) async -> Bool = { _ in false }
        /// 0.9.10: the reopen safety net waits this long for an app to be
        /// running again after a run, looks every `reopenPoll`, then checks
        /// for `reopenVerify` after opening it.
        public var remoteProbeTTL: TimeInterval = 2
        /// 0.9.10: the least time between two looks at the deferred casks when the app comes forward.
        public var activationOfferGap: TimeInterval = 30
        public var reopenGrace: Duration = .seconds(15)
        public var reopenPoll: Duration = .seconds(1)
        public var reopenVerify: Duration = .seconds(5)
        /// 0.9.16: the bundle on disk for a cask (versions and creation
        /// time). Default reads nothing (tests, demo). `live()` reads the
        /// app's Info.plist and executable.
        public var bundleFacts: @Sendable (Package) -> [InstalledBundleFacts] = { _ in [] }
        /// 0.9.16: `systemextensionsctl list`. Default is a readable, empty list
        /// (tests, demo): the tool never runs and nothing is stale or unverified.
        /// An unreadable list (`.unknown`) is "couldn't check", never clean.
        public var systemExtensionList: @Sendable () async -> SystemExtensionList.Parsed = { .entries([]) }
        /// 0.9.16: the CFBundleVersion a running process loaded, by pid.
        /// Default nil (tests, demo): unknown, never "current".
        public var loadedVersion: @Sendable (Int32) -> String? = { _ in nil }
        /// 0.9.16: how long Restart waits for a normal quit, and how often it looks.
        public var restartTimeout: Duration = .seconds(20)
        public var restartPoll: Duration = .milliseconds(500)
        /// How long Restart keeps re-reading the loaded version while it is not yet readable or not yet new.
        public var restartRecheckWindow: Duration = .seconds(10)
        /// A Brewfile's bytes (demo: a fixed one). 0.9.0 (F4): read once,
        /// regular files only, capped (BrewfileSnapshot.read); brew runs a
        /// private copy of these bytes, never the user's path.
        public var readBrewfile: @Sendable (String) throws -> Data = { try BrewfileSnapshot.read($0) }
        /// Standard-user and Homebrew-prefix check at launch. nil: not
        /// checked (tests, demo); `live()` uses POSIX group and access calls.
        public var accountRunability: AccountRunabilityProbe?
        /// Another account's Homebrew this account can't open. nil: no check.
        public var lockedHomebrew: (@Sendable () -> LockedHomebrew?)?
        /// How far Homebrew's installer has come. nil: no check.
        public var homebrewSetup: (@Sendable (BrewClient) -> HomebrewSetup)?

        public init(makeClient: @escaping @Sendable () throws -> BrewClient,
                    streamRunner: StreamingCommandRunning,
                    cache: StatusCache?,
                    logURL: URL?,
                    ttl: TimeInterval = 3600,
                    now: @escaping @Sendable () -> Date = { Date() },
                    makeCatalog: (@Sendable (BrewClient, IntelbrewDetection) -> CatalogProviding)? = nil,
                    hardware: MacHardware = .current()) {
            self.makeClient = makeClient
            self.streamRunner = streamRunner
            self.cache = cache
            self.logURL = logURL
            self.ttl = ttl
            self.now = now
            self.makeCatalog = makeCatalog ?? Self.liveCatalog
            self.hardware = hardware
        }

        /// Intelbrew mode (or any brew told not to use the API) searches the
        /// local taps; otherwise formulae.brew.sh and the user's own taps.
        public static let liveCatalog: @Sendable (BrewClient, IntelbrewDetection) -> CatalogProviding = { client, detection in
            if detection.detected || client.sources.effective(Intelbrew.noAPIKey) != nil {
                return TapCatalog(client: client, detection: detection)
            }
            // 0.8.6 (H1): plus the user's own taps.
            return UserTapsCatalog(api: APICatalog(fetcher: APIFetcher(), platform: client.platform),
                                   client: client, detection: detection)
        }

        /// The real thing: brew from its standard locations (or
        /// TANKARD_BREW), posix_spawn, the user's cache and log paths.
        /// 0.8.8 (security review #1): the app runs only a standard brew. A
        /// TANKARD_BREW naming anything else (a dev build's test switch; a
        /// release never sees it, TestHooks) means "no brew found".
        public static func live(environment: [String: String] = ProcessInfo.processInfo.environment) -> Dependencies {
            let override = environment["TANKARD_BREW"].flatMap { $0.isEmpty ? nil : $0 }
            var d = Dependencies(
                makeClient: { try BrewClient.locate(override: override, standardOnly: true) },
                // 0.8.8 (security review #3): a step that may need sudo gets
                // the password helper's ticket for its brew process.
                // 0.8.8 (gauntlet 3, B2): and counts the steps whose dialog was cancelled.
                streamRunner: StreamingProcessRunner(onSpawn: { pid, env in
                    AskpassTicket.issue(pid: pid, environment: env, cancelledWithReason: { AskpassCancels.record(reason: $0) })
                }, cancelPasswordDialog: { pid in AskpassTicket.cancelDialog(pid: pid) },
                   passwordDialogCancelled: { pid, start in
                       AskpassTicket.dialogStopOutcome(pid: pid, start: start.map { .init(sec: $0.sec, usec: $0.usec) }) == .cancelled
                   },
                   withdrawPasswordStop: { pid, start in
                       AskpassTicket.withdrawDialogStop(pid: pid, start: start.map { .init(sec: $0.sec, usec: $0.usec) })
                   }),
                cache: StatusCache(url: StatusCache.defaultURL),
                logURL: AppPaths.upgradeLog
            )
            d.appManagementGate = true
            d.refreshesAppManagementGrant = environment["TANKARD_E2E"] == nil
            d.insightsCache = InsightsCache(url: InsightsCache.defaultURL)
            d.autoUpdateLogURL = AutoUpdateLog.defaultURL
            d.historyURL = HistoryLog.defaultURL
            d.restorePointsURL = RestorePointStore.defaultDirectory
            d.appReplaceSafety = .live()
            d.keptApps = KeptApps()
            d.crashReports = { CrashWatch.liveReports() }
            d.measureFolder = { try FolderSize.measure($0) }
            d.storageHistoryURL = StorageHistory.defaultURL
            d.firstSeenURL = FirstSeenVersions.defaultURL
            d.backgroundUpdates = true
            d.downloadMonitor = { client, env in DownloadMonitor.live(client: client, env: env) }
            d.askpassHelper = AdminPassword.liveHelper()
            d.selfBundleReplaced = SelfBundleIdentity.liveCheck()
            // 0.9.4 (QA hold R6): at the config home the client's commands
            // get, not the one a shell profile edited since launch names.
            d.brewEnvFiles = { EnvironmentSources.brewEnvFilesNow(prefix: $0.installation.prefix, sources: $0.sources) }
            d.readBrewEnvFile = { BrewEnvFileRead.fromDisk($0) }
            d.resolveBrewDirectory = { CleanupAutoremoveProof.physicalDirectory($0) }
            d.reloadSources = { EnvironmentSources.load(prefix: $0.installation.prefix, process: $0.sources.process) }
            d.updateFeed = .live()
            d.releaseNotes = .live()
            d.leftovers = .live()
            d.halfRemoved = HalfRemovedApps()
            d.lockWait = .live
            d.brewLockHeld = { LockHolders.anyHeld(prefix: $0.installation.prefix) }
            d.sudoReset = { await SudoReset.run() }
            // Gate F1: the process scan only; the lock files are
            // `brewLockHeld` (one lsof), looked at only when no brew runs.
            // Both run off the main actor (HomebrewBusyProbe).
            d.homebrewBusy = { client in
                HomebrewProcesses.running(client.installation, table: SystemProcessTable())
            }
            d.electronGPU = .live
            d.remoteProbe = { RemoteSessionProbe.runForConsole() }
            d.autoRemoteProbe = { RemoteSessionProbe.run() }
            d.guiSession = { GUISession.allowsNoQuit(GUISession.current()) }
            d.reopenApp = { await RemoteSafeLive.open(bundleID: $0) }
            d.bundleFacts = { package in (package.appPaths ?? []).map(InstalledBundleFacts.read) }
            d.systemExtensionList = { await SystemExtensionCtl.list() }
            d.loadedVersion = { LaunchServicesVersion.read(pid: $0) }
            d.homebrewChangedAt = { HomebrewChanges.latest(client: $0) }
            d.accountRunability = .live
            d.lockedHomebrew = { LockedHomebrew.find() }
            d.homebrewSetup = { client in
                HomebrewSetup(rubyReady: FileManager.default.fileExists(atPath: HomebrewSetup.rubyPath(repository: client.installation.repository)),
                              busy: HomebrewProcesses.running(client.installation, table: SystemProcessTable()))
            }
            let times = BuildTimeSource.live()
            d.buildTimes = times
            d.classifier = CompileClassifier(estimator: times)
            return d
        }
    }

    // MARK: state

    public internal(set) var report: StatusReport? {
        // 0.8.5: a no-op unless the casks changed (and on an affected Mac).
        didSet {
            electron.update(packages: report?.packages ?? [])
            scheduleWaitEnd()
            // 0.9.4 (bug hunt R1 review): an open plan follows the new read
            // (an automatic update upgraded some of it, or brew update moved
            // a version), so Upgrade runs what the sheet shows now.
            if upgradePlan != nil { revalidateUpgradePlan() }
            // 0.9.4 (bug hunt R3): and an open Clean Up preview.
            if showCleanupSheet { rebuildCleanupIfInventoryChanged() }
        }
    }
    /// Where `report` came from on screen: the disk cache or a live read.
    public private(set) var reportFromCache = false
    public private(set) var isRefreshing = false
    /// How many status reads have ended (any outcome). Tests wait on it for
    /// the read a finished session starts (in a Task, so `isRefreshing` is
    /// still false right after `isFinished`).
    @ObservationIgnored private(set) var refreshesCompleted = 0
    /// How many status reads have begun (set on the main actor as each
    /// read starts). Tests count it to see that a caller didn't start one.
    @ObservationIgnored private(set) var refreshesStarted = 0
    /// What a running refresh is doing ("Running brew update…").
    public private(set) var refreshPhase: String?
    public internal(set) var error: StoreError?
    /// 0.8.8 (gauntlet 26, P3): the last `brew update` failure, until the
    /// next update (manual, scheduled or background) or Dismiss. A read
    /// that runs no update (window to the front, after an install) used to
    /// clear it, so the status bar said "Updated just now" alone while the
    /// catalog was still the old one.
    /// 0.8.8 (final gauntlet, bug 3): saved in the settings, so a relaunch
    /// keeps it too (`UpdateFailureRecord`).
    @ObservationIgnored var updateFailure: StoreError? {
        didSet { settings.lastUpdateFailure = updateFailure.flatMap { UpdateFailureRecord(error: $0, at: deps.now()).encoded() } }
    }
    public private(set) var upgrade: UpgradeSession?
    /// 0.9.10: class B casks the user chose to upgrade "when at this Mac",
    /// by package id (name for the notice). Offered again, as a plan, once
    /// the session is no longer remote.
    /// Kept in the settings, so a quit doesn't forget them.
    public internal(set) var deferredUpgrades: [String: String] {
        get { settings.deferredUpgrades }
        set { settings.deferredUpgrades = newValue }
    }
    /// 0.9.10: critical apps that were open when a session started (the
    /// reopen safety net looks for them when it ends).
    @ObservationIgnored var reopenTargets: [UUID: [ReopenTarget]] = [:]
    /// 0.9.12: how long Tankard waits for an input-hook app to quit (tests
    /// install a virtual clock).
    @ObservationIgnored var inputHookQuitTiming: InputHookQuitTiming = .live
    /// 0.9.12: the bundle ID of an installed app, read from its Info.plist
    /// (tests install a fake). nil: it can't be read.
    @ObservationIgnored var bundleIDResolver: @Sendable (String) -> String? = { Bundle(path: $0)?.bundleIdentifier }
    /// 0.9.12: the input-hook apps Tankard closed in the run now, by package
    /// ID (the name shown), until their step's notice is written.
    @ObservationIgnored var inputHookClosed: [Package.ID: String] = [:]
    @ObservationIgnored var reopenWatchTask: Task<Void, Never>?
    /// What the reopen safety net found for each app, by package id (tests read it).
    @ObservationIgnored var reopenOutcomes: [String: ReopenWatch.Outcome] = [:]
    @ObservationIgnored var remoteReading: (Date, RemoteSession)?
    /// 0.9.16: the full reading a Restart acts on (SSH included), same TTL.
    @ObservationIgnored var restartRemoteReading: (Date, RemoteSession)?
    /// 0.9.10: when the app last came forward and looked at the deferred casks.
    @ObservationIgnored var lastActivationOffer: Date?
    /// The activity (plan, session, App Management pages) is showing:
    /// the main window's sheet, or (0.8.5) the progress panel a menu-bar
    /// Upgrade opens (`activityPresentation`). Hiding it puts the next one
    /// back on the main window.
    /// 0.8.6 (UI details M2): the main window's content height, for
    /// sheets taller than a small window (`SheetHeight.fit`). nil before
    /// the window has laid out.
    public var sheetRoom: Double?
    /// 0.8.6 (UI details M8): the main window's content width (the detail
    /// pane narrows in a narrow window, `DetailPaneWidth`).
    public var windowWidth: Double?

    public var showUpgradeSheet = false {
        didSet {
            if !showUpgradeSheet, activityPresentation != .mainWindowSheet { activityPresentation = .mainWindowSheet }
            // The panel's notes page goes with it (Close, a relaunch).
            if !showUpgradeSheet, progressPanelNotes != nil { progressPanelNotes = nil }
        }
    }
    /// 0.8.5: where the activity shows (ProgressPanel.swift).
    public internal(set) var activityPresentation: ActivityPresentation = .mainWindowSheet
    /// 0.8.5: bumped when the model needs the main window open (a
    /// progress-panel run that upgraded Tankard itself: the relaunch
    /// question lives there). The app opens the window on each change.
    public internal(set) var mainWindowRequests = 0
    /// 0.8.5: how long a progress panel stays up after a clean finish.
    @ObservationIgnored public var progressPanelAutoClose: Duration = .seconds(2)
    /// 0.8.5 (review): bumped when the progress panel must come to the
    /// front even though it is already open (the menu-bar panel's Show
    /// Upgrade Progress, the panel may be behind other windows).
    public internal(set) var progressPanelFrontRequests = 0
    /// 0.8.5 (review): where the current session belongs: the progress
    /// panel (a menu-bar Upgrade) or the main window. Unlike
    /// `activityPresentation` it stays while the panel is hidden, so a
    /// hidden panel run still notifies, and keeps its notes, at the end.
    @ObservationIgnored var runHome: ActivityPresentation = .mainWindowSheet
    /// 0.8.5 (review): the post-install notes of a progress-panel run,
    /// shown as the panel's last page (never handed to a main window
    /// that may be closed or behind other apps).
    public internal(set) var progressPanelNotes: PostInstallNotes?
    /// 0.8.5 (review): the panel's close button mid-run asks once per
    /// launch whether to close it ("Closing this window doesn't stop the
    /// upgrade"). True while that question is up.
    public var progressPanelHideQuestion = false
    @ObservationIgnored var progressPanelHideExplained = false
    /// 0.8.3: an upgrade run a quit interrupted, offered at the next launch (QuitGuard.swift).
    public internal(set) var interruptedRun: InterruptedRunOffer?
    /// 0.8.3: the running session is ending because Tankard quits.
    var quittingMidRun = false
    /// Tankard ▸ Check for Tankard Updates…: the sheet and where the check stands.
    public var selfUpdate: SelfUpdateCheck?
    public var showSelfUpdate = false
    /// The running Tankard was just upgraded through brew: offer to relaunch.
    public var offerRelaunch = false
    /// 0.8.3: brew replaced this app's own bundle (the tankard cask
    /// upgraded). This process is the old build running from files that are
    /// gone, so from here on it does as little as possible: the relaunch
    /// offer and nothing else (no re-read, no background `brew update`, no
    /// new brew commands, no post-install notes).
    public internal(set) var selfReplaced = false
    /// Whether brew was found and runs (the welcome screen otherwise).
    public private(set) var homebrewState: HomebrewState = .checking
    /// When Homebrew's installer last showed a sign of working, nil while
    /// there is no brew (AppStore+FirstRun.swift).
    @ObservationIgnored var installerLastSeen: Date?
    /// The folder of the installer script opened in Terminal.
    @ObservationIgnored var installerFolder: URL?
    /// Launch check: administrator vs standard user, and whether the
    /// Homebrew prefix is writable. nil until the check finishes, and
    /// when no probe is set (tests, demo).
    public internal(set) var accountRunability: AccountRunability?
    /// The launch banner was closed. Health still shows the same result.
    public internal(set) var accountRunabilityBannerDismissed = false
    /// The pinned package the Upgrade Anyway confirmation is open for.
    public var pinnedUpgradeConfirmation: Package?
    /// Package Upgrade Anyway unpinned, until it is pinned again.
    var pendingPinRestoreID: Package.ID?
    /// The last package upgraded through Upgrade Anyway, for Retry.
    var lastPinnedAnywayID: Package.ID?
    /// The package the uninstall confirmation is open for.
    public var uninstallCandidate: Package?
    /// The packages the uninstall confirmation covers (one, or a multi-selection).
    public var uninstallPackages: [Package] = []
    /// The packages the user asked to uninstall in the current run (not
    /// the no-longer-needed dependencies that follow).
    var uninstallRootIDs: Set<String> = []
    /// The Reinstall confirmation, when a formula would compile or a cask
    /// would ask for the password.
    public var reinstallConfirmation: ReinstallPlan?
    /// "Also remove its settings and data": off each time the sheet opens
    /// (AppStore+Leftovers.swift). nil: not offered for this package.
    public internal(set) var leftoverReview: LeftoverReview?
    public internal(set) var removesLeftovers = false
    @ObservationIgnored var leftoverTask: Task<Void, Never>?
    /// Casks whose uninstall stopped partway, as the disk had it at the last
    /// look, and what came of trying to put one back.
    public internal(set) var halfRemoved: [Package.ID: HalfRemovedCask] = [:]
    public internal(set) var halfRemovedMessage: [Package.ID: String] = [:]
    /// How often each was looked at by itself, so a slower look at all of them can't undo it.
    @ObservationIgnored var halfRemovedLooks: [Package.ID: Int] = [:]
    @ObservationIgnored var halfRemovedRetry: Duration = .seconds(5)
    @ObservationIgnored var halfRemovedTask: Task<Void, Never>?
    @ObservationIgnored var confirmingUninstall = false
    /// 0.8: the uninstall sheet's "Also remove these" (its no-longer-needed dependencies).
    public var uninstallRemovesOrphans = true
    /// 0.9.15: what brew's autoremove would also remove with
    /// this Uninstall (brew.env turns it on), for the user to confirm.
    public var uninstallAutoremoveReview: UninstallAutoremoveReview?

    /// 0.9.15: the Uninstall confirmation that lists what
    /// Homebrew would remove besides what the sheet named.
    public struct UninstallAutoremoveReview: Identifiable, Equatable, Sendable {
        public var id = UUID()
        /// What the user asked to uninstall ("xz" or "xz, m4").
        public var subject: String
        /// What brew would also uninstall, as `brew uninstall --dry-run` lists it.
        public var extras: [String]
        /// Selected packages that stay, and what needs them; nil: none.
        public var staysNote: String?
    }

    /// "Uninstall and remove these": the uninstall runs, with the list the
    /// user saw as the only extra it may remove (asked again right before).
    /// `shown`: the list that was on screen; a click on one that was
    /// replaced since does nothing.
    public func confirmUninstallAutoremoveReview(_ shown: UUID? = nil) {
        if let shown, let now = uninstallAutoremoveReview?.id, shown != now { return }
        guard let review = uninstallAutoremoveReview, let pending = pendingUninstallReview, pending.id == review.id else {
            uninstallAutoremoveReview = nil
            pendingUninstallReview = nil
            return
        }
        uninstallAutoremoveReview = nil
        pendingUninstallReview = nil
        Task { await startReviewedUninstall(pending, vetted: Set(review.extras)) }
    }

    /// The uninstall brew was asked about, with the extras it may remove.
    private func startReviewedUninstall(_ pending: PendingUninstallReview, vetted: Set<String>) async {
        let before = upgrade?.id, notice = busyNoticeToken
        await startSession(.uninstall, packages: pending.targets, isRetry: pending.isRetry, skipGate: pending.skipGate,
                           skipCheck: pending.skipCheck, fromActivity: pending.fromActivity,
                           autoremoveVetted: vetted)
        // Something took brew since the list was asked for: say so,
        // unless the start did or waits for an answer itself.
        guard upgrade?.id == before, appManagementPrompt == nil, busyNoticeToken == notice,
              appManagementGrantCheck == nil, newRunBlocked else { return }
        showBusyNotice(Self.notStartedNotice(pending.targets.first.map { BrewCommands.display(BrewCommands.uninstallArguments(for: $0)) }
                                                 ?? String(localized: "Uninstall"),
                                             running: quickAction, upgrading: isUpgrading || autoUpdate.isRunning))
    }

    /// Cancel: nothing is uninstalled.
    public func cancelUninstallAutoremoveReview() {
        uninstallReviewTask?.cancel()
        uninstallReviewTask = nil
        uninstallLook = nil
        uninstallAutoremoveReview = nil
        pendingUninstallReview = nil
    }

    /// What the confirmation will start, kept while it is up.
    struct PendingUninstallReview {
        var id: UUID
        var targets: [Package]
        var isRetry: Bool
        var skipGate: Bool
        var fromActivity: Bool
        var skipCheck: ((Package) -> CommandQueue.SkipCheck?)?
    }

    @ObservationIgnored var pendingUninstallReview: PendingUninstallReview?

    /// 0.9.17: what the run behind the App Management explainer was started
    /// with, for its Continue and Skip Apps: a restart without it lost the
    /// uninstall's last look at each dependency.
    struct PromptedRun {
        var id: UUID
        var skipCheck: ((Package) -> CommandQueue.SkipCheck?)?
        var autoremoveVetted: Set<String>?
    }

    @ObservationIgnored var promptedRun: PromptedRun?

    func promptedRun(_ p: AppManagementPrompt) -> PromptedRun? { promptedRun?.id == p.id ? promptedRun : nil }
    @ObservationIgnored var uninstallReviewTask: Task<Void, Never>?

    /// The question to brew that comes before an uninstall, while it runs:
    /// the window shows it, and a second uninstall doesn't take its place.
    struct UninstallLook: Equatable {
        var id = UUID()
        var subject: String
        var since = Date()
    }

    var uninstallLook: UninstallLook?
    /// After this long a new uninstall may take over from one brew never answered.
    @ObservationIgnored var uninstallLookPatience: TimeInterval = 60

    /// "Checking what else…" for the status bar; nil: no such question is open.
    public var uninstallLookNote: String? {
        uninstallLook.map { String(localized: "Checking what else goes with \($0.subject)…") }
    }
    /// For the run the review starts (UpgradeSession.uninstallStaysNote).
    @ObservationIgnored var uninstallStaysNote: String?

    /// 0.9.15: an Uninstall whose brew.env may turn brew's
    /// autoremove on. brew does the autoremove itself, and no flag undoes it,
    /// so Tankard asks brew what it would also remove (`brew uninstall
    /// --dry-run`, which lists the autoremove set after the named packages
    /// are gone, cmd/uninstall.rb) and shows it. A list it can't get or
    /// trust is a refusal that says how to uninstall from Terminal.
    func reviewUninstallAutoremove(_ requested: [Package], isRetry: Bool, skipGate: Bool, fromActivity: Bool,
                                   skipCheck: ((Package) -> CommandQueue.SkipCheck?)?) {
        guard let client = try? resolvedClient(), let detection = report?.intelbrew, let first = requested.first else { return }
        func subject(_ packages: [Package]) -> String {
            var names: [String] = []
            for p in packages where !names.contains(p.name) { names.append(p.name) }
            return names.joined(separator: ", ")
        }
        if let look = uninstallLook, Date().timeIntervalSince(look.since) < uninstallLookPatience {
            showBusyNotice(String(localized: "\(subject(requested)) wasn't uninstalled: Tankard is still checking \(look.subject). Try again in a moment."))
            return
        }
        var env = client.environment(for: detection, readOnly: false)
        env["HOMEBREW_NO_AUTO_UPDATE"] = "1"
        env.merge(Self.uninstallEnvironment(.uninstall)) { $1 }
        let brew = client.installation.brewPath
        let runner = client.runner
        uninstallReviewTask?.cancel()
        uninstallAutoremoveReview = nil
        pendingUninstallReview = nil
        uninstallStaysNote = nil
        // A name that is both an installed formula and an installed cask
        // needs brew's --formula or --cask.
        let formulaNames = Set(packages.filter { $0.kind == .formula }.map(\.name))
        let shared = Set(packages.filter { $0.kind == .cask && formulaNames.contains($0.name) }.map(\.name))
        let look = UninstallLook(subject: subject(requested))
        uninstallLook = look
        uninstallReviewTask = Task { [weak self] in
            defer { if let self, self.uninstallLook?.id == look.id { self.uninstallLook = nil } }
            let reviewed = await Self.uninstallReview(requested, sharedNames: shared, brew: brew, runner: runner, env: env)
            guard let self, !Task.isCancelled else { return }
            self.uninstallLook = nil
            let targets = reviewed.targets
            self.uninstallStaysNote = Self.uninstallStaysText(reviewed.stays)
            let extras: [String]
            switch reviewed.answer {
            case .needed(let kept, let by):
                self.showBusyNotice(Self.uninstallNeededText(kept, by: by), seconds: 20)
                return
            case .tooOld:
                self.brewTooOldForUninstall = true
                return
            case .unreadable(let said):
                self.showBusyNotice(Self.uninstallRefusalText(name: first.name, brewSaid: said), seconds: 20)
                return
            case .extras(let names):
                extras = names
            }
            let review = UninstallAutoremoveReview(subject: subject(targets), extras: extras, staysNote: self.uninstallStaysNote)
            let pending = PendingUninstallReview(id: review.id, targets: targets, isRetry: isRetry,
                                                 skipGate: skipGate, fromActivity: fromActivity, skipCheck: skipCheck)
            if extras.isEmpty {
                // Nothing beyond what was named: no confirmation to ask for.
                await self.startReviewedUninstall(pending, vetted: [])
                return
            }
            self.pendingUninstallReview = pending
            self.uninstallAutoremoveReview = review
        }
    }

    /// `uninstall --dry-run`, with `--force` when a formula has several
    /// versions: Tankard removes them all, one step each. Without it brew
    /// previews the newest version's removal alone, and still counts what
    /// that version needs as needed; the real run doesn't, and removes it.
    /// What goes after any one step is part of what goes when all are gone.
    /// Only the preview: a real `--force` skips the pin check and the lock.
    nonisolated static func uninstallDryRunCommand(_ targets: [Package]) -> [String] {
        let several = targets.contains { $0.kind == .formula && Set($0.installedVersions).count > 1 }
        return ["uninstall", "--dry-run"] + (several ? ["--force"] : [])
    }

    /// `brew uninstall --dry-run --formula|--cask <names>`; nil when the
    /// answer can't be trusted: mixed kinds or nothing to ask about.
    nonisolated static func uninstallDryRunArguments(_ targets: [Package]) -> [String]? {
        guard let kind = targets.first?.kind, targets.allSatisfy({ $0.kind == kind }) else { return nil }
        // A formula with several kegs is several steps with one name: asked once.
        var names: [String] = []
        for n in targets.map(\.qualifiedName) where !names.contains(n) { names.append(n) }
        return uninstallDryRunCommand(targets) + [kind == .cask ? "--cask" : "--formula"] + BrewOperand.list(names)
    }

    /// What brew said to `uninstall --dry-run`.
    enum UninstallDryRunAnswer: Equatable {
        /// What brew would also uninstall (its autoremove), sorted; [] when nothing.
        case extras([String])
        /// brew before 7.0.13: uninstall has no --dry-run.
        case tooOld
        /// brew refuses these (its names) because installed packages need them.
        case needed([String], by: String)
        /// It failed, or its output is not a list Tankard understands. The string is what brew
        /// said (its error lines), "" when it said nothing useful.
        case unreadable(String)
    }

    /// Runs one `brew uninstall --dry-run ...` with the environment the real
    /// run gets and reads its answer: exit 0, a "Would uninstall" line the
    /// caller recognizes (`witness`, on the trimmed stdout lines) for every
    /// target, and the autoremove list as long as its header says.
    nonisolated static func uninstallDryRunAnswer(_ args: [String], witness: ([String]) -> Bool, brew: String,
                                                  runner: CommandRunning, env: [String: String]) async -> UninstallDryRunAnswer {
        guard let result = try? await runner.run(brew, args, environment: env) else { return .unreadable("") }
        // Too old is brew's own words and nothing else: brew 7.0.12 and older print
        // "Error: invalid option: --dry-run" (the option arrived in 7.0.13). Any other failure
        // (a lock, the network, an unknown formula) is refused with brew's error, never "too old".
        if result.exitCode != 0,
           Self.withoutColor(result.stderrString + "\n" + result.stdoutString).split(whereSeparator: \.isNewline)
               .contains(where: { $0.trimmingCharacters(in: .whitespaces) == "Error: invalid option: --dry-run" }) {
            return .tooOld
        }
        if result.exitCode != 0, let r = Self.uninstallNeeded(Self.withoutColor(result.stderrString)) {
            return .needed(r.names, by: r.by)
        }
        guard result.exitCode == 0 else {
            return .unreadable(Self.brewSaid(Self.withoutColor(result.stderrString), Self.withoutColor(result.stdoutString)))
        }
        // HOMEBREW_COLOR in brew.env can force color: read the text without the escape codes.
        let out = Self.withoutColor(result.stdoutString)
        let lines = out.split(separator: "\n", omittingEmptySubsequences: true).map { $0.trimmingCharacters(in: .whitespaces) }
        guard witness(lines) else { return .unreadable("") }
        // Only what sits under "Would autoremove": a formula with a package's name
        // is still a formula brew removes (a cask and a formula can share a token).
        let names = Array(Set(AutoremovePlan.parse(out).formulae)).sorted()
        // The list is trusted only when it is as long as its header says (on either
        // stream): a header with fewer names under it, or none, is a list that was
        // cut or not understood, never "nothing else".
        let announced = announcedAutoremoveCount(out + "\n" + Self.withoutColor(result.stderrString))
        guard announced == 0 || announced == names.count else { return .unreadable("") }
        return .extras(names)
    }

    /// The answer for these packages: brew prints "Would uninstall <formula>
    /// <version>" per keg and "Would uninstall Cask <token>" per cask
    /// (uninstall.rb, cask/installer.rb); a package with no such line is not
    /// trusted (a cask: no mention of it).
    nonisolated static func uninstallAutoremoveAnswer(_ targets: [Package], brew: String, runner: CommandRunning,
                                                      env: [String: String]) async -> UninstallDryRunAnswer {
        // Formulae and casks are asked apart (one `--formula` or `--cask` each) and the lists joined.
        let groups = [targets.filter { $0.kind != .cask }, targets.filter { $0.kind == .cask }].filter { !$0.isEmpty }
        guard !groups.isEmpty else { return .unreadable("") }
        var all = Set<String>()
        for group in groups {
            guard let args = uninstallDryRunArguments(group) else { return .unreadable("") }
            let answer = await uninstallDryRunAnswer(args, witness: { lines in
                group.allSatisfy { p in Self.wouldUninstall(lines, name: p.name, cask: p.kind == .cask) }
            }, brew: brew, runner: runner, env: env)
            switch answer {
            case .extras(let names): all.formUnion(names)
            case .tooOld, .unreadable, .needed: return answer
            }
        }
        return .extras(all.sorted())
    }

    /// Formulae and casks in one question, as they go in one run: an app and
    /// the formula it needs, or a formula only the two of them used. nil when
    /// brew could take a name for the other kind, or didn't answer clearly.
    nonisolated static func uninstallMixedAnswer(_ targets: [Package], sharedNames: Set<String>, brew: String,
                                                 runner: CommandRunning, env: [String: String]) async -> UninstallDryRunAnswer? {
        guard Set(targets.map { $0.kind == .cask }).count == 2,
              !targets.contains(where: { sharedNames.contains($0.name) }) else { return nil }
        var names: [String] = []
        for n in targets.map(\.qualifiedName) where !names.contains(n) { names.append(n) }
        let answer = await uninstallDryRunAnswer(uninstallDryRunCommand(targets) + BrewOperand.list(names), witness: { lines in
            targets.allSatisfy { p in Self.wouldUninstall(lines, name: p.name, cask: p.kind == .cask) }
        }, brew: brew, runner: runner, env: env)
        switch answer {
        case .extras, .needed: return answer
        case .tooOld, .unreadable: return nil
        }
    }

    /// The selection as brew would take it. A package brew refuses because
    /// something installed needs it stays, and the rest is asked about again.
    /// `answer` is for `targets`.
    nonisolated static func uninstallReview(_ requested: [Package], sharedNames: Set<String>, brew: String, runner: CommandRunning,
                                            env: [String: String]) async -> (targets: [Package], stays: [(name: String, by: String)], answer: UninstallDryRunAnswer) {
        var targets = requested
        var stays: [(name: String, by: String)] = []
        while true {
            var answer = await uninstallMixedAnswer(targets, sharedNames: sharedNames, brew: brew, runner: runner, env: env)
            if answer == nil { answer = await uninstallAutoremoveAnswer(targets, brew: brew, runner: runner, env: env) }
            guard case .needed(let names, let by)? = answer else { return (targets, stays, answer ?? .unreadable("")) }
            let left = targets.filter { !names.contains($0.name) }
            // None of them by the name Tankard knows, or nothing left to remove.
            guard !left.isEmpty, left.count < targets.count, !Task.isCancelled else {
                var needers = stays.map(\.by)
                if !needers.contains(by) { needers.append(by) }
                return (targets, stays, .needed(stays.map(\.name) + names, by: needers.joined(separator: ", ")))
            }
            stays += names.map { ($0, by) }
            targets = left
        }
    }

    /// brew's "Refusing to uninstall <keg paths or tokens>\nbecause it is
    /// required by <names>, which is currently installed." (dependents_message.rb)
    nonisolated static func uninstallNeeded(_ text: String) -> (names: [String], by: String)? {
        guard let m = text.firstMatch(of: /Refusing to uninstall (.+)\r?\nbecause (?:it is|they are) required (?:by|to build) (.+), which (?:is|are) currently installed/) else { return nil }
        // "a", "a and b", "a, b and c"
        let names = String(m.1).replacingOccurrences(of: " and ", with: ", ").components(separatedBy: ", ").map { word -> String in
            // A keg is its path: …/Cellar/<name>/<version>.
            let parts = word.trimmingCharacters(in: .whitespaces).split(separator: "/").map(String.init)
            if let i = parts.lastIndex(of: "Cellar"), i + 1 < parts.count { return parts[i + 1] }
            return parts.last ?? ""
        }.filter { !$0.isEmpty }
        return names.isEmpty ? nil : (names, String(m.2))
    }

    /// "xz stays: python@3.13 needs it." per refused package.
    nonisolated static func uninstallStaysText(_ stays: [(name: String, by: String)]) -> String? {
        guard !stays.isEmpty else { return nil }
        return stays.map { String(localized: "\($0.name) stays installed, because it is needed by \($0.by).") }.joined(separator: " ")
    }

    /// Everything selected is needed: nothing starts.
    nonisolated static func uninstallNeededText(_ names: [String], by: String) -> String {
        let list = names.joined(separator: ", ")
        return String(localized: "Uninstall did not start. Homebrew won't remove \(list), because it is needed by \(by).")
    }

    /// The extras, or nil when the dry run can't be trusted (or brew is too old).
    nonisolated static func uninstallAutoremoveExtras(_ targets: [Package], brew: String, runner: CommandRunning,
                                                      env: [String: String]) async -> [String]? {
        if case .extras(let names) = await uninstallAutoremoveAnswer(targets, brew: brew, runner: runner, env: env) { return names }
        return nil
    }

    /// brew's "Would uninstall" line for a package: `name version`, or `user/repo/name version`
    /// for a tapped formula, or `Cask name`.
    nonisolated static func wouldUninstall(_ lines: [String], name: String, cask: Bool) -> Bool {
        if cask { return lines.contains("Would uninstall Cask \(name)") }
        return lines.contains { l in
            guard l.hasPrefix("Would uninstall ") else { return false }
            // brew always gives the version: a line without one was cut short.
            let parts = l.dropFirst("Would uninstall ".count).split(separator: " ")
            guard parts.count >= 2, let word = parts.first else { return false }
            return word == name || word.hasSuffix("/" + name)
        }
    }

    /// What a step may autoremove without being a surprise: the confirmed list and the
    /// selected packages (each is uninstalled anyway).
    nonisolated static func uninstallVettedSet(confirmed: Set<String>, targets: [Package]) -> Set<String> {
        // A selected cask is not a formula: a formula sharing its token is still a surprise.
        confirmed.union(targets.filter { $0.kind != .cask }.flatMap { [$0.name, $0.qualifiedName] })
    }

    /// What brew said, for a refusal: its "Error:" lines (else the first lines) of `first`, then
    /// `second`, on one line, at most 300 characters. "" when both are empty.
    nonisolated static func brewSaid(_ first: String, _ second: String) -> String {
        func lines(_ t: String) -> [String] {
            // Control characters and text-direction marks have no place in a notice.
            t.split(whereSeparator: \.isNewline).map { line in
                String(String.UnicodeScalarView(line.unicodeScalars.filter {
                    $0.properties.generalCategory != .control && $0.properties.generalCategory != .format
                })).trimmingCharacters(in: .whitespaces)
            }.filter { !$0.isEmpty }
        }
        let all = lines(first) + lines(second)
        let errors = all.filter { $0.hasPrefix("Error:") }
        let picked = (errors.isEmpty ? Array(all.prefix(2)) : Array(errors.prefix(2)))
        let text = picked.joined(separator: " ")
        return text.count > 300 ? String(text.prefix(300)) + "..." : text
    }

    /// `text` without terminal codes (color, cursor, titles), its lines ended by "\n".
    nonisolated static func withoutColor(_ text: String) -> String {
        TerminalEscapes.strip(text).replacingOccurrences(of: "\r\n", with: "\n")
    }

    /// The N of every "Would autoremove N unneeded formula(e)" header in brew's output, added up.
    nonisolated static func announcedAutoremoveCount(_ text: String) -> Int {
        var total = 0
        for raw in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = raw.trimmingCharacters(in: .whitespaces).lowercased()
            guard line.hasPrefix("==>"), let r = line.range(of: "would autoremove ") else { continue }
            let digits = line[r.upperBound...].prefix { $0.isNumber }
            total += Int(digits) ?? 1
        }
        return total
    }

    /// Right before the confirmed uninstall: the list is asked for again, and
    /// the step is skipped (nothing uninstalled) if brew would now remove
    /// anything the user did not see.
    nonisolated static func uninstallAutoremoveRecheck(_ targets: [Package], vetted: Set<String>, brew: String,
                                                       runner: CommandRunning, env: [String: String]) -> CommandQueue.SkipCheck {
        {
            guard let now = await uninstallAutoremoveExtras(targets, brew: brew, runner: runner, env: env) else {
                return String(localized: "Skipped: Tankard could not ask Homebrew again what this uninstall would also remove, so nothing was uninstalled.")
            }
            let surprise = Set(now).subtracting(vetted)
            guard !surprise.isEmpty else { return nil }
            let list = surprise.sorted().joined(separator: ", ")
            return String(localized: "Skipped: Homebrew would now also remove \(list), which you did not confirm, so nothing was uninstalled. Start the uninstall again to review it.")
        }
    }

    /// The refusal for an Uninstall whose dry run can't be read.
    nonisolated static func uninstallRefusalText(name: String, brewSaid: String = "") -> String {
        if !brewSaid.isEmpty {
            return String(localized: "Uninstall did not start. Tankard couldn't ask Homebrew what \(name) would also remove. Homebrew said: \(brewSaid)")
        }
        return String(localized: "Uninstall did not start. Tankard couldn't ask Homebrew what \(name) would also remove, so it can't tell whether Homebrew's autoremove would uninstall other packages. Run brew uninstall --dry-run \(name) in Terminal to see what else would go.")
    }

    /// The old detector's refusal (kept for the queue precondition an unvetted uninstall carried).
    nonisolated static func uninstallDoubtRefusalText(subject: String, name: String) -> String {
        String(localized: "Uninstall did not start. Tankard can't tell what Homebrew would also remove with \(name): \(subject) may turn on its autoremove, and the preview didn't work. Set HOMEBREW_NO_AUTOREMOVE=1 in brew.env (a variable set in Terminal doesn't help: brew.env overrides it), or run brew uninstall --dry-run \(name) in Terminal to see what else would go.")
    }

    /// Discover's store, made when Discover is first opened.
    public private(set) var discover: DiscoverStore?
    /// 0.3: the upgrade sheet's first page when something would compile.
    public internal(set) var upgradePlan: UpgradePlan?
    /// 0.3: the App Management sheet (shown in the activity sheet).
    public private(set) var appManagementPrompt: AppManagementPrompt?
    /// 0.9.4: set while the gate waits for the probe (Onboarding.swift).
    var appManagementGrantCheck: AppManagementGrantCheck?
    @ObservationIgnored var appManagementProbeTask: Task<Void, Never>?
    /// 0.8.1: the "Run again" offer after a relaunch (waits for a click).
    public internal(set) var appManagementResume: AppManagementResume?
    /// 0.8.3: "Relaunch Tankard" started the helper; this instance quits.
    @ObservationIgnored private(set) var relaunching = false
    /// 0.8.8: Tankard is quitting (`prepareForTermination`): no new sheet.
    @ObservationIgnored public private(set) var terminating = false
    /// 0.3: the Cleanup sheet's state.
    public private(set) var cleanup: CleanupStore?
    public var showCleanupSheet = false
    /// 0.3: bumped when build times arrive, so warnings re-render.
    public private(set) var buildTimesRevision = 0
    /// 0.4a: a pin, unpin or service command running through the queue
    /// (its display form). See Pins.swift and ServicesStore.swift.
    public internal(set) var quickAction: String?
    /// The queued id of the `runQuick` command running now, so Stop and
    /// the timeout can cancel it.
    @ObservationIgnored var quickActionCommand: UUID?
    /// Stop was clicked before `runQuick` stored `quickActionCommand`.
    @ObservationIgnored var quickActionStopRequested = false
    /// History entries to mark timed out once they arrive from the queue.
    @ObservationIgnored var pendingTimedOut: [UUID: String] = [:]
    /// 0.4: why a click on Pin, Unpin, Start, Stop or Restart did nothing
    /// (brew was busy, or not ready). Shown in the status bar for a few
    /// seconds. See `runQuick`.
    public internal(set) var busyNotice: String?
    @ObservationIgnored var busyNoticeToken = 0
    /// 0.9.15: an uninstall was asked on a brew before 7.0.13 (no `uninstall --dry-run`):
    /// the window offers Update Homebrew (the refresh button's `brew update`).
    public var brewTooOldForUninstall = false
    /// What that offer says.
    public static var brewTooOldForUninstallText: String {
        String(localized: "Homebrew is too old to preview what an uninstall removes. Update Homebrew first.")
    }
    /// The offer's button: Tankard's existing manual refresh, which runs `brew update` first.
    public func updateHomebrewForUninstall() async {
        brewTooOldForUninstall = false
        await refresh(manual: true)
    }
    /// 0.8.10: a safety copy an earlier Replace left behind (Application
    /// Support, or an older copy still under Caches). One notice, with
    /// Show in Finder. Nothing is moved. Nil when there is none.
    public internal(set) var replaceLeftoverNotice: ReplaceLeftoverNotice?
    /// Previous versions of apps, as of the last look (AppStore+KeptApps.swift).
    public internal(set) var keptApps = KeptAppsStatus()
    /// Copies and put-backs the user should know about, until closed.
    public internal(set) var keptAppNotices: [ReplaceLeftoverNotice] = []
    /// Apps upgraded in the last day, and those that crashed since (CrashWatch.swift).
    public internal(set) var upgradedApps: [UpgradedApp] = []
    @ObservationIgnored var crashWatchTask: Task<Void, Never>?
    /// The Put Back confirmation in Restore Points.
    public internal(set) var pendingPutBack: PutBackRequest?
    public internal(set) var putBackRunning = false
    /// Homebrew ▸ Storage… (Storage.swift).
    @ObservationIgnored public let storage: StorageStore
    /// When each offered version was first seen (WaitBeforeUpgrading.swift).
    @ObservationIgnored public let firstSeen: FirstSeenVersions
    @ObservationIgnored var waitEndTask: Task<Void, Never>?
    @ObservationIgnored var keptAppsTask: Task<Void, Never>?
    /// Formulae built from source that newly have a bottle, named by the
    /// window's banner and the menu-bar notice. See AppStore+BottleNotice.swift.
    public internal(set) var bottleNotice: BottleNotice?
    /// 0.8.2: what the last Refresh / Check Now found ("3 new upgrades"),
    /// shown in the status bar for a few seconds. See UserCheckFeedback.swift.
    public internal(set) var checkNote: String?
    @ObservationIgnored var checkNoteToken = 0
    /// 0.8.2: posts a notification for a check the user started while the
    /// window wasn't in front (the app's SystemNotifier; nil in tests).
    @ObservationIgnored public var notifier: UpgradeNotifying?
    /// 0.4a: the Services tab's state, made when it is first opened.
    public internal(set) var services: ServicesStore?
    /// 0.4a: the Homebrew menu's sheet (revert to standard Homebrew, uninstall).
    public var managementSheet: HomebrewManagement.Kind?
    /// 0.5: the Auto-update log sheet on the main window.
    public var showAutoUpdateLog = false
    /// 0.6: Health, History or Remove Unused Dependencies (HealthStore.swift).
    public var toolSheet: ToolSheet?
    /// 0.8.1: the first-launch welcome's state, while it shows.
    public internal(set) var onboarding: OnboardingState?
    /// This launch may offer unfinished first-time setup (a real launch,
    /// not demo, script, e2e or snapshot). Set by `showOnboardingIfFirstLaunch`.
    @ObservationIgnored var onboardingLaunchAllowed = false
    public internal(set) var health: HealthStore?
    public internal(set) var autoremove: AutoremoveStore?
    /// 0.8: a background `brew update` is queued or running (the status
    /// bar's "Checking for updates…"). See AppStore+BackgroundUpdate.swift.
    public internal(set) var backgroundUpdating = false
    /// 0.8: when the last background `brew update` failed (offline…), so the
    /// next try waits instead of failing every few seconds.
    @ObservationIgnored var lastBackgroundUpdateFailure: Date?
    /// 0.8: background `brew update`s this launch ran (the e2e harness counts them).
    @ObservationIgnored public internal(set) var backgroundUpdateRuns = 0
    /// 0.8.5: how long after `lastBackgroundUpdateFailure` the next try waits
    /// (ScheduledQuietReason.retryAfter; an hour for other failures).
    @ObservationIgnored var backgroundFailureRetry: TimeInterval = BackgroundUpdatePolicy.failureRetry
    /// 0.8.5: sleep and network, for scheduled checks (ScheduledChecks.swift).
    @ObservationIgnored public let system: ScheduleConditions
    /// 0.8.5: the queued id of the scheduled `brew update` running now.
    @ObservationIgnored var scheduledUpdateCommand: UUID?

    /// Stop Now on an in-flight automatic run.
    public func stopAutoUpdateNow() {
        autoUpdate.stopNow(store: self)
    }
    /// 0.8.5: History entries to mark quiet once they arrive from the queue.
    @ObservationIgnored var pendingQuiet: [UUID: ScheduledQuietReason] = [:]
    /// 0.8.5: History entries to mark as builds from source once they arrive.
    @ObservationIgnored var pendingBuilt: Set<UUID> = []
    /// 0.8.6 (VM test M1): History entries to mark as upgraded once they arrive.
    /// History entry id → whether brew's error named another package.
    @ObservationIgnored var pendingUpgradedAnyway: [UUID: Bool] = [:]
    /// 0.8.8: History entries to mark "upgraded earlier in this run" once
    /// they arrive (entry id → the earlier step's package).
    @ObservationIgnored var pendingUpgradedEarlier: [UUID: String] = [:]
    /// 0.9.7 (gate): a password group's member outcomes, until its entry arrives.
    @ObservationIgnored var pendingGroupMembers: [UUID: [HistoryEntry.Member]] = [:]
    /// 0.9.7 (re-gate H1/H2): entries Stop Now ended at the password dialog,
    /// to be shown "stopped" once they arrive.
    @ObservationIgnored var pendingStopped: Set<UUID> = []
    /// 0.8.6 (L7): the restore point saved before each upgrade session.
    @ObservationIgnored var sessionRestorePoints: [UUID: RestorePoint.ID] = [:]
    /// 0.8.5: how the last scheduled `brew update` went (auto-update reads it).
    @ObservationIgnored public internal(set) var lastScheduledUpdate: ScheduledUpdateResult?

    public var tab: MainTab = .installed
    public var filter: PackageFilter = .all {
        // 0.8.8 (gauntlet 3, B10): the detail pane showed a package the
        // new filter hides; the selection goes with it.
        didSet { if filter != oldValue { dropSelectionHiddenByFilter() } }
    }
    /// 0.9.4 (review): the Installed table's column sort (the table binds
    /// to it), so a multi-selection's fallback primary is the first
    /// survivor on screen (`tableRows`, MultiSelect.swift).
    public var tableSortOrder: [KeyPathComparator<Package>] = AppStore.defaultTableSort
    public var search = "" {
        // 0.9.4 (review): a search that hides rows of a multi-selection
        // drops them, so the status bar and ⌘U never upgrade hidden rows.
        didSet { if search != oldValue { reconcileSelectionWithVisibleRows() } }
    }
    /// The primary selection: the package the detail pane shows (0.9.4:
    /// the last clicked row of a multi-selection). Setting it directly
    /// selects that one row (`selectedIDs` follows); the table sets both
    /// through `selectRows` (MultiSelect.swift).
    public var selection: Package.ID? {
        didSet {
            guard !adoptingRowSelection else { return }
            let ids: Set<Package.ID> = selection.map { [$0] } ?? []
            if selectedIDs != ids { selectedIDs = ids }
        }
    }
    /// 0.9.4: every selected row in the Installed table (Cmd- and
    /// Shift-click); it contains `selection` when that is set.
    public internal(set) var selectedIDs: Set<Package.ID> = []
    /// 0.9.4: `selectRows` is setting `selection`; `selectedIDs` is already right.
    @ObservationIgnored var adoptingRowSelection = false
    /// 0.8.3: bumped when something asks the Installed table to scroll its
    /// selection into view (a menu-bar package row; see MenuBarNavigation).
    public internal(set) var revealRequest = 0

    @ObservationIgnored public let deps: Dependencies
    @ObservationIgnored public let queue: CommandQueue
    /// 0.9.7 (round 3): an install the last session left running (Quit
    /// Anyway): waited for at launch, then reported (AppStore+LastSession).
    public internal(set) var lastSessionInstall: LastSessionInstall?
    /// Packages a rollback of the last session left installed but not
    /// linked (the launch banner), one line each.
    public internal(set) var unlinkedRollbackLines: [String] = []
    /// 0.9.7 (round 4): Quit Anyway couldn't hand the held install off, so
    /// Tankard stays open until it finishes.
    public internal(set) var handoffFailed = false
    /// 0.3 settings (menu bar, notifications, the App Management flag).
    @ObservationIgnored public let settings: AppSettings
    /// 0.4: vulnerabilities, sizes, caveats' notes, self-updating apps.
    @ObservationIgnored public let insights: InsightsStore
    /// "What's Changed": nil without a feed.
    @ObservationIgnored public let whatsChanged: WhatsChangedStore?
    /// 0.5: automatic updates (settings, log, the run itself).
    @ObservationIgnored public let autoUpdate: AutoUpdater
    /// 0.6: every queued command, recorded by the queue's observer.
    @ObservationIgnored public let history: HistoryLog
    /// 0.6: Brewfile export, check and restore.
    @ObservationIgnored public let brewfile = BrewfileStore()
    /// 0.7: the Taps sheet (TapsStore.swift).
    @ObservationIgnored public let taps = TapsStore()
    /// 0.8: the Adopt Apps sheet (AdoptStore.swift).
    @ObservationIgnored public let adopt = AdoptStore()
    /// The Turn On Apps run started from Adopt Apps: Done opens Adopt Apps again.
    @ObservationIgnored var adoptReturnRun: UUID?
    /// 0.8.10: the running Replace with Homebrew's Version, by package id
    /// (AppStore+ReplaceApp.swift).
    @ObservationIgnored var replaceBackups: [String: ReplaceBackup] = [:]
    /// 0.7: restore points and "Keep the previous version" (RestorePoints.swift).
    @ObservationIgnored public let restorePoints: RestorePointStore
    /// 0.8.5: Electron apps on a Mac Pro 6,1 (ElectronGPU.swift).
    @ObservationIgnored public let electron: ElectronGPUStore
    @ObservationIgnored private var client: BrewClient?
    @ObservationIgnored private(set) var refreshTask: Task<Void, Never>?

    public init(deps: Dependencies, settings: AppSettings? = nil) {
        self.deps = deps
        let recorder = HistoryRecorder()
        // 0.9.12 (g44 #1): the queue knows Tankard's own password helper
        // (its structural gate refuses a password step with no precondition).
        self.queue = CommandQueue(runner: deps.streamRunner, observer: { id, command, event in
            recorder.observe(id, command, event)
        }, ownAskpass: deps.askpassHelper)
        self.history = HistoryLog(url: deps.historyURL)
        self.storage = StorageStore(history: StorageHistory(url: deps.storageHistoryURL))
        self.whatsChanged = deps.releaseNotes.map(WhatsChangedStore.init)
        self.system = ScheduleConditions()
        self.electron = ElectronGPUStore(probe: deps.electronGPU)
        // No settings (tests only; the app always passes them): a private
        // suite per store. One shared suite let concurrent tests see each
        // other's run journal and App Management retry (an interrupted-run
        // offer opened the sheet in an unrelated test).
        self.settings = settings ?? AppSettings.ephemeral("net.mindtricks.tankard.ephemeral.\(UUID().uuidString)")
        self.firstSeen = FirstSeenVersions(url: deps.firstSeenURL, defaults: self.settings.defaults, now: deps.now())
        self.restorePoints = RestorePointStore(directory: deps.restorePointsURL,
                                               settings: RollbackSettings(defaults: self.settings.defaults))
        self.insights = InsightsStore(settings: InsightSettings(defaults: self.settings.defaults),
                                      cache: deps.insightsCache, ttl: deps.ttl, now: deps.now)
        self.autoUpdate = AutoUpdater(settings: AutoUpdateSettings(defaults: self.settings.defaults, now: deps.now),
                                      log: AutoUpdateLog(url: deps.autoUpdateLogURL))
        // 0.8.8: the last brew update's failure, unless an update has
        // succeeded since (a background check's, outside this store).
        updateFailure = UpdateFailureRecord.load(self.settings)
        wireInsights()
        recorder.setSink { [weak self] e in self?.historyRecorded(e) }
        loadPendingPinRestore()
        wireUpgradeRules()
        system.onWillSleep = { [weak self] in self?.stopScheduledUpdate() }
    }

    // MARK: derived

    public var packages: [Package] { report?.packages ?? [] }
    public var intelbrewMode: Bool { report?.intelbrew.detected ?? false }
    public var lastUpdated: Date? { report?.generatedAt }

    public var isStale: Bool {
        guard let t = lastUpdated else { return true }
        return deps.now().timeIntervalSince(t) > deps.ttl
    }

    public func count(_ f: PackageFilter) -> Int {
        packages.filter { f.includes($0) }.count
    }

    /// 0.8.2: the filter bar's segments (PackageFilter.visibleSegmented).
    public var visibleSegmentedFilters: [PackageFilter] {
        PackageFilter.visibleSegmented(selected: filter, count: count)
    }

    /// 0.8.2: the More menu's items with their counts.
    public var moreFilterItems: [PackageFilter.MenuItem] {
        PackageFilter.moreItems(selected: filter, count: count)
    }

    /// The rows for the table: filter, then search (name, full name, description).
    /// "deps:<name>" / "uses:<name>" (the context menu's Show Dependencies /
    /// Show What Uses It) list those packages instead.
    public var visiblePackages: [Package] {
        if let related = RelatedSearch(search), let rows = related.rows(in: packages, selected: selectedPackage) {
            return rows.filter { filter.includes($0) }
        }
        let q = searchTerm.lowercased()
        return packages.filter { p in filter.includes(p) && Self.matches(p, q) }
    }

    static func matches(_ p: Package, _ q: String) -> Bool {
        q.isEmpty
            || p.name.lowercased().contains(q)
            || p.fullName.lowercased().contains(q)
            || (p.desc?.lowercased().contains(q) ?? false)
    }

    /// 0.8.3: the Installed search finds nothing in any filter (not a
    /// "deps:"/"uses:" list): the empty list offers Discover instead.
    public var searchFindsNothingInstalled: Bool {
        let q = searchTerm.lowercased()
        guard !q.isEmpty, RelatedSearch(search) == nil else { return false }
        return !packages.contains { Self.matches($0, q) }
    }

    /// 0.8.3: what the Installed search looks for: the field's text, or
    /// the package part of a pasted "brew install x" (PastedCommand).
    public var searchTerm: String { PastedCommand.searchTerm(search) }

    /// 0.8.3: the Installed list's "Search Discover for 'x'": Discover with
    /// the same term. The caller loads the catalog (DiscoverStore.activate).
    @discardableResult
    public func searchDiscover(for term: String) -> DiscoverStore? {
        guard let d = openDiscover() else { return nil }
        d.query = term
        tab = .discover
        return d
    }

    /// 0.8.8: a selected package the filter now hides is deselected. A
    /// selection not in the list yet (Show in Installed right after an
    /// install) stays: it shows when the read lands.
    func dropSelectionHiddenByFilter() {
        // 0.9.4: the other rows of a multi-selection the filter hides go too.
        if selectedIDs.count > 1 {
            reconcileSelectionWithVisibleRows()
            return
        }
        guard let s = selection, let p = packages.first(where: { $0.id == s }), !filter.includes(p) else { return }
        selection = nil
    }

    public var selectedPackage: Package? {
        guard let selection else { return nil }
        return packages.first { $0.id == selection }
    }

    /// What Upgrade all runs: pinned packages are left out (0.4), as
    /// `brew upgrade` leaves them out.
    public var upgradable: [Package] { packages.filter(\.isUpgradeTarget) }
    /// Ids of everything installed (Discover's "installed" mark).
    public var installedIDs: Set<String> { Set(packages.map(\.id)) }
    public var hasBrew: Bool { client != nil }
    /// 0.8: the brew settings Tankard found (environment, brew.env, shell
    /// profiles), once brew was located.
    public var brewSources: EnvironmentSources? { client?.sources }

    /// 0.8.8 (gauntlet 3, B6): the last refresh (or its brew update) failed,
    /// so the list's "no upgrades" isn't known: the summary mustn't say
    /// "Everything is up to date" (offline, every row was "can't be read").
    public var upgradeCheckFailed: Bool { error?.fromRefresh == true }
    /// 0.8: the brew repository's last fetch (see `BrewClient.lastFetch`).
    var brewLastFetch: Date? { client?.lastFetch() }
    public var isUpgrading: Bool { upgrade.map { !$0.isFinished } ?? false }

    // MARK: loading

    /// 0.8.7: start() has run, so the launch's cache-or-read decision is
    /// made (revalidateIfStale waits for it).
    @ObservationIgnored var launchStarted = false

    /// Shows the cached report at once (if any), then refreshes when there
    /// is none or it is older than the TTL. Returns when that is done.
    public func start() async {
        // The saved list of another Homebrew on this Mac (Intel's in /usr/local,
        // Apple silicon's in /opt/homebrew) says nothing about this one.
        let prefix = (try? resolvedClient())?.installation.prefix
        if report == nil, let cached = deps.cache?.load(), prefix == nil || cached.host.prefix.isEmpty || cached.host.prefix == prefix {
            report = insights.decorate(cached)
            reportFromCache = true
            LaunchTiming.mark("list (cache)", once: true)
            // 0.8.8 (final gauntlet, bug 3): the saved list comes with the
            // failure saved with it, until the next update or Dismiss.
            if error == nil, let failure = updateFailure { error = Self.refreshFailure(failure) }
        }
        // Standard-user and prefix access: POSIX checks off the main
        // thread, after the cached list is on screen. Does not wait for brew.
        await refreshAccountRunability()
        // 0.9.7 (round 3; 4c: after the cached list is on screen, so the
        // window can be browsed while it waits): Homebrew busy (an install
        // the last session left running, a Terminal brew): nothing that
        // takes brew's lock starts until it has ended. Browsing, search
        // and details work meanwhile; the banner says why.
        let gate = await waitForLastSessionInstall()
        let held = gate.marker
        // 0.8.6 (M4): also when brew changed something since the cached
        // read (Terminal), or an interrupted run waits to be offered.
        launchStarted = true
        loadUpgradedApps()
        // 0.8.10: safety copies an earlier Replace left behind: logged, one
        // notice, never moved or deleted.
        if deps.appReplaceSafety != nil { Task { await self.noteReplaceLeftovers() } }
        let stale = isStale, changed = homebrewChangedSinceRead, journal = settings.defaults.data(forKey: RunJournal.key) != nil
        // 0.8.8: also when a relaunch for App Management left its operation
        // (it is offered against what brew says now, not the saved list).
        let pendingRetry = settings.appManagementPendingRetry != nil
        let unlinked = settings.defaults.data(forKey: UnlinkedRollback.key) != nil
        let keptUnfinished = await hasUnfinishedKeptApps()
        if stale || changed || journal || pendingRetry || unlinked || gate.mustReread || keptUnfinished {
            LaunchTiming.note("launch read: stale=\(stale) changed=\(changed) journal=\(journal) retry=\(pendingRetry)")
            await refresh(manual: false)
        } else {
            // A status read does this; the saved list alone doesn't say which
            // apps were put back.
            reloadKeptApps()
            startInsights(force: false)
        }
        // 0.8.8: the "Run again" offer is this launch's only: shown now or
        // dropped, never attached to a later, unrelated run's read.
        if pendingRetry { resumeAppManagementRetry() }
        if let held { await finishLastSessionInstall(held) }
        reportUnlinkedRollbacks()
        await reportInterruptedPutBacks()
        // Prefix folders may have been unknown before brew was located.
        await refreshAccountRunability()
        await restorePendingPinAfterLaunch()
    }

    /// 0.8.6 (M4): brew's folders changed after the report on screen was
    /// read (a few stat calls; nothing is run).
    public var homebrewChangedSinceRead: Bool {
        guard let probe = deps.homebrewChangedAt, let t = lastUpdated, let client = try? resolvedClient(),
              let changed = probe(client) else { return false }
        return changed > t
    }

    /// Re-reads status if the data is older than the TTL, or (0.8.6, M4)
    /// brew changed something since (window became active).
    public func revalidateIfStale() {
        // 0.8.7: not before start() has shown the cache. On macOS 26 the
        // window becomes key before the window's start task runs: with no
        // report yet, isStale was true, so every launch read brew live
        // (and, with the scan on refresh, scanned) behind the cache.
        guard launchStarted || report != nil else { return }
        if homebrewState.needsWelcome, !isRefreshing {
            Task { await checkAgain() }
            return
        }
        // 0.8.6 (VM test M3): a tap added or removed in Terminal (a few
        // stat calls; Discover reloads only when its taps changed).
        refreshDiscoverIfTapsChanged()
        guard !isRefreshing, !isUpgrading, !selfReplaced, isStale || homebrewChangedSinceRead else { return }
        Task { await refresh(manual: false) }
    }

    /// 0.8.6 (VM test M3): Discover, once opened, re-reads its taps when
    /// they changed outside Tankard (window activation, Refresh).
    func refreshDiscoverIfTapsChanged() {
        guard let d = discover, d.phase == .ready else { return }
        Task { await d.activate() }
    }

    /// The welcome screen's "Check again": look for brew afresh and read status.
    public func checkAgain() async {
        client = nil
        await refresh(manual: false)
        await refreshAccountRunability()
    }

    /// `manual`: the refresh button. Runs `brew update` first.
    public func refresh(manual: Bool) async {
        if manual { refreshDiscoverIfTapsChanged() }
        await refresh(manual ? .manual : .automatic)
    }

    /// 0.8: what a refresh does besides reading status.
    enum RefreshKind {
        /// Re-read only; joins a refresh that is already running.
        case automatic
        /// `brew update` first, through the queue.
        case manual
        /// A background `brew update` just finished: re-read (always, even
        /// when another read is running, which may have started before the
        /// update), but don't measure sizes again: an update installs nothing.
        case afterUpdate
        /// 0.8.5: as `.manual`, for a scheduled check (the notification
        /// check, auto-update): its `brew update` has a time limit, stops
        /// when the Mac sleeps, and a "try later" failure (offline, brew
        /// busy) is quiet: no error on screen, one quiet History line.
        case scheduled
        /// 0.9.4 (bug hunt R3): as `.automatic`, but never joins a read
        /// already running: one that started before a change Tankard just
        /// made (Auto-update's upgrades, Trust) read the old state.
        case afterChange
    }

    /// 0.9.4 (bug hunt R3): brew changed what is installed (Auto-update
    /// upgraded packages) after the read on screen started, and no read
    /// started since has succeeded. An upgrade plan, an App Management
    /// handoff and Clean Up wait for one instead of running against the
    /// old list.
    public private(set) var statusStale = false
    /// The reads begun up to this one started before the change.
    @ObservationIgnored private var staleBeforeRead = 0

    /// Marks the status on screen as older than a change brew just made.
    func markStatusStale() {
        markStatusStale(beforeRead: refreshesStarted)
    }

    /// 0.9.4 (bug hunt R4): stale until a read later than `read` succeeds.
    private func markStatusStale(beforeRead read: Int) {
        statusStale = true
        staleBeforeRead = max(staleBeforeRead, read)
    }

    /// The newest read that succeeded.
    @ObservationIgnored private var lastSucceededRead = 0

    /// 0.9.4 (bug hunt R6): a run of Tankard's own changed what is
    /// installed, and no read begun after it has succeeded yet (its
    /// follow-up read may still be out). Unlike `statusStale`, the run's
    /// own retries (Retry, App Management's) start from its result at
    /// once; only what deletes previous versions (Clean Up, whose keep list
    /// needs the version an upgrade left) waits. Clean Up started while the
    /// read was queued used the pre-upgrade list and removed that version.
    public private(set) var inventoryUnsettled = false
    /// The reads begun up to this one started before the change.
    @ObservationIgnored private var unsettledBeforeRead = 0

    /// Marks the list on screen as older than a run that just finished.
    func markInventoryUnsettled() {
        inventoryUnsettled = true
        unsettledBeforeRead = max(unsettledBeforeRead, refreshesStarted)
    }

    /// 0.9.4 (bug hunt R6): Clean Up waits for a read that succeeds after
    /// the last change: a stale list, or a run's read still out.
    public var cleanupWaitsForRead: Bool { statusStale || inventoryUnsettled }

    /// 0.9.4 (bug hunt R5): brew changed what is installed once the reads
    /// up to `read` had begun, and the read after the change failed: stale,
    /// unless a read begun since has succeeded.
    func markStatusStale(afterFailedReadSince read: Int) {
        guard lastSucceededRead <= read else { return }
        markStatusStale(beforeRead: read)
    }

    /// 0.9.4 (bug hunt R4): the sheets' Refresh while the status is stale
    /// (their confirmation waits for it, and the modal sheet turns the
    /// menu's Refresh off): a read begun now.
    public func refreshStaleStatus() {
        rereadStaleStatus()
    }

    /// 0.9.4 (bug hunt R3): a status read started after the caller's
    /// change (never joining one already running). True when it read status.
    @discardableResult
    func refreshAfterChange() async -> Bool {
        await refresh(.afterChange)
    }

    /// 0.9.4 (bug hunt R3): the status is stale: read it again, unless a
    /// read is already running (it ends in a fresh one when it started
    /// after the change; else the caller's next try asks again).
    func rereadStaleStatus() {
        guard statusStale || inventoryUnsettled, !isRefreshing else { return }
        Task { await refreshAfterChange() }
    }

    /// 0.8: `brew outdated --greedy` is read with the status ("Include
    /// self-updating apps", or a cask set to "Homebrew updates it").
    var wantsGreedyList: Bool { insights.settings.includeSelfUpdatingApps || !upgradeRules.homebrewUpdatedTokens.isEmpty }

    /// 0.9.4 (bug hunt): whether the last status read on screen asked brew
    /// for its --greedy list.
    @ObservationIgnored var lastReadAskedGreedy = false
    /// 0.9.4 (bug hunt R3): the re-read the setting started (tests await it).
    @ObservationIgnored var greedyFollowUp: Task<Void, Never>?
    /// How many callers are waiting on a read already running (tests wait
    /// on it to know a caller joined before letting the read end).
    @ObservationIgnored private(set) var refreshWaiters = 0

    /// 0.9.4 (bug hunt): a re-read for brew's --greedy list after a setting
    /// asked for it. A re-read joins one already running, and that one
    /// decided before the change whether to ask brew: "Include self-updating
    /// apps" turned on during a Refresh showed no self-updating apps until
    /// the next Refresh. Reads again once it ends, if it didn't ask.
    func refreshForGreedyList() async {
        await refresh(.automatic)
        guard wantsGreedyList, !lastReadAskedGreedy else { return }
        // Not straight into another automatic read: the one that just
        // ended may still be `refreshTask` (its caller hasn't resumed to
        // clear it), and it would join that and read nothing.
        while let running = refreshTask {
            await running.value
            if refreshTask == running { refreshTask = nil }
        }
        if !lastReadAskedGreedy { await refresh(.automatic) }
    }

    /// Returns whether this call's own read succeeded (false when it
    /// joined another, or didn't read).
    @discardableResult
    func refresh(_ kind: RefreshKind) async -> Bool {
        // 0.8.5: a scheduled refresh's caller reads this
        // run's result, never the last one's (brew not found returns early).
        if kind == .scheduled { lastScheduledUpdate = nil }
        // 0.8.3: the bundle was replaced: the new instance reads status.
        if selfReplaced { return false }
        // 0.9.7 (round 3): nothing reads while the last session's install runs.
        if case .running = lastSessionInstall { return false }
        // 0.9.2 (bug hunt): one read at a time. Two callers that waited on
        // the same read used to start theirs together once it ended, and
        // the first to finish cleared `refreshTask` and `isRefreshing`
        // while the other still ran. A caller that isn't joining waits
        // until no read is running, and clears only its own task.
        while let running = refreshTask {
            refreshWaiters += 1
            await running.value
            refreshWaiters -= 1
            if kind == .automatic { return false }
            // Its caller hasn't resumed to clear it yet.
            if refreshTask == running { refreshTask = nil }
        }
        let outcome = ReadOutcome()
        let task = Task { outcome.succeeded = await performRefresh(kind) }
        refreshTask = task
        await task.value
        if refreshTask == task { refreshTask = nil }
        return outcome.succeeded
    }

    /// One read's result, set by its task.
    @MainActor private final class ReadOutcome { var succeeded = false }

    /// 0.8.4: whether a path exists, through the client (demo mode's is
    /// a fake; this Mac's disk is never asked). The context menu's Show in
    /// Finder.
    public func pathExists(_ path: String) -> Bool {
        (try? resolvedClient())?.fileExists(path) ?? false
    }

    func resolvedClient() throws -> BrewClient {
        if let client { return client }
        let c = try deps.makeClient()
        client = c
        return c
    }

    @discardableResult
    private func performRefresh(_ kind: RefreshKind) async -> Bool {
        refreshesStarted += 1
        let readID = refreshesStarted
        var succeeded = false
        isRefreshing = true
        defer {
            // 0.9.4 (bug hunt R6): a read begun after a run's change failed:
            // the pre-run list is stale, marked as the read ends (the
            // caller's continuation runs a hop after `isRefreshing` goes false).
            if !succeeded, inventoryUnsettled, readID > unsettledBeforeRead {
                markStatusStale(afterFailedReadSince: unsettledBeforeRead)
            }
            isRefreshing = false
            refreshPhase = nil
            refreshesCompleted += 1
            // 0.9.10: deliberately NOT here: a background status read never
            // offers (or starts) the casks that wait for this Mac; only
            // `appDidBecomeActive` does (AppStore+RemoteSafe.swift).
        }
        let client: BrewClient
        do {
            var c = try resolvedClient()
            // 0.8.8 (gauntlet 3, B6): a Refresh (or a scheduled check) reads
            // brew's settings again: a proxy or other setting the user fixed
            // since launch takes effect now, not after a relaunch.
            if kind == .manual || kind == .scheduled, let reload = deps.reloadSources {
                c.sources = reload(c)
                self.client = c
            }
            client = c
        } catch {
            self.error = StoreError(title: String(localized: "Homebrew not found"), detail: String(describing: error), fromRefresh: true)
            installerLastSeen = nil
            if let locked = await findLockedHomebrew() {
                homebrewState = .otherAccount(locked)
            } else if case BrewClientError.brewNotFound(let searched) = error {
                homebrewState = .missing(searched: searched)
            } else {
                homebrewState = .missing(searched: BrewInstallation.candidates)
            }
            await refreshAccountRunability()
            return false
        }
        // The welcome screen is up and the installer is still working. Or
        // Tankard was opened in the middle: Homebrew has no Ruby yet.
        var unfinished = false
        if homebrewState == .checking, report == nil { unfinished = await homebrewSetup(client)?.rubyReady == false }
        if homebrewState.needsWelcome || unfinished, await installerStillWorking(client) {
            homebrewState = .installing
            return false
        }

        var updateError: StoreError?
        var updated = false
        if kind == .manual {
            if skipsBrewUpdateBecauseReadOnly {
                refreshPhase = String(localized: "Reading installed packages…")
            } else {
                refreshPhase = String(localized: "Running brew update…")
                updateError = await runUpdate(client)
                updated = updateError == nil
            }
        } else if kind == .scheduled {
            if skipsBrewUpdateBecauseReadOnly {
                refreshPhase = String(localized: "Reading installed packages…")
            } else {
                refreshPhase = String(localized: "Running brew update…")
                let r = await runScheduledUpdate(client)
                lastScheduledUpdate = r
                updateError = r.error
                updated = r.succeeded
            }
        }
        // 0.9.4 (bug hunt R4): brew update moved the metadata (versions,
        // bottles) the list on screen was read from. Until this read or a
        // later one succeeds, an upgrade plan, an App Management handoff and
        // Clean Up wait: Auto-update gave up when this read failed, and the
        // open plan ran against the old versions. R5: a Refresh's update too.
        if updated { markStatusStale(beforeRead: readID - 1) }
        switch kind {
        case .manual: updateFailure = updateError
        // 0.9.4 (bug hunt): a quiet scheduled failure (offline, brew busy,
        // slept, timed out) ran no update either: it keeps the last one's
        // failure instead of clearing it.
        case .scheduled: if lastScheduledUpdate?.quiet == nil { updateFailure = updateError }
        case .afterUpdate: updateFailure = nil
        case .automatic, .afterChange: break
        }

        refreshPhase = String(localized: "Reading installed packages…")
        // 0.8: detection first (it decides brew's environment), then
        // `brew info --installed`, `brew info --sizes` and (with "Include
        // self-updating apps") `brew outdated --greedy` all at once. The list
        // appears when `brew info` (and the greedy check, when on) answer;
        // sizes fill in when they land (the Size column shows "–" until then).
        let detection = await client.detectIntelbrew()
        let env = client.environment(for: detection)
        let measureSizes = kind != .afterUpdate
        if measureSizes { insights.measureSizes(client: client, env: env) }
        // 0.8: also when a cask is set to "Homebrew updates it" (Adopt).
        let wantsGreedy = wantsGreedyList
        async let greedy = wantsGreedy ? Self.readGreedy(client, env: env) : nil
        do {
            let status = try await client.status(detection: detection)
            let greedyRead = await greedy
            let fresh = Self.markSelfUpdating(status, greedy: greedyRead?.result)
            // 0.9.4 (bug hunt R3): a read begun after the change is current.
            if readID > staleBeforeRead { statusStale = false }
            if readID > unsettledBeforeRead { inventoryUnsettled = false }
            lastSucceededRead = max(lastSucceededRead, readID)
            succeeded = true
            // Skip this version: pruned only here, on a complete fresh read, and
            // against the list as the screen will show it (self-updating casks
            // the app bundle proves outdated are recovered first). Not when a
            // change since this read began already made it stale.
            // A --greedy read that was asked for and didn't exit 0 may list the
            // wrong versions: no pruning from it at all.
            // Nor one that misses an outdated cask the plain read of this same
            // refresh lists: --greedy is a superset of it, so that answer is
            // cut short or about something else.
            let plainCasks = Set(status.packages.filter { $0.kind == .cask && $0.upgradeAvailable }.map { $0.name.lowercased() })
            var greedyCasks: Set<String> = []
            if case .success(let list)? = greedyRead?.result {
                greedyCasks = Set(list.casks.map { ($0.name as NSString).lastPathComponent.lowercased() })
            }
            let greedyTrusted = !wantsGreedy || (greedyRead?.exitedCleanly == true && plainCasks.isSubset(of: greedyCasks))
            let proven = readID > staleBeforeRead && readID > unsettledBeforeRead && greedyTrusted
            // Wait before upgrading: noted whether or not the setting is on.
            firstSeen.record(SelfUpdatingCasks.recoverFromInfoVersions(fresh).packages, prefix: fresh.host.prefix,
                             complete: proven && fresh.inventoryComplete, now: deps.now())
            if proven {
                let greedyComplete = insights.settings.includeSelfUpdatingApps && greedyRead?.exitedCleanly == true
                let untrustedTaps = Set(taps.taps.compactMap { $0.trusted == false ? $0.name.lowercased() : nil })
                upgradeRules.prune(SelfUpdatingCasks.recoverFromInfoVersions(fresh).packages, greedyComplete: greedyComplete,
                                   inventoryComplete: fresh.inventoryComplete, notify: false, untrustedTaps: untrustedTaps)
            }
            report = insights.decorate(fresh)
            reportFromCache = false
            lastReadAskedGreedy = wantsGreedy
            LaunchTiming.mark("list (brew)", once: true)
            LaunchTiming.note("status read " + fresh.timingsMs.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " "))
            try? deps.cache?.save(fresh)
            error = updateFailure.map(Self.refreshFailure)
            homebrewState = .ready
            settleKeptApps()
            reloadHalfRemoved()
            recordStorageIfDue()
            startInsights(force: kind != .afterUpdate, measureSizes: false)
            // 0.8.1: relaunched for App Management: the operation it was
            // for. 0.8.8: offered by the launch (start()) once its read has
            // ended; until then the interrupted-run offer waits too.
            if settings.appManagementPendingRetry == nil, settings.defaults.data(forKey: RunJournal.key) != nil {
                // 0.8.3: an upgrade run a quit or crash interrupted.
                Task { @MainActor in self.offerInterruptedRun() }
            }
        } catch {
            // Keep what's on screen; say what went wrong.
            self.error = Self.refreshFailure(updateError ?? StoreError(title: String(localized: "Refresh failed"), detail: String(describing: error)))
            if homebrewState.needsWelcome, report == nil, await homebrewIsBusy(client) {
                homebrewState = .installing
            } else if let broken = await Self.probeBroken(client) {
                homebrewState = broken
            } else if homebrewState != .ready {
                homebrewState = .ready
            }
        }
        // 0.9.4 (review): a multi-selection keeps only the rows still
        // shown (removed ones, and ones the filter or search now hides),
        // in one pass; then a lone selection that is gone, as before.
        reconcileSelectionWithVisibleRows()
        if let s = selection, !packages.contains(where: { $0.id == s }) { selection = nil }
        await refreshAccountRunability()
        // First-time setup that never finished: offer it once brew is
        // usable, including after Check Again on the no-Homebrew screen.
        offerUnfinishedOnboarding()
        return succeeded
    }

    /// `brew update` through the queue. nil on success.
    func runUpdate(_ client: BrewClient) async -> StoreError? {
        let cmd = await updateCommand(client)
        let collector = OutputCollector()
        do {
            let code = try await queue.run(cmd) { collector.add($0) }
            guard code != 0 else {
                settings.lastBrewUpdate = deps.now()
                return nil
            }
            return Self.updateError(code: code, lines: collector.lines(), display: cmd.display)
        } catch {
            return StoreError(title: String(localized: "brew update didn't run"), detail: String(describing: error))
        }
    }

    /// Intelbrew was turned on or off outside Tankard since the list was read
    /// (the saved one at launch): what it says about bottles, and the
    /// environment of a run, would be for the other. Read again instead.
    private func intelbrewChanged() async -> Bool {
        guard let shown = report?.intelbrew, let client = try? resolvedClient() else { return false }
        guard await client.detectIntelbrew().detected != shown.detected else { return false }
        markStatusStale()
        showBusyNotice(String(localized: "Homebrew's package source changed since Tankard read your packages. Tankard is reading them again. Try again when it's done."))
        Task { await refresh(manual: false) }
        return true
    }

    func updateCommand(_ client: BrewClient) async -> QueuedCommand {
        let args = ["update"]
        // 0.9.17: always asked now. The report may be the saved one, from
        // before Intelbrew was turned on or off.
        let detection = await client.detectIntelbrew()
        return QueuedCommand(executable: client.installation.brewPath, arguments: args,
                             environment: client.environment(for: detection, readOnly: false),
                             display: BrewCommands.display(args))
    }

    static func updateError(code: Int32, lines: [String], display: String) -> StoreError {
        let tail = BrewOutputTail.lines(lines, limit: 6).joined(separator: "\n")
        if SudoDetector.needsSudo(lines) {
            return StoreError(title: String(localized: "brew update needs administrator rights"),
                              detail: String(localized: "Run this in Terminal:"), terminalCommand: display)
        }
        if let kind = BrewFailure.classify(lines) {
            return StoreError(title: kind.title, detail: kind.explanation + "\n\n" + tail, terminalCommand: display)
        }
        return StoreError(title: String(localized: "brew update failed (exit \(code))"), detail: tail, terminalCommand: display)
    }

    /// After a failed status read: does `brew --version` run at all? A brew
    /// that can't start (missing Ruby, broken checkout) gets the welcome
    /// screen with what it printed; one that runs keeps the normal error.
    static func probeBroken(_ client: BrewClient) async -> HomebrewState? {
        let path = client.installation.brewPath
        do {
            let r = try await client.runner.run(path, ["--version"], environment: client.environment(for: await client.detectIntelbrew()))
            guard r.exitCode != 0 else { return nil }
            let text = (r.stderrString + "\n" + r.stdoutString).trimmingCharacters(in: .whitespacesAndNewlines)
            let tail = ProxySettings.maskText(text.split(separator: "\n").suffix(8).joined(separator: "\n"))
            return .broken(path: path, detail: tail.isEmpty ? String(localized: "brew --version exited \(r.exitCode)") : tail)
        } catch {
            return .broken(path: path, detail: String(describing: error))
        }
    }

    public func dismissError() {
        error = nil
        updateFailure = nil
    }

    /// 0.8.6 (VM test L2): an error from reading status (or its brew update).
    nonisolated static func refreshFailure(_ e: StoreError) -> StoreError {
        var e = e
        e.fromRefresh = true
        return e
    }

    // MARK: Discover

    /// Discover's store for this brew, made on first use. Loading the
    /// catalog is up to the caller (`DiscoverStore.activate()`), so nothing
    /// is fetched until Discover is opened.
    @discardableResult
    public func openDiscover() -> DiscoverStore? {
        if let discover { return discover }
        guard let client = try? resolvedClient(), let detection = report?.intelbrew else { return nil }
        let d = DiscoverStore(provider: deps.makeCatalog(client, detection), ttl: deps.ttl, now: deps.now, classifier: deps.classifier)
        discover = d
        return d
    }

    /// Installs one package from Discover through the queue and the sheet.
    public func startInstall(_ entry: CatalogEntry) async {
        guard !installedIDs.contains(entry.id) else { return }
        await startSession(.install, packages: [entry.asPackage()])
    }

    /// The "Install (compiles)" confirmation's button. 0.9.4 (bug hunt R1
    /// review): while an automatic update runs it waits (the button is
    /// off); the confirmation used to close first, then startSession
    /// refused, so the user had to find the package and click again.
    public func confirmCompileInstall(_ entry: CatalogEntry) async {
        guard !newRunBlocked else { return }
        discover?.confirmInstall = nil
        await startInstall(entry)
    }

    /// Installed packages that need `p` (uninstall is blocked while any do).
    public func dependents(of p: Package) -> [Package] {
        Dependents.of(p, among: packages)
    }

    /// The context menu's Show Dependencies: keeps `p` selected (its detail
    /// stays in the pane) and lists the installed packages it needs.
    public func showDependencies(of p: Package) {
        showRelated(.dependencies(of: p.fullName), selecting: p)
    }

    /// The context menu's Show What Uses It: the installed packages that need `p`.
    public func showDependents(of p: Package) {
        showRelated(.dependents(of: p.fullName), selecting: p)
    }

    private func showRelated(_ related: RelatedSearch, selecting p: Package) {
        tab = .installed
        filter = .all
        selection = p.id
        search = related.query
    }

    /// Closes the uninstall confirmation without starting anything.
    public func dismissUninstallSheet() {
        clearLeftovers()
        uninstallCandidate = nil
        uninstallPackages = []
    }

    /// Opens the uninstall confirmation. "Also remove these" starts on,
    /// as brew's own uninstall would remove them (its autoremove).
    public func requestUninstall(_ p: Package) {
        // 0.8.5 (review): not while the progress panel holds the activity.
        guard !progressPanelHoldsActivity else { return }
        uninstallRemovesOrphans = true
        uninstallPackages = [p]
        uninstallCandidate = p
        prepareLeftovers(for: p)
    }

    /// 0.8: the dependencies nothing needs once `p` is gone (the sheet
    /// lists them, with "Also remove these"). Never the ones that were
    /// unused before: those stay for Remove Unused Dependencies.
    public func uninstallOrphans(of p: Package) -> [Package] {
        let client = try? resolvedClient()
        return dependencyGraph.orphans(afterRemoving: [p], keeping: noCleanupFormulae) { client?.intentUnknown($0) ?? false }
    }

    /// HOMEBREW_NO_CLEANUP_FORMULAE: brew's autoremove leaves these formulae
    /// and what they need, so Tankard's own list does too.
    var noCleanupFormulae: Set<String> {
        CleanupKeep.names(brewSources?.effective(CleanupKeep.key)?.value)
    }

    /// The uninstall's command as the queue runs it (HOMEBREW_NO_AUTOREMOVE=1),
    /// then, with `orphans`, one line per no-longer-needed dependency: what
    /// the sheet shows and the detail pane's Uninstall button tooltip.
    /// 0.8.4: a formula with several installed versions shows its command
    /// once per version, as it runs.
    public nonisolated static func uninstallDisplay(_ p: Package, orphans: [Package] = []) -> String {
        uninstallSteps([p] + orphans).map {
            BrewCommands.display(BrewCommands.uninstallArguments(for: $0), environment: uninstallEnvironment(.uninstall))
        }.joined(separator: "\n")
    }

    /// The confirmation's line: "Removes xz 5.8.1." or, 0.8.4, with several
    /// installed versions, "Removes all installed versions of xz (5.6.3,
    /// 5.8.1)." `dependenciesStay`: adds "Its dependencies stay installed."
    public nonisolated static func uninstallSummary(_ p: Package, dependenciesStay: Bool) -> String {
        // 0.8.5 (newbie review M4): an app says what happens to the app
        // and to its settings; casks have no dependencies to mention.
        if p.kind == .cask {
            if let c = p.confirmedFinish { return HalfRemovedText.summary(p, c) }
            let apps = (p.appPaths ?? []).map { (($0 as NSString).lastPathComponent as NSString).deletingPathExtension }
            if p.confirmedZap != nil {
                return apps.isEmpty ? String(localized: "Removes \(p.name) \(p.installedVersion), and its settings and data listed below.")
                    : String(localized: "Deletes \(ListFormatter.localizedString(byJoining: apps)) from Applications, and its settings and data listed below.")
            }
            if apps.isEmpty {
                return String(localized: "Removes \(p.name) \(p.installedVersion). Your settings and data for it usually stay on this Mac, though the app's own uninstall step can remove some.")
            }
            let list = ListFormatter.localizedString(byJoining: apps)
            return String(localized: "Deletes \(list) from Applications. Your settings and data for it usually stay on this Mac, though the app's own uninstall step can remove some.")
        }
        let versions = Set(p.installedVersions).sorted { PkgVersion(parsing: $0) < PkgVersion(parsing: $1) }
        if p.kind == .formula && versions.count > 1 {
            let list = versions.joined(separator: ", ")
            return dependenciesStay
                ? String(localized: "Removes all installed versions of \(p.name) (\(list)). Its dependencies stay installed.")
                : String(localized: "Removes all installed versions of \(p.name) (\(list)).")
        }
        return dependenciesStay
            ? String(localized: "Removes \(p.name) \(p.installedVersion). Its dependencies stay installed.")
            : String(localized: "Removes \(p.name) \(p.installedVersion).")
    }

    /// Runs `brew uninstall` for a package nothing depends on. 0.8: not
    /// for a pinned one either (brew refuses it, and still exits 0); the
    /// sheet offers Unpin and Uninstall instead. With "Also remove these"
    /// on, its no-longer-needed dependencies follow, each by name (brew's
    /// autoremove stays off, so nothing else goes), and are skipped if an
    /// earlier step fails.
    public func startUninstall(_ p: Package) async {
        guard appManagementGrantCheck == nil, !confirmingUninstall else { return }
        var p = p
        // A state other than the sheet shows goes back to the sheet.
        confirmingUninstall = true
        defer { confirmingUninstall = false }
        // Cancel closes the sheet while Tankard looks: then nothing starts.
        let inSheet = uninstallCandidate?.id == p.id
        let asShown = await halfRemovedStillAsShown(p)
        guard !inSheet || uninstallCandidate?.id == p.id else { return }
        guard asShown, halfRemoved[p.id]?.canRecover != false else { return }
        p.confirmedFinish = halfRemoved[p.id]
        // "Also remove its settings and data": the list is made again, and a
        // longer one goes back to the sheet.
        if removesLeftovers(of: p) {
            guard let confirmed = await confirmLeftovers(p) else { return }
            p.confirmedZap = confirmed
        }
        guard appManagementGrantCheck == nil else { return }
        clearLeftovers()
        uninstallCandidate = nil
        uninstallPackages = []
        guard !progressPanelHoldsActivity else { return }
        guard dependents(of: p).isEmpty, !p.pinned else { return }
        let orphans = uninstallRemovesOrphans ? uninstallOrphans(of: p) : []
        // The list is from the last refresh: right before each dependency's
        // own uninstall, what is installed is read again, and one that is
        // now on request, pinned or needed stays (the log says why).
        let ids = Set(orphans.map(\.id))
        var skipCheck: ((Package) -> CommandQueue.SkipCheck?)?
        if let check = orphanRecheck() {
            skipCheck = { pkg in
                guard ids.contains(pkg.id) else { return nil }
                let skip: CommandQueue.SkipCheck = { await check(pkg) }
                return skip
            }
        }
        uninstallRootIDs = [p.id]
        await startSession(.uninstall, packages: Self.uninstallSteps([p] + orphans), skipCheck: skipCheck)
        upgrade?.uninstallRootIDs = uninstallRootIDs
    }

    /// 0.8.4: plain `brew uninstall` removes one keg of a formula (the
    /// linked one, else the newest) and prints "… is still installed" for
    /// the rest. So a formula with several installed versions gets one step
    /// per version, chained: each keeps brew's own checks (pinned, keg
    /// lock, dependents), unlike `--force`, which skips the pin check and
    /// the keg lock (uninstall.rb). After the run the installed packages
    /// are read again (`checkUninstalled`).
    ///
    /// 0.8.5 (bug hunt L9): each step's `installedVersion` is the version it
    /// is expected to remove, so the sheet's chips read "bh-a 1.2", "bh-a
    /// 1.0", not "bh-a" twice: the one in use first (brew removes the
    /// linked keg first), then the rest, newest first (else the newest).
    public nonisolated static func uninstallSteps(_ packages: [Package]) -> [Package] {
        packages.flatMap { p -> [Package] in
            let versions = Set(p.installedVersions)
            guard p.kind == .formula, versions.count > 1 else { return [p] }
            let rest = versions.subtracting([p.installedVersion]).sorted { PkgVersion(parsing: $0) > PkgVersion(parsing: $1) }
            let order = (versions.contains(p.installedVersion) ? [p.installedVersion] : []) + rest
            return order.map { v in
                var step = p
                step.installedVersion = v
                return step
            }
        }
    }

    /// 0.8.4: after an uninstall, what of it is still installed: a fresh
    /// `brew info --json=v2 --installed`, for the packages whose every step
    /// succeeded (a failed one is still installed, and says so already).
    func checkUninstalled(_ session: UpgradeSession) {
        let ran = session.packages.filter { p in
            session.items.allSatisfy { $0.package.id != p.id || $0.state == .done }
        }
        // A failed or cancelled one too: its app may be gone from Applications.
        let looks = deps.halfRemoved != nil && session.packages.contains { $0.kind == .cask }
        guard !ran.isEmpty || looks else { return }
        guard let client = try? resolvedClient(), let detection = report?.intelbrew else {
            session.finishInstalledCheck(nil, error: "brew isn't available")
            return
        }
        session.beginInstalledCheck()
        let env = client.environment(for: detection)
        let classifier = StatusClassifier(platform: client.platform, intelbrewMode: detection.detected)
        Task {
            await noteHalfRemoved(session)
            guard !ran.isEmpty else { return session.endInstalledCheck() }
            await noteLeftoversStillThere(session)
            do {
                let live = classifier.classify(info: try await client.installedInfo(env: env))
                var left: [String: [String]] = [:]
                for p in ran {
                    if let now = live.first(where: { $0.id == p.id }) {
                        left[p.name] = now.installedVersions.isEmpty ? [now.installedVersion] : now.installedVersions
                    }
                }
                session.finishInstalledCheck(left)
            } catch {
                session.finishInstalledCheck(nil, error: String(describing: error))
            }
        }
    }

    /// 0.8.6 (VM test M1): after an upgrade run with failed steps, the
    /// installed version of each of those packages (a fresh `brew info
    /// --json=v2 --installed`), so a step brew upgraded before it failed
    /// over another package counts as upgraded. nil: the read failed.
    /// 0.8.6: with the linked keg (`linked_keg`) and keg-only.
    nonisolated func upgradedVersionsCheck(_ client: BrewClient, env: [String: String], intelbrewMode: Bool)
        -> @Sendable ([Package]) async -> [String: InstalledNow]? {
        let classifier = StatusClassifier(platform: client.platform, intelbrewMode: intelbrewMode,
                                          folderTime: client.caskFolderTime)
        return { packages in
            guard let info = try? await client.installedInfo(env: env) else { return nil }
            return Self.installedNow(info, classifier: classifier, ids: Set(packages.map(\.id)))
        }
    }

    /// 0.8.6: deletes the restore point saved before
    /// `session` only when a fresh `brew info --installed` read matches the
    /// point, whatever the run's result (a failed or stopped run that poured
    /// a dependency shows up in the read). A run that upgraded something
    /// keeps it without a read; a failed read keeps it.
    func dropRestorePointIfUnchanged(_ pointID: RestorePoint.ID, after session: UpgradeSession) {
        guard session.succeededCount == 0,
              let point = restorePoints.points.first(where: { $0.id == pointID }),
              let client = try? resolvedClient(), let detection = report?.intelbrew else { return }
        let env = client.environment(for: detection)
        let classifier = StatusClassifier(platform: client.platform, intelbrewMode: detection.detected,
                                          folderTime: client.caskFolderTime)
        Task { @MainActor [weak self] in
            guard let info = try? await client.installedInfo(env: env) else { return }
            guard RestoreDiff.between(point, classifier.classify(info: info)).isEmpty else { return }
            self?.restorePoints.delete(pointID)
        }
    }

    nonisolated static func installedNow(_ info: BrewInfoJSON, classifier: StatusClassifier, ids: Set<String>) -> [String: InstalledNow] {
        var found: [String: InstalledNow] = [:]
        for p in classifier.classify(info: info) where ids.contains(p.id) {
            if p.kind == .formula {
                let f = info.formulae.first { $0.fullName == p.fullName && $0.tap == p.tap }
                found[p.id] = InstalledNow(version: p.installedVersion, linkedVersion: f?.linkedKeg,
                                           kegOnly: f?.kegOnly ?? (p.kegOnly ?? false))
            } else {
                found[p.id] = InstalledNow(version: p.installedVersion, linkedVersion: p.installedVersion, kegOnly: false)
            }
        }
        return found
    }

    /// 0.8: reads the installed packages again (`brew info --json=v2
    /// --installed`) and re-checks one orphan against them. A failed read
    /// keeps the dependency.
    func orphanRecheck() -> (@Sendable (Package) async -> String?)? {
        guard let client = try? resolvedClient(), let detection = report?.intelbrew else { return nil }
        let env = client.environment(for: detection), kept = noCleanupFormulae
        let classifier = StatusClassifier(platform: client.platform, intelbrewMode: detection.detected,
                                          folderTime: client.caskFolderTime)
        return { orphan in
            do {
                let live = classifier.classify(info: try await client.installedInfo(env: env))
                return DependencyGraph.recheckOrphan(orphan, live: live, keeping: kept)
            } catch {
                return "Kept \(orphan.name): couldn't read what is installed now (\(error))."
            }
        }
    }

    // MARK: upgrades

    /// Queues `brew upgrade` for each package, in order, and opens the sheet.
    /// `fromActivity`: started from the activity itself (startSession).
    public func startUpgrade(_ packages: [Package]? = nil, fromActivity: Bool = false) async {
        let origin = PlanOrigin(isUpgradeAll: packages == nil, skippedWhenOpened: [], heldWhenOpened: [])
        await startUpgrade(packages, fromActivity: fromActivity, origin: origin)
    }

    /// `origin`: the plan the run came from. A plan that needed no
    /// confirmation still hands its origin on, so an App Management prompt
    /// that rebuilds the plan keeps Upgrade All's baselines.
    func startUpgrade(_ packages: [Package]?, fromActivity: Bool, origin: PlanOrigin) async {
        // 0.9.10: Upgrade All leaves connection-critical casks out while remote.
        await refreshRemotePolicy()
        let targets = packages?.filter(\.isManualUpgradeTarget)
            ?? RemoteUpgrade.filterUpgradeAll(upgradable, policy: remotePolicyNow()).kept
        await startSession(.upgrade, packages: targets, fromActivity: fromActivity, origin: origin)
    }

    /// 0.9.4 (bug hunt R5): explicit upgrade targets as the list on screen
    /// has them now, by package ID: a captured copy (an interrupted run's
    /// offer, a failed step, a menu built earlier) of a package upgraded or
    /// removed since isn't queued, and the rest carry brew's current
    /// versions. nil: everything upgradable.
    func upgradeTargets(_ packages: [Package]?) -> [Package] {
        guard let packages else { return upgradable }
        let now = Dictionary(self.packages.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var seen = Set<String>()
        return packages.compactMap { now[$0.id] }.filter { seen.insert($0.id).inserted && $0.isManualUpgradeTarget }
    }

    /// The Upgrade buttons (0.3): when any upgrade would compile, the sheet
    /// first shows the plan with the compile warnings and "Skip packages
    /// that would compile"; otherwise it starts at once, as before.
    public func requestUpgrade(_ packages: [Package]? = nil, confirmedLeftOut: Set<UpgradePlan.LeftOutKey> = []) async {
        // 0.8.5 (review): not over the progress panel's plan or result
        // (the window's buttons say why); its own Retry goes through
        // `requestUpgradeInActivity`.
        guard !progressPanelHoldsActivity else { return }
        await requestUpgradeInActivity(packages, confirmedLeftOut: confirmedLeftOut)
    }

    /// `requestUpgrade`, from the activity itself (Retry): may replace the
    /// finished run it shows.
    /// `skipCompiling`: the plan starts with "Skip packages that would
    /// compile" ticked (the Upgrades filter's button).
    /// `forceConfirmation` (0.9.10): the plan sheet always shows, whatever
    /// the password and running-app state (the deferred class B casks).
    func requestUpgradeInActivity(_ packages: [Package]? = nil, skipCompiling: Bool = false,
                                  forceConfirmation: Bool = false, confirmedLeftOut: Set<UpgradePlan.LeftOutKey> = []) async {
        // 0.9.4 (bug hunt): nor while an automatic update has the queue
        // (startSession refuses then; a plan opened now couldn't start).
        guard !newRunBlocked else { return }
        // 0.9.4 (bug hunt R4): nor from a list older than brew's last
        // change (Auto-update's upgrades or its brew update, and the read
        // after them failed): the targets and the plan would be the old
        // ones. A fresh read is asked for; the next Upgrade uses it.
        guard !statusStale else { return rereadStaleStatus() }
        // The plan lists only what this account can run.
        guard let targets = packagesAllowedOnThisAccount(upgradeTargets(packages)), !targets.isEmpty else { return }
        await refreshRemotePolicy()
        // 0.9.10: while remote, connection-critical casks are left out of
        // Upgrade All, and class B ones can't run (see RemoteUpgrade).
        var plan = makeUpgradePlan(targets, explicit: packages != nil)
        plan.skipCompiling = skipCompiling
        plan.confirmedLeftOut = confirmedLeftOut
        // 0.8.5: and when brew would close an app that is open now.
        plan.runningApps = runningCaskApps(plan.rows.map(\.package))
        noteAppsThatStayOpen(&plan)
        // 0.9.4 (QA hold, R3): the plan names the selected targets the
        // filter or the search hides (a label only: whether the plan shows
        // and what it runs are as before). Not for Upgrade All.
        if packages != nil { plan.hiddenIDs = Set(hiddenSelectedUpgradeTargets(among: targets).map(\.id)) }
        // 0.8.3: also when a cask's installer will ask for the password.
        if plan.needsConfirmation || forceConfirmation {
            upgradePlan = plan
            showUpgradeSheet = true
        } else {
            await startUpgrade(targets, fromActivity: true, origin: plan.origin)
        }
    }

    /// 0.8.5 (newbie review H2): the casks among `targets` whose app is
    /// running now, by installed path or the bundle id brew quits (the same
    /// check automatic updates' safe mode uses). None when "Don't quit
    /// running apps during upgrades" is on: brew then leaves them running.
    func runningCaskApps(_ targets: [Package]) -> [RunningCaskApp] {
        // 0.9.12: with the setting on, only input-hook casks (their step is
        // held while the app is open; the plan says so).
        // 0.9.10: a class A cask runs with --no-quit while remote: not closed.
        let policy = remotePolicyNow()
        let casks = targets.filter {
            $0.kind == .cask && RemoteUpgrade.environment(.upgrade, $0, policy: policy).isEmpty
                && (!leavesOpen($0) || Self.isInputHook($0))
        }
        guard !casks.isEmpty else { return [] }
        let running = autoUpdate.conditions.runningApps()
        guard !running.isEmpty else { return [] }
        // 0.9.4 (bug hunt R4): every open app of each cask, not only the
        // first: one acknowledged app no longer stands for the others.
        return casks.flatMap { p in
            let hook = Self.isInputHook(p)
            // Open, though only its `uninstall signal` IDs say so: the step
            // is held whatever the setting (`quitInputHookApps`).
            let found = hook ? AutoUpdateSafeMode.matchingRunningApps(p, running: running, resolved: resolvedBundleIDs(p)) : []
            if hook, let app = AutoUpdateSafeMode.matchingSignalApps(p, running: running).first(where: { !found.contains($0) }) {
                return [RunningCaskApp(packageID: p.id, name: Self.inputHookHeldName(p), identity: app.bundleID, held: true)]
            }
            // An app brew won't quit is named by `keepsRunningNote` instead.
            let closing = hook ? running : AutoUpdateSafeMode.splitByBrewQuit(p, running: running).closed
            return AutoUpdateSafeMode.runningApps(p, running: closing, resolved: hook ? resolvedBundleIDs(p) : []).map {
                RunningCaskApp(packageID: p.id, name: $0.name.hasSuffix(".app") ? String($0.name.dropLast(4)) : p.name,
                               identity: $0.identity, held: leavesOpen(p))
            }
        }
    }

    /// 0.9.16: casks whose app stays open because "Don't quit running apps"
    /// is on, or because the cask doesn't tell brew to quit it. Class A while remote is named by `classARestartNote` instead
    /// (that upgrade already passes `--no-quit`). Input-hook casks and
    /// Tankard itself are named by their own notes.
    func keepsRunningCaskApps(_ targets: [Package]) -> [RunningCaskApp] {
        let policy = remotePolicyNow()
        let casks = targets.filter { p in
            p.kind == .cask && !Self.isInputHook(p) && !SelfInstall.isTankardCask(p)
                && RemoteUpgrade.environment(.upgrade, p, policy: policy).isEmpty
        }
        return openCaskApps(casks, held: true, onlyWhatBrewLeaves: true)
    }

    /// 0.9.16: class A casks in a remote plan whose app is open now. The
    /// upgrade does not quit them, so the old process may still be running
    /// when brew exits.
    func classARunningNames(_ safe: [Package]) -> [String] {
        openCaskApps(safe, held: false).map(\.name)
    }

    func noteAppsThatStayOpen(_ plan: inout UpgradePlan) {
        plan.keepsRunningApps = keepsRunningCaskApps(plan.rows.map(\.package))
        plan.classARunningNames = classARunningNames(plan.remoteSafe)
    }

    private func openCaskApps(_ casks: [Package], held: Bool, onlyWhatBrewLeaves: Bool = false) -> [RunningCaskApp] {
        guard !casks.isEmpty else { return [] }
        let running = autoUpdate.conditions.runningApps()
        guard !running.isEmpty else { return [] }
        return casks.flatMap { p in
            AutoUpdateSafeMode.runningApps(p, running: onlyWhatBrewLeaves && !leavesOpen(p) ? AutoUpdateSafeMode.splitByBrewQuit(p, running: running).left : running).map {
                RunningCaskApp(packageID: p.id, name: $0.name.hasSuffix(".app") ? String($0.name.dropLast(4)) : p.name,
                               identity: $0.identity, held: held)
            }
        }
    }

    public func setPlanSkipCompiling(_ skip: Bool) {
        upgradePlan?.skipCompiling = skip
    }

    /// 0.9.4 (bug hunt R1 review): the open plan against the packages on
    /// screen now: what was upgraded (by an automatic update) or
    /// uninstalled meanwhile leaves it, and the rest carry brew's current
    /// versions and bottles. Returns whether what it runs changed (the plan
    /// then says so, and Upgrade shows it before running).
    /// An Upgrade All plan also drops a package that became
    /// skipped, or was left to its own updater, since the plan opened.
    /// The baseline is `skippedWhenOpened` and `heldWhenOpened`, not the
    /// copy in the row: revalidation replaces that copy. A hand-picked plan
    /// (`isUpgradeAll` false) keeps a package that gains either flag.
    @discardableResult
    func revalidateUpgradePlan() -> Bool {
        guard let plan = upgradePlan else { return false }
        let now = Dictionary(packages.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        // A skip or hold gained since open, as opposed to a package upgraded
        // or removed meanwhile. The note below says which.
        var droppedForNewFlag = false, droppedForWait = false
        func stillPlanned(_ captured: Package) -> Package? {
            guard let current = now[captured.id], current.isManualUpgradeTarget else { return nil }
            guard plan.isUpgradeAll else { return current }
            if current.versionSkipped == true, !plan.skippedWhenOpened.contains(captured.id) {
                droppedForNewFlag = true
                return nil
            }
            if current.selfUpdateHeld == true, !plan.heldWhenOpened.contains(captured.id) {
                droppedForNewFlag = true
                return nil
            }
            if current.waitingUntil != nil, !plan.waitingWhenOpened.contains(captured.id) {
                droppedForWait = true
                return nil
            }
            return current
        }
        // An app set to Skip that was opened since leaves Upgrade All too.
        let planned = plan.rows.compactMap { stillPlanned($0.package) }
        let opened = plan.isUpgradeAll ? planned.filter(skippedWhileOpen) : []
        let openedIDs = Set(opened.map(\.id))
        let kept = planned.filter { !openedIDs.contains($0.id) }
        var fresh = UpgradePlan(packages: kept, classifier: deps.classifier, among: packages)
        fresh.id = plan.id
        // 0.9.10: the remote lists follow the same read. remoteSafe and
        // remoteLeftOutRunnable are taken from what the rows and the
        // left-out list kept, so a dropped package does not linger there.
        let keptIDs = Set(kept.map(\.id))
        fresh.remoteSafe = plan.remoteSafe.filter { keptIDs.contains($0.id) }
        fresh.remoteDeferred = plan.remoteDeferred.compactMap(stillPlanned)
        fresh.remoteLeftOut = plan.remoteLeftOut.compactMap(stillPlanned)
        fresh.openSkipped = plan.openSkipped.compactMap(stillPlanned) + opened
        let leftIDs = Set(fresh.remoteLeftOut.map(\.id))
        fresh.remoteLeftOutRunnable = plan.remoteLeftOutRunnable.filter { leftIDs.contains($0.id) }
        fresh.remoteExplicit = plan.remoteExplicit
        fresh.confirmedLeftOut = plan.confirmedLeftOut
        fresh.isUpgradeAll = plan.isUpgradeAll
        fresh.skippedWhenOpened = plan.skippedWhenOpened
        fresh.heldWhenOpened = plan.heldWhenOpened
        fresh.waitingWhenOpened = plan.waitingWhenOpened
        fresh.skipCompiling = plan.skipCompiling
        fresh.hiddenIDs = plan.hiddenIDs
        fresh.runningApps = plan.runningApps.filter { a in kept.contains { $0.id == a.packageID } }
        // 0.9.4 (bug hunt): and the apps open now. "Don't quit running apps
        // during upgrades" turned off (or an app opened) while the plan was
        // up: brew quit the app the plan never named.
        // 0.9.4 (bug hunt R4): by app, not by cask: a second app of a cask
        // the plan names, opened since, is named too.
        let known = Set(fresh.runningApps)
        fresh.runningApps += runningCaskApps(kept).filter { !known.contains($0) }
        noteAppsThatStayOpen(&fresh)
        fresh.changedNote = plan.changedNote
        let targetsChanged = !fresh.sameTargets(as: plan)
        let newlyOpen = !Set(fresh.runningCaskAppsToRun + fresh.inputHookCaskAppsToRun)
            .isSubset(of: Set(plan.runningCaskAppsToRun + plan.inputHookCaskAppsToRun))
        let changed = targetsChanged || newlyOpen
        // A skip or hold on an app the plan leaves out changes what it
        // lists, not what it runs: the note, without asking again.
        if targetsChanged || droppedForNewFlag || droppedForWait {
            // A skip or hold (including mixed with an upgrade meanwhile)
            // is not "Homebrew's list changed" or "upgraded or removed".
            if droppedForWait {
                fresh.changedNote = UpgradePlan.waitStartedNote
            } else if !opened.isEmpty {
                fresh.changedNote = UpgradePlan.openedMeanwhileNote
            } else if droppedForNewFlag {
                fresh.changedNote = String(localized: "Some packages were skipped or left to their own updater while this was open. The plan now shows what is still outdated.")
            } else {
                fresh.changedNote = kept.isEmpty
                    ? String(localized: "Everything in this plan was upgraded or removed meanwhile. Nothing is left to upgrade.")
                    : String(localized: "Homebrew's list changed while this was open. The plan now shows what is still outdated.")
            }
        }
        if fresh != plan { upgradePlan = fresh }
        return changed
    }

    /// Start on the plan page.
    public func confirmUpgradePlan() async {
        guard upgradePlan != nil else { return }
        // 0.9.4 (bug hunt): an automatic update started while the plan
        // was open. startSession would refuse, leaving an empty sheet with
        // no buttons; the plan stays (its Upgrade button waits) instead.
        guard !newRunBlocked else { return }
        // 0.9.4 (bug hunt R3): Auto-update changed packages and no read
        // begun since has succeeded (its own re-read joined an older one or
        // failed): the plan would be checked against the old list. It waits
        // for a fresh read (the button is off meanwhile).
        guard !statusStale else { return rereadStaleStatus() }
        // 0.9.4 (bug hunt R1 review): a plan gone stale since the last
        // read shows its new targets first; the next Upgrade runs them.
        // tank-g44-3: revalidate only filters the remote split from when
        // the sheet opened. A session that started or ended meanwhile
        // would stay stale if Confirm returned on a list change first.
        // Re-split the revalidated plan on a fresh reading before that
        // return, so dropped targets stay dropped and the note stays.
        let listChanged = revalidateUpgradePlan()
        guard let plan = upgradePlan else { return }
        // 0.9.11: the session may have changed since the sheet opened (SSH or
        // Screen Sharing started, or ended). A fresh reading splits the plan
        // again; if that differs, the page shows the new split and nothing
        // runs until the next Confirm.
        remoteReading = nil
        await refreshRemotePolicy()
        let resplit = await resplitPlanForRemote(plan)
        // Cancelled, or another plan opened, while Tankard looked.
        guard upgradePlan?.id == plan.id else { return }
        if let resplit {
            upgradePlan = resplit
            return
        }
        guard !listChanged else { return }
        upgradePlan = nil
        let run = plan.toRun
        if run.isEmpty {
            showUpgradeSheet = false
            Task { await settlePinnedUpgradeIfIdle() }
            return
        }
        let ids = Set(run.map(\.id))
        let acknowledged = Set(plan.runningApps.filter { ids.contains($0.packageID) })
        // 0.9.7 (option A): the plan page named the password group; Start is
        // the consent to run it as one.
        await startSession(.upgrade, packages: run, fromActivity: true, acknowledgedApps: acknowledged,
                     passwordGroup: insights.settings.askPasswordOnce, origin: plan.origin)
        Task { await settlePinnedUpgradeIfIdle() }
    }

    /// 0.9.4 (bug hunt R3): the App Management prompt's run-now buttons
    /// (Continue without relaunching, Continue Without It, Skip Apps) on
    /// an upgrade check what they run against the status now: Auto-update
    /// may have upgraded some of it while the prompt was up, and an app may
    /// have opened that brew would quit. Anything new shows as the plan
    /// first (its Upgrade runs it); a stale status waits for a fresh read.
    /// Returns false when the caller must not start `run` now.
    func appManagementUpgradeStillHolds(_ p: AppManagementPrompt, run: [Package]) -> Bool {
        guard p.action == .upgrade else { return true }
        return appManagementUpgradeStillHolds(run: run, acknowledgedApps: p.acknowledgedApps, origin: p.origin)
    }

    private func appManagementUpgradeStillHolds(run: [Package], acknowledgedApps: Set<RunningCaskApp>,
                                                origin: PlanOrigin = .handPicked) -> Bool {
        guard !statusStale else {
            rereadStaleStatus()
            return false
        }
        // What it asked to upgrade, against the same packages now (one
        // that wasn't outdated then and isn't now changes nothing).
        let asked = UpgradePlan(packages: run.filter(\.isManualUpgradeTarget), classifier: deps.classifier, among: packages)
        let now = Dictionary(packages.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        // The user's latest intent wins. Upgrade All lets a
        // skipped version in (select-all) and the prompt copy was taken at
        // Confirm, so a skip or hold gained while the prompt (or the grant
        // check) was up is checked here, as revalidateUpgradePlan does.
        // The baselines say what was already skipped or held when it opened.
        var droppedForNewFlag = false, droppedForWait = false
        let planned = run.compactMap { now[$0.id] }.filter(\.isManualUpgradeTarget).filter { p in
            guard origin.isUpgradeAll else { return true }
            if p.versionSkipped == true, !origin.skippedWhenOpened.contains(p.id) { droppedForNewFlag = true; return false }
            if p.selfUpdateHeld == true, !origin.heldWhenOpened.contains(p.id) { droppedForNewFlag = true; return false }
            if p.waitingUntil != nil, !origin.waitingWhenOpened.contains(p.id) { droppedForWait = true; return false }
            return true
        }
        let opened = origin.isUpgradeAll ? planned.filter(skippedWhileOpen) : []
        let openedIDs = Set(opened.map(\.id))
        let kept = planned.filter { !openedIDs.contains($0.id) }
        // The origin is the plan Confirm started. Upgrade All keeps its
        // baselines, so a later skip still leaves. A hand-picked request
        // passes the default, so isUpgradeAll stays false. remoteExplicit
        // stays false here too.
        var fresh = UpgradePlan(packages: kept, classifier: deps.classifier, among: packages)
        fresh.openSkipped = opened
        fresh.isUpgradeAll = origin.isUpgradeAll
        fresh.skippedWhenOpened = origin.skippedWhenOpened
        fresh.heldWhenOpened = origin.heldWhenOpened
        fresh.waitingWhenOpened = origin.waitingWhenOpened
        fresh.runningApps = runningCaskApps(kept)
        noteAppsThatStayOpen(&fresh)
        let targetsChanged = !fresh.sameTargets(as: asked)
        // 0.9.4 (bug hunt R4): each open app by identity: a second app of
        // a cask whose first app was acknowledged isn't covered by it.
        let newlyOpen = !Set(fresh.runningApps).isSubset(of: acknowledgedApps)
        guard targetsChanged || newlyOpen else { return true }
        if targetsChanged {
            fresh.changedNote = droppedForWait ? UpgradePlan.waitStartedNote
                : !opened.isEmpty ? UpgradePlan.openedMeanwhileNote : droppedForNewFlag
                ? String(localized: "Some packages were skipped or left to their own updater while this was open. The plan now shows what is still outdated.")
                : kept.isEmpty
                ? String(localized: "Everything in this plan was upgraded or removed meanwhile. Nothing is left to upgrade.")
                : String(localized: "Homebrew's list changed while this was open. The plan now shows what is still outdated.")
        }
        appManagementPrompt = nil
        upgradePlan = fresh
        showUpgradeSheet = true
        return false
    }

    public func cancelUpgradePlan() {
        upgradePlan = nil
        showUpgradeSheet = false
        Task { await settlePinnedUpgradeIfIdle() }
    }

    /// The Upgrades filter's "Upgrade N without building from source":
    /// every upgrade except what would compile. 0.8.5 (final pass F1): it
    /// opens the plan like the other Upgrade buttons, with the compiling
    /// ones already skipped, so the open-apps note and the password lock
    /// and order show first; it no longer starts at once.
    public func startUpgradeSkippingCompiles() async {
        guard !progressPanelBlocksNewRun() else { return }
        await requestUpgradeInActivity(nil, skipCompiling: true)
    }

    /// The Upgrades filter's button: shown when some upgrades would
    /// compile and some wouldn't. `count` includes casks (they never
    /// compile), so the title doesn't say "bottles".
    public struct SkipCompilesButton: Equatable, Sendable {
        public var count: Int
        public var title: String
        public var help: String
    }

    public var skipCompilesButton: SkipCompilesButton? {
        let (rest, compiling) = deps.classifier.partitionUpgrades(upgradable, among: packages)
        guard !rest.isEmpty, !compiling.isEmpty else { return nil }
        let names = ListFormatter.localizedString(byJoining: compiling.map(\.name))
        return SkipCompilesButton(
            count: rest.count,
            title: String(localized: "Upgrade \(rest.count) without building from source"),
            help: String(localized: "Upgrade everything except what would build from source: \(names). Shows the plan first."))
    }

    // MARK: replace with bottle (0.3)

    /// Source builds whose installed version has a bottle here.
    public var bottleReplaceable: [Package] { packages.filter(BottleReplacement.isEligible) }

    /// `brew reinstall --force-bottle --formula <qualified>` for each
    /// eligible package, through the queue and the sheet.
    public func startReplaceWithBottle(_ targets: [Package]? = nil, fromActivity: Bool = false) async {
        let chosen = (targets ?? bottleReplaceable).filter(BottleReplacement.isEligible)
        let prior = upgrade
        await startSession(.replaceBottle, packages: chosen, fromActivity: fromActivity)
        // Being replaced: the new-bottle banner stops naming them.
        if let started = upgrade, started !== prior, var notice = bottleNotice {
            notice.keys.subtract(chosen.map(BottleAvailableNotificationDiff.key))
            bottleNotice = notice.keys.isEmpty ? nil : notice
        }
    }

    // MARK: cleanup (0.3)

    /// Opens the Cleanup sheet and runs the dry run.
    public func openCleanup() {
        guard makeCleanupPreview() else { return }
        showCleanupSheet = true
    }

    /// 0.9.4 (bug hunt R3): what the open Clean Up preview was worked out
    /// from: each package's installed versions. R4: and the retention
    /// settings that decide its keep list.
    struct CleanupInputs: Equatable {
        var inventory: [String: [String]]
        /// "Keep the previous version after upgrades".
        var keepPrevious: Bool
        /// HOMEBREW_NO_CLEANUP_FORMULAE as a brew.env file sets it (its
        /// list wins over Tankard's); nil when none does.
        var brewEnvKeep: String?
        var brewEnvSetsKeep: Bool { brewEnvKeep != nil }
        /// 0.9.4 (bug hunt R5): HOMEBREW_NO_CLEANUP_FORMULAE in the
        /// environment Tankard gives brew (the app's or a shell profile's,
        /// which a Refresh reads again): Tankard's list is added to it, so
        /// the command carries it. nil when unset.
        var inheritedKeep: String?
        /// 0.9.4 (R6): the config home brew gets (its brew.env is the one
        /// the dry run and the command read).
        var configHome: [String: String]
        /// What decides the cache Clean Up cleans and which
        /// downloads in it are old enough to go: HOMEBREW_CACHE and
        /// HOMEBREW_CLEANUP_MAX_AGE_DAYS, as a brew.env file sets them (its
        /// line wins) and as the environment Tankard gives brew has them.
        /// The preview resolved them once; an edit with the sheet open
        /// makes a new preview, so Clean Up never cleans a cache, or ages,
        /// the sheet did not show. Only the keys that are set are present.
        var brewEnvCleanup: [String: String]
        var inheritedCleanup: [String: String]
        /// The folder that cache path leads to, with links followed: a link
        /// can point somewhere else while the path stays the same. nil: no
        /// such folder.
        var cacheFolder: String?
        /// 0.9.4 (QA hold A1): why Clean Up cannot run (a brew.env may turn
        /// brew's autoremove back on); nil when it can. Read from the disk
        /// each time, so an edit while the sheet is open makes a new preview.
        var autoremoveRefusal: String?
    }

    @ObservationIgnored var cleanupInputs: CleanupInputs?

    /// The variables that decide which cache `brew cleanup`
    /// cleans and how old a download must be (CleanupInputs).
    nonisolated static let cleanupCacheKeys = ["HOMEBREW_CACHE", "HOMEBREW_CLEANUP_MAX_AGE_DAYS"]

    /// The brew.env lines that decide what a started Clean Up removes: the
    /// cache keys and the keep list. bin/brew reads the files itself, over
    /// anything Tankard passes.
    nonisolated static func cleanupBrewEnv(_ files: [(String, [String: String])]) -> [String: String] {
        (cleanupCacheKeys + [CleanupKeep.key]).reduce(into: [:]) { out, key in
            out[key] = EnvironmentSources.brewEnvSetting(key, files: files)?.value
        }
    }

    /// The folder brew's download cache is in, with links followed: the
    /// brew.env line, else the environment's, else brew's default (brew.sh).
    nonisolated static func cleanupCacheFolder(_ files: [(String, [String: String])], environment: [String: String],
                                               resolve: (String) -> String?) -> String? {
        let set = EnvironmentSources.brewEnvSetting("HOMEBREW_CACHE", files: files)?.value ?? environment["HOMEBREW_CACHE"]
        let path = set.flatMap { $0.isEmpty ? nil : $0 }
            ?? (environment["HOME"] ?? NSHomeDirectory()) + "/Library/Caches/Homebrew"
        return resolve(path)
    }

    /// Clean Up's look at that folder before each start of brew. No folder
    /// at the click (nil): brew makes it on its first run, no change.
    nonisolated static func cleanupCacheFolderChange(from confirmed: String?, now: String?) -> String? {
        guard let confirmed, now != confirmed else { return nil }
        return String(localized: "Clean Up stopped: Homebrew's download cache moved to another folder after you clicked, so it could remove other files than the preview showed. Open Clean Up again to see what it would remove now.")
    }

    /// Clean Up's look at those lines before each start of brew: the step can
    /// wait behind another command or for brew's lock, and the click's check
    /// against the preview is over by then. nil when they are as they were.
    nonisolated static func cleanupBrewEnvChange(from confirmed: [String: String],
                                                 now: [(String, [String: String])]) -> String? {
        guard cleanupBrewEnv(now) != confirmed else { return nil }
        return String(localized: "Clean Up stopped: brew.env changed after you clicked, so it could remove other files than the preview showed. Open Clean Up again to see what it would remove now.")
    }

    static func cleanupInventory(_ packages: [Package]) -> [String: [String]] {
        Dictionary(packages.map { ($0.id, Set($0.installedVersions + [$0.installedVersion]).sorted()) },
                   uniquingKeysWith: { a, _ in a })
    }

    /// The inputs a Clean Up preview made now would use (nil: no client).
    func currentCleanupInputs() -> CleanupInputs? {
        guard let client = try? resolvedClient(), let detection = report?.intelbrew else { return nil }
        return CleanupInputs(
            inventory: Self.cleanupInventory(packages),
            keepPrevious: restorePoints.settings.keepPreviousVersion,
            brewEnvKeep: EnvironmentSources.brewEnvSetting(CleanupKeep.key, files: deps.brewEnvFiles(client))?.value,
            inheritedKeep: client.environment(for: detection)[CleanupKeep.key],
            configHome: client.sources.configHomeEnvironment(),
            brewEnvCleanup: Self.cleanupCacheKeys.reduce(into: [:]) { out, key in
                out[key] = EnvironmentSources.brewEnvSetting(key, files: deps.brewEnvFiles(client))?.value
            },
            inheritedCleanup: Self.cleanupCacheKeys.reduce(into: [:]) { out, key in
                out[key] = client.environment(for: detection)[key]
            },
            cacheFolder: Self.cleanupCacheFolder(deps.brewEnvFiles(client), environment: client.environment(for: detection),
                                                 resolve: deps.resolveBrewDirectory),
            autoremoveRefusal: cleanupAutoremoveRefusal(client, detection))
    }

    /// 0.9.4 (QA hold A1): why a Clean Up started now is refused, as the
    /// sheet says it; nil when Tankard can prove brew's autoremove stays off
    /// (CleanupAutoremoveProof), with the brew.env files read now.
    func cleanupAutoremoveRefusal(_ client: BrewClient, _ detection: IntelbrewDetection) -> String? {
        let env = client.environment(for: detection, readOnly: false).merging(Self.cleanupEnvironment(.cleanup)) { $1 }
        return Self.cleanupAutoremoveRefusal(environment: env, installation: client.installation,
                                             resolve: deps.resolveBrewDirectory, read: deps.readBrewEnvFile)
    }

    nonisolated static func cleanupAutoremoveRefusal(environment: [String: String], installation: BrewInstallation,
                                                     resolve: (String) -> String?,
                                                     read: (String) -> BrewEnvFileRead) -> String? {
        guard let doubt = CleanupAutoremoveProof.doubt(environment: environment, brewPath: installation.brewPath,
                                                       nominalPrefix: installation.prefix,
                                                       resolveDirectory: resolve, read: read) else { return nil }
        let subject = doubt.subject
        return String(localized: "Clean Up is off. Tankard can't confirm that Homebrew's autoremove stays off, so Clean Up could also uninstall formulae this preview doesn't list. Check \(subject): it must be readable, with HOMEBREW_NO_AUTOREMOVE=1 or no such line, and any HOMEBREW_XDG_CONFIG_HOME line must be a full path.")
    }

    /// The same check right before the queued step starts (the queue's
    /// precondition), on the environment the step carries: brew.env edited
    /// after Clean Up was clicked, while something ran ahead of it, still
    /// stops it. nil for every other action.
    ///
    /// 0.9.4 (round 2): the queue also runs it as the step's launch check,
    /// right before it starts brew, each time (a lock retry starts brew
    /// again after a wait). That narrows the gap and does not close it: a
    /// brew.env replaced after the last read and before bin/brew's own
    /// read (process start and bash's first 150 lines of bin/brew) still
    /// counts. Nothing Tankard can pass makes bin/brew skip the files or
    /// keep its own value over theirs (bin/brew:128-181).
    nonisolated static func cleanupAutoremovePrecondition(_ action: SessionAction, environment: [String: String],
                                                          installation: BrewInstallation,
                                                          resolve: @escaping @Sendable (String) -> String?,
                                                          read: @escaping @Sendable (String) -> BrewEnvFileRead)
        -> ((Package) -> (@Sendable () -> String?)?)? {
        // 0.9.15: Uninstall passes the same HOMEBREW_NO_AUTOREMOVE=1
        // and brew.env beats it the same way, so it gets the same last look.
        if action == .uninstall {
            let checked = environment.merging(uninstallEnvironment(action)) { $1 }
            return { p in
                let name = p.name
                return {
                    uninstallAutoremoveDoubt(environment: checked, installation: installation, resolve: resolve, read: read)
                        .map { uninstallDoubtRefusalText(subject: $0.subject, name: name) }
                }
            }
        }
        guard action == .cleanup else { return nil }
        let checked = environment.merging(cleanupEnvironment(action)) { $1 }
        return { _ in { cleanupAutoremoveRefusal(environment: checked, installation: installation, resolve: resolve, read: read) } }
    }

    /// 0.9.15: the Clean Up proof for a
    /// `brew uninstall` Tankard starts with HOMEBREW_NO_AUTOREMOVE=1 (an
    /// Uninstall, a rollback's uninstall). brew's uninstall runs
    /// Cleanup.autoremove unless that variable is on (cmd/uninstall.rb), and
    /// bin/brew exports the brew.env lines over Tankard's value (bin/brew
    /// export_homebrew_env_file), with no command-line flag to undo it.
    /// `environment` is what the process gets (the variable is added here);
    /// nil: proven.
    nonisolated static func uninstallAutoremoveDoubt(environment: [String: String], installation: BrewInstallation,
                                                     resolve: (String) -> String?, lastLineWins: Bool = false,
                                                     read: (String) -> BrewEnvFileRead) -> CleanupAutoremoveProof.Doubt? {
        let env = environment.merging([RestorePlan.noAutoremoveKey: "1"]) { $1 }
        return CleanupAutoremoveProof.doubt(environment: env, brewPath: installation.brewPath,
                                            nominalPrefix: installation.prefix, resolveDirectory: resolve,
                                            lastLineWins: lastLineWins, read: read)
    }

    /// A rollback's uninstall never runs on a doubt: a rollback must not
    /// remove anything the restore sheet did not list. An off line that a
    /// later brew.env line turns on again is no doubt.
    nonisolated static func rollbackAutoremoveRefusal(environment: [String: String], installation: BrewInstallation,
                                                      resolve: (String) -> String?,
                                                      read: (String) -> BrewEnvFileRead) -> String? {
        guard let doubt = uninstallAutoremoveDoubt(environment: environment, installation: installation,
                                                   resolve: resolve, lastLineWins: true, read: read) else { return nil }
        let subject = doubt.subject
        return String(localized: "The rollback's uninstall did not start. Tankard can't confirm that Homebrew's autoremove stays off, so brew could also uninstall formulae the restore doesn't list. Check \(subject): it must be readable, with HOMEBREW_NO_AUTOREMOVE=1 or no such line, and any HOMEBREW_XDG_CONFIG_HOME line must be a full path.")
    }

    /// 0.9.4 (bug hunt R3): the open Clean Up preview was worked out from
    /// another inventory (Auto-update upgraded a formula, which left a
    /// second version on disk): its keep list and dry run are made again.
    /// Clean Up used to run with the old list and remove the version
    /// "Keep the previous version" keeps, which the preview never showed.
    /// Returns whether it did.
    @discardableResult
    func rebuildCleanupIfInventoryChanged() -> Bool {
        guard cleanup != nil, cleanupInputs != currentCleanupInputs() else { return false }
        return makeCleanupPreview()
    }

    /// The Cleanup store (keep list, brew.env) for the packages now, and its dry run.
    @discardableResult
    private func makeCleanupPreview() -> Bool {
        guard let (c, inputs) = cleanupStoreNow() else { return false }
        cleanup = c
        cleanupInputs = inputs
        Task { await c.load() }
        return true
    }

    /// A Cleanup store (not loaded) for the packages, settings and
    /// environment now, and the inputs it was made from.
    func cleanupStoreNow() -> (CleanupStore, CleanupInputs)? {
        guard let client = try? resolvedClient(), let detection = report?.intelbrew,
              let inputs = currentCleanupInputs() else { return nil }
        // 0.8.5 (M1): the old versions kept for Restore Points stay.
        let keep = inputs.keepPrevious
        // 0.8.5: brew.env's own list wins over Tankard's.
        let c = CleanupStore(client: client, env: client.environment(for: detection),
                             kept: CleanupKeep.keptFormulae(packages, keepPrevious: keep), keepPrevious: keep,
                             brewEnvSetsKeep: inputs.brewEnvSetsKeep, autoremoveRefusal: inputs.autoremoveRefusal)
        return (c, inputs)
    }

    /// 0.9.4 (bug hunt R5): the keep list a Clean Up run gives brew: the
    /// preview's (startCleanup has checked it matches the inputs now), else
    /// one worked out now exactly as a preview would. A start with no
    /// preview used to pass none, and removed the versions "Keep the
    /// previous version" keeps.
    /// Fix R1 (hardening): nil when no keep list can be worked out, never
    /// an empty one in its place (an empty list that was worked out, with
    /// nothing to keep, is still a list). Clean Up then starts nothing.
    func cleanupKeepForRun() -> [String: String]? {
        if let c = cleanup { return c.extraEnvironment }
        return cleanupStoreNow()?.0.extraEnvironment
    }

    /// The real `brew cleanup`, through the queue and the live log.
    public func startCleanup() async {
        // 0.9.4 (bug hunt R1 review): the sheet (and its dry run) stays
        // while an automatic update runs; startSession would refuse.
        guard !newRunBlocked else { return }
        // 0.9.4 (bug hunt R3): not against a list older than Auto-update's
        // upgrades, nor with a preview of another inventory: it shows
        // again, worked out afresh, and the next Clean Up runs that.
        // R6: nor while a run's follow-up read is still out (the list on
        // screen is the one before it; a stale mark after the read fails
        // comes too late for a command already queued). The progress
        // panel's unread run says why first, as startSession would.
        guard !progressPanelBlocksNewRun() else { return }
        guard !cleanupWaitsForRead else { return rereadStaleStatus() }
        // 0.9.4 (QA hold R6): nor when brew's folders changed after the
        // list on screen was read (an upgrade in Terminal that left a
        // previous version the list, and so the keep list, doesn't have):
        // the list is stale until a read begun now succeeds, and the
        // preview is made again from it.
        if homebrewChangedSinceRead {
            markStatusStale()
            return rereadStaleStatus()
        }
        // 0.9.4 (bug hunt R4): only a finished preview's Clean Up runs (a
        // replacement dry run still pending has shown nothing yet), and
        // only one worked out from the inventory and retention settings
        // now ("Keep the previous version" turned on with the sheet open
        // left a preview that removed what the setting now keeps).
        // R5: no preview at all (a direct start) still keeps what a preview
        // would: its keep list is worked out now (cleanupKeepForRun).
        if let c = cleanup, c.phase != .ready { return }
        guard !rebuildCleanupIfInventoryChanged() else { return }
        // 0.9.4 (QA hold A1): nor unless brew's autoremove is sure to stay
        // off (brew.env read again now; an edit since the preview has just
        // made a new one above). The sheet stays and says why.
        guard currentCleanupInputs()?.autoremoveRefusal == nil else { return }
        showCleanupSheet = false
        await startSession(.cleanup, packages: [Package.command("brew cleanup")])
    }

    // MARK: build times (0.3)

    /// A compile warning is on screen. In Intelbrew mode only, this is when
    /// Intelbrew's build-time JSON is fetched (once per 24 h; errors keep
    /// the cached copy). Normal mode never fetches it.
    public func compileWarningShown() {
        guard intelbrewMode, let times = deps.buildTimes else { return }
        Task {
            await times.refreshIfNeeded()
            buildTimesRevision += 1
        }
    }

    // MARK: App Management (0.3)

    /// "I've done this": remember the explainer was seen. 0.8.1: when
    /// Tankard can relaunch itself, the sheet turns to the relaunch offer
    /// (macOS applies the grant to a process started after it); otherwise
    /// run the pending operation (first use) or retry the blocked one once.
    public func appManagementDone() async {
        guard var p = appManagementPrompt else { return }
        if deps.relaunch != nil, p.stage == .explain {
            settings.appManagementExplained = true
            p.stage = .relaunch
            appManagementPrompt = p
            return
        }
        // 0.9.4 (bug hunt R1 review): it would run now; it waits instead.
        guard !appManagementRunBlocked(p) else { return }
        settings.appManagementExplained = true
        await appManagementContinue()
    }

    /// 0.9.4 (bug hunt R1 review): the prompt's buttons that start brew
    /// wait while brew runs (an automatic update started after the prompt
    /// opened): startSession refuses then, and the prompt, already
    /// cleared, left a blank sheet (first use, no run before it).
    public var appManagementRunsBlocked: Bool { newRunBlocked }

    /// Whether `p`'s run-now buttons would start brew and can't now.
    func appManagementRunBlocked(_ p: AppManagementPrompt) -> Bool {
        p.canRetry && appManagementRunsBlocked
    }

    /// 0.8.1: carry on in this process ("Continue without relaunching"):
    /// first use runs what was asked for; a block is retried once.
    public func appManagementContinue() async {
        guard let p = appManagementPrompt, !appManagementRunBlocked(p) else { return }
        settings.appManagementExplained = true
        guard !p.canRetry || appManagementUpgradeStillHolds(p, run: p.packages) else { return }
        appManagementPrompt = nil
        guard p.canRetry else {
            if upgrade == nil || upgrade?.isFinished == true { showUpgradeSheet = false }
            return
        }
        await startSession(p.action, packages: p.packages, isRetry: p.reason == .blocked, skipGate: true,
                     skipCheck: promptedRun(p)?.skipCheck, fromActivity: true,
                     passwordGroup: p.reason == .firstUse && p.passwordGroup, origin: p.origin,
                     autoremoveVetted: promptedRun(p)?.autoremoveVetted)
    }

    /// 0.8.1: "Relaunch Tankard": keep the operation for the next launch
    /// (offered again then, `resumeAppManagementRetry`), then quit and start
    /// again. Not while brew is running. Only the cask targets that change
    /// apps are kept; for an uninstall only the package the user chose.
    public func appManagementRelaunch() {
        guard let p = appManagementPrompt, let relaunch = deps.relaunch, !isUpgrading, !autoUpdate.isRunning else { return }
        settings.appManagementExplained = true
        // 0.9.11 (hardening): nothing is kept for a relaunch that won't happen.
        if relaunchRefused() {
            appManagementPrompt = nil
            if upgrade == nil || upgrade?.isFinished == true { showUpgradeSheet = false }
            return
        }
        let classifier = deps.classifier
        var pending = p.canRetry
            ? AppManagementPendingRetry.make(action: p.action, targets: p.packages, root: p.packages.first, savedAt: deps.now(),
                                             compiles: { classifier.upgradeMethod($0).compiles })
            : nil
        // An adopt's per-app self-update choices go with it.
        if p.action == .adopt, !adopt.policiesToSave.isEmpty {
            pending?.policies = adopt.policiesToSave.mapValues(\.rawValue)
        }
        appManagementPrompt = nil
        // Saved only once the helper has started; a failed start leaves
        // nothing behind to offer at the next launch.
        settings.appManagementPendingRetry = nil
        if relaunch() {
            relaunching = true
            settings.appManagementPendingRetry = pending?.encoded()
            // 0.8.8 (gauntlet, the relaunch wedge): the prompt is gone but
            // the activity sheet's own flag was still set, so SwiftUI put
            // the (now empty, zero-size) sheet back each time AppKit ended
            // it for the quit, and termination was refused under it.
            prepareForTermination()
        } else {
            error = StoreError(title: String(localized: "Couldn't relaunch Tankard"),
                               detail: String(localized: "Quit Tankard and open it again, then run it again."))
            if upgrade == nil || upgrade?.isFinished == true { showUpgradeSheet = false }
        }
    }

    /// 0.8.1: Esc on the relaunch page: close, run nothing. 0.8.6 (M2):
    /// also Cancel on the explainer, which then shows again next time.
    public func appManagementCancel() {
        guard let p = appManagementPrompt else { return }
        if p.stage == .relaunch || p.reason == .blocked { settings.appManagementExplained = true }
        appManagementPrompt = nil
        if upgrade == nil || upgrade?.isFinished == true { showUpgradeSheet = false }
        Task { await settlePinnedUpgradeIfIdle() }
    }

    /// 0.8.6 (M2): "Skip Apps": run only the targets that don't change
    /// apps (formulae, fonts…); with none, the same as Cancel. The
    /// explainer shows again before the next app change.
    public func appManagementSkipApps() async {
        guard let p = appManagementPrompt, p.reason == .firstUse, p.canRetry else { return appManagementCancel() }
        let rest = p.others
        guard !rest.isEmpty else { return appManagementCancel() }
        guard !appManagementRunsBlocked else { return }
        guard appManagementUpgradeStillHolds(p, run: rest) else { return }
        appManagementPrompt = nil
        await startSession(p.action, packages: rest, skipGate: true, skipCheck: promptedRun(p)?.skipCheck, fromActivity: true,
                     passwordGroup: p.passwordGroup, origin: p.origin)
    }

    /// Whether "Relaunch Tankard" can be offered now.
    public var canRelaunch: Bool { deps.relaunch != nil && !isUpgrading && !autoUpdate.isRunning }

    /// 0.8.1: after a relaunch for App Management, the operation it was for
    /// (once: the saved one is cleared first), if it still applies to what
    /// brew now says and is less than 15 minutes old. Never run on its own:
    /// the activity sheet offers "Run again" and waits for a click.
    @discardableResult
    func resumeAppManagementRetry() -> Bool {
        // This instance is the one quitting for the relaunch: the saved
        // operation is the next instance's. (A status read still running
        // here when "Relaunch Tankard" was clicked used to end in the quit
        // delay, take the offer and clear it, so the new instance offered
        // nothing.)
        guard !relaunching, let data = settings.appManagementPendingRetry else { return false }
        settings.appManagementPendingRetry = nil
        // 0.8.8: against a fresh read only (a launch whose read failed
        // drops it rather than offering it against the saved list).
        guard !reportFromCache, !terminating, !isUpgrading, upgradePlan == nil, appManagementPrompt == nil,
              let pending = AppManagementPendingRetry.decode(data) else { return false }
        let classifier = deps.classifier
        guard let offer = pending.resolve(installed: packages, now: deps.now(),
                                          compiles: { classifier.upgradeMethod($0).compiles }) else { return false }
        appManagementResume = offer
        showUpgradeSheet = true
        return true
    }

    /// "Run again": through the normal path for the action, gates on: an
    /// upgrade through requestUpgrade (compile plan, pins, rules), an
    /// uninstall through its confirmation (which works out the unused
    /// dependencies again and rechecks each before it runs), an install or
    /// adopt through startSession's own checks.
    public func appManagementResumeConfirm() async {
        // 0.9.4 (bug hunt R1 review): the offer stays while brew runs.
        guard let r = appManagementResume, !appManagementRunsBlocked else { return }
        // 0.9.4 (bug hunt R4): the offer resolved its targets at launch.
        // An upgrade waits for a read later than brew's last change, and
        // runs what the list says now: Auto-update may have upgraded some
        // of it while the offer was up (Run Again used to forward the
        // captured packages, and the upgrade checked those).
        if r.action == .upgrade, statusStale { return rereadStaleStatus() }
        appManagementResume = nil
        let now = Dictionary(packages.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        switch r.action {
        case .upgrade:
            let asked = UpgradePlan(packages: r.packages.filter(\.isManualUpgradeTarget), classifier: deps.classifier, among: packages)
            let kept = r.packages.compactMap { now[$0.id] }.filter(\.isManualUpgradeTarget)
            let confirmedLeftOut = UpgradePlan.leftOutKeys(r.packages)
            // Hand-picked, not Upgrade All: the relaunch offer has no origin,
            // so isUpgradeAll stays false.
            var fresh = UpgradePlan(packages: kept, classifier: deps.classifier, among: packages)
            guard fresh.sameTargets(as: asked) else {
                // What changed shows first, with the apps open now; its
                // Upgrade runs it.
                fresh.runningApps = runningCaskApps(kept)
                noteAppsThatStayOpen(&fresh)
                fresh.changedNote = kept.isEmpty
                    ? String(localized: "Everything in this plan was upgraded or removed meanwhile. Nothing is left to upgrade.")
                    : String(localized: "Homebrew's list changed while this was open. The plan now shows what is still outdated.")
                fresh.remoteExplicit = true
                fresh.confirmedLeftOut = confirmedLeftOut
                upgradePlan = fresh
                showUpgradeSheet = true
                return
            }
            showUpgradeSheet = false
            // The plan (an app open now, a compile, a password) or the run.
            await requestUpgrade(kept, confirmedLeftOut: confirmedLeftOut)
        case .uninstall:
            showUpgradeSheet = false
            // 0.9.4 (bug hunt R4): as the list shows it now (gone: nothing to remove).
            let kept = r.packages.compactMap { now[$0.id] }
            guard !kept.isEmpty else { return }
            Task { @MainActor in
                // The activity sheet closes first; the confirmation follows.
                try? await Task.sleep(for: .milliseconds(450))
                self.requestUninstall(kept)
            }
        default:
            let run = r.packages.filter { !installedIDs.contains($0.id) }
            guard !run.isEmpty else { showUpgradeSheet = false; return }
            await startSession(r.action, packages: run, fromActivity: true)
            if r.action == .adopt, isUpgrading || appManagementPrompt != nil || appManagementGrantCheck?.action == .adopt {
                adopt.policiesToSave = r.policies.compactMapValues(SelfUpdatePolicy.init(rawValue:))
            }
        }
    }

    /// Demo and screenshots: the offer as a relaunch would leave it.
    public func demoAppManagementResume(_ targets: [Package]) {
        settings.appManagementPendingRetry = AppManagementPendingRetry.make(
            action: .upgrade, targets: targets, root: nil, savedAt: deps.now(), compiles: { _ in false })?.encoded()
        // (The demo's own launch never saves one: its settings are ephemeral.)
        resumeAppManagementRetry()
    }

    /// "Cancel" on the Run again offer.
    public func appManagementResumeCancel() {
        appManagementResume = nil
        if upgrade == nil || upgrade?.isFinished == true { showUpgradeSheet = false }
    }

    /// "Continue Without It" (0.8.5: "Not now"): first use still runs what
    /// the user asked for (it may already be allowed); after a block
    /// ("Close"), just closes.
    public func appManagementNotNow() async {
        guard let p = appManagementPrompt else { return }
        if p.reason == .firstUse, appManagementRunBlocked(p) { return }
        settings.appManagementExplained = true
        if p.reason == .firstUse, p.canRetry, !appManagementUpgradeStillHolds(p, run: p.packages) { return }
        appManagementPrompt = nil
        if p.reason == .firstUse, p.canRetry {
            // 0.9.7 (re-gate N1): the plan's password group goes with it.
            await startSession(p.action, packages: p.packages, skipGate: true, skipCheck: promptedRun(p)?.skipCheck,
                         fromActivity: true, passwordGroup: p.passwordGroup, origin: p.origin,
                         autoremoveVetted: promptedRun(p)?.autoremoveVetted)
        } else if upgrade == nil {
            showUpgradeSheet = false
        }
    }

    /// Shows the explainer on its own (demo and screenshots).
    public func showAppManagementExplainer(packages: [Package] = [], reason: AppManagementPrompt.Reason = .firstUse) {
        appManagementPrompt = AppManagementPrompt(reason: reason, action: .upgrade, packages: packages)
        showUpgradeSheet = true
    }

    // MARK: quitting (0.8.8)

    /// What Tankard ▸ Quit (⌘Q) and the menu-bar panel's Quit do now.
    /// AppKit refuses to terminate while a sheet is attached ("App
    /// termination blocked by modal sheet") before it asks the app
    /// delegate, so the quit guard's question has to be asked here, not in
    /// applicationShouldTerminate, whenever a sheet may be up.
    public enum QuitStep: Equatable, Sendable {
        /// brew is running: "Homebrew is still working… Quit anyway?" first.
        case ask(QuitPrompt)
        /// Nothing to ask about: close every sheet, then quit.
        case closeSheetsAndQuit
    }

    public var quitStep: QuitStep {
        if let prompt = quitPrompt { return .ask(prompt) }
        return .closeSheetsAndQuit
    }

    /// Tankard is about to terminate (Quit, or a relaunch): every sheet
    /// the store presents is closed in its own state, so SwiftUI doesn't
    /// put one back after AppKit ends it, and nothing new is offered
    /// (post-install notes, the Run again and interrupted-run offers)
    /// until `terminationCancelled`.
    public func prepareForTermination() {
        terminating = true
        dismissPresentations()
        // dismissPresentations keeps a running session's sheet; quitting
        // closes it too (the quit guard has already stopped brew, or the
        // user chose Quit Now and the stop ran out of time).
        showUpgradeSheet = false
        appManagementPrompt = nil
        appManagementResume = nil
        interruptedRun = nil
        upgradePlan = nil
        progressPanelNotes = nil
        progressPanelHideQuestion = false
        offerRelaunch = false
        insights.pendingNotes = nil
    }

    /// The quit didn't happen after all (AppKit still refused, or the
    /// relaunch gave up): offers may show again.
    public func terminationCancelled() {
        terminating = false
    }

    // MARK: sessions

    /// One sheet run of `action` over `targets`, each a queued command.
    /// `fromActivity`: started from the activity on screen (its plan, Retry,
    /// the App Management pages), which may replace the run it shows.
    func startSession(_ action: SessionAction, packages requested: [Package], isRetry: Bool = false, skipGate: Bool = false,
                      skipCheck: ((Package) -> CommandQueue.SkipCheck?)? = nil, fromActivity: Bool = false,
                      acknowledgedApps: Set<RunningCaskApp> = [], grantChecked: Bool = false,
                      passwordGroup: Bool = false, origin: PlanOrigin = .handPicked,
                      autoremoveVetted: Set<String>? = nil) async {
        // 0.8.5: nothing else replaces the progress panel's
        // run (a hidden, failed one nobody has read among them): Clean Up,
        // Remove Unused, Taps, Brewfile, Adopt, Turn On Apps say why.
        guard fromActivity || !progressPanelBlocksNewRun() else { return }
        // 0.9.10: one look at the session for this run. Class B casks never
        // start while remote (the plan offers them "when at this Mac").
        // A run that waited on App Management since Confirm takes a fresh one.
        let waited = action == .upgrade && (grantChecked || skipGate)
        if waited { remoteReading = nil }
        if [.upgrade, .install, .reinstall, .replaceBottle].contains(action), await intelbrewChanged() { return }
        await refreshRemotePolicy()
        if waited, !statusStale, !newRunBlocked, !remoteSplitStillHolds(requested, origin: origin) { return }
        let policy = remotePolicyNow()
        var targets = withoutRemoteBlocked(action, requested, policy: policy)
        if appManagementGrantCheck != nil, let first = targets.first {
            let command = BrewCommands.display(BrewCommands.arguments(action, for: first))
            showBusyNotice(String(localized: "App Management is being checked. Try \(command) again when the check finishes."))
            return
        }
        // An automatic run has the queue until its commands finish.
        guard !newRunBlocked, let client = try? resolvedClient() else { return }
        if refuseIfAccountCannotMutate() { return }
        guard let allowed = packagesAllowedOnThisAccount(targets) else { return }
        targets = allowed
        guard !targets.isEmpty, let detection = report?.intelbrew else { return }
        // Fix R1 (hardening): Clean Up runs only with a keep list, checked
        // here before anything else happens; the run carries this one.
        // Other actions add no keep list.
        let cleanupKeepList: [String: String]
        if action == .cleanup {
            // 0.9.4 (QA hold A1): and only when no brew.env can turn brew's
            // autoremove back on (a direct start and a Retry come here too).
            guard cleanupAutoremoveRefusal(client, detection) == nil else { return }
            guard let k = cleanupKeepForRun() else { return }
            cleanupKeepList = k
        } else {
            cleanupKeepList = [:]
        }
        // 0.9.15: and an Uninstall only after brew was asked what
        // it would also remove (`brew uninstall --dry-run`, with the environment
        // the real run gets), always: no reading of brew.env decides whether to
        // ask. brew autoremoves unless HOMEBREW_NO_AUTOREMOVE is on by the time
        // it reads its settings (env_config.rb, bin/brew:128-181), and only its
        // own answer is exact. The user confirms a list beyond the selection
        // (`autoremoveVetted`: the confirmed extras; [] when there are none).
        if action == .uninstall, autoremoveVetted == nil {
            reviewUninstallAutoremove(targets, isRetry: isRetry, skipGate: skipGate, fromActivity: fromActivity,
                                      skipCheck: skipCheck)
            return
        }
        // 0.9.4 (bug hunt R4): every upgrade, planned or not (a selected
        // package's or the menu bar's Upgrade starts without a plan), waits
        // for a status read later than brew's last change.
        guard action != .upgrade || !statusStale else { return rereadStaleStatus() }
        if grantChecked, action == .upgrade,
           !appManagementUpgradeStillHolds(run: targets, acknowledgedApps: acknowledgedApps, origin: origin) { return }
        if deps.appManagementGate, !skipGate, !isRetry,
           targets.contains(where: { AppManagement.modifiesApps(action, $0) }) {
            // 0.9.4: go by the probe, not only by what was clicked before.
            if !grantChecked, let path = appManagementRefreshTarget() {
                return refreshAppManagementGrant(path, before: action, targets: targets) { [weak self] in
                    await self?.startSession(action, packages: targets, skipCheck: skipCheck, fromActivity: fromActivity,
                                       acknowledgedApps: acknowledgedApps, grantChecked: true, passwordGroup: passwordGroup,
                                       origin: origin, autoremoveVetted: autoremoveVetted)
                }
            }
            if !settings.appManagementExplained {
                appManagementPrompt = AppManagementPrompt(reason: .firstUse, action: action, packages: targets)
                appManagementPrompt?.acknowledgedApps = acknowledgedApps
                appManagementPrompt?.passwordGroup = passwordGroup
                appManagementPrompt?.origin = origin
                promptedRun = appManagementPrompt.map { PromptedRun(id: $0.id, skipCheck: skipCheck, autoremoveVetted: autoremoveVetted) }
                showUpgradeSheet = true
                return
            }
        }
        // 0.7: a restore point before every upgrade session.
        let sessionPoint = action == .upgrade ? saveRestorePoint(.upgrade, upgrading: targets) : nil
        if action == .upgrade { saveRunJournal(targets, origin: origin) }
        var env = client.environment(for: detection, readOnly: false)
        // Upgrade to exactly what the list shows; the refresh button is
        // where `brew update` runs.
        env["HOMEBREW_NO_AUTO_UPDATE"] = "1"
        let brew = client.installation.brewPath
        // 0.8.4: a password helper in brew.env that isn't Tankard's: no dialog.
        let foreign = foreignAskpass(client)
        // 0.8.5: an upgrade run asks for the password near the end, once.
        // 0.9.11: and Tankard's own cask after everything (`runOrder`).
        let ordered = action == .upgrade ? AdminPassword.runOrder(targets) : targets
        // 0.9.7 (option A): the casks that need the password as one group,
        // only from a confirmed plan that named them, with the setting on.
        let groupPlan = passwordGroup ? passwordGroupPlan(action, ordered, env: env, brew: brew, foreign: foreign, remote: policy) : nil
        // 0.9.6: N/M for the password dialog when several steps need it
        // (0.9.7: none when they are one group: one dialog).
        let passwordCounts = groupPlan == nil ? AdminPassword.passwordStepCounts(ordered) : [:]
        let readsAfterStop = action == .upgrade || action == .install || action == .reinstall
        let receiptCheck = deps.receiptReader
        // 0.9.15: a confirmed Uninstall is not held by the proof it
        // could not pass; its first step asks brew for the list again instead.
        let autoremoveProof: ((Package) -> (@Sendable () -> String?)?)? = action == .uninstall && autoremoveVetted != nil ? nil
            : Self.cleanupAutoremovePrecondition(action, environment: env, installation: client.installation,
                                                 resolve: deps.resolveBrewDirectory, read: deps.readBrewEnvFile)
        // Clean Up also stops when the brew.env lines its preview was made
        // from, or the folder its cache path leads to, have changed since
        // the click.
        let proofCheck: ((Package) -> (@Sendable () -> String?)?)?
        if action == .cleanup {
            let files = deps.brewEnvFiles, confirmed = Self.cleanupBrewEnv(files(client))
            let resolve = deps.resolveBrewDirectory, runEnv = env
            let folder: @Sendable () -> String? = {
                Self.cleanupCacheFolder(files(client), environment: runEnv, resolve: resolve)
            }
            let confirmedFolder = folder()
            proofCheck = { p in
                let proof = autoremoveProof?(p)
                return {
                    proof?() ?? Self.cleanupBrewEnvChange(from: confirmed, now: files(client))
                        ?? Self.cleanupCacheFolderChange(from: confirmedFolder, now: folder())
                }
            }
        } else {
            proofCheck = autoremoveProof
        }
        // Every step asks for itself right before it runs (the list after the
        // earlier ones are gone), not only the first.
        var vettedSkipCheck: ((Package) -> CommandQueue.SkipCheck?)? = skipCheck
        if action == .uninstall, let confirmed = autoremoveVetted {
            // A package the user selected is no surprise in another step's list.
            let vetted = Self.uninstallVettedSet(confirmed: confirmed, targets: targets)
            let stepEnv = env.merging(Self.uninstallEnvironment(action)) { $1 }
            let runner = client.runner
            vettedSkipCheck = { p in
                let recheck = Self.uninstallAutoremoveRecheck([p], vetted: vetted, brew: brew, runner: runner, env: stepEnv)
                guard let other = skipCheck?(p) else { return recheck }
                return {
                    if let reason = await other() { return reason }
                    return await recheck()
                }
            }
        }
        // The proof (Clean Up, Uninstall) and the password helper's own last look both
        // run before a step: one does not stand in for the other.
        let askpassCheck = foreignAskpassPrecondition(client, action: action, foreignAtStart: foreign)
        let startCheck: (Package) -> (@Sendable () -> String?)? = { p in
            let proof = proofCheck?(p), askpass = askpassCheck(p)
            guard proof != nil || askpass != nil else { return nil }
            return { proof?() ?? askpass?() }
        }
        upgrade = UpgradeSession(
            packages: ordered, intelbrewMode: detection.detected, action: action, queue: queue,
            makeCommand: { [policy, leftOpen = Set(ordered.filter(leavesOpen).map(\.id)),
                            keep = restorePoints.settings.keepPreviousVersion,
                            askpass = deps.askpassHelper, foreign, passwordCounts,
                            cleanupKeep = cleanupKeepList] p in
                let args = BrewCommands.arguments(action, for: p)
                // 0.4: "Don't quit running apps" adds brew's own variable for cask upgrades.
                // 0.7: "Keep the previous version" adds HOMEBREW_NO_INSTALL_CLEANUP to every
                // upgrade, install and reinstall (any of them can run brew's periodic cleanup).
                let extra = InsightSettings.extraEnvironment(action, p, dontQuitApps: leftOpen.contains(p.id))
                    .merging(RemoteUpgrade.environment(action, p, policy: policy)) { $1 }
                    .merging(RollbackSettings.extraEnvironment(action, p, keep: keep)) { $1 }
                    .merging(Self.uninstallEnvironment(action)) { $1 }
                    .merging(cleanupKeep) { $1 }
                    .merging(Self.cleanupEnvironment(action)) { $1 }
                let display = BrewCommands.display(args, environment: extra)
                // 0.8.3: a cask change may run sudo: Tankard's password dialog
                // (not in the command shown or copied).
                let password = AdminPassword.environment(helper: askpass, arguments: args, display: display,
                                                         foreign: foreign, passwordOf: passwordCounts[p.id])
                return QueuedCommand(executable: brew, arguments: args,
                                     environment: env.merging(extra) { $1 }.merging(password) { $1 },
                                     display: display)
            },
            logURL: deps.logURL,
            // 0.8: an uninstall with its dependencies: if one step fails, the rest are skipped.
            // 0.8.5: the same for Remove Unused: a failed keep
            // step skips the autoremove, which would remove what it kept.
            // 0.9.17: and Remove Tap: a failed untrust leaves the tap in place.
            chainKey: (action == .uninstall || action == .autoremove || action == .untap) && targets.count > 1 ? { _ in action.rawValue } : nil,
            // 0.9.4 (QA hold A1): Clean Up's own last look at brew.env (it
            // never runs sudo, so the password check has nothing for it).
            precondition: startCheck,
            // 0.9.4 (QA hold A1, round 2): the same, right before every start of brew.
            launchCheck: proofCheck,
            // 0.9.12: an input-hook app that is open is quit before its step.
            // Then the app is copied, when its previous version is kept.
            skipCheck: halfRemovedSkipCheck(action, then: leftoverSkipCheck(action, then: openAppSkipCheck(action, upgradeAll: origin.isUpgradeAll, then: inputHookSkipCheck(action, then: keptAppSkipCheck(action, then: vettedSkipCheck))))),
            downloads: deps.downloadMonitor?(client, env),
            // 0.8.3: several packages: one `brew fetch` downloads them all first, in parallel.
            prefetch: Prefetch.steps(action, targets) { [concurrency = Prefetch.environment(brewSources)] args in
                QueuedCommand(executable: brew, arguments: args, environment: env.merging(concurrency) { $1 },
                              display: BrewCommands.display(args, environment: concurrency))
            },
            // 0.9.15: a confirmed uninstall is for one start of brew: when brew's lock is
            // held it fails, it does not wait and start again on a list nobody looked at.
            // The same for Remove Unused: brew autoremove removes whatever is unused
            // when it starts, and the list was checked before the wait.
            lockWait: (action == .uninstall && autoremoveVetted != nil) || action == .autoremove ? nil : deps.lockWait,
            // 0.9.7: also for installs: after a Stop Now, every stopped step is read again.
            upgradeCheck: readsAfterStop ? upgradedVersionsCheck(client, env: env, intelbrewMode: detection.detected) : nil,
            receiptCheck: readsAfterStop ? receiptCheck : nil,
            // 0.9.2: in init, before the steps are enqueued (not after).
            passwordGroup: groupPlan,
            // 0.9.12 (g44 #1): the group's own last look before it starts.
            groupPrecondition: groupPlan == nil ? nil : groupAskpassPrecondition(client),
            sudoReset: groupPlan == nil ? nil : deps.sudoReset,
            passwordFocus: deps.askpassFocus,
            onFinish: { [weak self] session in
                self?.sessionFinished(session)
            })
        upgrade?.isRetry = isRetry
        upgrade?.origin = origin
        if action == .uninstall {
            upgrade?.uninstallRootIDs = uninstallRootIDs
            upgrade?.uninstallStaysNote = uninstallStaysNote
            uninstallStaysNote = nil
        }
        // 0.8.6: ⌘Q during "Checking what brew upgraded…"
        // quits without a prompt; the journal mustn't still list every target.
        upgrade?.onUpgradeCheckStarted = { [weak self] session in self?.runJournalSessionFinished(session) }
        upgrade?.onItemsChanged = { [weak self] session in self?.updateRunJournal(session) }
        if action == .replaceApp {
            upgrade?.setReplaceCheck { [weak self] session in
                await self?.replaceSessionFinished(session)
            }
        }
        // 0.8.6 (walkthrough L7): dropped again if the run changes nothing.
        if let u = upgrade, let point = sessionPoint { sessionRestorePoints[u.id] = point.id }
        // 0.9.10: critical apps open now are looked for again when it ends.
        if action == .upgrade, let u = upgrade {
            let open = Set(autoUpdate.conditions.runningApps().compactMap(\.bundleID))
            let watch = ReopenWatch.targets(targets, userTokens: insights.settings.connectionCriticalTokens, running: open)
            if !watch.isEmpty { reopenTargets[u.id] = watch }
        }
        upgrade?.foreignAskpass = foreign
        upgrade?.appNoticeAfter = { [weak self] p, succeeded in self?.inputHookNotice(p, succeeded: succeeded) }
        // 0.9.16: a cask brew exited 0 for may still be the old process.
        if action == .upgrade {
            upgrade?.staleAfterStep = { [weak self] package in
                guard let self else { return nil }
                return await self.staleUpgradeMark(package)
            }
        }
        upgrade?.selfReplacedCheck = deps.selfBundleReplaced
        // 0.8.5: time so far and an estimate for builds from source.
        if let u = upgrade {
            u.now = deps.now
            configureBuildProgress(u)
        }
        // 0.8.5 (review): the panel's run stays the panel's while hidden.
        runHome = activityPresentation
        showUpgradeSheet = true
    }

    /// 0.8.4: brew.env's SUDO_ASKPASS, when it isn't Tankard's own helper
    /// (read from disk now in the app). nil without a client.
    public func foreignAskpass(_ client: BrewClient? = nil) -> ForeignAskpass? {
        guard let client = client ?? (try? resolvedClient()) else { return nil }
        return ForeignAskpass.detect(brewEnvFiles: deps.brewEnvFiles(client), own: deps.askpassHelper)
    }

    /// 0.8.4: each sudo-capable step re-reads brew.env right before it
    /// starts and is refused when a foreign helper could get the password
    /// (AdminPassword.refusal); the sheet then shows the Terminal command.
    nonisolated func foreignAskpassPrecondition(_ client: BrewClient, action: SessionAction, foreignAtStart: ForeignAskpass?)
        -> (Package) -> (@Sendable () -> String?)? {
        let own = deps.askpassHelper
        let check = askpassPrecondition(client)
        return { p in
            let args = BrewCommands.arguments(action, for: p)
            // What the step's command carries (makeCommand builds it the same way).
            let env = AdminPassword.environment(helper: own, arguments: args, display: "", foreign: foreignAtStart)
            return check(args, env, [p])
        }
    }

    /// 0.9.12 (g44 #1): the same for the password group: its own command
    /// (arguments and environment as it will run) and every member.
    nonisolated func groupAskpassPrecondition(_ client: BrewClient) -> (QueuedCommand, [Package]) -> CommandQueue.Precondition? {
        let check = askpassPrecondition(client)
        return { command, members in check(command.arguments, command.environment, members) }
    }

    /// The check both use: brew.env read again right before the start
    /// (AdminPassword.refusal, for each package), then the hold once this
    /// Tankard was replaced on disk. nil: the command can't run sudo.
    nonisolated func askpassPrecondition(_ client: BrewClient)
        -> (_ arguments: [String], _ environment: [String: String], _ packages: [Package]) -> CommandQueue.Precondition? {
        let files = deps.brewEnvFiles, own = deps.askpassHelper, replaced = deps.selfBundleReplaced
        return { args, env, packages in
            guard AdminPassword.mayNeedSudo(args) else { return nil }
            // 0.9.11: a step known to need the password, with Tankard's own
            // dialog, is held once this Tankard was replaced on disk.
            // 0.9.12: and every other cask step, with or without Tankard's
            // helper: an unannounced sudo in its uninstall fails the same
            // way after brew moved the old app aside.
            let holdsOnUnreadable = own != nil && packages.contains(where: AdminPassword.required)
            return {
                let foreign = ForeignAskpass.detect(brewEnvFiles: files(client), own: own)
                for p in packages.isEmpty ? [nil] : packages.map(Optional.some) {
                    if let refusal = AdminPassword.refusal(arguments: args, package: p, environment: env, foreign: foreign) {
                        return refusal
                    }
                }
                return AdminPassword.selfReplacedHold(holds: true, foreign: foreign, replaced: replaced,
                                                     alsoWhenUnreadable: holdsOnUnreadable)
            }
        }
    }

    /// 0.8: Uninstall removes only the package, as its confirmation says
    /// ("Its dependencies stay installed"). brew 7 runs `brew autoremove`
    /// after every uninstall unless HOMEBREW_NO_AUTOREMOVE is set
    /// (cmd/uninstall.rb), which also removes every other unused dependency
    /// on the Mac; Remove Unused Dependencies is the place for that.
    public nonisolated static func uninstallEnvironment(_ action: SessionAction) -> [String: String] {
        action == .uninstall ? [RestorePlan.noAutoremoveKey: "1"] : [:]
    }

    /// 0.9.4 (QA hold A1): Clean Up removes what its preview lists and
    /// nothing else. `brew cleanup` with no arguments also autoremoves
    /// unneeded formulae unless HOMEBREW_NO_AUTOREMOVE is set (cleanup.rb
    /// `clean!`, the dry run and the real run alike), which the sheet never
    /// listed. On the preview's dry run and on the queued command.
    public nonisolated static func cleanupEnvironment(_ action: SessionAction) -> [String: String] {
        action == .cleanup ? [RestorePlan.noAutoremoveKey: "1"] : [:]
    }

    /// 0.7: a sheet run whose commands come from the caller (a restore).
    func startCustomSession(_ action: SessionAction, packages rows: [Package], intelbrewMode: Bool,
                            makeCommand: (Package) -> QueuedCommand, chainKey: ((Package) -> String?)?,
                            precondition: ((Package) -> (@Sendable () -> String?)?)? = nil,
                            launchCheck: ((Package) -> CommandQueue.Precondition?)? = nil,
                            skipCheck: ((Package) -> CommandQueue.SkipCheck?)? = nil,
                            failureCancels: ((_ failed: Package, _ later: Package) -> Bool)? = nil) {
        guard !isUpgrading, !autoUpdate.isRunning, !rows.isEmpty, !progressPanelBlocksNewRun() else { return }
        if refuseIfAccountCannotMutate() { return }
        guard let allowed = packagesAllowedOnThisAccount(rows) else { return }
        let rows = allowed
        guard !rows.isEmpty else { return }
        upgrade = UpgradeSession(packages: rows, intelbrewMode: intelbrewMode, action: action, queue: queue,
                                 makeCommand: makeCommand, logURL: deps.logURL, chainKey: chainKey,
                                 precondition: precondition,
                                 launchCheck: launchCheck,
                                 skipCheck: skipCheck,
                                 failureCancels: failureCancels,
                                 downloads: downloadMonitorForCustomSession(),
                                 lockWait: deps.lockWait,
                                 passwordFocus: deps.askpassFocus,
                                 onFinish: { [weak self] session in self?.sessionFinished(session) })
        showUpgradeSheet = true
    }

    /// A restore's reinstalls download too.
    private func downloadMonitorForCustomSession() -> DownloadMonitor? {
        guard let make = deps.downloadMonitor, let client = try? resolvedClient(),
              let detection = report?.intelbrew else { return nil }
        return make(client, client.environment(for: detection, readOnly: false))
    }

    private func sessionFinished(_ session: UpgradeSession) {
        // 0.8.5: after the rest (it may open the App Management page).
        defer { progressPanelSessionFinished(session) }
        // 0.9.10: an app the run closed and nothing reopened.
        startReopenWatch(session)
        // 0.9.4 (bug hunt R6): the change boundary. Until a read begun from
        // here succeeds, Clean Up waits (the run's own retries don't).
        markInventoryUnsettled()
        releaseKeptApps(session.items.map(\.package))
        if session.action == .upgrade, session.items.contains(where: { $0.state != .skipped && $0.state != .waiting }) {
            noteUpgradeRunForStorage(automatic: false)
        }
        if session.action == .upgrade {
            noteUpgradedApps(session.items.compactMap { i in i.state == .done ? i.doneAt.map { (i.package, $0) } : nil })
        }
        if session.action == .adopt { adoptSessionFinished(session) }
        // A Replace settled its copy before this, in `setReplaceCheck`:
        // the signature read is awaited there, off the main actor.
        // 0.8.5: a tap added or removed (Enable Casks among them): Discover
        // lists what the taps now hold.
        if session.action == .tap || session.action == .untap, let d = discover {
            Task { await d.reload() }
        }
        // 0.8.6 (VM test M1): steps that upgraded although brew exited non-zero.
        for id in session.upgradedAnyway {
            let other = session.upgradedOverAnotherPackage.contains(id)
            if !history.markUpgradedAnyway(id, overAnotherPackage: other) { pendingUpgradedAnyway[id] = other }
        }
        // 0.8.8: steps an earlier step of the run had already upgraded.
        for (id, by) in session.doneByEarlierStep where !history.markUpgradedEarlier(id, by: by) {
            pendingUpgradedEarlier[id] = by
        }
        // 0.9.7 (gate): the password group's entry names each member's outcome.
        if case let (id, members)? = session.groupHistoryMembers, !history.markMembers(id, members) {
            pendingGroupMembers[id] = members
        }
        // 0.9.7 (re-gate H1/H2): Stop Now closed the dialog: "stopped", from
        // the stop, whatever brew's exit code said.
        for id in session.stoppedAtPasswordDialog where !history.markStopped(id) { pendingStopped.insert(id) }
        runJournalSessionFinished(session)
        restoreSessionFinished(session)
        recordBuilds(session)
        // 0.8.6 (walkthrough L7): a run that changed nothing keeps no
        // restore point: eight small runs left eight points, most identical.
        // "upgraded nothing" isn't "changed nothing" (brew may
        // have poured dependencies before the package failed or was
        // stopped), so the point goes only when a fresh read matches it.
        if let pointID = sessionRestorePoints.removeValue(forKey: session.id) {
            dropRestorePointIfUnchanged(pointID, after: session)
        }
        selfUpgradeFinished(session)
        // 0.8.3: Tankard's own bundle was just replaced: only the relaunch
        // offer. The new instance reads status, shows notes and prompts.
        if selfReplaced { return }
        // 0.8: an uninstalled cask's self-update choice goes with it.
        if session.action == .uninstall {
            checkUninstalled(session)
            for item in session.items where item.state == .done && item.package.kind == .cask {
                upgradeRules.setSelfUpdatePolicy(SelfUpdateRule.key(item.package), .automatic)
            }
        }
        // Reconcile: what brew now says, not what we assume. Then (0.4)
        // the caveats of what changed, once. 0.9.4 (bug hunt R5): a read of
        // its own (one already running began before the change), and when
        // it fails, the pre-run list stays marked stale: an upgrade plan and
        // Clean Up (whose keep list needs the version an upgrade left) wait
        // for a read that succeeds. (Not before the read: the run's own
        // Retry and App Management retry start from its result at once.)
        // R6: the failed read marks it stale itself (performRefresh), as the
        // read ends; Clean Up has waited since the change boundary above.
        Task {
            await self.refreshAfterChange()
            // Upgrade Anyway: pin again after success, failure, or Stop Now.
            if session.action == .upgrade, self.appManagementPrompt == nil {
                await self.restorePendingPin()
            }
            self.offerPostInstallNotes(for: session)
            // 0.8.5 (review): a progress-panel run closes, or notifies,
            // only now that its notes are known.
            self.progressPanelRunSettled(session)
        }
        // A cask step macOS blocked: explain, offer one retry. 0.8.1: a
        // restore's blocked step (a command row) is explained too, without
        // a retry (Restore Points runs it again).
        if !session.isRetry, !session.blockedPackages.isEmpty, !terminating {
            let retry = AppManagement.retryable(session.action) ? session.blockedPackages : []
            appManagementPrompt = AppManagementPrompt(reason: .blocked, action: session.action, packages: retry)
            appManagementPrompt?.origin = session.origin
            showUpgradeSheet = true
        }
    }

    /// Clears a finished session (the sheet's Done button).
    public func closeUpgrade() {
        // 0.8.5 (review): a progress-panel run's notes are the panel's
        // last page, not a sheet on a main window that may be closed or
        // behind other apps (whose sheet would also hold the menu gate).
        if runHome == .progressPanel, !selfReplaced, let notes = insights.pendingNotes {
            insights.pendingNotes = nil
            if upgrade?.isFinished == true { upgrade = nil }
            runHome = .mainWindowSheet
            let wasShowing = showsProgressPanel
            progressPanelNotes = notes
            activityPresentation = .progressPanel
            showUpgradeSheet = true
            if !wasShowing { progressPanelFrontRequests += 1 }
            return
        }
        showUpgradeSheet = false
        let reopenAdopt = upgrade.map { $0.isFinished && $0.id == adoptReturnRun && $0.finishedCleanly } ?? false
        if upgrade?.isFinished == true {
            upgrade = nil
            runHome = .mainWindowSheet
            adoptReturnRun = nil
        }
        if !selfReplaced { insights.presentPending() }
        if reopenAdopt { reopenAdoptAfterTap() }
    }

    /// After the finished run's sheet has gone, unless something else opened.
    private func reopenAdoptAfterTap() {
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(450))
            guard !self.isSheetPresented, !self.terminating else { return }
            self.openAdopt()
        }
    }
}

/// Collects streamed output from a background thread.
final class OutputCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var assembler = LineAssembler()

    func add(_ d: Data) { lock.withLock { _ = assembler.feed(d) } }

    func lines() -> [String] {
        lock.withLock {
            assembler.finish()
            return assembler.lines
        }
    }
}
