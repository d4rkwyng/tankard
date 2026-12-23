import AskpassSupport
import Foundation
import os
import Testing
@testable import TankardCore
@testable import TankardAppModel

// Tests for guards that nothing pinned: each fails when its guard is taken out.

/// tank-astra-46: the helper leaves its mark through `AskpassDecision.record`,
/// which the ticket tests run for real. main.swift can't be run in a test (its
/// parent must be sudo), so its two calls are checked in the source.
struct V0917AskpassRecordTests {
    typealias T = AskpassTicket

    private func withTicket(_ body: (T.Ticket, String) throws -> Void) throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("tankard-rec-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: base) }
        try SleepChild.with { child in
            _ = try #require(T.issue(pid: child.ticket.pid, environment: [Askpass.askpassKey: "/x/h"], directory: base + "/t"))
            try body(child.ticket, base + "/t")
        }
    }

    @Test func stopNowLeavesTheMarkWithItsReason() throws {
        try withTicket { t, dir in
            var d = AskpassDecision()
            d.decideCancel(.stopNow)
            d.record(on: t, in: dir)
            #expect(T.isCancelled(t, in: dir))
            #expect(T.cancelReason(t, in: dir) == .stopNow)
        }
    }

    @Test func okWithdrawsALostStopNowAndLeavesNoMark() throws {
        try withTicket { t, dir in
            var d = AskpassDecision()
            d.decideOK()
            #expect(T.requestStop(t, in: dir))
            d.record(on: t, in: dir)
            #expect(!T.stopRequested(t, in: dir))
            #expect(!T.isCancelled(t, in: dir))
        }
    }

    @Test func aDialogThatEndedUndecidedCountsAsCancelled() throws {
        try withTicket { t, dir in
            AskpassDecision().record(on: t, in: dir)
            #expect(T.isCancelled(t, in: dir))
        }
    }

    @Test func theHelperRecordsBeforeTheDialogAndBeforeItSendsOrExits() throws {
        let main = try v094Source("tankard-askpass/main.swift")
        let parts = main.components(separatedBy: "endDecision.record(on: matchedTicket, in: ticketDir)")
        try #require(parts.count == 3)
        #expect(parts[0].hasSuffix("endDecision.decideCancel(.stopNow)\n    "))
        #expect(parts[1].contains("app.runModal(for: panel)"))
        #expect(parts[1].hasSuffix("if snapshotPath == nil, let matchedTicket, let ticketDir {\n    "))
        #expect(parts[2].hasPrefix("\n}\nguard snapshotPath == nil, endDecision.sendsPassword else { exit(1) }"))
    }
}

/// tank-astra-44: Return starts Clean Up only in the branch where nothing a
/// rollback needs would go.
struct V0917CleanupReturnKeyTests {
    @Test func returnIsOnlyOnTheButtonThatRemovesNoRollbackVersion() throws {
        let source = try v094Source("TankardApp/ActivitySheets.swift")
        let start = try #require(source.range(of: "struct CleanupSheet: View {"))
        let end = try #require(source.range(of: "private func results(", range: start.upperBound..<source.endIndex))
        let sheet = source[start.upperBound..<end.lowerBound]
        let branch = try #require(sheet.range(of: "if cleanup.cleanUpIsDefault {"))
        let other = try #require(sheet.range(of: "} else {", range: branch.upperBound..<sheet.endIndex))
        let safe = sheet[branch.upperBound..<other.lowerBound]
        #expect(safe.contains(".keyboardShortcut(.defaultAction)"))
        #expect(sheet.components(separatedBy: ".defaultAction").count == 2)
        #expect(sheet[other.upperBound...].contains("store.startCleanup()"))
    }
}

/// The lock wait, for the runs that had no test of it.
@MainActor
struct V0917LockWaitGapTests {
    typealias Group = V0912GroupPreconditionTests
    typealias Wait = V0912LockWaitPreconditionTests

    /// A fallback step waits for brew's lock; a foreign helper appears in
    /// brew.env meanwhile. The retry is refused, and so are the steps after it.
    @Test func aFallbackStepsRetryIsRefusedWhenAForeignHelperAppears() async throws {
        let rig = Group()
        let box = BrewEnvBox()
        let st = await rig.store(box, runner: EnvRecordingRunner())
        let client = try st.resolvedClient()
        let calls = V097PasswordGroupTests.Calls()
        let first = ["upgrade", "--cask", "a"]
        let s = rig.session(calls: calls, precondition: st.foreignAskpassPrecondition(client, action: .upgrade, foreignAtStart: nil),
                            lockWait: Wait.wait { box.files = Group.foreignFiles },
                            brew: { args, out in
                                if args == Group.groupArgs { out(Data(Group.ambiguous.utf8)); return 1 }
                                if args == first { out(Data(Group.lockedLine.utf8)); return 1 }
                                return 0
                            }, found: { _ in nil })
        #expect(await waitUntil { s.isFinished })
        #expect(s.group?.fallback.count == 3)
        #expect(calls.brews == [["upgrade", "--formula", "xz"], Group.groupArgs, first])
        #expect(s.items.dropFirst().allSatisfy { $0.state == .failed(-1) })
        if case .foreignHelper = s.sudoOutcome {} else { Issue.record("not a foreign-helper outcome: \(String(describing: s.sudoOutcome))") }
    }

