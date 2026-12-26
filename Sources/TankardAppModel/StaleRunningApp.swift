import Darwin
import Foundation
import TankardCore

// 0.9.16: after a cask upgrade brew can exit 0 while the app that was
// already running keeps the old code (`--no-quit`, or a pkg whose quit
// step does nothing). This decides that from facts the caller supplies.
// The live app has no public API for the CFBundleVersion the process
// loaded: NSRunningApplication exposes launchDate and bundleURL only, and
// Launch Services' LSCopyApplicationInformation is not in the public SDK
// (the private symbol is not called). Reading the bundle URL's Info.plist
// after brew replaces the bundle returns the new on-disk version. The live
// check reads the loaded version with /usr/bin/lsappinfo for the matching
// pids and compares it with the bundle on disk. Equal is current, different
// is stale, and either side missing is unknown.

/// The installed app bundle, as read from disk (or supplied by a test).
public struct InstalledBundleFacts: Equatable, Sendable {
    public var path: String
    public var bundleID: String?
    /// CFBundleVersion of the bundle on disk.
    public var cfBundleVersion: String?
    public var shortVersion: String?
    /// Latest modification or creation date of the bundle, its Info.plist and its executable. nil when
    /// the bundle could not be read.
    public var changedAt: Date?

    public init(path: String, bundleID: String?, cfBundleVersion: String?, shortVersion: String?, changedAt: Date?) {
        self.path = path
        self.bundleID = bundleID
        self.cfBundleVersion = cfBundleVersion
        self.shortVersion = shortVersion
        self.changedAt = changedAt
    }

    /// Reads Info.plist. A missing plist leaves the versions and `changedAt`
    /// nil, which the check treats as unknown, not stale.
    public static func read(_ path: String) -> InstalledBundleFacts {
        let url = URL(fileURLWithPath: path)
        let infoURL = url.appendingPathComponent("Contents/Info.plist")
        let info = NSDictionary(contentsOf: infoURL) as? [String: Any]
        let fm = FileManager.default
        // Modification dates are the vendor's build time (a cask's app keeps
        // its build date; measured: Maccy's executable was dated months
        // before the upgrade), so they don't show when brew put the files
        // here. The creation date of the bundle, its Info.plist and its
        // executable does: the new copy was created by this upgrade.
        func dates(_ file: String) -> [Date] {
            let a = (try? fm.attributesOfItem(atPath: file)) ?? [:]
            return [a[.modificationDate] as? Date, a[.creationDate] as? Date].compactMap { $0 }
        }
        // The bundle folder's own modification date moves when anything is added to it; only its creation counts.
        var all = dates(infoURL.path)
        if let born = (try? fm.attributesOfItem(atPath: path))?[.creationDate] as? Date { all.append(born) }
        if let exec = info?["CFBundleExecutable"] as? String, !exec.isEmpty {
            all += dates(url.appendingPathComponent("Contents/MacOS").appendingPathComponent(exec).path)
        }
        return InstalledBundleFacts(path: path, bundleID: info?["CFBundleIdentifier"] as? String,
                                    cfBundleVersion: info?["CFBundleVersion"] as? String,
                                    shortVersion: info?["CFBundleShortVersionString"] as? String,
                                    changedAt: all.max())
    }
}

public enum StaleAppVerdict: Equatable, Sendable {
    case notRunning
    case current
    case stale
    case unknown
}

public enum StaleRunningApp {
    /// brew's display name, else the app file's name, else the token.
    /// The same order as `ReopenWatch.targets`.
    public static func displayName(_ package: Package) -> String {
        let file = package.appPaths?.first.map { ($0 as NSString).lastPathComponent }
        let fromPath = file.map { $0.hasSuffix(".app") ? String($0.dropLast(4)) : $0 }
        return package.displayName ?? fromPath ?? package.name
    }

    public static func verdict(appPaths: [String], quitBundleIDs: [String], running: [RunningApp],
                               bundles: [InstalledBundleFacts]) -> StaleAppVerdict {
        let paths = Set(appPaths.map { ($0 as NSString).standardizingPath })
        let matchedApps = running.filter { matches($0, paths: paths, quitBundleIDs: quitBundleIDs) }
        guard !matchedApps.isEmpty else { return .notRunning }
        var current = false
        for app in matchedApps {
            switch one(app, paths: paths, bundles: bundles) {
            case .stale: return .stale
            case .current: current = true
            case .unknown, .notRunning: break
            }
        }
        // One process proved current while another of the same app couldn't be read: unknown.
        if current && matchedApps.allSatisfy({ one($0, paths: paths, bundles: bundles) == .current }) { return .current }
        return .unknown
    }

