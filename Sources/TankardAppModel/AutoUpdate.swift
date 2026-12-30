import AskpassSupport
import Foundation
import Observation
import TankardCore

// v0.5: automatic package updates. Opt-in (off by default), on a daily or
// weekly schedule, only while Tankard runs, only on AC power and while the
// Mac is idle, and always in safe mode: bottles only, nothing pinned, no
// running app quit, Tankard itself left to brew. It runs from the same
// timer as the v0.3 update notifications (BackgroundChecker), never from a
// helper or launch agent.

// MARK: schedule

public enum AutoUpdateFrequency: String, CaseIterable, Identifiable, Sendable, Codable {
    case daily, weekly
    public var id: String { rawValue }
    public var title: String { self == .daily ? String(localized: "Every day") : String(localized: "Every week") }
}

/// The user's chosen slot: a time of day, and for weekly a weekday.
public struct AutoUpdateSchedule: Equatable, Sendable {
    public var frequency: AutoUpdateFrequency
    public var hour: Int
    public var minute: Int
    /// 1 = Sunday … 7 = Saturday (Calendar's numbering).
    public var weekday: Int
    /// Minutes after midnight when upgrading stops (the next day's when it
    /// is not after the start). nil: no end.
    public var end: Int?

    public init(frequency: AutoUpdateFrequency = .daily, hour: Int = 3, minute: Int = 0, weekday: Int = 1, end: Int? = nil) {
        self.frequency = frequency
        self.hour = min(max(hour, 0), 23)
        self.minute = min(max(minute, 0), 59)
        self.weekday = min(max(weekday, 1), 7)
        self.end = end.map { min(max($0, 0), 24 * 60 - 1) }
    }

    /// When a run for the slot at `slot` must stop: the first end time after it.
    public func end(ofSlot slot: Date, calendar: Calendar = .current) -> Date? {
        guard let end else { return nil }
        for ahead in 0...2 {
            guard let day = calendar.date(byAdding: .day, value: ahead, to: slot),
                  let e = calendar.date(bySettingHour: end / 60, minute: end % 60, second: 0, of: day), e > slot else { continue }
            return e
        }
        return nil
    }

    /// The slot on the day of `day` (at hour:minute), or nil if the day
    /// doesn't match a weekly schedule's weekday.
    private func slot(onDayOf day: Date, calendar: Calendar) -> Date? {
        if frequency == .weekly, calendar.component(.weekday, from: day) != weekday { return nil }
        return calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day)
    }

    /// The most recent slot at or before `now`.
    public func latestSlot(atOrBefore now: Date, calendar: Calendar = .current) -> Date {
        for back in 0...8 {
            guard let day = calendar.date(byAdding: .day, value: -back, to: now),
                  let s = slot(onDayOf: day, calendar: calendar), s <= now else { continue }
            return s
        }
        return now.addingTimeInterval(-8 * 86400)
    }

    /// The first slot strictly after `date`.
    public func nextSlot(after date: Date, calendar: Calendar = .current) -> Date {
        for ahead in 0...8 {
            guard let day = calendar.date(byAdding: .day, value: ahead, to: date),
                  let s = slot(onDayOf: day, calendar: calendar), s > date else { continue }
            return s
        }
        return date.addingTimeInterval(8 * 86400)
    }

    /// "Every day at 03:00", "Every Sunday at 03:00".
    public func text(calendar: Calendar = .current) -> String {
        let time = String(format: "%02d:%02d", hour, minute)
        let until = end.map { String(format: "%02d:%02d", $0 / 60, $0 % 60) }
        if frequency == .daily {
            if let until { return String(localized: "Every day from \(time) to \(until)") }
            return String(localized: "Every day at \(time)")
        }
        let names = calendar.weekdaySymbols
        let name = names.indices.contains(weekday - 1) ? names[weekday - 1] : String(localized: "Sunday")
        if let until { return String(localized: "Every \(name) from \(time) to \(until)") }
        return String(localized: "Every \(name) at \(time)")
    }
}

// MARK: conditions (power, idle, running apps)

/// An app that is running now (NSWorkspace in the app; a fake in tests).
public struct RunningApp: Equatable, Sendable {
    public var path: String?
    public var bundleID: String?
    /// When the process launched. The stale-app check uses the loaded
    /// CFBundleVersion, not this date (see `StaleRunningApp`).
    public var launchDate: Date?
    /// CFBundleVersion the process loaded, when the caller knows it. The
    /// live app leaves this nil: no public API reports it.
    public var loadedVersion: String?
    /// The process id, so the loaded version can be read for exactly the
    /// processes the check is about.
    public var pid: Int32?
    public init(path: String?, bundleID: String?, launchDate: Date? = nil, loadedVersion: String? = nil, pid: Int32? = nil) {
        self.path = path
        self.bundleID = bundleID
        self.launchDate = launchDate
        self.loadedVersion = loadedVersion
        self.pid = pid
    }
}

/// What auto-update asks the Mac before it runs. The app uses IOKit
/// (power source, HIDIdleTime) and NSWorkspace; tests inject fakes.
@MainActor
public protocol AutoUpdateConditions: AnyObject {
    /// true on AC power, false on battery or UPS, nil when unknown
    /// (treated as "not on AC": auto-update waits).
    func onACPower() -> Bool?
    /// Seconds since the last keyboard or mouse input; nil when unknown
    /// (treated as "not idle").
    func idleSeconds() -> TimeInterval?
    func runningApps() -> [RunningApp]
    /// 0.9.12: asks the app to quit, gracefully (NSRunningApplication.terminate
    /// in the app); never a force-terminate. Returns at once: the caller
    /// looks at `runningApps()` until it is gone.
    func requestQuit(_ app: RunningApp)
}

extension AutoUpdateConditions {
    /// Default: nothing (the demo and tests that don't quit anything).
    public func requestQuit(_ app: RunningApp) {}
}

/// The default when nothing real is wired in (tests, demo): never on AC,
/// so nothing ever runs by accident.
@MainActor
public final class NeverConditions: AutoUpdateConditions {
    public init() {}
    public func onACPower() -> Bool? { nil }
    public func idleSeconds() -> TimeInterval? { nil }
    public func runningApps() -> [RunningApp] { [] }
}

/// Fixed answers (demo mode and tests).
@MainActor
public final class FixedConditions: AutoUpdateConditions {
    public var ac: Bool?
    public var idle: TimeInterval?
    public var apps: [RunningApp]
    public init(ac: Bool?, idle: TimeInterval?, apps: [RunningApp] = []) {
        self.ac = ac
        self.idle = idle
        self.apps = apps
    }
    public func onACPower() -> Bool? { ac }
    public func idleSeconds() -> TimeInterval? { idle }
    public func runningApps() -> [RunningApp] { apps }
}

// MARK: the decision

public enum AutoUpdateDecision: Equatable, Sendable {
    public enum Wait: Equatable, Sendable {
        /// Tankard just launched: let the window's own reads finish.
        case startup
        /// An upgrade, refresh or other brew command is running.
        case busy
        case onBattery
        case notIdle
    }

    case off
    /// 0.6: snoozed until this time (nil: until turned back on).
    case snoozed(until: Date?)
    /// This slot already ran (or the schedule started after it).
    case notDue(next: Date)
    /// Due, but a condition isn't met; look again after `retry` seconds.
    case waiting(Wait, retry: TimeInterval)
    /// Run now, for the slot at this time.
    case run(slot: Date)
}

public enum AutoUpdatePolicy {
    /// Idle for at least this long (no keyboard or mouse input).
    public static let idleThreshold: TimeInterval = 10 * 60
    /// Nothing runs sooner than this after launch.
    public static let startupDelay: TimeInterval = 5 * 60
    /// How often a due run that waits on power, idle or a busy queue looks again.
    public static let recheck: TimeInterval = 60

    /// Whether to run now. Pure: every input is passed in.
    ///
    /// - The slot is the schedule's most recent time at or before `now`.
    /// - A slot runs once: not when `lastRun` (the last run's start) is at
    ///   or after it, and not when the schedule was set (`since`) after it.
    /// - A slot missed while the Mac slept or Tankard wasn't running still
    ///   runs, as soon as the conditions allow, until the next slot
    ///   replaces it (it never runs twice to catch up). With an end time, it
    ///   runs only before that; after it, the next slot is up.
    public static func decide(enabled: Bool, schedule: AutoUpdateSchedule, since: Date?, lastRun: Date?,
                              launchedAt: Date, now: Date, onAC: Bool?, idle: TimeInterval?, busy: Bool,
                              snoozed: Bool = false, snoozeEnds: Date? = nil,
                              calendar: Calendar = .current) -> AutoUpdateDecision {
        guard enabled else { return .off }
        if snoozed { return .snoozed(until: snoozeEnds) }
        let slot = schedule.latestSlot(atOrBefore: now, calendar: calendar)
        if let since, slot <= since { return .notDue(next: schedule.nextSlot(after: max(now, since), calendar: calendar)) }
        if let lastRun, slot <= lastRun { return .notDue(next: schedule.nextSlot(after: max(now, lastRun), calendar: calendar)) }
        if let end = schedule.end(ofSlot: slot, calendar: calendar), now >= end {
            return .notDue(next: schedule.nextSlot(after: now, calendar: calendar))
        }
        let earliest = launchedAt.addingTimeInterval(startupDelay)
        if now < earliest { return .waiting(.startup, retry: earliest.timeIntervalSince(now)) }
        if busy { return .waiting(.busy, retry: recheck) }
        guard onAC == true else { return .waiting(.onBattery, retry: recheck) }
        guard let idle, idle >= idleThreshold else {
            return .waiting(.notIdle, retry: max(recheck / 2, idleThreshold - (idle ?? 0)))
        }
        return .run(slot: slot)
    }
}

// MARK: safe mode

/// Why safe mode leaves a package out.
public enum AutoUpdateSkip: Equatable, Sendable, Codable {
    case pinned
    /// No bottle: the upgrade would compile.
    case compiles
    /// A dependency it would upgrade too has no bottle.
    case dependencyCompiles(String)
    /// A dependency it needs is pinned and has an upgrade waiting.
    case dependencyPinned(String)
    /// A dependency `brew upgrade` would also upgrade is held by skip-this-
    /// version or the bump rule.
    case dependencyHeldByRules(String)
    /// brew's installed-dependents check would also upgrade this package
    /// (a dependent, or a package reached through one), and skip-this-
    /// version or the bump rule holds it.
    case dependentHeldByRules(String)
    /// brew's installed-dependents check would go on to upgrade (or
    /// rebuild) this dependent, and it has no bottle.
    case dependentCompiles(package: String, dependent: String)
    /// The cask's app is running (and "Don't quit running apps" is off).
    case appRunning(String)
    /// 0.9.12: an input-hook app (dictation, shortcut or key-remapping tool)
    /// is running. An unattended run never quits it, and never replaces it
    /// while it runs, whatever "Don't quit running apps" says.
    case inputHookRunning(String)
    /// A cask whose apps brew didn't list, with "Don't quit running apps" off.
    case appUnknown
    /// Tankard's own cask: that update stays with brew.
    case tankardItself
    /// 0.6: the user skipped exactly this version.
    case versionSkipped(String)
    /// Wait before upgrading: this version is held until then.
    case waiting(Date)
    /// 0.6: the bump rule leaves it out ("major", or "unknown" when the
    /// versions can't be compared).
    case bumpRule(from: String, to: String, bump: String)
    /// 0.8: the user chose "App updates itself" for this cask.
    case appUpdatesItself
    /// 0.8.3: a pkg (or sudo installer) cask: brew would ask for the
    /// administrator password, and an automatic run never asks.
    case needsPassword
    /// 0.8.4: another brew (Terminal's) held brew's lock longer than the
    /// lock wait allows. Not a failure: the next run tries again.
    case homebrewBusy
    /// 0.8.4: Tankard quit (through the quit guard) before this step ran or
    /// finished. The interrupted slot runs again at the next launch.
    case quit
    /// The run reached its end time before this package's turn.
    case endTime
    /// Stop Now ended the automatic run. The package underway may have
    /// finished; later packages wait for the next run.
    case stopNow
    /// 0.8.4: brew.env sets a password helper that isn't Tankard's (the
    /// path), or clears HOMEBREW_NO_SUDO (nil: no foreign helper). Either
    /// one alone is enough: a sudo-capable cask step is skipped, never run
    /// unattended. Checked right before each such step; formulae are
    /// unaffected.
    case foreignAskpass(String?)
    /// 0.8.5: the step ran past auto-update's time limit and was stopped
    /// (brew undoes the unfinished step). The next run tries again.
    case timedOut
    /// 0.8.5: the Mac went to sleep during the step and it failed: not
    /// counted as a failure. The next run tries again.
    case slept
    /// 0.9.8: the new version needs another OS (Linux); `brew upgrade`
    /// would fail every cycle. Pin it to hide it.
    case unsupportedPlatform(String)
    /// 0.9.8: a dependency `brew upgrade` would upgrade too needs another OS.
    case dependencyUnsupportedPlatform(String)
    /// 0.9.12: a connection-critical cask (class A or B) while any remote
    /// peer is connected (SSH included), or while the probe can't be read.
    /// Not a failure: the next run tries again.
    case remoteSessionConnected
    /// 0.9.12: the same cask kinds, because the remote check itself failed
    /// (netstat unreadable): nothing is known, so an unattended run waits.
    case remoteCheckFailed

