import Foundation
import Testing
import TankardCore
@testable import TankardAppModel

// tank-astra-135: the interrupted-run offer ("Upgrade the Remaining N").
// Direction under test:
//  (i)  a package the user CHOSE by hand that is skipped or left to its own
//       updater: does it come back in the offer after the interruption?
//  (ii) a package the user SKIPPED: is it ever upgraded, or does it lose its
//       skip?
@MainActor
struct TankAstra135Tests {
    func store() async throws -> (AppStore, Package, Package) {
        var deps = Demo.dependencies(.arm64, pace: 0.01)
        deps.remoteProbeTTL = 0
        let s = AppStore(deps: deps, settings: testSettings())
        s.autoUpdate.conditions = FixedConditions(ac: nil, idle: nil, apps: [])
        await s.start()
        let formulas = s.upgradable.filter { $0.kind == .formula }
        try #require(formulas.count >= 2)
        return (s, formulas[0], formulas[1])
    }

    func journal(_ s: AppStore, _ targets: [Package]) {
        let j = RunJournal(targets: targets.map(\.fullName), finished: nil, savedAt: Date())
        s.settings.defaults.set(j.encoded(), forKey: RunJournal.key)
    }

    /// The ids a started run or an opened plan holds.
    func runIDs(_ s: AppStore) -> Set<String> {
        if let u = s.upgrade { return Set(u.items.map(\.package.id)) }
        if let p = s.upgradePlan { return Set(p.rows.map(\.package.id)) }
        return []
    }

    // (i) The user picked `chosen` (skipped version, allowed by hand) and
    // `other`; the run was interrupted. The offer should bring `chosen` back.
    @Test(arguments: [false, true])
    func astra135ChosenSkippedPackageIsOfferedAgain_FIX(held: Bool) async throws {
        let (s, other, chosenBase) = try await store()
        let chosen = held ? try #require(s.packages.first { $0.name == "google-chrome" && $0.isManualUpgradeTarget }) : chosenBase
        if held { s.setSelfUpdatePolicy(chosen, .app) } else { s.setVersionSkipped(chosen, true) }
        let now = try #require(s.packages.first { $0.id == chosen.id })
        try #require(held ? now.selfUpdateHeld == true : now.versionSkipped == true)
        journal(s, [other, now])
        let offered = s.offerInterruptedRun()
        try #require(offered, "the other package is still offered")
        let ids = Set(try #require(s.interruptedRun).packages.map(\.id))
        #expect(ids.contains(other.id), "the unflagged package is offered")
        #expect(ids.contains(chosen.id), "the package the user chose by hand comes back in the offer")
    }

    // (ii) A package skipped while the offer is open must not be upgraded by
    // its Upgrade button, and its skip must still be there afterwards.
    @Test func astra135SkippedWhileOfferOpenIsNotUpgraded_FIX() async throws {
        let (s, keep, late) = try await store()
        journal(s, [keep, late])
        try #require(s.offerInterruptedRun())
        let offer = try #require(s.interruptedRun)
        try #require(Set(offer.packages.map(\.id)) == [keep.id, late.id])
        s.setVersionSkipped(late, true)
        s.interruptedRunConfirm()
        let ids = runIDs(s)
        #expect(ids.contains(keep.id), "the other package runs")
        #expect(!ids.contains(late.id), "a version skipped while the offer was open is not upgraded")
        let after = try #require(s.packages.first { $0.id == late.id })
        #expect(after.versionSkipped == true, "the skip is still there")
    }

    // (ii) Skipped BEFORE the relaunch: it is not in the offer and keeps its skip.
    @Test func astra135SkippedBeforeRelaunchIsNeverOfferedAndKeepsItsSkip_GUARD() async throws {
        let (s, keep, skipped) = try await store()
        s.setVersionSkipped(skipped, true)
        let skippedNow = try #require(s.packages.first { $0.id == skipped.id })
        journal(s, [keep, skippedNow])
        try #require(s.offerInterruptedRun())
        let ids = Set(try #require(s.interruptedRun).packages.map(\.id))
        #expect(ids.contains(keep.id))
        s.interruptedRunConfirm()
        #expect(!runIDs(s).contains(skipped.id), "never upgraded")
        let after = try #require(s.packages.first { $0.id == skipped.id })
        #expect(after.versionSkipped == true, "keeps its skip")
    }
}
