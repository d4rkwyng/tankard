import Foundation
import Testing
import TankardCore
@testable import TankardAppModel

// Interrupted-run resume matches package identity (kind + qualified name),
// not the short name. A formula and a cask can share `foo`.
@MainActor
struct InterruptedRunIdentityTests {
    func store() async throws -> AppStore {
        var deps = Demo.dependencies(.arm64, pace: 0.01)
        deps.remoteProbeTTL = 0
        let settings = testSettings()
        InsightSettings(defaults: settings.defaults).includeSelfUpdatingApps = true
        let s = AppStore(deps: deps, settings: settings)
        s.autoUpdate.conditions = FixedConditions(ac: nil, idle: nil, apps: [])
        await s.start()
        return s
    }

    func formula(_ name: String, tap: String = "homebrew/core", fullName: String? = nil) -> Package {
        var p = Package.command(name)
        let qualified = fullName ?? name
        p.id = "formula:\(tap)/\(name)"
        if qualified.contains("/") { p.id = "formula:\(qualified)" }
        p.kind = .formula
        p.name = name
        p.fullName = qualified
        p.tap = tap
        p.installedVersion = "1.0"
        p.installedVersions = ["1.0"]
        p.currentVersion = "1.1"
        p.upgradeAvailable = true
        p.upgradeHasBottle = true
        p.status = .bottle
        return p
    }

    func cask(_ name: String, tap: String = "homebrew/cask", fullName: String? = nil) -> Package {
        var p = Package.command(name)
        let qualified = fullName ?? name
        p.id = "cask:\(tap)/\(name)"
        if qualified.contains("/") { p.id = "cask:\(qualified)" }
        p.kind = .cask
        p.name = name
        p.fullName = qualified
        p.tap = tap
        p.installedVersion = "1.0"
        p.installedVersions = ["1.0"]
        p.currentVersion = "1.1"
        p.upgradeAvailable = true
        p.upgradeHasBottle = nil
        p.status = .cask
        p.autoUpdates = false
        return p
    }

    func journal(targets: [String], ids: [Package.ID]? = nil, handPicked: Bool? = false) -> RunJournal {
        RunJournal(targets: targets, finished: nil, savedAt: Date(timeIntervalSince1970: 1_700_000_000),
                   handPicked: handPicked, targetIDs: ids)
    }

    func runIDs(_ s: AppStore) -> Set<String> {
        if let u = s.upgrade { return Set(u.items.map(\.package.id)) }
        if let p = s.upgradePlan { return Set(p.rows.map(\.package.id)) }
        return []
    }

    @Test func formulaJournalDoesNotMatchSameNamedCask() {
        let f = formula("foo")
        let c = cask("foo")
        let j = journal(targets: [f.fullName], ids: [f.id])
        #expect(j.remaining(in: [f, c]).map(\.id) == [f.id])
        #expect(!j.remaining(in: [f, c]).contains { $0.kind == .cask })
    }

    @Test func caskJournalDoesNotMatchSameNamedFormula() {
        let f = formula("foo")
        let c = cask("foo")
        let j = journal(targets: [c.fullName], ids: [c.id])
        #expect(j.remaining(in: [f, c]).map(\.id) == [c.id])
        #expect(!j.remaining(in: [f, c]).contains { $0.kind == .formula })
    }

    @Test func formulaAndCaskEntriesBothResumeWhenBothWereRecorded() {
        let f = formula("foo")
        let c = cask("foo")
        let j = journal(targets: [f.fullName, c.fullName], ids: [f.id, c.id])
        #expect(Set(j.remaining(in: [f, c]).map(\.id)) == [f.id, c.id])
    }

    @Test func tappedFormulaAndCaskResumeByQualifiedIdentity() {
        let core = formula("foo")
        let tapped = formula("foo", tap: "someone/tools", fullName: "someone/tools/foo")
        let tappedCask = cask("bar", tap: "someone/apps", fullName: "someone/apps/bar")
        let otherCask = cask("bar")
        let j = journal(targets: [tapped.fullName, tappedCask.fullName], ids: [tapped.id, tappedCask.id])
        let left = j.remaining(in: [core, tapped, otherCask, tappedCask])
        #expect(left.map(\.id) == [tapped.id, tappedCask.id])
    }

    @Test func shortNameDoesNotMatchADifferentTap() {
        let core = formula("foo")
        let tapped = formula("foo", tap: "someone/tools", fullName: "someone/tools/foo")
        let j = journal(targets: [core.fullName], ids: [core.id])
        #expect(j.remaining(in: [core, tapped]).map(\.id) == [core.id])
    }