    public var text: String {
        switch self {
        case .pinned: return String(localized: "pinned")
        case .compiles: return String(localized: "no bottle, would compile from source")
        case .dependencyCompiles(let d): return String(localized: "its dependency \(d) would compile from source")
        case .dependencyPinned(let d): return String(localized: "its dependency \(d) is pinned")
        case .dependencyHeldByRules(let d): return String(localized: "its dependency \(d) is held by the upgrade rules")
        case .dependentHeldByRules(let d): return String(localized: "upgrading it would also upgrade \(d), which is held by the upgrade rules")
        case .unsupportedPlatform(let os): return String(localized: "the new version no longer supports macOS (it needs \(os))")
        case .dependencyUnsupportedPlatform(let d): return String(localized: "its dependency \(d) no longer supports macOS (its new version needs Linux)")
        case .dependentCompiles(let p, let d): return String(localized: "upgrading \(p) would need \(d) rebuilt from source; upgrade by hand")
        case .appRunning(let a): return String(localized: "\(a) is running")
        case .inputHookRunning(let a): return String(localized: "\(a) is running and watches the keyboard, so an automatic run leaves it alone; close it and the next run upgrades it")
        case .appUnknown: return String(localized: "couldn't tell whether its app is running; upgrade it by hand")
        case .tankardItself: return String(localized: "Tankard updates itself through brew")
        case .versionSkipped(let v): return String(localized: "you chose to skip \(v)")
        case .waiting(let until): return String(localized: "waiting until \(WaitText.day(until))")
        case .remoteSessionConnected: return String(localized: "a remote session is connected")
        case .remoteCheckFailed: return String(localized: "couldn't check for remote sessions")
        case .appUpdatesItself: return String(localized: "set to update itself")
        case .needsPassword: return String(localized: "needs your administrator password; upgrade it by hand")
        case .homebrewBusy: return String(localized: "Homebrew was busy")
        case .timedOut: return String(localized: "took too long and was stopped; the next automatic run tries again")
        case .slept: return String(localized: "interrupted by sleep; the next automatic run tries again")
        case .quit: return String(localized: "Tankard quit; the next automatic run upgrades it")
        case .stopNow: return String(localized: "Stop Now; the next automatic run upgrades it")
        case .endTime: return String(localized: "the end time was reached; the next automatic run upgrades it")
        case .foreignAskpass(_?): return String(localized: "your Homebrew settings use a different password program; upgrade it by hand")
        case .foreignAskpass(nil): return String(localized: "your Homebrew settings allow password prompts here; upgrade it by hand")
        case .bumpRule(let a, let b, let bump):
            if bump == VersionBump.unknown.title {
                return String(localized: "\(a) → \(b): versions can't be compared, so only \"All versions\" upgrades it; upgrade by hand")
            }
            return String(localized: "\(a) → \(b): \(bump) version; upgrade by hand")
        }
    }
}

public struct AutoUpdatePlan: Equatable, Sendable {
    public var run: [Package]
    public var skipped: [(package: Package, reason: AutoUpdateSkip)]

    public static func == (a: Self, b: Self) -> Bool {
        a.run == b.run && a.skipped.map(\.package) == b.skipped.map(\.package) && a.skipped.map(\.reason) == b.skipped.map(\.reason)
    }
}

/// 0.9.12: what an unattended run's full remote probe said.
public enum AutoRemoteState: Equatable, Sendable {
    case clear
    case connected
    /// netstat couldn't be read: nothing is known.
    case unreadable

    /// The skip for a connection-critical cask, nil when the way is clear.
    public var skip: AutoUpdateSkip? {
        switch self {
        case .clear: return nil
        case .connected: return .remoteSessionConnected
        case .unreadable: return .remoteCheckFailed
        }
    }
}

/// Safe mode: what an automatic run upgrades and what it leaves out. Pure.
public enum AutoUpdateSafeMode {
    /// Tankard's own cask token.
    public static let tankardCask = "tankard"

    /// 0.8.3: an automatic run's environment: whatever brew.env or the
    /// caller set, no SUDO_ASKPASS and HOMEBREW_NO_SUDO=1.
    public static func unattended(_ env: [String: String]) -> [String: String] {
        var e = env.merging(AdminPassword.unattendedEnvironment) { $1 }
        e[Askpass.askpassKey] = nil
        e[Askpass.contextKey] = nil
        return e
    }

    public static func isTankard(_ p: Package) -> Bool {
        p.kind == .cask && (p.name == tankardCask || p.fullName.hasSuffix("/" + tankardCask))
    }

    /// The running app of a cask, by installed path or by the bundle id its
    /// uninstall stanza quits. The app's file name ("Cursor.app") as text.
    public static func runningApp(_ p: Package, running: [RunningApp], resolved: [String] = []) -> String? {
        let paths = Set((p.appPaths ?? []).map { ($0 as NSString).standardizingPath })
        let ids = p.quitBundleIDs ?? []
        for app in running {
            if let path = app.path.map({ ($0 as NSString).standardizingPath }), paths.contains(path) {
                return (path as NSString).lastPathComponent
            }
            if let id = app.bundleID, quits(ids, id, resolved: resolved) {
                return app.path.map { ($0 as NSString).lastPathComponent } ?? id
            }
        }
        return nil
    }

    /// Whether a cask's `uninstall quit` IDs (exact, or ending in one `*`)
    /// name this bundle ID (`QuitID`), or it is one of `resolved`: the IDs
    /// read from the installed apps' Info.plist (0.9.12, input-hook casks,
    /// whose quit stanza may not name the app at all).
    static func quits(_ ids: [String], _ bundleID: String, resolved: [String] = []) -> Bool {
        ids.contains { QuitID.matches(pattern: $0, bundleID: bundleID) }
            || resolved.contains { $0.caseInsensitiveCompare(bundleID) == .orderedSame }
    }

    /// 0.9.12: the running apps of a cask, as the list gave them (what an
    /// input-hook cask's quit step is asked to close).
    public static func matchingRunningApps(_ p: Package, running: [RunningApp], resolved: [String] = []) -> [RunningApp] {
        let paths = Set((p.appPaths ?? []).map { ($0 as NSString).standardizingPath })
        let ids = p.quitBundleIDs ?? []
        return running.filter { app in
            (app.path.map { paths.contains(($0 as NSString).standardizingPath) } ?? false)
                || (app.bundleID.map { quits(ids, $0, resolved: resolved) } ?? false)
        }
    }

    /// `running` split by what `brew upgrade` does to the apps of this cask:
    /// it quits (and opens again) only what the cask's `uninstall quit:`
    /// names, and leaves every other app open on the old version. Most app
    /// casks name nothing. A cask whose stanza wasn't read, and an app with
    /// no bundle ID beside a stanza that quits something, count as closed:
    /// that note asks for the work to be saved.
    static func splitByBrewQuit(_ p: Package, running: [RunningApp]) -> (closed: [RunningApp], left: [RunningApp]) {
        guard let ids = p.quitBundleIDs else { return (running, []) }
        var closed: [RunningApp] = [], left: [RunningApp] = []
        for app in running {
            let quit = app.bundleID.map { quits(ids, $0) } ?? !ids.isEmpty
            if quit { closed.append(app) } else { left.append(app) }
        }
        return (closed, left)
    }

    /// 0.9.13: the running apps whose bundle ID the cask's `uninstall
    /// signal` stanza names (`signalBundleIDs`). Matching only: nothing in
    /// Tankard sends a signal. A running one means the cask's app is open
    /// though no path or quit ID found it (a pkg cask, as karabiner-elements).
    public static func matchingSignalApps(_ p: Package, running: [RunningApp]) -> [RunningApp] {
        let ids = p.signalBundleIDs ?? []
        return running.filter { app in app.bundleID.map { quits(ids, $0) } ?? false }
    }

    /// 0.9.4 (bug hunt R4): every running app of a cask (a cask can ship
    /// more than one), each once: its file name ("Cursor.app") and an
    /// identity (its standardized path, else its bundle id) that tells two
    /// apps of the same cask apart.
    public static func runningApps(_ p: Package, running: [RunningApp], resolved: [String] = []) -> [(name: String, identity: String)] {
        let paths = Set((p.appPaths ?? []).map { ($0 as NSString).standardizingPath })
        let ids = p.quitBundleIDs ?? []
        var seen = Set<String>()
        var out: [(name: String, identity: String)] = []
        for app in running {
            let path = app.path.map { ($0 as NSString).standardizingPath }
            let match = (path.map(paths.contains) ?? false) || (app.bundleID.map { quits(ids, $0, resolved: resolved) } ?? false)
            guard match, let identity = path ?? app.bundleID, seen.insert(identity).inserted else { continue }
            out.append((path.map { ($0 as NSString).lastPathComponent } ?? identity, identity))
        }
        return out
    }