    /// `brew autoremove` removes what is unused when it starts. The list was
    /// looked at before brew's lock was found held, so it doesn't wait and
    /// start again on a list nobody saw.
    @Test func removeUnusedDoesNotStartAgainAfterALockWait() async throws {
        var deps = Demo.dependencies(.intelbrew, pace: 0)
        let log = CallLog()
        let runs = OSAllocatedUnfairLock(initialState: 0)
        deps.streamRunner = FakeStreamRunner(log: log) { args, out in
            guard args.first == "autoremove", runs.withLock({ $0 += 1; return $0 }) == 1 else { return 0 }
            out(Data(Wait.lockedLine("/usr/local/Cellar/libyaml").utf8))
            return 1
        }
        deps.lockWait = Wait.wait()
        let store = AppStore(deps: deps)
        await store.start()
        store.openAutoremove()
        let a = try #require(store.autoremove)
        #expect(await waitUntil { a.phase == .ready })
        await store.startAutoremove()
        let s = try #require(store.upgrade)
        #expect(await waitUntil { s.isFinished })
        #expect(log.count("autoremove") == 1)
        #expect(s.failureKinds == [.locked])
    }

    /// GUARD: Clean Up still waits for the lock and runs again.
    @Test func cleanUpStartsAgainAfterALockWait() async throws {
        var deps = Demo.dependencies(.intelbrew, pace: 0)
        let log = CallLog()
        let runs = OSAllocatedUnfairLock(initialState: 0)
        deps.streamRunner = FakeStreamRunner(log: log) { args, out in
            guard args.first == "cleanup", runs.withLock({ $0 += 1; return $0 }) == 1 else { return 0 }
            out(Data(Wait.lockedLine("/usr/local/Cellar/xz").utf8))
            return 1
        }
        deps.lockWait = Wait.wait()
        let store = AppStore(deps: deps)
        await store.start()
        store.openCleanup()
        let c = try #require(store.cleanup)
        #expect(await waitUntil { c.phase == .ready && !c.measuringCache })
        await store.startCleanup()
        let s = try #require(store.upgrade)
        #expect(await waitUntil { s.isFinished })
        #expect(log.count("cleanup") == 2)
        #expect(s.items.allSatisfy { $0.state == .done })
    }
}

/// Confirm, when an app of the plan was opened and the session changed too.
@MainActor
struct V0917OpenedAppAndResplitTests {
    let rig = TankG443ConfirmResplitTests()

    /// Upgrade All with a formula, Chrome and Tailscale; Chrome is closed.
    private func open(_ session: RemoteSession) async throws -> (AppStore, OSAllocatedUnfairLock<RemoteSession>, OSAllocatedUnfairLock<[RunningApp]>, UpgradePlan) {
        let probe = OSAllocatedUnfairLock(initialState: session)
        let store = await rig.store(probe: probe)
        let kept = try rig.formula(store)
        try rig.keepOutdated(store, names: ["tailscale-app", "google-chrome", kept.name])
        store.demoRequirePassword("tailscale-app")
        let running = OSAllocatedUnfairLock<[RunningApp]>(initialState: [])
        store.insights.dontQuitAppsDuringUpgrade = false
        store.autoUpdate.conditions = OpenApps { _ in running.withLock { $0 } }
        await store.requestUpgrade()
        let plan = try #require(store.upgradePlan)
        try #require(plan.runningApps.isEmpty)
        try #require(plan.rows.contains { $0.package.name == "google-chrome" })
        return (store, probe, running, plan)
    }

    private func openChrome(_ store: AppStore, _ running: OSAllocatedUnfairLock<[RunningApp]>) throws {
        let chrome = try #require(store.packages.first { $0.name == "google-chrome" })
        let path = try #require(chrome.appPaths?.first)
        running.withLock { $0 = [RunningApp(path: path, bundleID: nil)] }
    }

    @Test func aSessionThatStartedStillLeavesTheCriticalCaskOut() async throws {
        let (store, probe, running, opened) = try await open(RemoteSession.none)
        try #require(opened.rows.contains { $0.package.name == "tailscale-app" })
        try openChrome(store, running)
        let ssh = TankG443ConfirmResplitTests.ssh
        probe.withLock { $0 = ssh }
        await store.confirmUpgradePlan()
        #expect(store.upgrade == nil)
        let plan = try #require(store.upgradePlan)
        #expect(plan.id == opened.id)
        #expect(!plan.rows.contains { $0.package.name == "tailscale-app" })
        #expect(plan.remoteLeftOut.map(\.name) == ["tailscale-app"])
    }

    @Test func aSessionThatEndedNamesTheAppBrewWouldNowQuit() async throws {
        let (store, probe, running, opened) = try await open(TankG443ConfirmResplitTests.ssh)
        try #require(opened.remoteLeftOut.map(\.name) == ["tailscale-app"])
        try openChrome(store, running)
        probe.withLock { $0 = RemoteSession.none }
        await store.confirmUpgradePlan()
        #expect(store.upgrade == nil)
        let plan = try #require(store.upgradePlan)
        #expect(plan.rows.contains { $0.package.name == "tailscale-app" })
        #expect(plan.runningApps.contains { $0.packageID == "cask:google-chrome" })
    }
}
