import AppKit
import Foundation
import Testing
import TankardCore
@testable import TankardAppModel

/// 0.9.16: the version a running process loaded comes from /usr/bin/lsappinfo,
/// an Apple CLI with no documented output. Every failure is "unknown", never
/// "current". The fixtures are real output captured in a macOS 15 VM (the
/// ASN counter and the apps are the VM's, no user data).
struct LaunchServicesVersionTests {
    static let findMaccy = "ASN:0x0-0x25025-\"Maccy\":\n"
    static let infoMaccy = "\"CFBundleVersion\"=\"62\"\n"
    static let infoTailscale = "\"CFBundleVersion\"=\"101.106.3\"\n"
    static let infoNull = "\"CFBundleVersion\"=[ NULL ] \n"

    @Test func theAsnComesFromTheFindLine() {
        #expect(LaunchServicesVersion.parseASN(find: Self.findMaccy) == "ASN:0x0-0x25025")
        #expect(LaunchServicesVersion.parseASN(find: "\n") == nil)
        #expect(LaunchServicesVersion.parseASN(find: "") == nil)
        #expect(LaunchServicesVersion.parseASN(find: "no such thing") == nil)
    }

    @Test func theVersionComesFromTheInfoLine() {
        #expect(LaunchServicesVersion.parseVersion(info: Self.infoMaccy) == "62")
        #expect(LaunchServicesVersion.parseVersion(info: Self.infoTailscale) == "101.106.3")
        #expect(LaunchServicesVersion.parseVersion(info: Self.infoNull) == nil)
        #expect(LaunchServicesVersion.parseVersion(info: "") == nil)
        #expect(LaunchServicesVersion.parseVersion(info: "\"CFBundleVersion\"=\"\"\n") == nil)
        #expect(LaunchServicesVersion.parseVersion(info: "garbage\n") == nil)
    }

    /// Captured on macOS 27.2: `info -only version` prints the app's whole
    /// record with every other field empty, and the key is `Version`.
    static func info27(_ version: String) -> String {
        """
        [ NULL ]  ASN:0x0-0x12012:\u{20}
            bundleID=[ NULL ]\u{20}
            bundle path=[ NULL ]\u{20}
            executable path=[ NULL ]\u{20}
         !cgsConnection !signalled type=[ NULL ]  flavor=[ NULL ]  Version=\(version) Arch=!!none\u{20}

        """
    }

    @Test func theVersionComesFromTheMacOS27Record() {
        #expect(LaunchServicesVersion.parseVersion(info: Self.info27("\"1.15.1\"")) == "1.15.1")
        #expect(LaunchServicesVersion.parseVersion(info: Self.info27("\"1.2 (34)\"")) == "1.2 (34)")
        #expect(LaunchServicesVersion.parseVersion(info: Self.info27("[ NULL ] ")) == nil)
        #expect(LaunchServicesVersion.parseVersion(info: Self.info27("\"\"")) == nil)
        #expect(LaunchServicesVersion.parseVersion(info: Self.info27("\"1.15.1")) == nil)
    }

    @Test func aRecordWithTwoVersionsOrAnotherKeyIsUnknown() {
        let two = Self.info27("\"1\"") + Self.info27("\"2\"")
        #expect(LaunchServicesVersion.parseVersion(info: two) == nil)
        #expect(LaunchServicesVersion.parseVersion(info: " minVersion=\"14.0\" Arch=ARM64\n") == nil)
    }

    /// The real tool on the Mac running the tests, so a macOS release that
    /// changes its output fails here. Finder is on the sealed system volume,
    /// so its loaded version is the one on disk. Without a login session
    /// (no Finder, or none that Launch Services lists) there is nothing to read.
    @Test func thisMacsToolGivesFindersVersion() throws {
        guard let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first,
              let path = finder.bundleURL?.path,
              let found = LaunchServicesVersion.runTool("/usr/bin/lsappinfo", ["find", "pid=\(finder.processIdentifier)"], 10),
              LaunchServicesVersion.parseASN(find: found) != nil else { return }
        let disk = try #require(InstalledBundleFacts.read(path).cfBundleVersion)
        let loaded = LaunchServicesVersion.read(pid: finder.processIdentifier, timeout: 10)
        #expect(loaded == disk)
    }

