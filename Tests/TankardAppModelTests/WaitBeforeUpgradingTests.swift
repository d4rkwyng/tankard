import Foundation
import os
import Testing
import TankardCore
@testable import TankardAppModel

/// "Wait before upgrading": when a version was first seen, which packages
/// wait, and every place that counts or upgrades. Only temporary files.

private let day: TimeInterval = 86_400
private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
private let brew = "/opt/homebrew"

private func offer(_ name: String, _ version: String?, kind: PackageKind = .formula, installed: String = "1.0", deps: [String] = []) -> Package {
    var p = pkg(name, kind: kind, deps: deps)
    p.installedVersion = installed
    p.installedVersions = [installed]
    p.currentVersion = version
    return p
}

@MainActor private final class Rig {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("tankard-wait-\(UUID().uuidString)/first-seen-versions.json")
    let defaults = testSettings().defaults
    var writeFails = false
    deinit {
        try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }
    /// A launch: reads the file again.
    func launch(_ now: Date = t0) -> FirstSeenVersions {
        FirstSeenVersions(url: url, defaults: defaults, write: { [weak self] data, url in
            if MainActor.assumeIsolated({ self?.writeFails ?? false }) { throw NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC)) }
            try data.write(to: url, options: .atomic)
        }, now: now)
    }
    func put(_ text: String) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }
    var aside: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path)) ?? []).filter { $0.contains(".unreadable-") }
    }
}

@MainActor struct FirstSeenVersionsTests {
    @Test func theWaitCountsFromTheFirstTimeItWasSeenAcrossLaunches() throws {
        let r = Rig(), xz = offer("xz", "1.1")
        r.launch().record([xz], prefix: brew, complete: true, now: t0)
        let next = r.launch(t0 + 2 * day)
        next.record([xz], prefix: brew, complete: true, now: t0 + 2 * day)
        #expect(next.waitingUntil(xz, prefix: brew, days: 3, now: t0 + 2 * day) == t0 + 3 * day)
        #expect(next.waitingUntil(xz, prefix: brew, days: 1, now: t0 + 2 * day) == nil)
        #expect(next.waitingUntil(xz, prefix: brew, days: 3, now: t0 + 3 * day) == nil, "over at that moment")
        #expect(next.waitingUntil(xz, prefix: brew, days: 0, now: t0) == nil, "off")
        #expect(next.problem == nil)
    }

    @Test func aNewerVersionStartsAgainAndAnOfferThatComesBackDoesNot() {
        let s = Rig().launch()
        s.record([offer("xz", "1.1")], prefix: brew, complete: true, now: t0)
        s.record([offer("xz", "1.2")], prefix: brew, complete: true, now: t0 + 5 * day)
        #expect(s.waitingUntil(offer("xz", "1.2"), prefix: brew, days: 7, now: t0 + 5 * day) == t0 + 12 * day)
        s.record([offer("xz", "1.1")], prefix: brew, complete: true, now: t0 + 6 * day)
        #expect(s.waitingUntil(offer("xz", "1.1"), prefix: brew, days: 7, now: t0 + 6 * day) == t0 + 7 * day)
        for n in 0..<30 { s.record([offer("xz", "2.\(n)")], prefix: brew, complete: true, now: t0 + 7 * day + Double(n)) }
        #expect(s.entries.count <= 5, "a package doesn't fill the file")
        #expect(s.entries.contains { $0.version == "2.29" })
    }