    static func matches(_ app: RunningApp, paths: Set<String>, quitBundleIDs: [String]) -> Bool {
        // A bundle id that isn't one this cask quits is a different app,
        // even when it was launched from the same path.
        if let id = app.bundleID, !quitBundleIDs.isEmpty {
            return quitBundleIDs.contains { QuitID.matches(pattern: $0, bundleID: id) }
        }
        if let path = app.path.map({ ($0 as NSString).standardizingPath }), paths.contains(path) { return true }
        if let id = app.bundleID {
            return quitBundleIDs.contains { QuitID.matches(pattern: $0, bundleID: id) }
        }
        return false
    }

    /// A loaded CFBundleVersion and the on-disk one, both known: equal is
    /// current, different is stale. Either side missing is unknown: file
    /// dates can't stand in (a cask's files keep the vendor's build dates,
    /// measured in the VM), and unknown is never reported as up to date.
    private static func one(_ app: RunningApp, paths: Set<String>, bundles: [InstalledBundleFacts]) -> StaleAppVerdict {
        guard let facts = facts(for: app, paths: paths, bundles: bundles) else { return .unknown }
        guard let loaded = app.loadedVersion, let disk = facts.cfBundleVersion, !loaded.isEmpty, !disk.isEmpty else { return .unknown }
        return loaded == disk ? .current : .stale
    }

    private static func facts(for app: RunningApp, paths: Set<String>, bundles: [InstalledBundleFacts]) -> InstalledBundleFacts? {
        if let id = app.bundleID, let hit = bundles.first(where: { $0.bundleID == id }) { return hit }
        if let path = app.path.map({ ($0 as NSString).standardizingPath }),
           let hit = bundles.first(where: { ($0.path as NSString).standardizingPath == path }) { return hit }
        let inPaths = bundles.filter { paths.contains(($0.path as NSString).standardizingPath) }
        return inPaths.count == 1 ? inPaths[0] : nil
    }
}

/// What a finished cask step should say about the app that is still open.
public struct StaleUpgradeMark: Equatable, Sendable {
    public var appName: String
    public var bundleID: String?
    /// The running app or its system extension is still the old one.
    public var stale: Bool
    /// "Maccy is still running the old version." Empty when this is only
    /// an informational extension note.
    public var note: String
    public var restartLine: String
    /// An older extension waiting to be removed on reboot. Not a failure.
    public var extensionNote: String?
    /// The app is running but the loaded version could not be read or
    /// compared. Never shown as cleanly upgraded.
    public var unverified: Bool

    public init(appName: String, bundleID: String?, stale: Bool, note: String, restartLine: String, extensionNote: String?,
                unverified: Bool = false) {
        self.unverified = unverified
        self.appName = appName
        self.bundleID = bundleID
        self.stale = stale
        self.note = note
        self.restartLine = restartLine
        self.extensionNote = extensionNote
    }
}