    /// A new app behind "… is an app downloaded from the Internet" has no
    /// version in Launch Services until the user answers (macOS 26 VM). The
    /// file it was started from says which one it is.
    @Test func anAppWaitingForTheUsersOkIsKnownByItsFile() {
        typealias File = LaunchServicesVersion.FileOnDisk
        let exe = "/Applications/Maccy.app/Contents/MacOS/Maccy"
        func read(_ started: File?, _ disk: File?) -> String? {
            LaunchServicesVersion.read(pid: 7, run: { _, a, _ in a.first == "find" ? Self.findMaccy : Self.infoNull },
                                       started: { _ in started }, onDisk: { $0 == exe ? disk : nil },
                                       diskVersion: { $0 == "/Applications/Maccy.app" ? "63" : nil })
        }
        let new = File(path: exe, number: 598_085, device: 16_777_227)
        #expect(read(new, new) == "63")
        // Still the old one, whose file was replaced.
        #expect(read(File(path: exe, number: 597_396, device: 16_777_227), new) == nil)
        #expect(read(File(path: exe, number: 598_085, device: 1), new) == nil)
        #expect(read(nil, new) == nil && read(new, nil) == nil)
        let bare = File(path: "/usr/local/bin/maccy", number: 1, device: 1)
        #expect(LaunchServicesVersion.read(pid: 7, run: { _, a, _ in a.first == "find" ? Self.findMaccy : Self.infoNull },
                                           started: { _ in bare }, onDisk: { _ in bare }, diskVersion: { _ in "63" }) == nil)
    }

    @Test func theKernelNamesTheFileAProcessRuns() throws {
        let child = try SleepChild()
        defer { child.end() }
        let file = try #require(LaunchServicesVersion.startedFrom(child.pid))
        #expect(file.path == "/bin/sleep" && file == LaunchServicesVersion.fileOnDisk("/bin/sleep"))
        #expect(LaunchServicesVersion.startedFrom(-1) == nil && LaunchServicesVersion.fileOnDisk("/nowhere") == nil)
    }

    @Test func aWorkingToolGivesTheVersionThroughBothCalls() {
        var calls: [[String]] = []
        let v = LaunchServicesVersion.read(pid: 3399, timeout: 1) { path, args, _ in
            #expect(path == "/usr/bin/lsappinfo")
            calls.append(args)
            return args.first == "find" ? Self.findMaccy : Self.infoMaccy
        }
        #expect(v == "62")
        #expect(calls == [["find", "pid=3399"], ["info", "-only", "version", "-app", "ASN:0x0-0x25025"]])
    }

    @Test func aPidThatIsNotPositiveIsNeverQueried() {
        var called = false
        for pid: Int32 in [0, -1, Int32.min] {
            #expect(LaunchServicesVersion.read(pid: pid, timeout: 1) { _, _, _ in
                called = true
                return Self.findMaccy
            } == nil)
        }
        #expect(!called)
    }

    @Test func aMissingToolATimeoutOrOddOutputIsUnknown() {
        #expect(LaunchServicesVersion.read(pid: 1, timeout: 1) { _, _, _ in nil } == nil)
        #expect(LaunchServicesVersion.read(pid: 1, timeout: 1) { _, args, _ in args.first == "find" ? Self.findMaccy : nil } == nil)
        #expect(LaunchServicesVersion.read(pid: 1, timeout: 1) { _, args, _ in args.first == "find" ? "\n" : Self.infoMaccy } == nil)
        #expect(LaunchServicesVersion.read(pid: 1, timeout: 1) { _, args, _ in args.first == "find" ? Self.findMaccy : Self.infoNull } == nil)
    }
}

struct SystemExtensionToolTests {
    /// Measured on macOS 15 and 26: the tool is /usr/bin/systemextensionsctl and
    /// /usr/sbin/systemextensionsctl does not exist. A wrong path made every
    /// live read "unknown" (found in a VM run), so it must be a real, executable file.
    @Test func theToolPathIsAnExecutableThatExists() {
        #expect(FileManager.default.isExecutableFile(atPath: SystemExtensionCtl.executablePath))
    }
}

@MainActor
struct LoadedVersionVerdictTests {
    static let macPath = "/Applications/Maccy.app"
    static let tsPath = "/Applications/Tailscale.app"