    @Test func onlyAVersionThatHasANumberWaits() {
        let s = Rig().launch()
        var current = offer("done", "1.0"); current.upgradeAvailable = false
        let odd = [offer("a", nil), offer("b", "", kind: .cask), offer("c", "latest", kind: .cask), current]
        s.record(odd, prefix: brew, complete: true, now: t0)
        #expect(s.entries.isEmpty)
        for p in odd { #expect(s.waitingUntil(p, prefix: brew, days: 14, now: t0) == nil, "\(p.name)") }
    }

    @Test func twoHomebrewsAndTwoKindsDoNotShare() {
        let s = Rig().launch()
        s.record([offer("docker", "1.1")], prefix: brew, complete: true, now: t0)
        s.record([offer("docker", "1.1", kind: .cask)], prefix: "/usr/local", complete: true, now: t0 + day)
        s.record([offer("docker", "1.1")], prefix: "/usr/local", complete: true, now: t0 + 2 * day)
        #expect(s.waitingUntil(offer("docker", "1.1"), prefix: brew, days: 3, now: t0 + 2 * day) == t0 + 3 * day, "another Homebrew's read drops nothing here")
        #expect(s.waitingUntil(offer("docker", "1.1"), prefix: "/usr/local", days: 3, now: t0 + 2 * day) == t0 + 5 * day)
    }

    @Test func anUninstalledPackageStartsAgainButOnlyACompleteReadProvesItGone() {
        let s = Rig().launch(), xz = offer("xz", "1.1"), jq = offer("jq", "1.1")
        s.record([xz, jq], prefix: brew, complete: true, now: t0)
        s.record([jq], prefix: brew, complete: false, now: t0 + day)
        #expect(s.entries.count == 2, "a partial read proves nothing")
        var odd = offer("odd", nil); odd.upgradeAvailable = false; odd.unreadable = "no receipt"
        s.record([jq, odd], prefix: brew, complete: true, now: t0 + day)
        #expect(s.entries.count == 2, "the one brew couldn't read may be it")
        s.record([jq], prefix: brew, complete: true, now: t0 + day)
        #expect(s.entries.map(\.id) == [jq.id])
        s.record([xz, jq], prefix: brew, complete: true, now: t0 + 2 * day)
        #expect(s.waitingUntil(xz, prefix: brew, days: 3, now: t0 + 2 * day) == t0 + 5 * day)
    }

    @Test func aRenamedPackageKeepsItsDate() {
        let s = Rig().launch(), old = offer("old", "1.1")
        s.record([old], prefix: brew, complete: true, now: t0)
        var new = offer("new", "1.1"); new.formerIDs = [old.id]
        s.record([new], prefix: brew, complete: true, now: t0 + day)
        #expect(s.waitingUntil(new, prefix: brew, days: 3, now: t0 + day) == t0 + 3 * day)
        #expect(s.entries.count == 1)
    }

    @Test func aClockSetBackNeverMakesTheWaitLongerThanItsDays() {
        let r = Rig(), s = r.launch(), xz = offer("xz", "1.1")
        s.record([xz], prefix: brew, complete: true, now: t0 + 400 * day)
        #expect(s.waitingUntil(xz, prefix: brew, days: 7, now: t0) == t0 + 7 * day)
        s.record([xz], prefix: brew, complete: true, now: t0)
        #expect(r.launch(t0 + day).waitingUntil(xz, prefix: brew, days: 7, now: t0 + day) == t0 + 7 * day, "and it doesn't start again each time")
        #expect(s.waitingUntil(xz, prefix: brew, days: 7, now: t0 + 400 * day) == nil, "a clock set forward ends it early")
    }

    // MARK: the file

    @Test func aFailedSaveHoldsForItsDaysAndNotForeverOverRelaunches() throws {
        let r = Rig(), xz = offer("xz", "1.1")
        r.writeFails = true
        for d in 0..<3 {
            let now = t0 + Double(d) * day, s = r.launch(now)
            s.record([xz], prefix: brew, complete: true, now: now)
            #expect(s.waitingUntil(xz, prefix: brew, days: 3, now: now) == t0 + 3 * day, "day \(d)")
            #expect(s.problem == .notSaved)
        }
        let late = r.launch(t0 + 3 * day)
        late.record([xz], prefix: brew, complete: true, now: t0 + 3 * day)
        #expect(late.waitingUntil(xz, prefix: brew, days: 3, now: t0 + 3 * day) == nil)
        r.writeFails = false
        late.record([xz], prefix: brew, complete: true, now: t0 + 3 * day)
        #expect(late.problem == nil, "saved with the next read, though nothing changed")
        let jq = offer("jq", "1.1"), after = r.launch(t0 + 4 * day)
        after.record([xz, jq], prefix: brew, complete: true, now: t0 + 4 * day)
        #expect(after.waitingUntil(jq, prefix: brew, days: 3, now: t0 + 4 * day) == t0 + 7 * day, "a full wait again")
    }

    @Test func aFailedSaveLeavesTheFileAsItWas() throws {
        let r = Rig()
        r.launch().record([offer("xz", "1.1")], prefix: brew, complete: true, now: t0)
        let before = try Data(contentsOf: r.url)
        r.writeFails = true
        let s = r.launch()
        s.record([offer("jq", "1.1")], prefix: brew, complete: true, now: t0 + day)
        #expect(try Data(contentsOf: r.url) == before)
        r.writeFails = false
        s.record([offer("jq", "1.1")], prefix: brew, complete: false, now: t0 + 2 * day)
        #expect(r.launch().waitingUntil(offer("jq", "1.1"), prefix: brew, days: 3, now: t0 + 2 * day) == t0 + 4 * day)
    }

    @Test func aDamagedFileIsSetAsideOnceAndSaid() throws {
        let r = Rig(), xz = offer("xz", "1.1")
        try r.put("[{\"prefix\": \"/opt/ho")
        let s = r.launch()
        #expect(s.problem == .restarted)
        s.record([xz], prefix: brew, complete: true, now: t0)
        #expect(s.problem == .restarted, "still said: the waits did start again")
        #expect(r.aside.count == 1)
        let next = r.launch(t0 + day)
        next.record([xz], prefix: brew, complete: true, now: t0 + day)
        #expect(next.problem == .restarted, "for as long as a wait can last")
        #expect(next.waitingUntil(xz, prefix: brew, days: 3, now: t0 + day) == t0 + 3 * day, "not again on the next launch")
        #expect(r.launch(t0 + 15 * day).problem == nil)
        #expect(r.aside.count == 1)
    }

    /// A launch from the saved list reads no Homebrew. Seen in a VM: the
    /// dates weren't saved until the next read, so relaunches started the
    /// waits again each time.
    @Test func aWaitFoundInTheSavedListIsSavedWithoutARead() throws {
        let r = Rig(), xz = offer("xz", "1.1")
        try r.put("[{\"id\": \"form")
        for launch in 0..<3 {
            let now = t0 + Double(launch) * day, s = r.launch(now)
            #expect(s.waitingUntil(xz, prefix: brew, days: 7, now: now) == t0 + 7 * day)
            s.saveAdded(now: now)
        }
        #expect(r.aside.count == 1)
        r.writeFails = true
        let s = r.launch(t0 + 3 * day)
        _ = s.waitingUntil(offer("jq", "2"), prefix: brew, days: 7, now: t0 + 3 * day)
        s.saveAdded(now: t0 + 3 * day)
        #expect(s.problem == .notSaved)
        #expect(r.launch(t0 + 3 * day).entries.map(\.id) == [xz.id], "the file is as it was")
    }

    @Test func oneDamagedEntryCostsOnlyItself() throws {
        let r = Rig(), xz = offer("xz", "1.1"), jq = offer("jq", "1.1")
        r.launch().record([xz, jq], prefix: brew, complete: true, now: t0)
        let text = try String(contentsOf: r.url, encoding: .utf8)
        try r.put(text.replacingOccurrences(of: "\"id\" : \"\(jq.id)\"", with: "\"id\" : 7"))
        for d in 1...3 {
            let s = r.launch(t0 + Double(d) * day)
            #expect(s.problem == .restarted)
            s.record([xz, jq], prefix: brew, complete: true, now: t0 + Double(d) * day)
            #expect(s.waitingUntil(xz, prefix: brew, days: 7, now: t0 + Double(d) * day) == t0 + 7 * day)
            #expect(s.waitingUntil(jq, prefix: brew, days: 7, now: t0 + Double(d) * day) == t0 + 8 * day)
            #expect(r.aside.count == 1, "set aside once, not at every launch")
        }
    }

    @Test func aFileThatCannotBeReadIsNotWrittenOver() throws {
        let r = Rig(), xz = offer("xz", "1.1")
        r.launch().record([xz], prefix: brew, complete: true, now: t0)
        let fm = FileManager.default
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: r.url.path)
        let s = r.launch(t0 + day)
        s.record([xz], prefix: brew, complete: true, now: t0 + day)
        #expect(s.problem == .notSaved)
        #expect(s.waitingUntil(xz, prefix: brew, days: 3, now: t0 + day) == t0 + 4 * day)
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: r.url.path)
        s.record([xz], prefix: brew, complete: true, now: t0 + day)
        #expect(s.problem == nil)
        #expect(s.waitingUntil(xz, prefix: brew, days: 3, now: t0 + day) == t0 + 3 * day, "the earlier date is back")
    }

    @Test func anotherRunningTankardsEntriesStay() {
        let r = Rig(), a = r.launch(), b = r.launch(), xz = offer("xz", "1.1"), jq = offer("jq", "1.1")
        a.record([xz], prefix: brew, complete: false, now: t0)
        b.record([jq], prefix: brew, complete: false, now: t0 + day)
        #expect(Set(r.launch().entries.map(\.id)) == [xz.id, jq.id])
    }

    @Test func nothingIsWrittenWhenNothingChanged() throws {
        let r = Rig(), s = r.launch(), xz = offer("xz", "1.1")
        s.record([xz], prefix: brew, complete: true, now: t0)
        try FileManager.default.removeItem(at: r.url)
        s.record([xz], prefix: brew, complete: true, now: t0 + day)
        #expect(!FileManager.default.fileExists(atPath: r.url.path))
    }
}