public enum StaleUpgrade {
    /// nil when there is nothing to say (not a cask, not running, current,
    /// or unknown). A stale app or a stale extension sets `stale`. A reboot
    /// note alone does not.
    public static func mark(package: Package, running: [RunningApp], bundles: [InstalledBundleFacts],
                            extensions: SystemExtensionList.Parsed) -> StaleUpgradeMark? {
        guard package.kind == .cask else { return nil }
        let name = StaleRunningApp.displayName(package)
        let paths = package.appPaths ?? []
        let ids = package.quitBundleIDs ?? []
        let app = StaleRunningApp.verdict(appPaths: paths, quitBundleIDs: ids, running: running, bundles: bundles)
        let bundleID = running.first { StaleRunningApp.matches($0, paths: Set(paths.map { ($0 as NSString).standardizingPath }), quitBundleIDs: ids) }?.bundleID
            ?? ids.first ?? bundles.first?.bundleID
        let short = bundles.compactMap(\.shortVersion).first ?? package.bundleShortVersion
        let build = bundles.compactMap(\.cfBundleVersion).first ?? package.bundleVersion
        let ext = SystemExtensionCheck.verdict(parsed: extensions, appBundleID: bundleID ?? "", shortVersion: short, buildVersion: build)
        let reboot: String?
        if case .current(let note) = ext { reboot = note } else { reboot = nil }
        let appStale = app == .stale
        let extStale = ext == .stale
        // Unknown is never clean: a running app whose loaded version couldn't be
        // read, or an extension list that couldn't be read (or whose versions
        // can't be compared). A readable list with no extension of this app
        // (`.absent`) has nothing to check.
        if (app == .unknown || ext == .unknown) && !appStale && !extStale {
            return StaleUpgradeMark(appName: name, bundleID: bundleID, stale: false, note: RestartCopy.cantCheck(name),
                                    restartLine: RestartCopy.restartLine(name), extensionNote: reboot, unverified: true)
        }
        guard appStale || extStale || reboot != nil else { return nil }
        let note = appStale ? RestartCopy.stillRunning(name) : (extStale ? RestartCopy.extensionStale(name) : "")
        return StaleUpgradeMark(appName: name, bundleID: bundleID, stale: appStale || extStale,
                                note: note, restartLine: RestartCopy.restartLine(name), extensionNote: reboot)
    }
}

public enum RestartCopy {
    public static func stillRunning(_ app: String) -> String {
        String(localized: "\(app) is still running the old version.")
    }
    public static func extensionStale(_ app: String) -> String {
        String(localized: "\(app)'s system extension is still the old version.")
    }
    public static func restartLine(_ app: String) -> String {
        String(localized: "Updated. Restart \(app) to finish updating.")
    }
    public static func cantCheck(_ app: String) -> String {
        String(localized: "Couldn't check whether \(app) restarted after the update.")
    }
    public static func restarted(_ app: String) -> String {
        String(localized: "\(app) restarted.")
    }
    public static func didntQuit(_ app: String) -> String {
        String(localized: "\(app) didn't quit; restart it yourself.")
    }
    public static func notRunning(_ app: String) -> String {
        String(localized: "\(app) quit before Tankard could confirm the update. Open it again.")
    }
    public static func remote(_ app: String) -> String {
        String(localized: "Restart \(app) when you're at this Mac.")
    }
}

public enum RestartOffer: Equatable, Sendable {
    case button(String)
    case remote(String)
    case none

    /// A connection-critical cask (class A or B, including the user's list)
    /// gets no Restart button while any remote session is detected. Other
    /// casks still do. `needsRestart` is the session's marker for this item.
    public static func offer(appName: String, package: Package, policy: RemotePolicy, needsRestart: Bool) -> RestartOffer {
        guard needsRestart else { return .none }
        if ConnectionCritical.classify(package, userTokens: policy.userTokens) != nil, policy.isRemote {
            return .remote(RestartCopy.remote(appName))
        }
        return .button(String(localized: "Restart \(appName)"))
    }
}

/// The re-check after a Restart. Only a positively current app clears the marker.
public enum RestartRecheck: Equatable, Sendable {
    case current, stale, unverified
}

public enum AppRestart {
    public enum Outcome: Equatable, Sendable {
        case restarted
        case didntQuit
        case reopenFailed
        case stillStale
        case unverified
        /// The app was gone when the re-check ran or answered.
        case notRunning
        /// The task was cancelled; nothing about the app is claimed.
        case cancelled
    }

