import Foundation
import Testing
import TankardCore
@testable import TankardAppModel

// The interrupted-run offer ("Upgrade the Remaining N").
// Direction under test:
//  (i)  a package the user CHOSE by hand that is skipped or left to its own
//       updater: does it come back in the offer after the interruption?
//  (ii) a package the user SKIPPED: is it ever upgraded, or does it lose its
//       skip?
@MainActor
struct InterruptedRunJournalTests {
    func store() async throws -> (AppStore, Package, Package) {
        var deps = Demo.dependencies(.arm64, pace: 0.01)
        deps.remoteProbeTTL = 0
        let settings = testSettings()
        InsightSettings(defaults: settings.defaults).includeSelfUpdatingApps = true
        let s = AppStore(deps: deps, settings: settings)
        s.autoUpdate.conditions = FixedConditions(ac: nil, idle: nil, apps: [])
        await s.start()
        let formulas = s.upgradable.filter { $0.kind == .formula }
        try #require(formulas.count >= 2)
        return (s, formulas[0], formulas[1])
    }

    /// Pass true for a hand-picked run, false for Upgrade All, or omit for an older journal.
    func journal(_ s: AppStore, _ targets: [Package], handPicked: Bool? = nil) {
        let j = RunJournal(targets: targets.map(\.fullName), finished: nil, savedAt: Date(), handPicked: handPicked)
        s.settings.defaults.set(j.encoded(), forKey: RunJournal.key)
    }

    /// The ids a started run or an opened plan holds.
    func runIDs(_ s: AppStore) -> Set<String> {
        if let u = s.upgrade { return Set(u.items.map(\.package.id)) }
        if let p = s.upgradePlan { return Set(p.rows.map(\.package.id)) }
        return []
    }

    @Test func interruptedRunHandPickedStartSavesTargetIDs() async throws {
        let (s, chosen, _) = try await store()
        await s.startUpgrade([chosen])
        let j = try #require(s.settings.defaults.data(forKey: RunJournal.key).flatMap(RunJournal.decode))
        #expect(j.handPicked == true)
        #expect(j.targetIDs == [chosen.id])
    }

    @Test func interruptedRunUpgradeAllStartSavesOrigin() async throws {
        let (s, first, second) = try await store()
        s.report?.packages = [first, second] // No cask App Management prompt before the write.
        await s.startUpgrade(nil)
        let j = try #require(s.settings.defaults.data(forKey: RunJournal.key).flatMap(RunJournal.decode))
        #expect(j.handPicked == false)
        #expect(j.targetIDs == [first.id, second.id])
    }

    /// A hand-picked journal with no ids offers nothing, even when a skipped
    /// package in another tap is the only short-name match (`chosen` itself
    /// is gone). The same run written with package ids still offers only
    /// the chosen id.
    @Test func interruptedRunHandPickedJournalWithoutIdsOffersNothing() async throws {
        let (s, chosen, _) = try await store()
        try #require(chosen.fullName == chosen.name)
        var skipped = chosen
        skipped.tap = "other/tools"
        skipped.fullName = "other/tools/\(chosen.name)"
        skipped.id = "formula:\(skipped.fullName)"
        skipped.versionSkipped = true

        s.report?.packages = [skipped]
        try #require(skipped.name == chosen.name && skipped.fullName != chosen.fullName)
        try #require(s.packages.filter(\.isManualUpgradeTarget).map(\.id) == [skipped.id])
        try #require(!s.upgradable.contains { $0.id == skipped.id })
        journal(s, [chosen], handPicked: true)
        let saved = try #require(s.settings.defaults.data(forKey: RunJournal.key).flatMap(RunJournal.decode))
        #expect(saved.handPicked == true && saved.targetIDs == nil)
        #expect(!s.offerInterruptedRun())
        #expect(s.interruptedRun == nil)
        #expect(s.showUpgradeSheet == false)
        #expect(s.settings.defaults.data(forKey: RunJournal.key) == nil)

        s.report?.packages = [chosen, skipped]
        s.saveRunJournal([chosen], origin: .handPicked)
        try #require(s.offerInterruptedRun())
        let offer = try #require(s.interruptedRun)
        #expect(offer.packages.map(\.id) == [chosen.id])
    }

    /// An older journal has no hand-picked flag. A shared short name whose
    /// other package is skipped is not in `upgradable`, so the offer is only
    /// the strict-list match and says nothing was left out.
    @Test func interruptedRunOldJournalSharedShortNameOffersOnlyTheStrictMatch() async throws {
        let (s, chosen, _) = try await store()
        try #require(chosen.fullName == chosen.name)
        var skipped = chosen
        skipped.tap = "other/tools"
        skipped.fullName = "other/tools/\(chosen.name)"
        skipped.id = "formula:\(skipped.fullName)"
        skipped.versionSkipped = true
        s.report?.packages = [chosen, skipped]
        try #require(!s.upgradable.contains { $0.id == skipped.id })
        journal(s, [chosen, skipped], handPicked: nil)
        try #require(s.offerInterruptedRun())
        let offer = try #require(s.interruptedRun)
        #expect(offer.packages.map(\.id) == [chosen.id])
    }