@MainActor struct WaitPlanTests {
    func auto(_ packages: [Package], _ rules: UpgradeRuleSnapshot = .init()) -> (run: [String], skipped: [String: AutoUpdateSkip]) {
        let r = AutoUpdateSafeMode.plan(packages, classifier: CompileClassifier(), running: [], dontQuitApps: false, rules: rules)
        return (r.run.map(\.name), Dictionary(uniqueKeysWithValues: r.skipped.map { ($0.package.name, $0.reason) }))
    }

    @Test func anAutomaticRunHoldsItAndWhatWouldPullItIn() {
        var lib = offer("lib", "1.1"); lib.waitingUntil = t0
        let app = offer("app", "1.1", deps: ["lib"]), other = offer("other", "1.1")
        let r = auto([lib, app, other])
        #expect(r.run == ["other"])
        #expect(r.skipped == ["lib": .waiting(t0), "app": .dependencyHeldByRules("lib")])
        #expect(AutoUpdateSkip.waiting(t0).text == "waiting until \(WaitText.day(t0))")
        var tool = offer("tool", "1.1", deps: ["base"]); tool.waitingUntil = t0
        #expect(auto([offer("base", "1.1"), tool]).skipped["base"] == .dependentHeldByRules("tool"))
    }

    @Test func onlyAManualUpgradeTakesIt() {
        var p = offer("xz", "1.1")
        #expect(p.isUpgradeTarget)
        p.waitingUntil = t0
        #expect(!p.isUpgradeTarget && p.isManualUpgradeTarget)
        #expect(PackageFilter.waiting.includes(p) && !PackageFilter.upgrades.includes(p))
        #expect(UpgradeBanner.text(p) == "Newer version: 1.0 → 1.1 (waiting until \(WaitText.day(t0)))")
        #expect(MenuBarSummary(packages: [p]).count == 0)
        #expect(UpgradeNotificationDiff.keys([p]).isEmpty)
    }