    func facts(_ path: String, _ id: String, version: String?) -> InstalledBundleFacts {
        InstalledBundleFacts(path: path, bundleID: id, cfBundleVersion: version, shortVersion: nil, changedAt: nil)
    }

    func verdict(loaded: String?, disk: String?) -> StaleAppVerdict {
        StaleRunningApp.verdict(
            appPaths: [Self.macPath], quitBundleIDs: ["org.p0deje.Maccy"],
            running: [RunningApp(path: Self.macPath, bundleID: "org.p0deje.Maccy", loadedVersion: loaded, pid: 5)],
            bundles: [facts(Self.macPath, "org.p0deje.Maccy", version: disk)])
    }

    @Test func equalIsCurrentDifferentIsStaleEitherMissingIsUnknown() {
        #expect(verdict(loaded: "63", disk: "63") == .current)
        #expect(verdict(loaded: "62", disk: "63") == .stale)
        #expect(verdict(loaded: nil, disk: "63") == .unknown)
        #expect(verdict(loaded: "62", disk: nil) == .unknown)
        #expect(verdict(loaded: "", disk: "63") == .unknown)
    }

    func tailscale() -> Package {
        var p = pkg("tailscale-app", kind: .cask, apps: [], quit: ["io.tailscale.ipn.macsys"])
        p.appPaths = nil
        p.displayName = "Tailscale"
        return p
    }

    @Test func aPkgCaskWithNoAppPathsIsCheckedThroughTheRunningAppsOwnPath() {
        let running = [RunningApp(path: Self.tsPath, bundleID: "io.tailscale.ipn.macsys", loadedVersion: "101.106.3", pid: 2159)]
        let bundles = [facts(Self.tsPath, "io.tailscale.ipn.macsys", version: "101.106.6")]
        let mark = StaleUpgrade.mark(package: tailscale(), running: running, bundles: bundles, extensions: .unknown)
        #expect(mark?.stale == true)
        #expect(mark?.unverified == false)
        #expect(mark?.restartLine == "Updated. Restart Tailscale to finish updating.")
    }

    @Test func anUnreadableRunningAppIsMarkedUnverifiedNeverClean() {
        let running = [RunningApp(path: Self.tsPath, bundleID: "io.tailscale.ipn.macsys", loadedVersion: nil, pid: 2159)]
        let bundles = [facts(Self.tsPath, "io.tailscale.ipn.macsys", version: "101.106.6")]
        let mark = StaleUpgrade.mark(package: tailscale(), running: running, bundles: bundles, extensions: .unknown)
        #expect(mark?.stale == false)
        #expect(mark?.unverified == true)
        #expect(mark?.note == "Couldn't check whether Tailscale restarted after the update.")
    }

    // Was `extensions: .unknown`, which pinned the wrong behavior: an extension
    // list that couldn't be read is not "nothing to say" (see the next test).
    @Test func aCurrentOrNotRunningAppWithAReadableExtensionListHasNothingToSay() {
        let bundles = [facts(Self.tsPath, "io.tailscale.ipn.macsys", version: "101.106.6")]
        let current = [RunningApp(path: Self.tsPath, bundleID: "io.tailscale.ipn.macsys", loadedVersion: "101.106.6", pid: 1)]
        #expect(StaleUpgrade.mark(package: tailscale(), running: current, bundles: bundles, extensions: .entries([])) == nil)
        #expect(StaleUpgrade.mark(package: tailscale(), running: [], bundles: bundles, extensions: .entries([])) == nil)
    }

    @Test func aCaskWithNoKnownBundleIDAndNoRunningAppIsNotMarkedWhenTheExtensionListWasRead() {
        // No appPaths, no quit ids, not running, no bundle facts: nothing names an app
        // whose extension could be checked, so a readable list leaves nothing to say.
        var plain = pkg("some-cask", kind: .cask, apps: [], quit: [])
        plain.appPaths = nil
        #expect(StaleUpgrade.mark(package: plain, running: [], bundles: [], extensions: .entries([])) == nil)
        // An unreadable list is still unverified.
        #expect(StaleUpgrade.mark(package: plain, running: [], bundles: [], extensions: .unknown)?.unverified == true)
    }