    /// Every package with an upgrade waiting, split into run and skipped.
    /// Upgrade targets are what Upgrade all uses (`isUpgradeTarget`: not
    /// pinned; self-updating casks only when that setting lists them); a
    /// pinned upgrade shows in `skipped` so the log says why.
    ///
    /// `upgradesWhileOpen`: the per-app choice, in place of `dontQuitApps`.
    ///
    /// `only` (the hidden `autoUpdateOnly` test hook): when set, only
    /// packages named in it are considered; the rest are out of scope (not
    /// run, not listed as skipped). The dependency checks still see every
    /// installed package.
    public static func plan(_ packages: [Package], classifier: CompileClassifier, running: [RunningApp],
                            dontQuitApps: Bool, only: Set<String>? = nil,
                            rules: UpgradeRuleSnapshot = UpgradeRuleSnapshot(),
                            remote: AutoRemoteState = .clear, criticalTokens: Set<String> = [],
                            resolveBundleID: (String) -> String? = { _ in nil },
                            upgradesWhileOpen: ((Package) -> Bool)? = nil) -> AutoUpdatePlan {
        let graph = DependencyGraph(packages)
        var run: [Package] = []
        var skipped: [(Package, AutoUpdateSkip)] = []
        let outdated = packages.filter { p in p.upgradeAvailable && (only?.contains(p.name) ?? true) }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        func compiles(_ p: Package) -> Bool { classifier.upgradeMethod(p).compiles }
        for p in outdated {
            if p.isHeld { skipped.append((p, .pinned)); continue }
            if isTankard(p) { skipped.append((p, .tankardItself)); continue }
            // 0.9.8: the new version needs Linux: `brew upgrade` would fail on it every cycle.
            if p.upgradeUnsupportedHere { skipped.append((p, .unsupportedPlatform(p.upgradeNeedsOS ?? "another system"))); continue }
            // 0.9.1: a self-updating cask left to its app's own updater
            // ("Include self-updating apps" off, no "Homebrew updates it").
            // Recovered info versions keep its upgrade visible; it never runs here.
            if p.selfUpdateHeld == true { skipped.append((p, .appUpdatesItself)); continue }
            // 0.8.3: its installer runs with sudo: nobody is there to type the password.
            if AdminPassword.required(p) { skipped.append((p, .needsPassword)); continue }
            // 0.6: skip this version, then the bump rule.
            if let reason = rules.skipReason(p) { skipped.append((p, reason)); continue }
            // 0.9.12: unattended, nobody can answer a dropped connection:
            // class A and B casks wait while any remote peer is connected.
            if let reason = remote.skip, ConnectionCritical.classify(p, userTokens: criticalTokens) != nil {
                skipped.append((p, reason)); continue
            }
            // 0.9.12: an input-hook app that is open is never quit and never
            // replaced while open, "Don't quit running apps" or not.
            if p.kind == .cask, InputHookApps.isFlagged(cask: p.name, quitBundleIDs: p.quitBundleIDs) {
                if let reason = inputHookSkip(p, running: running, resolved: (p.appPaths ?? []).compactMap(resolveBundleID)) {
                    skipped.append((p, reason)); continue
                }
            }
            if p.kind == .formula {
                if compiles(p) { skipped.append((p, .compiles)); continue }
                if let reason = dependencyProblem(p, graph: graph, compiles: compiles, rules: rules) { skipped.append((p, reason)); continue }
                if let d = dependentThatCompiles(p, graph: graph, compiles: compiles) {
                    skipped.append((p, .dependentCompiles(package: p.name, dependent: d.name))); continue
                }
                // Brew's installed-dependents check would
                // also upgrade a dependent (or a package reached through
                // one) that skip-this-version or the bump rule holds.
                if let d = dependentHeldByRules(p, graph: graph, rules: rules) {
                    skipped.append((p, .dependentHeldByRules(d.name))); continue
                }
            } else if !(upgradesWhileOpen?(p) ?? dontQuitApps) {
                if p.appPaths == nil && p.quitBundleIDs == nil { skipped.append((p, .appUnknown)); continue }
                if let app = runningApp(p, running: running) { skipped.append((p, .appRunning(app))); continue }
            }
            guard p.isManualUpgradeTarget else { continue }
            run.append(p)
        }
        return AutoUpdatePlan(run: run, skipped: skipped.map { (package: $0.0, reason: $0.1) })
    }

    /// Why an input-hook app's cask must wait, or nil when its app is known
    /// not to run. The plan asks, and the step again right before brew: the
    /// app may have been opened since.
    static func inputHookSkip(_ p: Package, running: [RunningApp], resolved: [String]) -> AutoUpdateSkip? {
        if let app = runningApp(p, running: running, resolved: resolved) { return .inputHookRunning(app) }
        // 0.9.13 (K1): a process its `uninstall signal` stanza names.
        if let app = matchingSignalApps(p, running: running).first { return .inputHookRunning(app.bundleID ?? "?") }
        // 0.9.13 (K1): fail closed. Nothing found running proves
        // nothing when Tankard has no app to look for, or no ID to
        // know it by: left alone, as AppStore's step check does.
        if (p.appPaths ?? []).isEmpty || (resolved.isEmpty && (p.quitBundleIDs ?? []).isEmpty) { return .appUnknown }
        return nil
    }

    /// Names `brew upgrade <p>` may install or upgrade: the installed
    /// receipt plus, when known, the new formula version's declared
    /// dependencies. The receipt alone misses a dependency
    /// the new version added.
    static func upgradeRootNames(_ p: Package) -> [String] {
        UpgradeCompileGraph.rootNames(p)
    }

    /// Direct names to follow from one package in the upgrade closure.
    /// An outdated formula uses its new version's declared dependencies;
    /// every formula also follows its receipt, which is already recursive
    /// in a real report and is the only list older reports have.
    static func closureChildNames(_ p: Package) -> [String] {
        UpgradeCompileGraph.childNames(p)
    }

    /// The new version's dependency closure: every installed (or looked-up)
    /// formula reachable from `p`'s receipt and current declared deps, each
    /// followed through its own receipt and, when it would be upgraded, its
    /// own new declared deps. Unresolved names are those
    /// brew would have to install and that this plan has no package for.
    static func upgradeDependencyClosure(_ p: Package, graph: DependencyGraph) -> (packages: [Package], unresolved: [String]) {
        UpgradeCompileGraph.dependencyClosure(p, graph: graph)
    }

    /// Whether bringing `d` in for this upgrade would compile: an outdated
    /// install with no bottle, or a formula that is not installed yet and
    /// has no bottle for this Mac.
    static func dependencyNeedsSourceBuild(_ d: Package, compiles: (Package) -> Bool) -> Bool {
        UpgradeCompileGraph.dependencyNeedsSourceBuild(d, compiles: compiles)
    }

    /// Installed-or-looked-up formulae the closure still cannot name.
    public static func missingUpgradeDependencyNames(_ packages: [Package]) -> [String] {
        UpgradeCompileGraph.missingDependencyNames(packages)
    }

    /// `brew upgrade <p>` also upgrades p's outdated dependencies and
    /// installs dependencies the new version added. One that would compile,
    /// one that is pinned, or one the upgrade rules hold, keeps p out.
    static func dependencyProblem(_ p: Package, graph: DependencyGraph, compiles: (Package) -> Bool,
                                  rules: UpgradeRuleSnapshot = UpgradeRuleSnapshot()) -> AutoUpdateSkip? {
        let resolved = upgradeDependencyClosure(p, graph: graph)
        // Fail closed: a new dependency we could not look up may have no bottle.
        if let name = resolved.unresolved.first { return .dependencyCompiles(name) }
        let deps = resolved.packages.filter { $0.kind == .formula }
        if let d = deps.first(where: { dependencyNeedsSourceBuild($0, compiles: compiles) }) {
            return .dependencyCompiles(d.name)
        }
        if let d = deps.first(where: { $0.upgradeAvailable && $0.isHeld }) { return .dependencyPinned(d.name) }
        // 0.9.8: brew would upgrade it too and fail ("Linux is required").
        if let d = deps.first(where: \.upgradeUnsupportedHere) { return .dependencyUnsupportedPlatform(d.name) }
        if let d = chainHeldByRules(deps, rules: rules) { return .dependencyHeldByRules(d.name) }
        return nil
    }

    /// The first outdated dependency in the resolved closure that skip-this-
    /// version or the bump rule keeps out of an automatic run.
    static func chainHeldByRules(_ deps: [Package], rules: UpgradeRuleSnapshot) -> Package? {
        deps.first { $0.upgradeAvailable && rules.skipReason($0) != nil }
    }

    /// After an upgrade, brew's installed-dependents check upgrades the
    /// outdated dependents of what it upgraded (and their dependencies,
    /// and so on; pinned ones are left alone). The first one in that chain
    /// that skip-this-version or the bump rule holds, or nil. Direct holds
    /// on `p` itself, and holds on `p`'s own dependency closure, are
    /// reported by the caller before this walk.
    static func dependentHeldByRules(_ p: Package, graph: DependencyGraph, rules: UpgradeRuleSnapshot) -> Package? {
        var seen: Set<String> = [p.id]
        var queue = [p]
        while !queue.isEmpty {
            let x = queue.removeFirst()
            for y in upgradeChainNeighbors(x, graph: graph) where seen.insert(y.id).inserted {
                if rules.skipReason(y) != nil { return y }
                queue.append(y)
            }
        }
        return nil
    }

    /// Formulae `brew upgrade` may also upgrade from `x`: its receipt
    /// dependencies, the new version's declared dependencies when `x` is
    /// outdated, and installed dependents. Pinned and current packages
    /// are left out: brew does not upgrade them.
    static func upgradeChainNeighbors(_ x: Package, graph: DependencyGraph) -> [Package] {
        UpgradeCompileGraph.chainNeighbors(x, graph: graph)
    }

    /// After an upgrade, brew's installed-dependents check upgrades the
    /// outdated dependents of what it upgraded (and their dependencies,
    /// and so on; pinned ones are left alone). The first one in that chain
    /// that would compile, or nil. When there is one, safe mode skips p:
    /// turning brew's check off instead (HOMEBREW_NO_INSTALLED_DEPENDENTS_CHECK)
    /// could leave that dependent linked against the removed old keg's
    /// library after a library bump, breaking it overnight. p stays in the
    /// Upgrades list to upgrade by hand.
    static func dependentThatCompiles(_ p: Package, graph: DependencyGraph, compiles: (Package) -> Bool) -> Package? {
        UpgradeCompileGraph.dependentThatCompiles(p, graph: graph, compiles: compiles)
    }

    /// The environment for an automatic run's commands, on top of brew's
    /// usual one. Never asks (no TTY anyway), no auto-update (the run did
    /// `brew update` first), and never quits an app: casks always get
    /// HOMEBREW_NO_UPGRADE_QUIT_CASKS=1, so an app opened after the plan was
    /// made keeps running too.
    /// brew's installed-dependents check always stays on.
    public static func environment(for p: Package) -> [String: String] {
        var env = ["HOMEBREW_NO_AUTO_UPDATE": "1", "HOMEBREW_NO_ASK": "1"]
        if p.kind == .cask { env[InsightSettings.noQuitKey] = "1" }
        return env
    }

    /// The lines Settings shows: exactly what safe mode does.
    public static let rules: [String] = [
        String(localized: "Runs brew update first, then upgrades one package at a time through Tankard's queue."),
        String(localized: "Bottles only: a formula with no bottle, or one whose upgrade would also upgrade a dependency that has none, is skipped. So is a formula whose upgrade would make brew upgrade or rebuild an installed dependent that has none: it stays in Upgrades to upgrade by hand."),
        String(localized: "Pinned packages are skipped, and so are packages whose dependencies are pinned."),
        String(localized: "Never quits an app: a cask whose app is running is skipped, unless \"Don't quit running apps\" is on (then it upgrades and the new version opens next time)."),
        String(localized: "An app that watches your keyboard (a dictation, launcher or key-remapping app) is never upgraded while it is open, even with \"Don't quit running apps\" on."),
        String(localized: "While anyone is connected to this Mac from elsewhere (SSH or Screen Sharing), or that can't be checked, Tailscale, VPN and remote-desktop apps wait for the next run."),
        String(localized: "Self-updating apps are included only when \"Include self-updating apps\" is on, or when you chose \"Homebrew updates it\" for that app; never when you chose \"App updates itself\"."),
        String(localized: "Tankard itself is never upgraded automatically: use brew upgrade --cask tankard."),
    ]
}

// MARK: settings

/// v0.5 settings, in the same UserDefaults as `AppSettings`. Every
/// setting ignores a write of the value it already has (no notification,
/// no defaults write), as 0.3.1 did for showMenuBarIcon: a Toggle, Picker
/// or DatePicker that writes back an unchanged value must not invalidate
/// anything.
@Observable @MainActor
public final class AutoUpdateSettings {
    enum Key {
        static let enabled = "autoUpdateEnabled"
        static let frequency = "autoUpdateFrequency"
        static let hour = "autoUpdateHour"
        static let minute = "autoUpdateMinute"
        static let weekday = "autoUpdateWeekday"
        static let end = "autoUpdateEnd"
        static let summarySeen = "autoUpdateSummarySeen"
        static let since = "autoUpdateScheduleSince"
        static let lastRun = "autoUpdateLastRun"
        static let dryRun = "autoUpdateDryRun"
        static let only = "autoUpdateOnly"
    }

