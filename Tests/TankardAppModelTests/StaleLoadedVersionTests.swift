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

    // Was `extensions: .unknown`, which pinned the wrong behaviour: an extension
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
    @Test func anUnverifiedAppIsNeverACleanUpgrade() async {
        let helper = StaleUpgradeSessionTests()
        let (s, gate) = helper.session([helper.maccy()])
        s.staleAfterStep = { _ in
            StaleUpgradeMark(appName: "Maccy", bundleID: "org.p0deje.Maccy", stale: false,
                             note: RestartCopy.cantCheck("Maccy"), restartLine: "", extensionNote: nil, unverified: true)
        }
        gate.release()
        #expect(await waitUntil { s.isFinished })
        #expect(s.items[0].state == .done)
        #expect(s.needsRestart.isEmpty)
        #expect(s.restartUnverified == Set([s.items[0].id]))
        #expect(s.title == "Upgrade finished; couldn't check restart")
        #expect(!s.finishedCleanly)
        #expect(s.doneNotification == nil)
        #expect(s.statusLine.contains("1 not checked for a restart"))
        #expect(s.sessionNotes.map(\.text).contains("Couldn't check whether Maccy restarted after the update."))
        #expect(s.resultsNotification?.title == "Upgrade finished; couldn't check restart")
    }
}
