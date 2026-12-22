import Foundation
import os
import Testing
import TankardCore
@testable import TankardAppModel

// 0.9.12: automatic runs have their own remote-safe rule. Unattended, nobody
// can answer a dropped connection, so class A and B casks wait while the FULL
// probe (SSH included, never `consoleDriven`) sees any peer, or can't be read.
@MainActor
struct V0912AutoRemoteTests {
    static let header = "Proto Recv-Q Send-Q  Local Address          Foreign Address        (state)"
    static let console = GUISession.Facts(uid: 501, euid: 501, consoleUID: 501, hasGraphicAccess: true)
    static let sshOnly = header + "\ntcp4  0  0  100.89.204.83.22  100.70.1.1.50122  ESTABLISHED"
    static let tunnel = sshOnly + """

    tcp4  0  0  127.0.0.1.5900   127.0.0.1.52311  ESTABLISHED
    tcp4  0  0  127.0.0.1.52311  127.0.0.1.5900   ESTABLISHED
    """

    /// The two probes as the live app wires them from one netstat reading:
    /// interactive (`consoleDriven`) and automatic (the full `parse`).
    static func probes(_ netstat: String, gui: GUISession.Facts = console)
        -> (interactive: RemoteSession, auto: RemoteSession) {
        (RemoteSessionProbe.consoleDriven(RemoteSessionProbe.parse(netstat: netstat), gui: gui,
                                          loopbackViewer: RemoteSessionProbe.hasLoopbackViewer(netstat: netstat)),
         RemoteSessionProbe.parse(netstat: netstat))
    }

    /// The arm64 demo (outdated casks, all self-updating: included). The
    /// first ordinary outdated cask is class B through the user's list; the
    /// rest are ordinary (tailscale-app, class A, is outdated too).
    func rig(interactive: RemoteSession = .none, auto: @escaping @Sendable () -> RemoteSession?,
             critical: Bool = true) async throws -> (store: AppStore, envs: EnvLog, critical: String, others: [String]) {
        var deps = Demo.dependencies(.arm64, pace: 0)
        let envs = EnvLog()
        deps.streamRunner = RecordingRunner(inner: deps.streamRunner, log: envs)
        deps.remoteProbe = { interactive }
        deps.autoRemoteProbe = auto
        deps.guiSession = { true }
        deps.remoteProbeTTL = 0
        let store = AppStore(deps: deps, settings: testSettings())
        await store.start()
        store.autoUpdate.calendar = utc
        store.insights.settings.dontQuitAppsDuringUpgrade = true
        store.insights.settings.includeSelfUpdatingApps = true
        #expect(await waitUntil { store.packages.filter { $0.kind == .cask && $0.isUpgradeTarget }.count >= 2 })
        let casks = store.packages.filter { $0.kind == .cask && $0.isUpgradeTarget }.map(\.name).sorted()
        // The demo's greedy list holds tailscale-app (built-in class A): it is
        // outdated in every rig. "Ordinary" casks are those no list classifies
        // (built-in A or B), so an "ordinary cask upgraded" assert can't pass by
        // a connection-critical one slipping through.
        let ordinary = casks.filter { name in
            store.packages.first { $0.kind == .cask && $0.name == name }
                .map { ConnectionCritical.classify($0, userTokens: []) == nil } ?? false
        }
        let token = try #require(ordinary.first)
        if critical { store.insights.settings.connectionCriticalCasks = token }
        // No critical cask at all: leave tailscale-app out of scope.
        else { store.autoUpdate.settings.defaults.set(ordinary, forKey: "autoUpdateOnly") }
        store.autoUpdate.settings.enabled = true
        return (store, envs, token, ordinary.filter { $0 != token })
    }

    func caskUpgrades(_ envs: EnvLog) -> [String] {
        envs.calls.filter { $0.0.first == "upgrade" && $0.0.contains("--cask") }.compactMap { $0.0.last }
    }