    @Test func interruptedFormulaOfferDoesNotIncludeSameNamedCask() async throws {
        let s = try await store()
        let f = formula("foo")
        let c = cask("foo")
        s.report?.packages = [f, c]
        try #require(Set(s.upgradable.map(\.id)) == [f.id, c.id])
        s.saveRunJournal([f], origin: PlanOrigin(isUpgradeAll: true, skippedWhenOpened: [], heldWhenOpened: []))
        let saved = try #require(s.settings.defaults.data(forKey: RunJournal.key).flatMap(RunJournal.decode))
        #expect(saved.targetIDs == [f.id])
        try #require(s.offerInterruptedRun())
        let offer = try #require(s.interruptedRun)
        #expect(offer.packages.map(\.id) == [f.id])
        await s.interruptedRunConfirm()
        #expect(runIDs(s) == [f.id])
        #expect(!runIDs(s).contains(c.id))
    }

    @Test func interruptedCaskOfferDoesNotIncludeSameNamedFormula() async throws {
        let s = try await store()
        let f = formula("foo")
        let c = cask("foo")
        s.report?.packages = [f, c]
        s.saveRunJournal([c], origin: .handPicked)
        try #require(s.offerInterruptedRun())
        let offer = try #require(s.interruptedRun)
        #expect(offer.packages.map(\.id) == [c.id])
        #expect(!offer.packages.contains { $0.id == f.id })
    }

    @Test func upgradeAllSavesPackageIDsForEveryTarget() async throws {
        let s = try await store()
        let f = formula("foo")
        let c = cask("foo")
        s.report?.packages = [f, c]
        s.saveRunJournal([f, c], origin: PlanOrigin(isUpgradeAll: true, skippedWhenOpened: [], heldWhenOpened: []))
        let saved = try #require(s.settings.defaults.data(forKey: RunJournal.key).flatMap(RunJournal.decode))
        #expect(saved.targets == ["foo", "foo"])
        #expect(saved.targetIDs == [f.id, c.id])
        try #require(s.offerInterruptedRun())
        #expect(Set(try #require(s.interruptedRun).packages.map(\.id)) == [f.id, c.id])
    }

    @Test func legacyJournalJSONWithoutIDsDecodes() throws {
        let json = """
        {"targets":["foo","someone/tools/bar"],"finished":1,"savedAt":1700000000}
        """
        let j = try #require(RunJournal.decode(Data(json.utf8)))
        #expect(j.targets == ["foo", "someone/tools/bar"])
        #expect(j.finished == 1)
        #expect(j.handPicked == nil)
        #expect(j.targetIDs == nil)
        let f = formula("foo")
        #expect(j.remaining(in: [f]).map(\.id) == [f.id])
    }

    @Test func legacyJournalJSONWithUnknownKeysAndMistypedOptionalsDecodes() throws {
        let json = """
        {"targets":["wget"],"savedAt":1700000000,"finished":"nope","handPicked":"yes","targetIDs":"formula:wget","extra":true}
        """
        let j = try #require(RunJournal.decode(Data(json.utf8)))
        #expect(j.targets == ["wget"])
        #expect(j.finished == nil)
        #expect(j.handPicked == nil)
        #expect(j.targetIDs == nil)
        let wget = formula("wget")
        #expect(j.remaining(in: [wget]).map(\.id) == [wget.id])
    }

    @Test func truncatedOrEmptyJournalJSONDoesNotDecode() {
        #expect(RunJournal.decode(Data()) == nil)
        #expect(RunJournal.decode(Data("{".utf8)) == nil)
        #expect(RunJournal.decode(Data(#"{"targets":["foo"]}"#.utf8)) == nil)
        #expect(RunJournal.decode(Data(#"{"savedAt":1}"#.utf8)) == nil)
    }

    @Test func legacyFullNameDoesNotMatchShortNameOfAnotherPackage() {
        let tapped = formula("foo", tap: "someone/tools", fullName: "someone/tools/foo")
        let j = journal(targets: ["foo"], ids: nil, handPicked: nil)
        #expect(j.remaining(in: [tapped]).isEmpty)
        let core = formula("foo")
        #expect(j.remaining(in: [core, tapped]).map(\.id) == [core.id])
    }

    @Test func legacySharedFullNameListedOnceOffersNeitherKind() {
        let f = formula("foo")
        let c = cask("foo")
        let j = journal(targets: ["foo"], ids: nil, handPicked: nil)
        #expect(j.remaining(in: [f, c]).isEmpty)
    }

    @Test func legacySharedFullNameListedTwiceOffersBothKinds() {
        let f = formula("foo")
        let c = cask("foo")
        let j = journal(targets: ["foo", "foo"], ids: nil, handPicked: false)
        #expect(Set(j.remaining(in: [f, c]).map(\.id)) == [f.id, c.id])
    }

    @Test func legacyUniqueCaskFullNameStillResumes() {
        let c = cask("firefox")
        let j = journal(targets: ["firefox"], ids: nil, handPicked: nil)
        #expect(j.remaining(in: [c]).map(\.id) == [c.id])
    }

    @Test func encodedJournalRoundTripsIDsAndFullNames() throws {
        let f = formula("foo")
        let original = journal(targets: [f.fullName], ids: [f.id], handPicked: true)
        let data = try #require(original.encoded())
        let decoded = try #require(RunJournal.decode(data))
        #expect(decoded == original)
    }
}
