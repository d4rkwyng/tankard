import Foundation
import TankardCore

// Says so when an app crashes in the day after its upgrade, and offers Put
// Back when Tankard kept the version before it.
//
// macOS writes a report for each crash to ~/Library/Logs/DiagnosticReports,
// named after the program and the time. Tankard reads those file names and
// nothing else: a report holds paths, names and memory. It looks only while
// an app was upgraded in the last day.

/// An app Tankard upgraded, watched for a crash.
public struct UpgradedApp: Codable, Equatable, Sendable, Identifiable {
    /// `Package.id`.
    public var id: String
    /// "Slack"
    public var name: String
    /// The program's name (CFBundleExecutable), which the report is named after.
    public var executable: String
    public var version: String
    public var upgradedAt: Date
    /// The first crash after the upgrade.
    public var crashedAt: Date?

    public init(id: String, name: String, executable: String, version: String, upgradedAt: Date, crashedAt: Date? = nil) {
        self.id = id
        self.name = name
        self.executable = executable
        self.version = version
        self.upgradedAt = upgradedAt
        self.crashedAt = crashedAt
    }
}

public enum CrashWatch {
    /// A crash later than this isn't put down to the upgrade.
    public static let window: TimeInterval = 24 * 3600
    /// A crash nobody dismissed is shown this long.
    public static let shownFor: TimeInterval = 7 * 24 * 3600
    /// Program names many apps share: a report under one says nothing about which.
    static let sharedNames: Set<String> = ["electron", "applet", "droplet", "java", "python", "launcher"]

    public static func canWatch(executable: String) -> Bool {
        !executable.isEmpty && !sharedNames.contains(executable.lowercased())
    }

    /// When `executable` crashed, from a report's file name:
    /// "Slack-2026-12-29-131804.ips" (a second report in that second has
    /// ".000" before the ending). nil: not a crash of it. "Slack Helper-…"
    /// is another program. The file's own date is no use: macOS changes it later.
    public static func crashTime(_ file: String, executable: String, timeZone: TimeZone = .current) -> Date? {
        guard file.hasPrefix(executable + "-") else { return nil }
        let rest = file.dropFirst(executable.count + 1)
        guard let m = rest.wholeMatch(of: /(\d{4})-(\d\d)-(\d\d)-(\d\d)(\d\d)(\d\d)(\.\d+)?\.(ips|crash)/) else { return nil }
        var c = Calendar(identifier: .gregorian)
        c.timeZone = timeZone
        return c.date(from: DateComponents(year: Int(m.1), month: Int(m.2), day: Int(m.3), hour: Int(m.4), minute: Int(m.5), second: Int(m.6)))
    }

    /// `apps` after a look at the reports: a first crash is noted, and what
    /// is too old to matter is dropped.
    public static func update(_ apps: [UpgradedApp], reports: [String], now: Date, timeZone: TimeZone = .current) -> [UpgradedApp] {
        apps.compactMap { app in
            var app = app
            if app.crashedAt == nil {
                app.crashedAt = reports.compactMap { crashTime($0, executable: app.executable, timeZone: timeZone) }
                    .filter { $0 >= app.upgradedAt.rounded && $0 <= app.upgradedAt.addingTimeInterval(window) }.min()
            }
            let until = app.crashedAt?.addingTimeInterval(shownFor) ?? app.upgradedAt.addingTimeInterval(window)
            return now <= until ? app : nil
        }
    }

    /// The names in the user's reports folder, and in its Retired folder:
    /// macOS moves a report there once it was sent to Apple, which can be
    /// before the next look. nil: the reports folder can't be listed.
    public static func liveReports(in folder: String = NSHomeDirectory() + "/Library/Logs/DiagnosticReports") -> [String]? {
        let files = FileManager.default
        guard let new = try? files.contentsOfDirectory(atPath: folder) else { return nil }
        return new + ((try? files.contentsOfDirectory(atPath: folder + "/Retired")) ?? [])
    }

    /// When the new app began: Homebrew can open it again before it ends, and
    /// a crash then counts. The date macOS gives an app, or the Contents
    /// folder Homebrew moves into the old one's folder, when it lands there.
    static func placedAt(_ path: String, done: Date, added: (String) -> Date?) -> Date {
        guard let placed = [added(path), added(path + "/Contents")].compactMap({ $0 }).max(),
              placed < done, done.timeIntervalSince(placed) < 3600 else { return done }
        return placed
    }

    public static func addedToFolder(_ path: String) -> Date? {
        (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.addedToDirectoryDateKey]))?.addedToDirectoryDate
    }

    public static func executable(ofApp path: String) -> String? {
        guard let data = FileManager.default.contents(atPath: path + "/Contents/Info.plist"),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return nil }
        return plist["CFBundleExecutable"] as? String
    }
}

private extension Date {
    /// To the second, as in a report's name.
    var rounded: Date { Date(timeIntervalSinceReferenceDate: timeIntervalSinceReferenceDate.rounded(.down)) }
}

/// The banner for one app.
public struct CrashNotice: Equatable, Sendable, Identifiable {
    public var id: String
    public var text: String
    /// The version before the upgrade, to put back.
    public var copy: KeptApp?
    /// What to do, when there is no copy and one could have been kept.
    public var hint: String?
}

extension AppStore {
    static let upgradedAppsKey = "upgradedAppsWatched"
    static let crashLookEvery: Duration = .seconds(60)