    @Test func thePlanNamesTheWaitingOnesBrewUpgradesAlong() {
        var lib = offer("lib", "1.1"); lib.waitingUntil = t0
        let mid = offer("mid", "1.1", deps: ["lib"]), app = offer("app", "1.1", deps: ["mid"]), other = offer("other", "1.1")
        let all = [lib, mid, app, other]
        let plan = UpgradePlan(packages: [app, other], classifier: CompileClassifier(), among: all)
        #expect(plan.waitingAlong.map(\.name) == ["lib"], "also through another dependency")
        #expect(plan.needsConfirmation && plan.waitingAlongNote?.contains("lib") == true)
        let alone = UpgradePlan(packages: [other], classifier: CompileClassifier(), among: all)
        #expect(alone.waitingAlong.isEmpty && alone.waitingAlongNote == nil && !alone.needsConfirmation)
        #expect(UpgradePlan(packages: [app, lib], classifier: CompileClassifier(), among: all).waitingAlong.isEmpty, "picked by hand")
    }

    /// brew looks for the dependents of what it was asked to upgrade, not of
    /// their dependencies (seen in a VM: pkgconf took ruby-build and
    /// openssl@4 along, not curl, which also needs openssl@4).
    @Test func thePlanDoesNotNameWhatBrewLeavesAlone() {
        func waiting(_ name: String, deps: [String] = []) -> Package { var p = offer(name, "1.1", deps: deps); p.waitingUntil = t0; return p }
        let tool = offer("tool", "1.1")
        let all = [tool, waiting("ssl"), waiting("build", deps: ["tool", "ssl"]), waiting("curl", deps: ["ssl"])]
        let plan = UpgradePlan(packages: [tool], classifier: CompileClassifier(), among: all)
        #expect(Set(plan.waitingAlong.map(\.name)) == ["build", "ssl"])
        #expect(plan.waitingAlongNote?.contains("may also upgrade") == true)
    }