    @ObservationIgnored public let defaults: UserDefaults
    @ObservationIgnored let now: @Sendable () -> Date

    /// Off by default.
    public var enabled: Bool {
        get { access(keyPath: \.enabled); return _enabled }
        set {
            guard newValue != _enabled else { return }
            withMutation(keyPath: \.enabled) { _enabled = newValue }
            defaults.set(newValue, forKey: Key.enabled)
            // Turning it on never runs a slot that has already passed.
            if newValue { since = now() }
        }
    }
    @ObservationIgnored private var _enabled: Bool

    public var frequency: AutoUpdateFrequency {
        get { access(keyPath: \.frequency); return _frequency }
        set {
            guard newValue != _frequency else { return }
            withMutation(keyPath: \.frequency) { _frequency = newValue }
            defaults.set(newValue.rawValue, forKey: Key.frequency)
            scheduleChanged()
        }
    }
    @ObservationIgnored private var _frequency: AutoUpdateFrequency

    /// 0–23. Default 3 (03:00).
    public var hour: Int {
        get { access(keyPath: \.hour); return _hour }
        set {
            let v = min(max(newValue, 0), 23)
            guard v != _hour else { return }
            withMutation(keyPath: \.hour) { _hour = v }
            defaults.set(v, forKey: Key.hour)
            scheduleChanged()
        }
    }
    @ObservationIgnored private var _hour: Int

    public var minute: Int {
        get { access(keyPath: \.minute); return _minute }
        set {
            let v = min(max(newValue, 0), 59)
            guard v != _minute else { return }
            withMutation(keyPath: \.minute) { _minute = v }
            defaults.set(v, forKey: Key.minute)
            scheduleChanged()
        }
    }
    @ObservationIgnored private var _minute: Int

    /// 1 = Sunday … 7 = Saturday. Default 1.
    public var weekday: Int {
        get { access(keyPath: \.weekday); return _weekday }
        set {
            let v = min(max(newValue, 1), 7)
            guard v != _weekday else { return }
            withMutation(keyPath: \.weekday) { _weekday = v }
            defaults.set(v, forKey: Key.weekday)
            scheduleChanged()
        }
    }
    @ObservationIgnored private var _weekday: Int

    /// When upgrading stops, in minutes after midnight; nil (the default):
    /// no end. A slot the old end time had closed stays closed.
    public var end: Int? {
        get { access(keyPath: \.end); return _end }
        set {
            let v = newValue.map { min(max($0, 0), 24 * 60 - 1) }
            guard v != _end else { return }
            let t = now()
            let old = schedule
            let closed = old.end(ofSlot: old.latestSlot(atOrBefore: t)).map { $0 <= t } ?? false
            withMutation(keyPath: \.end) { _end = v }
            if let v { defaults.set(v, forKey: Key.end) } else { defaults.removeObject(forKey: Key.end) }
            if closed { scheduleChanged() }
        }
    }
    @ObservationIgnored private var _end: Int?

    /// Runs up to this one's start were in a summary the user closed.
    public var summarySeen: Date? {
        get { access(keyPath: \.summarySeen); return _summarySeen }
        set {
            guard newValue != _summarySeen else { return }
            withMutation(keyPath: \.summarySeen) { _summarySeen = newValue }
            defaults.set(newValue, forKey: Key.summarySeen)
        }
    }
    @ObservationIgnored private var _summarySeen: Date?

    /// When the current schedule took effect: slots before it never run.
    public var since: Date? {
        get { access(keyPath: \.since); return _since }
        set {
            guard newValue != _since else { return }
            withMutation(keyPath: \.since) { _since = newValue }
            defaults.set(newValue, forKey: Key.since)
        }
    }
    @ObservationIgnored private var _since: Date?

    /// When the last automatic run started (one run per slot).
    public var lastRun: Date? {
        get { access(keyPath: \.lastRun); return _lastRun }
        set {
            guard newValue != _lastRun else { return }
            withMutation(keyPath: \.lastRun) { _lastRun = newValue }
            defaults.set(newValue, forKey: Key.lastRun)
        }
    }
    @ObservationIgnored private var _lastRun: Date?

    /// Hidden test hook (`defaults write net.mindtricks.tankard
    /// autoUpdateDryRun -bool true`): a due run plans and logs what it would
    /// do, and runs no brew command at all, not even `brew update`.
    public var dryRun: Bool {
        get { access(keyPath: \.dryRun); return _dryRun }
        set {
            guard newValue != _dryRun else { return }
            withMutation(keyPath: \.dryRun) { _dryRun = newValue }
            defaults.set(newValue, forKey: Key.dryRun)
        }
    }
    @ObservationIgnored private var _dryRun: Bool

    /// Hidden test hook (`defaults write net.mindtricks.tankard
    /// autoUpdateOnly -array xz`): when set, a run considers only the
    /// formulae and casks named here; everything else is out of scope.
    /// Read at each run, no UI.
    public var only: Set<String>? {
        guard let names = defaults.array(forKey: Key.only) as? [String] else { return nil }
        return Set(names)
    }

    public var schedule: AutoUpdateSchedule {
        AutoUpdateSchedule(frequency: frequency, hour: hour, minute: minute, weekday: weekday, end: end)
    }

    private func scheduleChanged() {
        if _enabled { since = now() }
    }

    public init(defaults: UserDefaults = .standard, now: @escaping @Sendable () -> Date = { Date() }) {
        self.defaults = defaults
        self.now = now
        _enabled = defaults.bool(forKey: Key.enabled)
        _frequency = AutoUpdateFrequency(rawValue: defaults.string(forKey: Key.frequency) ?? "") ?? .daily
        let s = AutoUpdateSchedule(frequency: .daily,
                                   hour: defaults.object(forKey: Key.hour) as? Int ?? 3,
                                   minute: defaults.integer(forKey: Key.minute),
                                   weekday: defaults.object(forKey: Key.weekday) as? Int ?? 1)
        _hour = s.hour
        _minute = s.minute
        _weekday = s.weekday
        _end = (defaults.object(forKey: Key.end) as? Int).map { min(max($0, 0), 24 * 60 - 1) }
        _summarySeen = defaults.object(forKey: Key.summarySeen) as? Date
        _since = defaults.object(forKey: Key.since) as? Date
        _lastRun = defaults.object(forKey: Key.lastRun) as? Date
        _dryRun = defaults.bool(forKey: Key.dryRun)
    }
}

// MARK: the log

/// One automatic run, as the Auto-update log shows it.
public struct AutoUpdateRun: Codable, Equatable, Identifiable, Sendable {
    public struct Item: Codable, Equatable, Sendable, Identifiable {
        public var id: String { name + "|" + detail }
        public var name: String
        public var isCask: Bool
        /// "5.8.3 → 5.8.4", a skip reason, or a failure.
        public var detail: String
        /// 0.8.5: skipped because the cask needs the administrator password
        /// (`AutoUpdateSkip.needsPassword`); the log offers Upgrade Now.
        /// nil otherwise and in logs from before 0.8.5.
        public var needsPassword: Bool?
        public init(name: String, isCask: Bool, detail: String, needsPassword: Bool? = nil) {
            self.name = name
            self.isCask = isCask
            self.detail = detail
            self.needsPassword = needsPassword
        }
    }

    public var id: UUID
    public var startedAt: Date
    public var finishedAt: Date?
    public var upgraded: [Item]
    public var skipped: [Item]
    public var failed: [Item]
    /// A problem with the run as a whole ("brew update failed …").
    public var note: String?
    public var dryRun: Bool
    /// 0.8.1: casks macOS's App Management permission blocked (nil in
    /// logs from before 0.8.1).
    public var appManagement: [String]?

    public init(id: UUID = UUID(), startedAt: Date, finishedAt: Date? = nil, upgraded: [Item] = [], skipped: [Item] = [],
                failed: [Item] = [], note: String? = nil, dryRun: Bool = false) {
        self.id = id
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.upgraded = upgraded
        self.skipped = skipped
        self.failed = failed
        self.note = note
        self.dryRun = dryRun
    }

    /// 0.9.12: the run as it may be kept: no credential in
    /// its note or an item's detail (brew's last line).
    public func masked() -> AutoUpdateRun {
        func m(_ items: [Item]) -> [Item] {
            items.map { var i = $0; i.detail = CredentialMask.text(i.detail); return i }
        }
        var r = self
        r.note = note.map { CredentialMask.text($0) }
        r.upgraded = m(upgraded)
        r.skipped = m(skipped)
        r.failed = m(failed)
        return r
    }

    /// 0.8.5: the casks skipped for the administrator password.
    public var passwordSkipped: [String] { skipped.filter { $0.needsPassword == true }.map(\.name) }

    /// "3 upgraded · 1 skipped · 1 failed", "Nothing to upgrade",
    /// "Dry run: 3 would upgrade".
    public var summary: String {
        if dryRun { return String(localized: "Dry run: \(upgraded.count) would upgrade") + (skipped.isEmpty ? "" : " · " + String(localized: "\(skipped.count) skipped")) }
        if upgraded.isEmpty && skipped.isEmpty && failed.isEmpty { return note == nil ? String(localized: "Nothing to upgrade") : String(localized: "Didn't run") }
        var parts: [String] = []
        if !upgraded.isEmpty { parts.append(String(localized: "\(upgraded.count) upgraded")) }
        if !skipped.isEmpty { parts.append(String(localized: "\(skipped.count) skipped")) }
        if !failed.isEmpty { parts.append(String(localized: "\(failed.count) failed")) }
        if upgraded.isEmpty && failed.isEmpty { parts.insert(String(localized: "Nothing upgraded"), at: 0) }
        return parts.joined(separator: " · ")
    }

    /// The notification, or nil when there is nothing worth one (nothing
    /// upgraded or failed).
    public var notification: UpgradeNotificationDiff.Message? {
        guard !dryRun, !(upgraded.isEmpty && failed.isEmpty && note == nil) else { return nil }
        let n = upgraded.count
        let title = n > 0 ? (String(localized: "Tankard upgraded \(n) packages", bundle: L10n.bundle))
            : (failed.isEmpty ? String(localized: "Auto-update didn't run") : String(localized: "Auto-update failed"))
        var lines: [String] = []
        if n > 0 {
            let names = upgraded.map(\.name)
            lines.append(names.prefix(4).joined(separator: ", ") + (names.count > 4 ? String(localized: " and \(names.count - 4) more") : ""))
        }
        if !failed.isEmpty { lines.append(String(localized: "Failed: ") + failed.map(\.name).prefix(3).joined(separator: ", ")) }
        if !(appManagement ?? []).isEmpty {
            lines.append(String(localized: "macOS blocked changing apps: allow Tankard in Privacy & Security → App Management, then relaunch it."))
        }
        if !skipped.isEmpty { lines.append(String(localized: "\(skipped.count) skipped (see the Auto-update log)")) }
        if let note, n == 0, failed.isEmpty { lines.append(note) }
        // 0.9.12: never a credential in a notification.
        return UpgradeNotificationDiff.Message(title: title, body: CredentialMask.text(lines.joined(separator: "\n")),
                                               newKeys: ["auto-update@\(id.uuidString)"], kind: .autoUpdate)
    }
}

/// The last runs, newest first, kept in
/// ~/Library/Application Support/net.mindtricks.tankard/auto-update-log.json.
@Observable @MainActor
public final class AutoUpdateLog {
    public nonisolated static let maxRuns = 20

