import Foundation
import Testing
import TankardCore
@testable import TankardAppModel

/// The small findings left after 0.9.18's hand test, and the uninstall and
/// upgrade-plan rows a user could notice (tank-astra-115, 120, 121, 123,
/// 127, 129).
@MainActor
struct SmallLeftoversTests {
    let preview = UninstallDryRunPreviewTests()

    nonisolated static func refusal(_ kegs: String, by: String, are: Bool = false) -> String {
        "Error: Refusing to uninstall \(kegs)\nbecause \(are ? "they are" : "it is") required by \(by), which is currently installed.\nYou can override this and force removal with:\n  brew uninstall --ignore-dependencies x\n"
    }

    // MARK: Turn On Apps

    @Test func addingATapDoesNotTalkAboutBottles() async throws {
        for scenario in [Demo.Variant.intelbrew, .arm64] {
            let store = AppStore(deps: Demo.dependencies(scenario, pace: 0), settings: testSettings())
            await store.start()
            await store.startSession(.tap, packages: [AppStore.tapPlaceholder(name: "homebrew/cask", url: nil)])
            let s = try #require(store.upgrade)
            #expect(!s.subtitle.lowercased().contains("bottle"), "\(s.subtitle)")
            #expect(!s.subtitle.contains("from source"), "\(s.subtitle)")
            #expect(!s.subtitle.isEmpty)
        }
    }

    func tapFrom(_ source: TapAddRequest.Source, exit: Int32 = 0) async throws -> AppStore {
        var deps = Demo.dependencies(.intelbrew, pace: 0)
        deps.streamRunner = FakeStreamRunner(log: CallLog()) { _, _ in exit }
        let store = AppStore(deps: deps, settings: testSettings())
        await store.start()
        store.requestEnableCasks(from: source)
        store.confirmAddTap()
        #expect(await waitUntil { store.upgrade?.action == .tap && store.upgrade?.isFinished == true })
        #expect(await waitUntil { !store.isRefreshing && store.refreshTask == nil })
        try await Task.sleep(for: .milliseconds(100))
        store.closeUpgrade()
        return store
    }

    @Test func doneAfterTurnOnAppsGoesBackToAdoptApps() async throws {
        let store = try await tapFrom(.adopt)
        #expect(await waitUntil { store.toolSheet == .adopt })
    }

    @Test func aTapAddedElsewhereOrFailedDoesNotOpenAdoptApps() async throws {
        for (source, exit) in [(TapAddRequest.Source.discover, Int32(0)), (.adopt, 1)] {
            let store = try await tapFrom(source, exit: exit)
            try await Task.sleep(for: .milliseconds(700))
            #expect(store.toolSheet == nil)
        }
    }

    // MARK: uninstalling several packages

    func formulae(_ store: AppStore) throws -> (Package, Package) {
        let all = store.packages.filter { $0.kind == .formula && !$0.pinned && Set($0.installedVersions).count <= 1 }
        try #require(all.count >= 2)
        return (all[0], all[1])
    }

    @Test func oneNeededPackageDoesNotStopTheOthers() async throws {
        let (store, log, stub, _) = try await preview.rig([.failed])
        let (a, b) = try formulae(store)
        stub.replaceAnswers([.failedWith(Self.refusal("/usr/local/Cellar/\(a.name)/1.0", by: "needy")), .ok(extras: [])])
        await store.startSession(.uninstall, packages: [a, b])
        #expect(await waitUntil { store.upgrade?.isFinished == true })
        #expect(store.upgrade?.items.map(\.package.id) == [b.id])
        #expect(log.count("uninstall") == 1)
        #expect(stub.dryRuns.dropFirst().allSatisfy { args in !args.contains { ($0 as NSString).lastPathComponent == a.name } })
    }

    @Test func aRefusedPackageSaysWhatNeedsIt() async throws {
        let (store, log, stub, p) = try await preview.rig([.failed])
        stub.replaceAnswers([.failedWith(Self.refusal("/usr/local/Cellar/\(p.name)/1.0", by: "needy"))])
        await store.startSession(.uninstall, packages: [p])
        #expect(await waitUntil { store.busyNotice != nil })
        #expect(store.busyNotice?.contains("needy") == true, "\(store.busyNotice ?? "")")
        #expect(store.upgrade == nil)
        #expect(log.count("uninstall") == 0)
    }