    func loadUpgradedApps() {
        guard deps.crashReports != nil, let data = settings.defaults.data(forKey: Self.upgradedAppsKey) else { return }
        upgradedApps = (try? JSONDecoder().decode([UpgradedApp].self, from: data)) ?? []
        watchUpgradedApps()
    }

    private func setUpgradedApps(_ apps: [UpgradedApp]) {
        guard apps != upgradedApps else { return }
        upgradedApps = apps
        if apps.isEmpty {
            settings.defaults.removeObject(forKey: Self.upgradedAppsKey)
        } else if let data = try? JSONEncoder().encode(apps) {
            settings.defaults.set(data, forKey: Self.upgradedAppsKey)
        }
    }

    /// Upgrades that worked, with when each ended. Only casks with one app:
    /// a crash of one of several can't be told from its name alone.
    func noteUpgradedApps(_ done: [(package: Package, at: Date)]) {
        guard deps.crashReports != nil else { return }
        let read = deps.appExecutable, added = deps.appAddedAt
        let found = done.compactMap { d -> (Package, Date, String, String)? in
            guard d.package.kind == .cask, !AdminPassword.isSelfCask(d.package), let version = d.package.currentVersion,
                  let path = d.package.appPaths?.first, d.package.appPaths?.count == 1 else { return nil }
            return (d.package, d.at, version, path)
        }
        guard !found.isEmpty else { return }
        Task {
            let apps = await Task.detached {
                found.compactMap { p, at, version, path -> UpgradedApp? in
                    guard let exe = read(path), CrashWatch.canWatch(executable: exe) else { return nil }
                    return UpgradedApp(id: p.id, name: KeptApps.appName(path), executable: exe, version: version,
                                       upgradedAt: CrashWatch.placedAt(path, done: at, added: added))
                }
            }.value
            // A new upgrade starts over; the same one, reported again by a retry, doesn't.
            let known = Set(upgradedApps.map { "\($0.id)|\($0.version)" })
            let fresh = apps.filter { !known.contains("\($0.id)|\($0.version)") }
            let ids = Set(fresh.map(\.id))
            setUpgradedApps(upgradedApps.filter { !ids.contains($0.id) } + fresh)
            watchUpgradedApps()
        }
    }

    /// Looks once a minute while there is something to watch.
    private func watchUpgradedApps() {
        guard crashWatchTask == nil, !upgradedApps.isEmpty else { return }
        crashWatchTask = Task { [weak self] in
            while let self, !self.upgradedApps.isEmpty, !Task.isCancelled {
                await self.lookForCrashes()
                try? await Task.sleep(for: Self.crashLookEvery)
            }
            self?.crashWatchTask = nil
        }
    }

    func lookForCrashes() async {
        guard let list = deps.crashReports, !upgradedApps.isEmpty else { return }
        // Nothing to look for: only the age counts.
        let names = upgradedApps.contains { $0.crashedAt == nil } ? await Task.detached { list() ?? [] }.value : []
        setUpgradedApps(CrashWatch.update(upgradedApps, reports: names, now: deps.now()))
    }

    /// The banners. Not for an app that is gone, has another version by now,
    /// or whose older version was put back.
    public var crashNotices: [CrashNotice] {
        upgradedApps.compactMap { app in
            guard app.crashedAt != nil, let p = packages.first(where: { $0.id == app.id }),
                  p.installedVersion == app.version, putBackCopy(p) == nil else { return nil }
            let copy = keptApps.copy(of: p).flatMap { $0.record.version == p.installedVersion ? nil : $0 }
            let canKeep = deps.keptApps != nil && KeptAppsStatus.block(p) == nil && !restorePoints.settings.keepPreviousVersion
            // "1.2.3,456": the part after the comma is the cask's own.
            let version = app.version.split(separator: ",").first.map(String.init) ?? app.version
            return CrashNotice(
                id: app.id, text: String(localized: "\(app.name) crashed after its upgrade to \(version)."), copy: copy,
                hint: copy == nil && canKeep
                    ? String(localized: "To be able to go back after the next upgrade, turn on \"Keep the previous version after upgrades\" in Settings ▸ Upgrades.") : nil)
        }
    }

    public func putBackCrashed(_ notice: CrashNotice) {
        guard let copy = notice.copy, let p = packages.first(where: { $0.id == notice.id }) else { return }
        requestPutBack(copy, of: p)
        // The confirmation is part of the Restore Points sheet.
        if pendingPutBack != nil { restorePoints.isShowing = true }
    }

    public func dismissCrash(_ notice: CrashNotice) {
        setUpgradedApps(upgradedApps.filter { $0.id != notice.id })
    }

    /// Demo and screenshots only (TANKARD_DEMO_CRASH).
    public func demoCrash() {
        guard let p = packages.first(where: { $0.kind == .cask && $0.appPaths?.count == 1 }), let path = p.appPaths?.first else { return }
        let record = KeptAppRecord(packageID: p.id, token: p.name, appPath: path, prefix: "/opt/homebrew", version: "141.0.7390.55",
                                   signed: true, madeAt: deps.now(), state: .kept, owner: .current())
        keptApps = KeptAppsStatus(copies: [KeptApp(id: "demo", path: "/demo", record: record)])
        upgradedApps = [UpgradedApp(id: p.id, name: KeptApps.appName(path), executable: "x", version: p.installedVersion,
                                    upgradedAt: deps.now(), crashedAt: deps.now())]
    }
}