    /// Asks the app to quit once, the way Quit does, then waits. Never a
    /// force-quit: the caller does not get a force closure. When the process
    /// is gone, opens it by bundle id and checks again, settling until the
    /// first positively current answer or until `recheckWindow` has run out
    /// on the clock (`now`): a pass may take seconds of its own, so the
    /// window is a deadline, not a count of sleeps. No pass starts after it.
    /// Every pass first looks that the process is still there, and so does
    /// the answer, so an app that quit or crashed meanwhile is `.notRunning`,
    /// never `.restarted`. A cancelled task stops the restart and says
    /// nothing about the app (`.cancelled`).
    @MainActor
    public static func run(requestQuit: () -> Void,
                           isRunning: () -> Bool,
                           reopen: () async -> Bool,
                           recheck: () async -> RestartRecheck,
                           sleep: (Duration) async -> Void,
                           timeout: Duration = .seconds(20),
                           poll: Duration = .milliseconds(500),
                           recheckWindow: Duration = .seconds(10),
                           now: () -> ContinuousClock.Instant = { ContinuousClock.now }) async -> Outcome {
        // A poll of zero or less would never add up to the timeout.
        let step = max(poll, .milliseconds(1))
        requestQuit()
        var waited: Duration = .zero
        while isRunning() {
            if Task.isCancelled { return .cancelled }
            if waited >= timeout { return .didntQuit }
            await sleep(step)
            waited += step
        }
        if Task.isCancelled { return .cancelled }
        guard await reopen() else { return Task.isCancelled ? .cancelled : .reopenFailed }
        waited = .zero
        while !isRunning() {
            if Task.isCancelled { return .cancelled }
            if waited >= timeout { return .reopenFailed }
            await sleep(step)
            waited += step
        }
        // The process is up, but Launch Services may not report its loaded
        // version yet, and a system extension activates a moment later. Ask
        // again every `poll` until the first positively current answer.
        let deadline = now().advanced(by: recheckWindow)
        var last = RestartRecheck.unverified
        while true {
            if Task.isCancelled { return .cancelled }
            guard isRunning() else { return .notRunning }
            let answer = await recheck()
            if Task.isCancelled { return .cancelled }
            guard isRunning() else { return .notRunning }
            if answer == .current { return .restarted }
            last = answer
            let left = deadline - now()
            if left <= .zero { break }
            await sleep(min(step, left))
        }
        switch last {
        case .stale: return .stillStale
        case .current: return .restarted
        case .unverified: return .unverified
        }
    }
}

/// Runs blocking work (a plist read, a tool that is waited on) on a GCD
/// thread and resumes the caller when it is done. Swift concurrency's
/// cooperative pool has a thread per core; blocking one of them for the
/// seconds a tool may take starves everything else that is awaiting.
enum OffPool {
    static func run<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { continuation.resume(returning: work()) }
        }
    }
}

/// `systemextensionsctl list`, no privileges. A missing tool, a non-zero
/// exit, an empty read, or a timeout is `.unknown` and never stale.
enum SystemExtensionCtl {
    /// Where macOS keeps the tool.
    static let executablePath = "/usr/bin/systemextensionsctl"

    static func list(timeout: Duration = .seconds(3)) async -> SystemExtensionList.Parsed {
        let box = ProcessBox()
        return await withTaskGroup(of: SystemExtensionList.Parsed?.self) { group in
            group.addTask { await OffPool.run { box.run() } }
            group.addTask {
                try? await Task.sleep(for: timeout)
                // A cancel means the read already finished. Terminating then
                // would hit a process that has exited, or a later call's.
                guard !Task.isCancelled else { return nil }
                box.terminate()
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first ?? .unknown
        }
    }

    final class ProcessBox: @unchecked Sendable {
        private let lock = NSLock()
        private var process: Process?

        func terminate() {
            lock.lock()
            process?.terminate()
            lock.unlock()
        }

        func run() -> SystemExtensionList.Parsed {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: SystemExtensionCtl.executablePath)
            p.arguments = ["list"]
            let pipe = Pipe()
            p.standardOutput = pipe
            p.standardError = FileHandle.nullDevice
            lock.lock()
            process = p
            lock.unlock()
            do { try p.run() } catch { return .unknown }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            guard p.terminationStatus == 0,
                  let text = String(data: data, encoding: .utf8),
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .unknown }
            return SystemExtensionList.parse(text)
        }
    }
}

/// The version a running process loaded, from `/usr/bin/lsappinfo`
/// (Apple's CLI; its output format is not documented). Defensive on every
/// side: absolute path, a timeout, only the pids the caller holds, and any
/// failure is nil, which the check treats as unknown, never as current.
public enum LaunchServicesVersion {
    /// `ASN:0x0-0x25025-"Maccy":` -> `ASN:0x0-0x25025`. nil for an empty or odd line.
    public static func parseASN(find output: String) -> String? {
        guard let line = output.split(separator: "\n").first(where: { $0.hasPrefix("ASN:") }) else { return nil }
        var body = String(line.dropFirst(4).prefix { $0.isHexDigit || $0 == "x" || $0 == "-" })
        while body.hasSuffix("-") { body.removeLast() }
        return body.isEmpty ? nil : "ASN:" + body
    }

