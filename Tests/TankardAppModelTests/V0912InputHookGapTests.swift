import Foundation
import os
import Testing
import TankardCore
@testable import TankardAppModel

/// 0.9.12: a cask on the input-hook list is matched to its running
/// app by the bundle ID read from the installed app's Info.plist, not by
/// token alone; an app that can't be identified is held, never upgraded
/// while open. And a Stop that leaves a closed app closed says so.
@MainActor
struct V0912InputHookGapTests {
    let hsPath = "/Applications/Hammerspoon.app"

    func rig(running: [RunningApp], resolver: @escaping @Sendable (String) -> String?, block: Bool = false) async throws
        -> V0912InputHookQuitStoreTests.Rig {
        let r = try await V0912InputHookQuitStoreTests().rig(running: running, block: block)
        var rep = try #require(r.store.report)
        let i = try #require(rep.packages.firstIndex { $0.id == r.wispr.id })
        rep.packages[i].id = "cask:homebrew/cask/hammerspoon"
        rep.packages[i].name = "hammerspoon"
        rep.packages[i].fullName = "homebrew/cask/hammerspoon"
        rep.packages[i].appPaths = [hsPath]
        rep.packages[i].quitBundleIDs = nil
        r.store.report = rep
        r.store.bundleIDResolver = resolver
        return V0912InputHookQuitStoreTests.Rig(store: r.store, conditions: r.conditions, seen: r.seen, wispr: rep.packages[i], clock: r.clock)
    }

    /// (a) The running app is listed by bundle ID under another path (moved,
    /// or run from a disk image): found through the ID the installed app has.
    @Test func aTokenOnlyCaskIsQuitByTheBundleIDResolvedFromItsInstalledApp() async throws {
        let moved = RunningApp(path: "/Volumes/Backup/Hammerspoon.app", bundleID: "org.hammerspoon.Hammerspoon")
        let r = try await rig(running: [moved]) { $0 == "/Applications/Hammerspoon.app" ? "org.hammerspoon.Hammerspoon" : nil }
        let s = try await V0912InputHookQuitStoreTests().run(r)
        #expect(r.conditions.quitRequests == [moved])
        #expect(r.seen.caskStarts("hammerspoon").first?.appRunning == false)
        #expect(s.items.first { $0.package.name == "hammerspoon" }?.state == .done)
    }

    /// (b) The ID can't be read and the app is open (found by its path): the
    /// step is held; nothing is quit blindly, brew is not started.
    @Test func anUnresolvableIDWithTheAppRunningByPathHoldsTheStep() async throws {
        let byPath = RunningApp(path: hsPath, bundleID: nil)
        let r = try await rig(running: [byPath]) { _ in nil }
        let s = try await V0912InputHookQuitStoreTests().run(r)
        #expect(r.conditions.quitRequests.isEmpty)
        #expect(r.seen.caskStarts("hammerspoon").isEmpty, "upgraded while open")
        #expect(s.items.first { $0.package.name == "hammerspoon" }?.state == .skipped)
        #expect(s.appNotices.contains { $0.contains("Hammerspoon") }, "\(s.appNotices)")
    }

    /// Automatic runs find the open app through the resolved ID too.
    @Test func anAutomaticRunSkipsAnAppOpenUnderAResolvedID() {
        let p = pkg("hammerspoon", kind: .cask, apps: ["/Applications/Hammerspoon.app"], quit: [])
        let moved = RunningApp(path: "/Volumes/Backup/Hammerspoon.app", bundleID: "org.hammerspoon.Hammerspoon")
        let plan = AutoUpdateSafeMode.plan([p], classifier: CompileClassifier(), running: [moved], dontQuitApps: false,
                                           resolveBundleID: { _ in "org.hammerspoon.Hammerspoon" })
        #expect(plan.run.isEmpty)
        #expect(plan.skipped.contains { if case .inputHookRunning = $0.reason { true } else { false } })
    }

    /// A Stop in the middle of the step leaves the app we closed closed: said.
    @Test func aStopMidStepSaysTheAppWeClosedIsStillClosed() async throws {
        let r = try await V0912InputHookQuitStoreTests().rig(running: [wisprApp], block: true)
        await r.store.requestUpgrade([r.wispr])
        if r.store.upgradePlan != nil { await r.store.confirmUpgradePlan() }
        let s = try #require(r.store.upgrade)
        #expect(await waitUntil { s.current != nil && !r.seen.starts.isEmpty })
        s.stopNow()
        #expect(await waitUntil { s.isFinished })
        #expect(r.conditions.calls == ["quit com.electron.wispr-flow"])
        #expect(s.appNotices.contains { $0.contains("Wispr Flow") && $0.contains("still closed") }, "\(s.appNotices)")
    }

    /// Guard: the quit is always the polite one. Nothing in Sources may call
    /// a force-terminate (the brief: never force-terminate).
    @Test func noSourceFileForceTerminatesAnApp() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let files = FileManager.default.enumerator(at: root.appendingPathComponent("Sources"), includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" } ?? []
        try #require(files.count > 50)
        let offenders = files.filter { (try? String(contentsOf: $0, encoding: .utf8))?.contains("forceTerminate") == true }
        #expect(offenders.isEmpty, "\(offenders.map(\.lastPathComponent))")
    }
}