    public private(set) var runs: [AutoUpdateRun]
    @ObservationIgnored public let url: URL?

    public nonisolated static var defaultURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent(AppPaths.bundleID, isDirectory: true).appendingPathComponent("auto-update-log.json")
    }

    /// `url` nil: memory only (tests, demo).
    /// The file was there and unreadable at launch, or a corrupt file
    /// could not be set aside.
    @ObservationIgnored fileprivate var readFailed = false

    public init(url: URL?) {
        self.url = url
        let r: (runs: [AutoUpdateRun], readFailed: Bool) = url.map(Self.load) ?? ([], false)
        let loaded = r.runs
        readFailed = r.readFailed
        // 0.9.12: a log written before masking is masked in memory; the
        // next save (a record or clear) writes it without the credentials.
        // Rework 2: never written at load.
        runs = loaded.map { $0.masked() }
    }

    public var latest: AutoUpdateRun? { runs.first }

    public func record(_ run: AutoUpdateRun) {
        let run = run.masked()
        var list = runs.filter { $0.id != run.id }
        list.insert(run, at: 0)
        runs = Array(list.prefix(Self.maxRuns))
        save()
    }

    /// Demo: show these runs without saving.
    public func seed(_ list: [AutoUpdateRun]) {
        runs = Array(list.sorted { $0.startedAt > $1.startedAt }.prefix(Self.maxRuns))
    }

    public func clear() {
        guard !runs.isEmpty else { return }
        runs = []
        save()
    }

    nonisolated static func load(_ url: URL) -> (runs: [AutoUpdateRun], readFailed: Bool) {
        // 0.8.5 (M2): run by run; a file it can't decode is set aside first.
        // A file it can't read at all is flagged.
        let r = SafeJSONList.load(AutoUpdateRun.self, from: url)
        return (Array(r.items.prefix(maxRuns)), r.readFailed)
    }

    private func save() {
        guard let url else { return }
        // As HistoryLog.save, for a log that could not be read at launch
        // or a corrupt file that could not be set aside.
        if readFailed {
            guard let disk = SafeJSONList.recover(AutoUpdateRun.self, from: url) else { return }
            readFailed = false
            let known = Set(runs.map(\.id))
            let merged = runs + disk.filter { !known.contains($0.id) }.map { $0.masked() }
            runs = Array(merged.sorted { $0.startedAt > $1.startedAt }.prefix(Self.maxRuns))
        }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? StatusReport.jsonEncoder().encode(runs).write(to: url, options: .atomic)
    }
}

/// "Last auto-update: today 03:12 · 4 upgraded".
public enum AutoUpdateText {
    public static func lastLine(_ run: AutoUpdateRun?, now: Date, calendar: Calendar = .current) -> String? {
        guard let run else { return nil }
        return String(localized: "Last auto-update: \(when(run.startedAt, now: now, calendar: calendar)) · \(run.summary)")
    }

    /// "today 3:04 AM", "yesterday 15:04", "16. Nov., 06:04". 0.8.6 (UI
    /// details L2): in the locale's style (the calendar's locale, else the
    /// user's), as History writes times; it was always en_US_POSIX "d MMM
    /// HH:mm" (an English month in German, 24-hour beside History's 12).
    public static func when(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        let locale = calendar.locale ?? .current
        var timeStyle = Date.FormatStyle(date: .omitted, time: .shortened, locale: locale, calendar: calendar)
        timeStyle.timeZone = calendar.timeZone
        let time = date.formatted(timeStyle)
        if calendar.isDate(date, inSameDayAs: now) { return String(localized: "today \(time)") }
        if let t = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(date, inSameDayAs: t) { return String(localized: "tomorrow \(time)") }
        if let y = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: y) { return String(localized: "yesterday \(time)") }
        var full = Date.FormatStyle(locale: locale, calendar: calendar).day().month(.abbreviated).hour().minute()
        full.timeZone = calendar.timeZone
        return date.formatted(full)
    }

    /// The Settings line under the schedule.
    public static func status(_ d: AutoUpdateDecision, now: Date, calendar: Calendar = .current) -> String {
        switch d {
        case .off: return String(localized: "Off")
        case .snoozed(let until): return snoozed(until: until, now: now, calendar: calendar)
        case .notDue(let next): return String(localized: "Next run: \(when(next, now: now, calendar: calendar))")
        case .run: return String(localized: "Due now")
        case .waiting(let w, _):
            switch w {
            case .startup: return String(localized: "Due: waiting a few minutes after launch")
            case .busy: return String(localized: "Due: waiting for brew to finish")
            case .onBattery: return String(localized: "Due: waiting for AC power")
            case .notIdle: return String(localized: "Due: waiting until the Mac is idle")
            }
        }
    }
}

// MARK: running it

/// Owns auto-update's settings, log and conditions, and runs one automatic
/// update. BackgroundChecker's timer asks it each tick.
@Observable @MainActor
public final class AutoUpdater {
    @ObservationIgnored public let settings: AutoUpdateSettings
    /// 0.6: skip this version, snooze, bump rules.
    @ObservationIgnored public let rules: UpgradeRulesSettings
    public let log: AutoUpdateLog
    /// Set by the app (IOKit, NSWorkspace). Defaults to never-AC.
    @ObservationIgnored public var conditions: AutoUpdateConditions
    @ObservationIgnored public var calendar: Calendar = .autoupdatingCurrent
    /// A run in progress (no second one starts while true).
    public private(set) var isRunning = false
    /// "Auto-update: brew upgrade --formula homebrew/core/xz" while it runs.
    public private(set) var activity: String?
    /// 0.8.4: the upgrade step the run is on (the quit guard's alert), nil
    /// outside the upgrade steps (brew update, the downloads, the re-read).
    public private(set) var step: AutoUpdateStep?
    /// The run is in its download/prefetch phase (`brew fetch`). The quit
    /// guard asks while this is true, as it does for an upgrade step.
    public private(set) var isDownloading = false
    /// How many packages the current download phase is fetching.
    public private(set) var downloadCount = 0
    /// 0.8.4: the quit guard stopped the run (QuitGuard.swift).
    @ObservationIgnored public private(set) var quitRequested = false
    /// Stop Now was clicked: safe phases cancel at once; an upgrade holds
    /// until the package finishes, then nothing further starts.
    public private(set) var stopNowRequested = false
    /// Stop Now is holding for the current upgrade to finish.
    public private(set) var finishingBeforeStop = false
    /// The queued id of the running upgrade step (Quit Now cancels it).
    @ObservationIgnored private var stepCommand: UUID?
    /// The queued id of the running `brew fetch` (Stop Now cancels it).
    @ObservationIgnored private var fetchCommand: UUID?
    /// 0.8.3: why automatic runs are paused (brew.env turns off brew's
    /// installed-dependents check), or nil. Updated by `checkPause` (each
    /// background tick and at the start of a run); Settings and the menu
    /// bar show it.
    public private(set) var pausedReason: String?
    /// The brew.env files to check, in bin/brew's order. Defaults to what
    /// the client read at launch (tests, demo); the app re-reads the real
    /// files each time, so an edit takes effect without a relaunch.
    @ObservationIgnored public var brewEnvFiles: @MainActor (BrewClient) -> [(String, [String: String])] = { $0.sources.brewEnvFiles }

    public init(settings: AutoUpdateSettings, log: AutoUpdateLog, conditions: AutoUpdateConditions = NeverConditions(),
                rules: UpgradeRulesSettings? = nil) {
        self.settings = settings
        self.rules = rules ?? UpgradeRulesSettings(defaults: settings.defaults)
        self.log = log
        self.conditions = conditions
        // The runs of a Tankard from before the summary are not news.
        // A log that can't be read now can hold some.
        if settings.summarySeen == nil { settings.summarySeen = log.latest?.startedAt ?? (log.readFailed ? Date() : .distantPast) }
    }

    /// 0.8.5: after a scheduled `brew update` that didn't finish (offline,
    /// brew busy, slept), the slot waits at least this long before trying again.
    public nonisolated static let quietRetry: TimeInterval = 15 * 60
    /// 0.8.5: the open slot doesn't run before this (memory only).
    @ObservationIgnored public internal(set) var retryNotBefore: Date?

    public func decide(store: AppStore, launchedAt: Date, now: Date) -> AutoUpdateDecision {
        if let r = retryNotBefore, r > now, settings.enabled, !rules.isSnoozed(now: now) {
            return .waiting(.busy, retry: r.timeIntervalSince(now))
        }
        return AutoUpdatePolicy.decide(enabled: settings.enabled, schedule: settings.schedule, since: settings.since,
                                lastRun: settings.lastRun, launchedAt: launchedAt, now: now,
                                onAC: conditions.onACPower(), idle: conditions.idleSeconds(),
                                busy: isRunning || store.isBusy || store.isRefreshing || store.homebrewState.needsWelcome
                                    || store.homebrewMutationsBlocked,
                                snoozed: rules.isSnoozed(now: now), snoozeEnds: rules.snoozeEnds,
                                calendar: calendar)
    }

    /// 0.8.3: safe mode relies on brew's installed-dependents check (see
    /// `dependentThatCompiles`). brew.env beats the environment Tankard
    /// passes (bin/brew exports it over the top), so a
    /// HOMEBREW_NO_INSTALLED_DEPENDENTS_CHECK there would turn the check off
    /// for automatic runs too. Then every automatic run is skipped until it
    /// is gone. Manual upgrades are unaffected. Returns the setting.
    @discardableResult
    public func checkPause(store: AppStore) -> EnvSetting? {
        guard let client = try? store.resolvedClient() else { return nil }
        let s = Self.dependentsCheckOff(brewEnvFiles(client))
        let reason = s == nil ? nil : Self.pausedText
        if pausedReason != reason { pausedReason = reason }
        return s
    }

    /// 0.8.4: the skip for a sudo-capable cask step when brew.env sets a
    /// password helper that isn't Tankard's, or clears HOMEBREW_NO_SUDO
    /// (either alone; read now, with `brewEnvFiles`); nil when it may run.
    func foreignAskpassSkip(store: AppStore) -> AutoUpdateSkip? {
        guard let client = try? store.resolvedClient() else { return nil }
        let files = brewEnvFiles(client)
        if let f = ForeignAskpass.detect(brewEnvFiles: files, own: store.deps.askpassHelper) {
            return .foreignAskpass(f.helper)
        }
        if EnvironmentSources.brewEnvSetting(Askpass.noSudoKey, files: files)?.value.isEmpty == true {
            return .foreignAskpass(nil)
        }
        return nil
    }

    /// 0.9.17: brew.env sets HOMEBREW_NO_UPGRADE_QUIT_CASKS to something
    /// brew reads as off (empty included). It beats the 1 Tankard passes, so
    /// brew would quit an open app whatever Tankard's setting says.
    func brewEnvQuitsApps(store: AppStore) -> Bool {
        guard let client = try? store.resolvedClient(),
              let s = EnvironmentSources.brewEnvSetting(InsightSettings.noQuitKey, files: brewEnvFiles(client)) else { return false }
        return !BrewBoolean.isSet(s.value)
    }

    /// The skip for a cask step brew would quit an open app for (see
    /// `brewEnvQuitsApps`), or whose app is set to Quit or Skip and was
    /// opened since the plan, looked at right before the step; nil when it may
    /// run. An input-hook app opened since is left alone whatever the settings.
    func quitsOpenAppSkip(_ p: Package, store: AppStore) -> AutoUpdateSkip? {
        if p.kind == .cask, InputHookApps.isFlagged(cask: p.name, quitBundleIDs: p.quitBundleIDs),
           let skip = AutoUpdateSafeMode.inputHookSkip(p, running: conditions.runningApps(), resolved: store.resolvedBundleIDs(p)) {
            return skip
        }
        guard p.kind == .cask, [.quit, .skip].contains(store.openAppPolicy(p)) || brewEnvQuitsApps(store: store) else { return nil }
        if p.appPaths == nil && p.quitBundleIDs == nil { return .appUnknown }
        return AutoUpdateSafeMode.runningApp(p, running: conditions.runningApps()).map(AutoUpdateSkip.appRunning)
    }