    /// An app and the formula it needs: brew refuses the formula when it is
    /// asked about alone, and takes both together.
    @Test func anAppAndTheFormulaItNeedsAreAskedAboutTogether() async throws {
        let (store, _, stub, _) = try await preview.rig([.failed])
        let (f, _) = try formulae(store)
        var c = f
        c.kind = .cask
        (c.id, c.name, c.fullName, c.tap) = ("cask:some-app", "some-app", "some-app", "homebrew/cask")
        stub.replaceAnswers([.raw("Would uninstall \(f.name) 1.0\nWould uninstall Cask \(c.name)\n==> Would autoremove 1 unneeded formula:\nshared-dep\n")])
        await store.startSession(.uninstall, packages: [c, f])
        #expect(await waitUntil { store.uninstallAutoremoveReview != nil || store.busyNotice != nil })
        #expect(store.uninstallAutoremoveReview?.extras == ["shared-dep"])
        #expect(stub.dryRuns.count == 1)
    }

    @Test func confirmingWhenBrewGotBusySaysSo() async throws {
        let (store, _, _, p) = try await preview.rig([.ok(extras: ["extra-a"])])
        await store.startSession(.uninstall, packages: [p])
        #expect(await waitUntil { store.uninstallAutoremoveReview != nil })
        store.putBackRunning = true
        store.confirmUninstallAutoremoveReview()
        #expect(await waitUntil(timeout: .seconds(3)) { store.busyNotice != nil })
        #expect(store.upgrade == nil)
        store.putBackRunning = false
    }

    // MARK: why an upgrade plan changed

    static let skippedNote = "skipped or left to their own updater"

    /// Skipping an app the plan already leaves out: the list gets shorter,
    /// what runs doesn't change.
    @Test func skippingAnAppThePlanLeavesOutIsSaid() async throws {
        var deps = Demo.dependencies(.arm64, pace: 0)
        let ssh = UpgradePlanSkipBaselineTests.ssh
        deps.remoteProbe = { ssh }
        deps.guiSession = { true }
        deps.remoteProbeTTL = 0
        let settings = testSettings()
        InsightSettings(defaults: settings.defaults).includeSelfUpdatingApps = true
        let s = AppStore(deps: deps, settings: settings)
        await s.start()
        await s.requestUpgradeAllPlan()
        let before = try #require(s.upgradePlan)
        let ts = try #require(before.remoteLeftOut.first { $0.name == "tailscale-app" })
        try #require(before.changedNote == nil)
        s.setVersionSkipped(ts, true)
        #expect(!s.revalidateUpgradePlan(), "what runs is the same: Confirm doesn't ask again")
        let after = try #require(s.upgradePlan)
        #expect(!after.remoteLeftOut.contains { $0.id == ts.id })
        #expect(after.changedNote?.contains(Self.skippedNote) == true, "\(after.changedNote ?? "none")")
    }

    /// "Include self-updating apps" turned off with one such app in the plan.
    @Test func anAppLeftToItsOwnUpdaterIsNotCalledUpgraded() async throws {
        let settings = testSettings()
        InsightSettings(defaults: settings.defaults).includeSelfUpdatingApps = true
        let s = AppStore(deps: Demo.dependencies(.arm64, pace: 0), settings: settings)
        await s.start()
        #expect(await waitUntil { s.packages.contains { $0.kind == .cask && $0.autoUpdates == true && $0.isUpgradeTarget } })
        let app = try #require(s.packages.first { $0.kind == .cask && $0.autoUpdates == true && $0.isUpgradeTarget })
        s.upgradePlan = s.makeUpgradePlan([app], explicit: false)
        s.insights.settings.includeSelfUpdatingApps = false
        try #require(s.packages.first { $0.id == app.id }?.selfUpdateHeld == true)
        s.revalidateUpgradePlan()
        let after = try #require(s.upgradePlan)
        #expect(after.rows.isEmpty)
        #expect(after.changedNote?.contains(Self.skippedNote) == true, "\(after.changedNote ?? "none")")
    }

    // MARK: Esc in What's Changed

    @Test func thePlanLetsGoOfEscWhileTheNotesAreOpen() async throws {
        guard #available(macOS 26, *) else { return }
        let store = AppStore(deps: Demo.dependencies(.intelbrew, pace: 0), settings: testSettings())
        let notes = try #require(store.whatsChanged)
        #expect(!notes.holdsEsc)
        notes.isShowing = true
        #expect(notes.holdsEsc)
        notes.isShowing = false
        #expect(!notes.holdsEsc, "the next Esc is the plan's")
    }
}