    // (1) auto run + console GUI session + an SSH peer only.
    @Test func autoRunSkipsCriticalCasksOverSshEvenAtTheConsole() async throws {
        let p = Self.probes(Self.sshOnly)
        #expect(!p.interactive.isRemote && p.auto.isRemote, "consoleDriven drops the SSH peer; the full probe keeps it")
        let r = try await rig(interactive: p.interactive, auto: { p.auto })
        let run = try #require(await r.store.autoUpdate.run(store: r.store, notifier: nil))
        let skip = AutoUpdateSkip.remoteSessionConnected.text
        #expect(skip == "a remote session is connected")
        #expect(run.skipped.contains { $0.name == r.critical && $0.detail == skip })
        #expect(!caskUpgrades(r.envs).contains { $0.hasSuffix(r.critical) })
        #expect(!run.upgraded.contains { $0.name == r.critical } && !run.failed.contains { $0.name == r.critical })
        // Everything else still runs: a cask no list classifies, by name.
        #expect(!r.others.isEmpty)
        #expect(run.upgraded.contains { r.others.contains($0.name) })
        #expect(run.upgraded.contains { !$0.isCask })
    }

    // (2) interactive click + console session + SSH only: local, the cask runs.
    @Test func interactiveConsoleSessionOverSshOnlyStaysLocal() async throws {
        let p = Self.probes(Self.sshOnly)
        let r = try await rig(interactive: p.interactive, auto: { p.auto })
        await r.store.refreshRemotePolicy()
        #expect(!r.store.remotePolicyNow().isRemote)
        let critical = try #require(r.store.packages.first { $0.name == r.critical })
        let plan = r.store.makeUpgradePlan([critical], explicit: true)
        #expect(plan.remoteDeferred.isEmpty)
        #expect(plan.rows.map(\.package.name) == [r.critical])
    }

    // (3) Screen Sharing tunnelled over SSH: remote on both paths.
    @Test func tunnelledScreenSharingIsRemoteForAutoAndInteractive() async throws {
        let p = Self.probes(Self.tunnel)
        let r = try await rig(interactive: p.interactive, auto: { p.auto })
        await r.store.refreshRemotePolicy()
        #expect(r.store.remotePolicyNow().isRemote)
        let critical = try #require(r.store.packages.first { $0.name == r.critical })
        #expect(r.store.makeUpgradePlan([critical], explicit: true).remoteDeferred.map(\.name) == [r.critical])
        let run = try #require(await r.store.autoUpdate.run(store: r.store, notifier: nil))
        #expect(run.skipped.contains { $0.name == r.critical && $0.detail == AutoUpdateSkip.remoteSessionConnected.text })
        #expect(!caskUpgrades(r.envs).contains { $0.hasSuffix(r.critical) })
    }

    @Test func noPeerUpgradesCriticalCasksAsBefore() async throws {
        let r = try await rig(auto: { RemoteSession.none })
        let run = try #require(await r.store.autoUpdate.run(store: r.store, notifier: nil))
        #expect(run.upgraded.contains { $0.name == r.critical })
        #expect(!run.skipped.contains { $0.detail == AutoUpdateSkip.remoteSessionConnected.text })
    }

    /// Unreadable (nil) is the unattended direction: skip, never run, and the
    /// reason says the check failed, not that a session is connected.
    @Test func unreadableProbeSkipsCriticalCasks() async throws {
        let r = try await rig(auto: { nil })
        let run = try #require(await r.store.autoUpdate.run(store: r.store, notifier: nil))
        #expect(AutoUpdateSkip.remoteCheckFailed.text == "couldn't check for remote sessions")
        #expect(run.skipped.contains { $0.name == r.critical && $0.detail == AutoUpdateSkip.remoteCheckFailed.text })
        #expect(!run.skipped.contains { $0.detail == AutoUpdateSkip.remoteSessionConnected.text })
        #expect(!caskUpgrades(r.envs).contains { $0.hasSuffix(r.critical) })
        #expect(!r.others.isEmpty)
        #expect(run.upgraded.contains { r.others.contains($0.name) })
    }