    @Test func interruptedRunTruncatedJournalDoesNotOfferAnUpgrade() async throws {
        let (s, chosen, _) = try await store()
        s.saveRunJournal([chosen], origin: .handPicked)
        let data = try #require(s.settings.defaults.data(forKey: RunJournal.key))
        s.settings.defaults.set(Data(data.dropLast()), forKey: RunJournal.key)
        #expect(!s.offerInterruptedRun())
        #expect(s.interruptedRun == nil)
    }

    // (i) The user picked `chosen` (skipped version, allowed by hand) and
    // `other`; the run was interrupted. The offer should bring `chosen` back.
    @Test(arguments: [false, true])
    func interruptedRunChosenSkippedPackageIsOfferedAgain_FIX(held: Bool) async throws {
        let (s, other, chosenBase) = try await store()
        let chosen = held ? try #require(s.packages.first { $0.name == "google-chrome" && $0.isManualUpgradeTarget }) : chosenBase
        if held { s.setSelfUpdatePolicy(chosen, .app) } else { s.setVersionSkipped(chosen, true) }
        let now = try #require(s.packages.first { $0.id == chosen.id })
        try #require(held ? now.selfUpdateHeld == true : now.versionSkipped == true)
        // Ids, as a hand-picked run actually saves them. A journal without
        // ids offers nothing.
        s.saveRunJournal([other, now], origin: .handPicked)
        let offered = s.offerInterruptedRun()
        try #require(offered, "the other package is still offered")
        let ids = Set(try #require(s.interruptedRun).packages.map(\.id))
        #expect(ids.contains(other.id), "the unflagged package is offered")
        #expect(ids.contains(chosen.id), "the package the user chose by hand comes back in the offer")
    }

    @Test func interruptedRunUpgradeAllOmitsPackageSkippedBeforeRelaunch_GUARD() async throws {
        let (s, keep, skipped) = try await store()
        journal(s, [keep, skipped], handPicked: false)
        s.setVersionSkipped(skipped, true)
        try #require(s.offerInterruptedRun())
        let offer = try #require(s.interruptedRun)
        #expect(offer.packages.map(\.id) == [keep.id])
    }

    // (ii) A package skipped while the offer is open must not be upgraded by
    // its Upgrade button, and its skip must still be there afterwards.
    @Test func interruptedRunSkippedWhileOfferOpenIsNotUpgraded_FIX() async throws {
        let (s, keep, late) = try await store()
        journal(s, [keep, late])
        try #require(s.offerInterruptedRun())
        let offer = try #require(s.interruptedRun)
        try #require(Set(offer.packages.map(\.id)) == [keep.id, late.id])
        s.setVersionSkipped(late, true)
        await s.interruptedRunConfirm()
        let ids = runIDs(s)
        #expect(ids.contains(keep.id), "the other package runs")
        #expect(!ids.contains(late.id), "a version skipped while the offer was open is not upgraded")
        let after = try #require(s.packages.first { $0.id == late.id })
        #expect(after.versionSkipped == true, "the skip is still there")
    }

    // (ii) Skipped BEFORE the relaunch: it is not in the offer and keeps its skip.
    @Test func interruptedRunSkippedBeforeRelaunchIsNeverOfferedAndKeepsItsSkip_GUARD() async throws {
        let (s, keep, skipped) = try await store()
        s.setVersionSkipped(skipped, true)
        let skippedNow = try #require(s.packages.first { $0.id == skipped.id })
        journal(s, [keep, skippedNow])
        try #require(s.offerInterruptedRun())
        let ids = Set(try #require(s.interruptedRun).packages.map(\.id))
        #expect(ids.contains(keep.id))
        await s.interruptedRunConfirm()
        #expect(!runIDs(s).contains(skipped.id), "never upgraded")
        let after = try #require(s.packages.first { $0.id == skipped.id })
        #expect(after.versionSkipped == true, "keeps its skip")
    }

    // Hold gained while the offer is open: dropped too.
    @Test func interruptedRunHeldWhileOfferOpenIsNotUpgraded_FIX() async throws {
        let (s, keep, _) = try await store()
        let chrome = try #require(s.packages.first { $0.name == "google-chrome" && $0.isManualUpgradeTarget })
        journal(s, [keep, chrome])
        try #require(s.offerInterruptedRun())
        try #require(Set(try #require(s.interruptedRun).packages.map(\.id)) == [keep.id, chrome.id])
        s.setSelfUpdatePolicy(chrome, .app)
        await s.interruptedRunConfirm()
        let ids = runIDs(s)
        #expect(ids.contains(keep.id))
        #expect(!ids.contains(chrome.id), "a cask left to its own updater while the offer was open is not upgraded")
    }

    // PIN: a package that was already skipped AND hand-picked when the offer
    // opened still runs on confirm. Build the offer by hand to isolate the
    // comparison against the opening snapshot.
    @Test func interruptedRunAlreadySkippedAndPickedStillRunsOnConfirm_PIN() async throws {
        let (s, keep, picked) = try await store()
        s.setVersionSkipped(picked, true)
        let pickedNow = try #require(s.packages.first { $0.id == picked.id })
        try #require(pickedNow.versionSkipped == true)
        s.interruptedRun = InterruptedRunOffer(packages: [keep, pickedNow], total: 2,
                                               skippedWhenOpened: [picked.id], heldWhenOpened: [])
        await s.interruptedRunConfirm()
        let ids = runIDs(s)
        #expect(ids.contains(keep.id))
        #expect(ids.contains(picked.id), "already skipped when the offer opened, and picked by hand: it runs")
    }
}