    @Test func anExtensionListThatCouldNotBeReadIsNeverACleanUpgrade() {
        let bundles = [facts(Self.tsPath, "io.tailscale.ipn.macsys", version: "101.106.6")]
        let current = [RunningApp(path: Self.tsPath, bundleID: "io.tailscale.ipn.macsys", loadedVersion: "101.106.6", pid: 1)]
        for running in [current, []] {
            let mark = StaleUpgrade.mark(package: tailscale(), running: running, bundles: bundles, extensions: .unknown)
            #expect(mark?.unverified == true)
            #expect(mark?.stale == false)
            #expect(mark?.note == "Couldn't check whether Tailscale restarted after the update.")
        }
    }
}

@MainActor
struct UnverifiedSessionTests {
    /// The upgrade worked: one quiet line, no warning box, title or count.
    @Test func unverifiedAppsAreOneQuietLine() async {
        let helper = StaleUpgradeSessionTests()
        var other = pkg("obsidian", kind: .cask, apps: ["/Applications/Obsidian.app"], quit: ["md.obsidian"])
        other.displayName = "Obsidian"
        let (s, gate) = helper.session([helper.maccy(), other])
        s.staleAfterStep = { p in
            StaleUpgradeMark(appName: p.displayName ?? "", bundleID: "org.p0deje.Maccy", stale: false,
                             note: RestartCopy.cantCheck("Maccy"), restartLine: "", extensionNote: nil, unverified: true)
        }
        gate.release()
        #expect(await waitUntil { s.isFinished })
        #expect(s.items[0].state == .done)
        #expect(s.needsRestart.isEmpty)
        #expect(s.restartUnverified == Set(s.items.map(\.id)))
        #expect(s.restartUnverifiedLine == "Reopen Maccy and Obsidian to be sure of using the new version.")
        #expect(s.title == "Upgrade complete")
        #expect(s.statusLine == "2 upgraded")
        #expect(s.sessionNotes.isEmpty)
        #expect(s.finishedCleanly)
        #expect(s.doneNotification != nil)
        #expect(s.resultsNotification?.title == "The upgrade finished")
    }

    private func tankard() -> Package {
        var p = pkg("tankard", kind: .cask, apps: ["/Applications/Tankard.app"], quit: ["net.mindtricks.tankard"])
        p.displayName = "Tankard"
        return p
    }

    private func staleMark(_ name: String) -> StaleUpgradeMark {
        StaleUpgradeMark(appName: name, bundleID: nil, stale: true, note: RestartCopy.stillRunning(name),
                         restartLine: RestartCopy.restartLine(name), extensionNote: nil)
    }

    /// The process that asks is the old Tankard: the sheet's own Relaunch
    /// line covers it, and a Restart would quit the only process that could
    /// open it again.
    @Test(arguments: [SelfBundleIdentity.State.replaced, .same])
    func tankardsOwnCaskIsNotCheckedForARestart(_ state: SelfBundleIdentity.State) async {
        let helper = StaleUpgradeSessionTests()
        let (s, gate) = helper.session([helper.maccy(), tankard()])
        s.selfReplacedCheck = { state }
        s.staleAfterStep = { p in self.staleMark(p.name) }
        gate.release()
        #expect(await waitUntil { s.isFinished })
        let maccy = s.items.first { $0.package.name == "maccy" }?.id
        #expect(s.needsRestart == Set([maccy].compactMap { $0 }))
        #expect(s.restartUnverified.isEmpty)
    }

    @Test func tankardAloneFinishesCleanly() async {
        let (s, gate) = StaleUpgradeSessionTests().session([tankard()])
        s.selfReplacedCheck = { .replaced }
        s.staleAfterStep = { p in self.staleMark(p.name) }
        gate.release()
        #expect(await waitUntil { s.isFinished })
        #expect(s.title == "Upgrade complete")
        #expect(s.finishedCleanly)
    }

    /// Its own bundle can't be read: no Relaunch line, so the quiet line names it.
    @Test func anUnreadableTankardIsNamedInTheQuietLine() async {
        let (s, gate) = StaleUpgradeSessionTests().session([tankard()])
        s.selfReplacedCheck = { .unreadable }
        s.staleAfterStep = { p in self.staleMark(p.name) }
        gate.release()
        #expect(await waitUntil { s.isFinished })
        #expect(s.needsRestart.isEmpty)
        #expect(s.restartUnverified == Set(s.items.map(\.id)))
        #expect(s.restartUnverifiedLine == "Reopen Tankard to be sure of using the new version.")
    }
}