    /// 0.9.12: is anyone connected from elsewhere, by the FULL probe: every
    /// SSH and Screen Sharing peer, not `consoleDriven` (an interactive
    /// click may treat a plain SSH login as not driving the GUI; an
    /// unattended run never does). A fresh reading each call. An unreadable
    /// probe is its own state, and an unattended run waits on it too:
    /// skipping only postpones a cask to the next run, while a wrong
    /// "nobody" can cut off someone's only way in.
    func remoteState(store: AppStore) async -> AutoRemoteState {
        let probe = store.deps.autoRemoteProbe
        guard let session = await OffPool.run({ probe() }) else { return .unreadable }
        return session.isRemote ? .connected : .clear
    }

    public nonisolated static let dependentsCheckKey = "HOMEBREW_NO_INSTALLED_DEPENDENTS_CHECK"
    public static var pausedText: String {
        String(localized: "brew.env turns off brew's dependents check; automatic updates paused.")
    }

    /// The brew.env setting that turns the check off, by brew's own rules
    /// (file precedence; `boolean: true`, so "0", "false", "no", "off",
    /// "nil" and blank leave it on). nil: the check is on.
    public nonisolated static func dependentsCheckOff(_ files: [(String, [String: String])]) -> EnvSetting? {
        guard let s = EnvironmentSources.brewEnvSetting(dependentsCheckKey, files: files),
              BrewBoolean.isSet(s.value) else { return nil }
        return s
    }