    /// `"CFBundleVersion"="62"` -> `62`; `"CFBundleVersion"=[ NULL ]` or anything else -> nil.
    /// macOS 27 answers the same question with the app's whole record, every
    /// other field empty: ` ... flavor=[ NULL ]  Version="62" Arch=!!none`.
    /// Both are the CFBundleVersion the process loaded, also after the bundle
    /// on disk was replaced (measured on 27.2).
    public static func parseVersion(info output: String) -> String? {
        for line in output.split(separator: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            let key = "\"CFBundleVersion\"=\""
            guard t.hasPrefix(key), t.hasSuffix("\"") else { continue }
            let v = String(t.dropFirst(key.count).dropLast())
            return v.isEmpty ? nil : v
        }
        return recordVersion(output)
    }

    /// The macOS 27 record's ` Version="62"`. nil unless there is exactly one.
    private static func recordVersion(_ output: String) -> String? {
        let parts = output.components(separatedBy: " Version=\"")
        guard parts.count == 2, let end = parts[1].firstIndex(of: "\"") else { return nil }
        let v = String(parts[1][..<end])
        return v.isEmpty || v.contains("\n") ? nil : v
    }

    /// Reads the loaded version for `pid`, or nil. Runs two short processes; call off the main actor.
    ///
    /// A process macOS holds back ("… is an app downloaded from the
    /// Internet", asked after a cask upgrade) has no version there yet
    /// (measured on 26: NULL until the user answers). The kernel knows the
    /// file it was started from: when that is still the file on disk, it
    /// runs the version on disk. APFS doesn't use a file number twice, so an
    /// app replaced since then never matches.
    public static func read(pid: Int32, timeout: TimeInterval = 3, run: (String, [String], TimeInterval) -> String? = Self.runTool,
                            started: (Int32) -> FileOnDisk? = Self.startedFrom, onDisk: (String) -> FileOnDisk? = Self.fileOnDisk,
                            diskVersion: (String) -> String? = { InstalledBundleFacts.read($0).cfBundleVersion }) -> String? {
        guard pid > 0 else { return nil }
        guard let found = run("/usr/bin/lsappinfo", ["find", "pid=\(pid)"], timeout),
              let asn = parseASN(find: found),
              let info = run("/usr/bin/lsappinfo", ["info", "-only", "version", "-app", asn], timeout) else { return nil }
        if let v = parseVersion(info: info) { return v }
        guard let file = started(pid), file == onDisk(file.path),
              let end = file.path.range(of: ".app/Contents/MacOS/", options: .backwards) else { return nil }
        return diskVersion(file.path[..<end.lowerBound] + ".app")
    }

    public struct FileOnDisk: Equatable, Sendable {
        public var path: String
        public var number: UInt64
        public var device: UInt32
    }

    /// The executable `pid` runs: the first file mapped into it.
    public static func startedFrom(_ pid: Int32) -> FileOnDisk? {
        var r = proc_regionwithpathinfo()
        let size = Int32(MemoryLayout<proc_regionwithpathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDREGIONPATHINFO, 0, &r, size) == size else { return nil }
        let path = withUnsafeBytes(of: &r.prp_vip.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        let st = r.prp_vip.vip_vi.vi_stat
        return path.isEmpty || st.vst_ino == 0 ? nil : FileOnDisk(path: path, number: st.vst_ino, device: st.vst_dev)
    }

    public static func fileOnDisk(_ path: String) -> FileOnDisk? {
        var st = stat()
        guard stat(path, &st) == 0 else { return nil }
        return FileOnDisk(path: path, number: st.st_ino, device: UInt32(bitPattern: st.st_dev))
    }

    public static func runTool(_ path: String, _ args: [String], _ timeout: TimeInterval) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let deadline = Date().addingTimeInterval(timeout)
        while p.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.02) }
        if p.isRunning { p.terminate(); return nil }
        guard p.terminationStatus == 0 else { return nil }
        return String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)
    }
}