    @Test func theFilterShowsHowManyWait() throws {
        #expect(PackageFilter.segmented.firstIndex(of: .waiting) == 2)
        #expect(PackageFilter.visibleSegmented(selected: .all) { $0 == .waiting ? 2 : 0 } == [.all, .upgrades, .waiting])
        #expect(PackageFilter.visibleSegmented(selected: .all) { _ in 0 } == [.all, .upgrades])
        var a = offer("a", "1.1"); a.waitingUntil = t0
        let b = offer("b", "1.1")
        let some = try #require(SummaryText.upgrades(StatusSummary(packages: [a, b]), targets: [b], waiting: 1))
        #expect(some.0 == "1 upgrade ready" && some.1.hasSuffix("· 1 waiting") && !some.1.contains("not included"))
        let none = try #require(SummaryText.upgrades(StatusSummary(packages: [a]), targets: [], waiting: 1))
        #expect(none.0 == "1 upgrade waiting")
        var pinned = offer("c", "1.1"); pinned.pinned = true
        let mixed = try #require(SummaryText.upgrades(StatusSummary(packages: [a, pinned]), targets: [], waiting: 1))
        #expect(mixed.0 == "1 upgrade waiting" && mixed.1 == "(1 not included)")
    }

    @Test func aDateIsSaidByMonthAndDay() {
        let d = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 28, hour: 15))!
        #expect(WaitText.day(d, locale: Locale(identifier: "en_US")) == "December 28")
    }

    @Test func theSettingIsKeptAndAnOddValueIsOff() {
        let d = testSettings().defaults, r = UpgradeRulesSettings(defaults: d)
        #expect(r.waitDays == 0)
        var told = 0
        r.onSkipsChange = { told += 1 }
        r.waitDays = 7
        #expect(told == 1 && UpgradeRulesSettings(defaults: d).waitDays == 7)
        d.set(5, forKey: UpgradeRulesSettings.Key.waitDays)
        #expect(UpgradeRulesSettings(defaults: d).waitDays == 0)
    }
}

@MainActor struct WaitStoreTests {
    private final class Clock: Sendable {
        let at = OSAllocatedUnfairLock(initialState: Date())
        func advance(_ t: TimeInterval) { at.withLock { $0 += t } }
    }
    private func store(_ clock: Clock, days: Int = 0, url: URL? = nil) async -> AppStore {
        var deps = Demo.dependencies(.arm64, pace: 0)
        deps.now = { clock.at.withLock { $0 } }
        deps.firstSeenURL = url
        let settings = testSettings()
        InsightSettings(defaults: settings.defaults).includeSelfUpdatingApps = true
        let s = AppStore(deps: deps, settings: settings)
        s.upgradeRules.waitDays = days
        s.autoUpdate.conditions = FixedConditions(ac: nil, idle: nil, apps: [])
        await s.start()
        await s.insights.waitForIdle()
        return s
    }