    /// The real VM capture: a truncated IPv6 SSH peer is remote on the auto
    /// path, and the unreadable-foreign-field fallback does the same.
    @Test func truncatedIPv6AndUnreadablePeersSkipOnTheAutoPath() async throws {
        // Verbatim from a macOS 15 VM (ssh -6 over link-local); see V0910RemoteSessionTests.vmIPv6.
        let line = Self.header + "\ntcp6       0      0  fe80::1c33:a6e6:.22    fe80::d011:e5ff:.55733 ESTABLISHED"
        let garbled = Self.header + "\ntcp6  0  0  fe80::1c33:a6e6:.22  garbled  ESTABLISHED"
        for text in [line, garbled] {
            let p = Self.probes(text)
            #expect(p.auto.isRemote && !p.interactive.isRemote, "console rule drops SSH; the auto probe keeps it")
            let r = try await rig(interactive: p.interactive, auto: { p.auto })
            let run = try #require(await r.store.autoUpdate.run(store: r.store, notifier: nil))
            #expect(run.skipped.contains { $0.name == r.critical && $0.detail == AutoUpdateSkip.remoteSessionConnected.text })
            #expect(!caskUpgrades(r.envs).contains { $0.hasSuffix(r.critical) })
            #expect(run.upgraded.contains { r.others.contains($0.name) })
        }
    }

    /// A peer who connects after the plan was made is caught right before the step.
    @Test func peerConnectingMidRunIsCaughtBeforeTheStep() async throws {
        let calls = OSAllocatedUnfairLock(initialState: 0)
        let ssh = RemoteSession(peers: [.init(service: .ssh, address: "100.70.1.1", viaTailscale: true)])
        let r = try await rig(auto: { calls.withLock { $0 += 1; return $0 == 1 ? RemoteSession.none : ssh } })
        let run = try #require(await r.store.autoUpdate.run(store: r.store, notifier: nil))
        #expect(calls.withLock { $0 } >= 2, "read again right before the step")
        #expect(run.skipped.contains { $0.name == r.critical && $0.detail == AutoUpdateSkip.remoteSessionConnected.text })
        #expect(!caskUpgrades(r.envs).contains { $0.hasSuffix(r.critical) })
    }

    /// No connection-critical cask waiting: netstat is never run.
    @Test func probeIsNotReadWithoutACriticalCask() async throws {
        let calls = OSAllocatedUnfairLock(initialState: 0)
        let ssh = RemoteSession(peers: [.init(service: .ssh, address: "100.70.1.1", viaTailscale: true)])
        let r = try await rig(auto: { calls.withLock { $0 += 1 }; return ssh }, critical: false)
        let run = try #require(await r.store.autoUpdate.run(store: r.store, notifier: nil))
        #expect(calls.withLock { $0 } == 0)
        #expect(run.upgraded.contains { $0.isCask })
    }

    /// The built-in lists too, and a dry run shows the skip.
    @Test func builtinClassAAndBAreSkippedInPlan() {
        func cask(_ n: String) -> Package {
            var p = Package.placeholder(kind: .cask, name: n)
            p.upgradeAvailable = true
            return p
        }
        let pkgs = [cask("tailscale-app"), cask("rustdesk"), cask("anydesk"), cask("zerotier-one")]
        func plan(_ connected: Bool) -> AutoUpdatePlan {
            AutoUpdateSafeMode.plan(pkgs, classifier: CompileClassifier(), running: [], dontQuitApps: true,
                                    remote: connected ? .connected : .clear)
        }
        #expect(plan(true).run.isEmpty)
        #expect(plan(true).skipped.map(\.reason) == Array(repeating: .remoteSessionConnected, count: 4))
        #expect(plan(false).skipped.isEmpty)
    }
}