    /// One automatic run: `brew update` and a re-read (the store's manual
    /// refresh, through the queue), the safe-mode plan, one `brew upgrade`
    /// per package through the queue, a re-read, the log and the
    /// notification. Returns the run (nil if one was already running).
    @discardableResult
    public func run(store: AppStore, notifier: UpgradeNotifying?, now: @escaping () -> Date = { Date() }) async -> AutoUpdateRun? {
        // 0.9.7 (round 3): not while the last session's install still runs.
        guard !isRunning, !store.lastSessionInstallBlocks else { return nil }
        isRunning = true
        quitRequested = false
        stopNowRequested = false
        finishingBeforeStop = false
        defer {
            isRunning = false
            activity = nil
            step = nil
            stepCommand = nil
            fetchCommand = nil
            finishingBeforeStop = false
            isDownloading = false
            downloadCount = 0
            runSlot = nil
        }
        let started = now()
        // The slot this run is for: a start time changed meanwhile doesn't move its end.
        runSlot = settings.schedule.latestSlot(atOrBefore: started, calendar: calendar)
        runStarted = started
        startedBeforeEnd = runEnd != nil
        // Recorded first, so a slot never runs twice, even if this one fails
        // (0.8.4: unless Tankard quits mid-run: see `stopForQuit`).
        let previousRun = settings.lastRun
        settings.lastRun = started
        var record = AutoUpdateRun(startedAt: started, dryRun: settings.dryRun)

        // 0.8.3: brew.env turned brew's dependents check off: skip the whole run.
        if let s = checkPause(store: store) {
            record.note = Self.pausedText
            let logFile = store.deps.logURL.map(LogFile.init)
            logFile?.append(["", "=== \(ISO8601DateFormatter().string(from: started)) auto-update (safe mode): skipped: "
                             + "\(Self.dependentsCheckKey)=\(s.value) in \(s.source) turns off brew's installed-dependents check"])
            logFile?.close()
            return finish(record, store: store, notifier: notifier, now: now)
        }

        if !settings.dryRun {
            activity = String(localized: "Auto-update: brew update")
            let bottlesBefore = store.report == nil ? nil : BottleAvailableNotificationDiff.keys(store.packages)
            // 0.8.5: a scheduled refresh (time limit, sleep, quiet failures).
            await store.refresh(.scheduled)
            if stopNowRequested {
                record.note = Self.stopNowText
                return finish(record, store: store, notifier: notifier, now: now)
            }
            if let quiet = store.lastScheduledUpdate?.quiet {
                // Offline, brew busy, slept or too slow: the slot stays open
                // and runs again once the wait below is over.
                record.note = quiet.text
                settings.lastRun = previousRun
                retryNotBefore = now().addingTimeInterval(max(quiet.retryAfter, Self.quietRetry))
                return finish(record, store: store, notifier: nil, now: now)
            }
            if let e = store.error {
                record.note = "\(e.title)" + (e.detail.isEmpty ? "" : ": \(e.detail.split(separator: "\n").last ?? "")")
                return finish(record, store: store, notifier: notifier, now: now)
            }
            // A bottle that appeared with this update is announced now, as
            // after Refresh or a background check: later it would already
            // look eligible. Recorded, so the re-read below won't repeat it.
            if store.report != nil { noteNewBottles(before: bottlesBefore, store: store, notifier: notifier) }
        }
        guard store.report != nil else {
            record.note = String(localized: "No Homebrew status to work from")
            return finish(record, store: store, notifier: notifier, now: now)
        }
        // 0.9.12: the probe runs only when a connection-critical cask is
        // waiting (no netstat otherwise).
        let criticalTokens = store.insights.settings.connectionCriticalTokens
        let criticalWaiting = store.packages.contains {
            $0.upgradeAvailable && (settings.only?.contains($0.name) ?? true)
                && ConnectionCritical.classify($0, userTokens: criticalTokens) != nil
        }
        // Look up any dependency the new formula versions
        // added that is not installed yet, so bottles-only can see whether
        // installing it would compile. Dry run runs no brew command.
        let planPackages = await packagesForPlan(store: store)
        let remote: AutoRemoteState = criticalWaiting ? await remoteState(store: store) : .clear
        let envQuits = brewEnvQuitsApps(store: store)
        let plan = AutoUpdateSafeMode.plan(planPackages, classifier: store.deps.classifier,
                                           running: conditions.runningApps(),
                                           dontQuitApps: store.insights.settings.dontQuitAppsDuringUpgrade
                                               && !envQuits,
                                           only: settings.only, rules: rules.snapshot,
                                           remote: remote,
                                           criticalTokens: criticalTokens,
                                           resolveBundleID: store.bundleIDResolver,
                                           upgradesWhileOpen: { !envQuits && store.upgradesWhileOpenUnattended($0) })
        record.skipped = plan.skipped.map {
            .init(name: $0.package.name, isCask: $0.package.kind == .cask, detail: $0.reason.text,
                  needsPassword: $0.reason == .needsPassword ? true : nil)
        }
        if settings.dryRun {
            record.upgraded = plan.run.map { .init(name: $0.name, isCask: $0.kind == .cask, detail: Self.versions($0)) }
            record.note = String(localized: "Dry run: no brew command ran")
            return finish(record, store: store, notifier: notifier, now: now)
        }

        let logFile = store.deps.logURL.map(LogFile.init)
        logFile?.append(["", "=== \(ISO8601DateFormatter().string(from: started)) auto-update (safe mode): "
                         + "\(plan.run.count) to upgrade, \(plan.skipped.count) skipped"])
        for s in plan.skipped { logFile?.append(["tankard: skipped \(s.package.name): \(s.reason.text)"]) }
        // Turning auto-update off or snoozing it stops further downloads
        // and upgrades. The command already underway finishes first.
        // Stop Now during brew update already returned above.
        if stopNowRequested {
            record.note = Self.stopNowText
            logFile?.close()
            return finish(record, store: store, notifier: notifier, now: now)
        }
        if let reason = stopReason(now: now()) {
            record.note = reason
            if reason == Self.endTimeText { noteEndTime(plan.run, in: &record, logFile: logFile) }
            logFile?.close()
            return finish(record, store: store, notifier: notifier, now: now)
        }
        // 0.7: a restore point before the run upgrades anything.
        if !plan.run.isEmpty { store.saveRestorePoint(.autoUpdate, upgrading: plan.run) }
        // 0.8.3: the downloads first, in parallel (quietly: the log only).
        let fetchTimedOut = await prefetch(plan.run, store: store, logFile: logFile, now: now)
        if stopNowRequested {
            record.note = Self.stopNowText
            logFile?.close()
            return finish(record, store: store, notifier: notifier, now: now)
        }
        if fetchTimedOut, !quitRequested { record.note = Self.fetchTimedOutText }
        // 0.8.4: a step that finds brew's lock held waits for it, as the
        // sheet's steps do; after one wait runs out, the rest don't wait again
        // (whatever holds it is long-running: one bounded wait per run).
        var lockWait = store.deps.lockWait
        // 0.9.4 (bug hunt R5): the package ID of each `record.upgraded`
        // item, in order: reconciliation compares packages, not short names
        // (a formula and a cask can share one).
        var upgradedIDs: [String] = []
        var upgradedApps: [(package: Package, at: Date)] = []
        for (n, p) in plan.run.enumerated() {
            if mayStartNothing(&record, now: now) { break }
            // 0.8.4: brew.env read again right before each sudo-capable cask
            // step: a foreign password helper, or HOMEBREW_NO_SUDO cleared
            // there, means the step is skipped, never run unattended.
            if AdminPassword.mayNeedSudo(BrewCommands.upgradeArguments(for: p)), let skip = foreignAskpassSkip(store: store) {
                record.skipped.append(.init(name: p.name, isCask: p.kind == .cask, detail: skip.text))
                logFile?.append(["tankard: skipped \(p.name): \(skip.text)"])
                continue
            }
            // 0.9.17: an app opened since the plan, while brew.env makes brew quit it.
            if let skip = quitsOpenAppSkip(p, store: store) {
                record.skipped.append(.init(name: p.name, isCask: p.kind == .cask, detail: skip.text))
                logFile?.append(["tankard: skipped \(p.name): \(skip.text)"])
                continue
            }
            // 0.9.12: a connection-critical step looks again right before it
            // starts: a run can be long (downloads, lock waits), and someone
            // may have connected since the plan was made.
            if ConnectionCritical.classify(p, userTokens: criticalTokens) != nil, let skip = await remoteState(store: store).skip {
                record.skipped.append(.init(name: p.name, isCask: p.kind == .cask, detail: skip.text))
                logFile?.append(["tankard: skipped \(p.name): \(skip.text)"])
                continue
            }
            // The last thing before brew: the copy of the app, when its previous
            // version is kept. No copy, no upgrade.
            if let held = await store.keepCopyBeforeUpgrade(p) {
                record.skipped.append(.init(name: p.name, isCask: p.kind == .cask, detail: held))
                logFile?.append(["tankard: skipped \(p.name): \(held)"])
                continue
            }
            // Copying a large app takes a while: Stop Now, Quit or the end
            // time may have come meanwhile.
            if mayStartNothing(&record, now: now) { break }
            var item = AutoUpdateRun.Item(name: p.name, isCask: p.kind == .cask, detail: Self.versions(p))
            activity = String(localized: "Auto-update: upgrading \(p.name)")
            step = AutoUpdateStep(name: p.name, index: n + 1, total: plan.run.count)
            // Waiting for another brew must not start this one after the end time.
            var wait = lockWait
            if let end = runEnd { wait?.limit = min(lockWait?.limit ?? .zero, .seconds(max(0, end.timeIntervalSince(now())))) }
            let result = await runUpgrade(p, store: store, logFile: logFile, lockWait: wait)
            let (code, lines) = (result.code, result.lines)
            // Stopped after brew had moved the app away and not back.
            if code != 0, result.cancelled || result.slept, p.kind == .cask,
               let backup = CaskUpgradeAppBackupParser.leftover(in: lines, caskName: p.name) {
                let why = backup.warning(for: p.name)
                logFile?.append(["tankard: stopped \(p.name): \(why)"])
                record.failed.append(.init(name: p.name, isCask: true, detail: why))
            }
            // 0.8.5: sleep first: a step the Mac slept
            // through was interrupted by sleep, even if the limit fired too.
            else if result.slept && code != 0 && !quitRequested {
                logFile?.append(["tankard: skipped \(p.name): \(AutoUpdateSkip.slept.text)"])
                record.skipped.append(.init(name: p.name, isCask: p.kind == .cask, detail: AutoUpdateSkip.slept.text))
            } else if result.timedOut {
                logFile?.append(["tankard: stopped \(p.name): \(AutoUpdateSkip.timedOut.text)"])
                record.skipped.append(.init(name: p.name, isCask: p.kind == .cask, detail: AutoUpdateSkip.timedOut.text))
            } else if result.cancelled {
                if stopNowRequested {
                    logFile?.append(["tankard: stopped \(p.name): Stop Now"])
                    record.skipped.append(.init(name: p.name, isCask: p.kind == .cask, detail: AutoUpdateSkip.stopNow.text))
                } else {
                    // Quit Now: brew stopped and undid the step (not a failure).
                    logFile?.append(["tankard: stopped \(p.name): Tankard is quitting"])
                    record.skipped.append(.init(name: p.name, isCask: p.kind == .cask, detail: AutoUpdateSkip.quit.text))
                }
            } else if code == 0 {
                if result.waited { item.detail += " · " + String(localized: "waited for another Homebrew command") }
                record.upgraded.append(item)
                upgradedIDs.append(p.id)
                upgradedApps.append((p, now()))
            } else if BrewFailure.classify(lines) == .locked {
                // The lock wait ran out (or there was none): skipped, not failed.
                if result.waited { lockWait = nil }
                logFile?.append(["tankard: skipped \(p.name): \(AutoUpdateSkip.homebrewBusy.text)"])
                record.skipped.append(.init(name: p.name, isCask: p.kind == .cask, detail: AutoUpdateSkip.homebrewBusy.text))
            } else {
                // 0.8.4: brew's last line goes to the Auto-update log and the
                // notification: never with a URL's user:password.
                let tail = ProxySettings.maskText(lines.last { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? "")
                var why = SudoDetector.needsSudo(lines) ? String(localized: "needs administrator rights") : String(localized: "brew exited \(Int(code))") + (tail.isEmpty ? "" : ": \(tail)")
                // 0.8.1: no sheet here to explain it: say so in the log and
                // the notification, and explain again before the next
                // cask change the user makes.
                if p.kind == .cask, AppManagement.isPermissionBlock(lines) {
                    why = BrewFailureKind.appManagement.title
                    record.appManagement = (record.appManagement ?? []) + [p.name]
                    store.settings.appManagementExplained = false
                }
                if p.kind == .cask, let backup = CaskUpgradeAppBackupParser.leftover(in: lines, caskName: p.name) {
                    why = backup.warning(for: p.name)
                }
                record.failed.append(.init(name: p.name, isCask: p.kind == .cask, detail: why))
            }
        }
        step = nil
        // 0.9.4 (bug hunt R3): brew changed packages after the read on
        // screen began. Until a read started after this succeeds, an open
        // upgrade plan, an App Management handoff and Clean Up wait.
        if !plan.run.isEmpty { store.markStatusStale() }
        store.releaseKeptApps(plan.run)
        store.noteUpgradedApps(upgradedApps)
        if !(record.upgraded + record.failed).isEmpty { store.noteUpgradeRunForStorage(automatic: true) }
        if record.note == Self.endTimeText { noteEndTime(plan.run, in: &record, logFile: logFile) }
        if stopNowRequested {
            let done = Set((record.upgraded + record.failed + record.skipped).map(\.name))
            for p in plan.run where !done.contains(p.name) {
                record.skipped.append(.init(name: p.name, isCask: p.kind == .cask, detail: AutoUpdateSkip.stopNow.text))
            }
            record.note = Self.stopNowText
        }
        if quitRequested {
            // 0.8.4: quit mid-run. The steps not run are logged, the slot is
            // opened again (lastRun back to the run before), and the next
            // launch's scheduler runs it once its conditions hold, with a
            // fresh brew update and plan. No prompt at the next launch, no
            // re-read and no notification now: Tankard is quitting.
            let done = Set((record.upgraded + record.failed + record.skipped).map(\.name))
            for p in plan.run where !done.contains(p.name) {
                record.skipped.append(.init(name: p.name, isCask: p.kind == .cask, detail: AutoUpdateSkip.quit.text))
            }
            // Stop After Current on the last step left nothing undone: the slot ran.
            if record.skipped.contains(where: { $0.detail == AutoUpdateSkip.quit.text }) {
                record.note = String(localized: "Tankard quit during the run")
                logFile?.append(["tankard: Tankard quit during the run; the rest wait for the next automatic run"])
                settings.lastRun = previousRun
            }
            logFile?.close()
            return finish(record, store: store, notifier: nil, now: now)
        }
        logFile?.close()
        // Reconcile with what brew now says: an upgrade that "succeeded" but
        // is still outdated counts as failed.
        if !plan.run.isEmpty {
            // 0.9.4 (bug hunt R3): a read of its own, begun now: joining one
            // already running (begun before the last upgrade) read the old
            // versions, and a plan confirmed then ran against them.
            // 0.9.4 (bug hunt R4): only a read that succeeded can say an
            // upgrade is still outdated; a failed one leaves the old report,
            // which lists every package it upgraded as outdated.
            if await store.refreshAfterChange() {
                let still = Set(store.packages.filter(\.upgradeAvailable).map(\.id))
                promoteUpgraded(plan.run, still: still, in: &record, ids: &upgradedIDs, store: store)
                var done: [AutoUpdateRun.Item] = [], notDone: [AutoUpdateRun.Item] = []
                for (item, id) in zip(record.upgraded, upgradedIDs) {
                    if still.contains(id) { notDone.append(item) } else { done.append(item) }
                }
                record.upgraded = done
                record.failed += notDone.map { .init(name: $0.name, isCask: $0.isCask, detail: String(localized: "still outdated after brew upgrade")) }
            }
        }
        return finish(record, store: store, notifier: notifier, now: now)
    }

    /// Installed packages, plus `brew info` for formula dependencies an
    /// outdated upgrade's new version needs that are not installed. A
    /// failed lookup leaves the name unresolved, and the plan skips that
    /// upgrade (fail closed).
    private func packagesForPlan(store: AppStore) async -> [Package] {
        var packages = store.packages
        guard !settings.dryRun else { return packages }
        guard let client = try? store.resolvedClient(), let detection = store.report?.intelbrew else { return packages }
        let env = client.environment(for: detection, readOnly: true)
        let builder = CatalogBuilder(platform: client.platform, intelbrewMode: detection.detected)
        for _ in 0..<8 {
            let missing = AutoUpdateSafeMode.missingUpgradeDependencyNames(packages)
            guard !missing.isEmpty else { break }
            do {
                let info = try await client.info(missing, kind: .formula, env: env)
                let extras = info.formulae.map { builder.entry($0).asPackage() }
                guard !extras.isEmpty else { break }
                packages.append(contentsOf: extras)
            } catch {
                break
            }
        }
        return packages
    }

    /// The background check's rule: the banner always; a notification only
    /// with the setting on and a baseline from an earlier check.
    private func noteNewBottles(before: Set<String>?, store: AppStore, notifier: UpgradeNotifying?) {
        let news = store.newBottles(before: before)
        let post = store.settings.notifyNewUpgrades && store.settings.notifiedBottles != nil
        store.recordNewBottles(news, postTo: post ? notifier : nil)
    }

    /// Packages the run didn't get to, which brew upgraded with another one
    /// (as its dependency): upgraded, not skipped.
    private func promoteUpgraded(_ run: [Package], still: Set<String>, in record: inout AutoUpdateRun, ids: inout [String], store: AppStore) {
        let left = [AutoUpdateSkip.endTime.text, AutoUpdateSkip.stopNow.text]
        for p in run where !still.contains(p.id) {
            guard let now = store.packages.first(where: { $0.id == p.id }), now.installedVersion != p.installedVersion,
                  let i = record.skipped.firstIndex(where: { $0.name == p.name && $0.isCask == (p.kind == .cask) && left.contains($0.detail) })
            else { continue }
            record.skipped.remove(at: i)
            record.upgraded.append(.init(name: p.name, isCask: p.kind == .cask, detail: "\(p.installedVersion) → \(now.installedVersion)"))
            ids.append(p.id)
        }
    }

    /// The packages of `run` the end time left for the next run.
    private func noteEndTime(_ run: [Package], in record: inout AutoUpdateRun, logFile: LogFile?) {
        let done = Set((record.upgraded + record.failed + record.skipped).map { "\($0.isCask)|\($0.name)" })
        for p in run where !done.contains("\(p.kind == .cask)|\(p.name)") {
            record.skipped.append(.init(name: p.name, isCask: p.kind == .cask, detail: AutoUpdateSkip.endTime.text))
            logFile?.append(["tankard: skipped \(p.name): \(AutoUpdateSkip.endTime.text)"])
        }
    }

    private func finish(_ r: AutoUpdateRun, store: AppStore, notifier: UpgradeNotifying?, now: () -> Date) -> AutoUpdateRun {
        var r = r
        r.finishedAt = now()
        log.record(r)
        if let message = r.notification { notifier?.post(message) }
        return r
    }

    static func versions(_ p: Package) -> String { "\(p.installedVersion) → \(p.currentVersion ?? "?")" }

    public static var stopNowText: String {
        String(localized: "Stopped: Stop Now ended the automatic run")
    }

    /// Shown on the Auto-update log when prefetch `brew fetch` hit its
    /// time limit. Each upgrade still downloads what's missing itself.
    public static var fetchTimedOutText: String {
        String(localized: "The download took too long and was stopped; each upgrade downloads what's missing itself")
    }

    /// Stop Now for an in-flight automatic run. `brew update` and
    /// `brew fetch` cancel at once. An upgrade holds until the package
    /// finishes, then nothing further starts. A second click is a no-op.
    public func stopNow(store: AppStore) {
        guard isRunning, !stopNowRequested else { return }
        stopNowRequested = true
        if let id = store.scheduledUpdateCommand {
            store.queue.cancel(id)
            activity = String(localized: "Auto-update: stopping…")
            return
        }
        if let id = fetchCommand ?? (stepCommand == nil ? store.queue.runningID : nil) {
            store.queue.cancel(id)
            activity = String(localized: "Auto-update: stopping download…")
            return
        }
        if let id = stepCommand {
            finishingBeforeStop = true
            store.queue.cancel(id)
            if let name = step?.name {
                activity = String(localized: "Finishing \(name) before stopping…")
            } else {
                activity = String(localized: "Auto-update: stopping…")
            }
            return
        }
        activity = String(localized: "Auto-update: stopping…")
    }

    /// Stop Now has something to stop.
    public var canStopNow: Bool { isRunning && !stopNowRequested }

    /// The slot the run in progress is for, and when it started.
    @ObservationIgnored private var runSlot: Date?
    @ObservationIgnored private var runStarted: Date?
    /// It started in its slot's time. Decided once: an end moved earlier
    /// during the run, even before its start, still ends it.
    @ObservationIgnored private var startedBeforeEnd = false

    /// When the run in progress must stop, by the end time set now. nil: no
    /// end, or the run didn't start in its slot's time (the demo's).
    private var runEnd: Date? {
        guard let runSlot, let runStarted, let end = settings.schedule.end(ofSlot: runSlot, calendar: calendar) else { return nil }
        return startedBeforeEnd || runStarted < end ? end : nil
    }

    /// Stop Now, Quit or `stopReason`: no further upgrade starts. The first
    /// two and the reason go to the run's note as they always have.
    private func mayStartNothing(_ record: inout AutoUpdateRun, now: () -> Date) -> Bool {
        if stopNowRequested {
            record.note = Self.stopNowText
            return true
        }
        if let reason = stopReason(now: now()) {
            record.note = reason
            return true
        }
        return quitRequested
    }

    public static var endTimeText: String {
        String(localized: "Stopped: the end time was reached")
    }

    /// Why an in-flight automatic run should start no further downloads or
    /// upgrades, or nil. Disable and snooze both stop at the next safe
    /// boundary: the download or upgrade already running finishes.
    private func stopReason(now: Date) -> String? {
        if !settings.enabled {
            return String(localized: "Stopped: auto-update was turned off during the run")
        }
        if rules.isSnoozed(now: now) {
            return String(localized: "Stopped: auto-update was snoozed during the run")
        }
        if let end = runEnd, now >= end { return Self.endTimeText }
        return nil
    }

    /// 0.8.3: one `brew fetch` per kind with two or more packages (Prefetch.swift),
    /// through the queue, with safe mode's environment. A failure is only
    /// logged: each upgrade downloads what's missing itself. A hung fetch
    /// is stopped at `fetchTimeout` (the queue's cancel: SIGINT to brew's
    /// process group, then SIGTERM, then SIGKILL) so it cannot hold the
    /// automatic run. Returns whether any fetch hit that limit.
    private func prefetch(_ run: [Package], store: AppStore, logFile: LogFile?, now: () -> Date) async -> Bool {
        guard let client = try? store.resolvedClient(), let detection = store.report?.intelbrew else { return false }
        let concurrency = Prefetch.environment(store.brewSources)
        let env = client.environment(for: detection, readOnly: false)
            .merging(["HOMEBREW_NO_AUTO_UPDATE": "1", "HOMEBREW_NO_ASK": "1"]) { $1 }
            .merging(concurrency) { $1 }
        let steps = Prefetch.steps(.upgrade, run) { args in
            QueuedCommand(executable: client.installation.brewPath, arguments: args, environment: env,
                          display: BrewCommands.display(args, environment: concurrency))
        }
        guard !steps.isEmpty else { return false }
        isDownloading = true
        downloadCount = steps.reduce(0) { $0 + $1.targets.count }
        defer {
            isDownloading = false
            downloadCount = 0
        }
        var timedOut = false
        let queue = store.queue
        for step in steps {
            guard !stopNowRequested, !quitRequested, stopReason(now: now()) == nil else { return timedOut }
            // A download has changed nothing yet: it stops at the end time.
            // The end time is a time of day, so it also passes while the Mac sleeps.
            let left = runEnd.map { max(0, $0.timeIntervalSince(now())) + 1 }
            let timeout = fetchTimeoutOverride ?? Self.fetchTimeout
            activity = String(localized: "Auto-update: downloading \(step.targets.count) packages")
            logFile?.append(["$ \(step.command.display)"])
            let collector = OutputCollector()
            let flags = ScheduledRunFlags()
            let id = UUID()
            fetchCommand = id
            if stopNowRequested || quitRequested { store.queue.cancel(id) }
            let event: CommandEvent = await withCheckedContinuation { cont in
                store.queue.enqueue(step.command, id: id) { event in
                    switch event {
                    case .started:
                        flags.startTimer(timeout) { queue.cancel(id) }
                        if let left { flags.startTimer(left, continuous: true) { queue.cancel(id) } }
                    case .output(let d): collector.add(d)
                    case .finished, .cancelled, .failed, .skipped:
                        flags.finish()
                        cont.resume(returning: event)
                    default: break
                    }
                }
            }
            fetchCommand = nil
            logFile?.append(collector.lines())
            switch event {
            case .finished(let code):
                if code != 0 { logFile?.append(["tankard: brew fetch exited with status \(code); each upgrade downloads what's missing itself"]) }
            case .cancelled:
                if flags.timedOut, stopReason(now: now()) == Self.endTimeText {
                    logFile?.append(["tankard: brew fetch stopped: the end time was reached"])
                    return timedOut
                }
                if flags.timedOut, !stopNowRequested, !quitRequested {
                    timedOut = true
                    logFile?.append(["tankard: brew fetch took too long and was stopped; each upgrade downloads what's missing itself"])
                    continue
                }
                logFile?.append(["tankard: brew fetch stopped"])
                return timedOut
            default:
                logFile?.append(["tankard: could not run brew fetch"])
            }
        }
        return timedOut
    }

    /// 0.8.4: the quit guard's choice for a running automatic run. After
    /// Current: no step starts after the running one. Now: the running step
    /// is stopped too (its process group, as the sheet's Stop Now). A
    /// download (`brew fetch`) cancels at once on Quit Now, as Stop Now does.
    public func stopForQuit(_ choice: QuitChoice, queue: CommandQueue) {
        guard isRunning else { return }
        quitRequested = true
        if choice == .now {
            if let id = fetchCommand { queue.cancel(id) }
            if let id = stepCommand { queue.cancel(id) }
        }
    }

    struct StepResult {
        var code: Int32
        var lines: [String]
        /// It waited for brew's lock at least once.
        var waited = false
        /// Stopped (Quit Now) or cancelled before it ran.
        var cancelled = false
        /// 0.8.5: stopped by the step time limit.
        var timedOut = false
        /// 0.8.5: the Mac slept while it ran.
        var slept = false
    }

    /// 0.8.5: an automatic upgrade step is stopped after this long (from
    /// when brew starts; safe mode never compiles, so a step this long is
    /// stuck, usually on a network that went away).
    public nonisolated static let stepTimeout: TimeInterval = 60 * 60
    /// Tests shorten it.
    @ObservationIgnored public var stepTimeoutOverride: TimeInterval?
    /// An automatic run's `brew fetch` is stopped after this long (from
    /// when brew starts). A download this long is stuck, usually on a
    /// network that went away; each upgrade still downloads what's missing.
    public nonisolated static let fetchTimeout: TimeInterval = 60 * 60
    /// Tests shorten it.
    @ObservationIgnored public var fetchTimeoutOverride: TimeInterval?

    /// `brew upgrade` for one package through the queue (the same strict
    /// FIFO as every other brew command), with safe mode's environment.
    /// 0.8.4: with `lockWait`, a lock failure waits and runs again, as in
    /// the sheet; the wait goes to upgrade.log.
    private func runUpgrade(_ p: Package, store: AppStore, logFile: LogFile?, lockWait: BrewLockWait?) async -> StepResult {
        guard let client = try? store.resolvedClient(), let detection = store.report?.intelbrew else {
            return StepResult(code: -1, lines: ["brew not found"])
        }
        let args = BrewCommands.upgradeArguments(for: p)
        let keep = RollbackSettings.extraEnvironment(.upgrade, p, keep: store.restorePoints.settings.keepPreviousVersion)
        let extra = AutoUpdateSafeMode.environment(for: p).merging(keep) { $1 }
        // 0.8.3: never a password prompt unattended: no SUDO_ASKPASS, and
        // brew told not to run sudo at all (a SUDO_ASKPASS from brew.env
        // can't bring a dialog up either).
        let env = AutoUpdateSafeMode.unattended(client.environment(for: detection, readOnly: false).merging(extra) { $1 })
        let cmd = QueuedCommand(executable: client.installation.brewPath, arguments: args, environment: env,
                                display: BrewCommands.display(args, environment: extra.filter {
                                    $0.key == InsightSettings.noQuitKey || $0.key == RollbackSettings.noInstallCleanupKey
                                }))
        logFile?.append(["$ \(cmd.display)"])
        let capture = StepCapture()
        let id = UUID()
        stepCommand = id
        defer { stepCommand = nil }
        if stopNowRequested {
            finishingBeforeStop = true
            store.queue.cancel(id)
        }
        let name = p.name
        let flags = ScheduledRunFlags()
        let timeout = stepTimeoutOverride ?? Self.stepTimeout
        let queue = store.queue
        let sleeps = store.system.sleepCount
        let event: CommandEvent = await withCheckedContinuation { cont in
            store.queue.enqueue(cmd, id: id, lockWait: lockWait) { [weak self] event in
                switch event {
                case .started: flags.startTimer(timeout) { queue.cancel(id) }
                case .output(let d): capture.add(d)
                case .lockWait(let holder):
                    if let holder {
                        // The locked attempt's output, then the wait.
                        logFile?.append(capture.restart())
                        logFile?.append([holder.isEmpty ? "tankard: another Homebrew command holds brew's lock; waiting for it"
                                         : "tankard: another Homebrew command holds brew's lock (pid \(holder)); waiting for it"])
                        Task { @MainActor in self?.lockWaitChanged(waiting: true, for: name) }
                    } else {
                        logFile?.append(["tankard: brew's lock is free: running it again", "$ \(cmd.display)"])
                        Task { @MainActor in self?.lockWaitChanged(waiting: false, for: name) }
                    }
                case .stopProgress(.ended(let code, _)): flags.noteEnded(code)
                case .stopProgress: break
                case .finished, .cancelled, .failed, .skipped:
                    flags.finish()
                    cont.resume(returning: event)
                }
            }
        }
        let lines = capture.finish()
        logFile?.append(lines)
        var result: StepResult
        switch event {
        case .finished(let code):
            if code != 0 { logFile?.append(["tankard: brew exited with status \(code)"]) }
            result = StepResult(code: code, lines: lines)
        case .cancelled where flags.endedCode == 0:
            // A stop lets a running upgrade finish, and this one did.
            result = StepResult(code: 0, lines: lines)
        case .cancelled, .skipped:
            result = StepResult(code: -1, lines: lines, cancelled: true)
        case .failed(let message):
            logFile?.append(["tankard: could not run brew: \(message)"])
            result = StepResult(code: -1, lines: ["Couldn't run brew: \(message)"])
        default:
            result = StepResult(code: -1, lines: lines)
        }
        result.waited = capture.waited
        result.timedOut = flags.timedOut && result.code != 0
        result.slept = store.system.sleepCount != sleeps
        // A wait that ran out: the last attempt's output was the locked one.
        if result.waited, !result.cancelled, result.code != 0, lines.isEmpty { result.lines = capture.lockedLines }
        return result
    }

    private func lockWaitChanged(waiting: Bool, for name: String) {
        guard isRunning, step?.name == name else { return }
        activity = waiting ? String(localized: "Waiting for another Homebrew command to finish…")
            : String(localized: "Auto-update: upgrading \(name)")
    }
}

/// 0.8.4: where an automatic run is: "xz, 3 of 7".
public struct AutoUpdateStep: Equatable, Sendable {
    public var name: String
    public var index: Int
    public var total: Int
}

/// One automatic step's output, attempt by attempt (fed from the queue's thread).
final class StepCapture: @unchecked Sendable {
    private let lock = NSLock()
    private var collector = OutputCollector()
    private var _waited = false
    private var _locked: [String] = []

    func add(_ d: Data) { lock.withLock { collector }.add(d) }

    /// The attempt that found the lock: its lines (kept to classify a wait
    /// that runs out); the next attempt starts over.
    func restart() -> [String] {
        lock.withLock {
            let lines = collector.lines()
            collector = OutputCollector()
            _waited = true
            _locked = lines
            return lines
        }
    }

    func finish() -> [String] { lock.withLock { collector }.lines() }
    var waited: Bool { lock.withLock { _waited } }
    var lockedLines: [String] { lock.withLock { _locked } }
}