    @Test func theDateIsRecordedWhileTheSettingIsOff() async throws {
        let clock = Clock(), s = await store(clock), n = s.upgradable.count
        try #require(n > 1)
        clock.advance(2 * day)
        s.upgradeRules.waitDays = 1
        #expect(s.upgradable.count == n, "seen two days ago")
        s.upgradeRules.waitDays = 7
        #expect(s.upgradable.isEmpty)
        #expect(s.count(.waiting) == n)
        s.upgradeRules.waitDays = 0
        #expect(s.upgradable.count == n && s.count(.waiting) == 0)
    }

    @Test func allOfThemComeBackWhenTheWaitIsOver() async throws {
        let clock = Clock(), s = await store(clock, days: 3)
        try #require(s.upgradable.isEmpty && s.count(.waiting) > 0)
        #expect(s.upgradeBarButton.count == 0)
        #expect(s.nextWaitEnd != nil, "a look is due when the first one ends")
        clock.advance(3 * day + 60)
        s.applyInsights()
        #expect(s.count(.waiting) == 0 && !s.upgradable.isEmpty)
        #expect(s.nextWaitEnd == nil)
    }

    @Test func aPackageHeldForAnotherReasonIsNotWaitingToo() async throws {
        let s = await store(Clock(), days: 3)
        let p = try #require(s.packages.first { $0.waitingUntil != nil })
        s.setVersionSkipped(p, true)
        let now = try #require(s.packages.first { $0.id == p.id })
        #expect(now.waitingUntil == nil && now.versionSkipped == true)
        #expect(UpgradeBanner.text(now).contains("skipped"))
    }

    @Test func aKnownVulnerabilityEndsAFormulasWait() async throws {
        let s = await store(Clock(), days: 14)
        var f = try #require(s.packages.first { $0.waitingUntil != nil && $0.kind == .formula })
        var c = try #require(s.packages.first { $0.waitingUntil != nil && $0.kind == .cask })
        f.vulnerabilities = [PackageVulnerability(id: "CVE-1", severity: .high)]
        c.vulnerabilities = f.vulnerabilities
        var r = try #require(s.report)
        r.packages = [f, c]
        let marked = s.markWaiting(r).packages
        #expect(marked[0].waitingUntil == nil && marked[0].isUpgradeTarget)
        #expect(marked[1].waitingUntil != nil)
    }

    @Test func upgradeNowUpgradesThatOneOnly() async throws {
        let s = await store(Clock(), days: 7)
        let p = try #require(s.packages.first { p in
            p.waitingUntil != nil && p.kind == .formula && !s.deps.classifier.upgradeMethod(p).compiles
                && UpgradePlan(packages: [p], classifier: s.deps.classifier, among: s.packages).waitingAlong.isEmpty
        })
        await s.upgradeNow(p)
        #expect(await waitUntil { s.upgrade?.isFinished == true })
        let run = try #require(s.upgrade)
        #expect(run.items.map(\.package.id) == [p.id])
        #expect(s.count(.waiting) > 0)
    }

    @Test func upgradeAllStartsNothingWhileAllWait() async throws {
        let s = await store(Clock(), days: 7)
        await s.requestUpgrade()
        #expect(s.upgradePlan == nil && s.upgrade == nil)
    }

    @Test func anUpgradeAllPlanDropsOneThatStartedWaiting() async throws {
        let s = await store(Clock())
        let two = Array(s.upgradable.prefix(2))
        s.upgradePlan = s.makeUpgradePlan(two, explicit: false)
        s.upgradeRules.waitDays = 7
        let plan = try #require(s.upgradePlan)
        #expect(plan.rows.isEmpty && plan.changedNote?.contains("wait") == true, "\(plan.changedNote ?? "")")
    }

    @Test func aPlanPickedByHandKeepsItAndSaysSo() async throws {
        let s = await store(Clock(), days: 7)
        let two = Array(s.packages.filter { $0.waitingUntil != nil }.prefix(2))
        s.upgradePlan = s.makeUpgradePlan(two, explicit: true)
        #expect(!s.revalidateUpgradePlan())
        let plan = try #require(s.upgradePlan)
        #expect(plan.rows.count == 2 && plan.needsConfirmation)
        #expect(plan.upgradeAllLeftOutNote?.contains("waiting") == true)
        s.selectedIDs = Set(two.map(\.id))
        #expect(s.upgradeBarButton.count == 2 && s.upgradeBarButton.help.contains("waiting"))
    }

    @Test func oneThatWasWaitingWhenTheRequestOpenedStays() async throws {
        let s = await store(Clock(), days: 7)
        let p = try #require(s.packages.first { $0.waitingUntil != nil })
        let plan = s.makeUpgradePlan([p], explicit: false)
        #expect(plan.waitingWhenOpened == [p.id] && plan.origin.waitingWhenOpened == [p.id])
        s.upgradePlan = plan
        s.revalidateUpgradePlan()
        #expect(s.upgradePlan?.rows.count == 1)
        var new = AppManagementPrompt(reason: .firstUse, action: .upgrade, packages: [p])
        new.origin = PlanOrigin(isUpgradeAll: true, skippedWhenOpened: [], heldWhenOpened: [])
        #expect(!s.appManagementUpgradeStillHolds(new, run: [p]), "it started waiting while the prompt was up")
        #expect(s.upgradePlan?.rows.isEmpty == true)
        s.upgradePlan = nil
        var known = AppManagementPrompt(reason: .firstUse, action: .upgrade, packages: [p])
        known.origin = plan.origin
        #expect(s.appManagementUpgradeStillHolds(known, run: [p]))
    }

    @Test func anInterruptedRunDropsOneThatStartedWaiting() async throws {
        let s = await store(Clock())
        let two = Array(s.upgradable.prefix(2))
        s.interruptedRun = InterruptedRunOffer(packages: two, total: 2)
        s.upgradeRules.waitDays = 7
        await s.interruptedRunConfirm()
        #expect(s.upgradePlan == nil && s.upgrade == nil)
        s.interruptedRun = InterruptedRunOffer(packages: two, total: 2, waitingWhenOpened: Set(two.map(\.id)))
        await s.interruptedRunConfirm()
        #expect(s.upgradePlan != nil || s.upgrade != nil, "it was waiting when the offer opened")
    }

    @Test func anAutomaticRunLeavesThemAndLogsWhy() async throws {
        let s = await store(Clock(), days: 7)
        await s.autoUpdate.run(store: s, notifier: nil)
        let run = try #require(s.autoUpdate.log.latest)
        #expect(run.upgraded.isEmpty)
        #expect(run.skipped.contains { $0.detail.hasPrefix("waiting until ") }, "\(run.skipped.map(\.detail))")
    }

    @Test func turningItOnSavesADateThatWasMissing() async throws {
        let rig = Rig(), s = await store(Clock(), url: rig.url), n = s.upgradable.count
        try FileManager.default.removeItem(at: rig.url)
        s.firstSeen.seed([])
        s.upgradeRules.waitDays = 7
        #expect(s.count(.waiting) == n)
        #expect(rig.launch().entries.count == n)
    }

    @Test func aReadSavesTheRecordForThisHomebrew() async throws {
        let r = Rig(), s = await store(Clock(), url: r.url)
        let saved = r.launch(Date()).entries
        let prefix = try #require(s.report).host.prefix
        #expect(!saved.isEmpty && Set(saved.map(\.prefix)) == [prefix])
        #expect(Set(s.upgradable.map(\.id)).isSubset(of: Set(saved.map(\.id))))
    }
}
