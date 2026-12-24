import Foundation
import Testing
import TankardCore
@testable import TankardAppModel

// Round 3. Confirm hands an Upgrade All plan to App Management
// as packages only, so the plan rebuilt when an app opens is no longer
// Upgrade All and a later skip stays. The note for a skip also still says
// Homebrew's list changed. The upgraded-meanwhile case is a guard.
@MainActor
struct UpgradePlanAppManagementOriginTests {
    /// Round 2's arm64 store: the demo gate is on, the explainer has not
    /// been marked, and grant refresh is off, so Confirm shows the
    /// first-use prompt in this call.
    func arm64Store(running: [RunningApp] = []) async -> AppStore {
        await UpgradePlanSkipBaselineTests().arm64Store(running: running)
    }

    static let canary = RunningApp(path: "/Applications/Google Chrome Canary.app", bundleID: "com.google.Chrome.canary")
    static let canaryPath = "/Applications/Google Chrome Canary.app"

    static let skippedNote = String(localized: "Some packages were skipped or left to their own updater while this was open. The plan now shows what is still outdated.")
    static let listChangedNote = String(localized: "Homebrew's list changed while this was open. The plan now shows what is still outdated.")
    static let everythingNote = String(localized: "Everything in this plan was upgraded or removed meanwhile. Nothing is left to upgrade.")

    // Why: Continue rebuilds with UpgradePlan(packages:), which drops
    // isUpgradeAll. A version skipped after that rebuild must still leave,
    // because the user asked for Upgrade All. Driven through
    // confirmUpgradePlan (the demo gate shows the prompt here); the origin
    // is not a parameter the test can pass.
    @Test func upgradeAllR3AppManagementContinueKeepsUpgradeAllOrigin_FIX() async throws {
        let s = await arm64Store(running: [V085RunningAppsTests.chrome])
        var report = try #require(s.report)
        let chromeIndex = try #require(report.packages.firstIndex { $0.name == "google-chrome" && $0.isManualUpgradeTarget })
        report.packages[chromeIndex].appPaths = ["/Applications/Google Chrome.app", Self.canaryPath]
        report.packages[chromeIndex].quitBundleIDs = ["com.google.Chrome", "com.google.Chrome.canary"]
        s.report = report
        let chrome = report.packages[chromeIndex]
        await s.requestUpgradeAllPlan()
        let opened = try #require(s.upgradePlan)
        try #require(opened.isUpgradeAll)
        try #require(opened.runningApps.contains { $0.packageID == chrome.id }, "Chrome is listed before Confirm")
        let formula = try #require(opened.rows.first { $0.package.kind == .formula }?.package)
        try #require(formula.versionSkipped != true)
        await s.confirmUpgradePlan()
        let prompt = try #require(s.appManagementPrompt, "Confirm shows the first-use prompt")
        try #require(prompt.reason == .firstUse)
        try #require(prompt.action == .upgrade)
        try #require(s.upgradePlan == nil)
        try #require(s.upgrade == nil)
        try #require(prompt.packages.contains { $0.id == formula.id })
        try #require(prompt.acknowledgedApps.contains { $0.packageID == chrome.id })
        let conditions = try #require(s.autoUpdate.conditions as? FixedConditions)
        conditions.apps.append(Self.canary)
        let chromeNow = try #require(s.packages.first { $0.id == chrome.id })
        try #require(s.runningCaskApps([chromeNow]).count >= 2, "Canary opened while the prompt was up")
        await s.appManagementContinue()
        try #require(s.upgrade == nil, "the newly open app shows the plan again")
        try #require(s.appManagementPrompt == nil)
        let rebuilt = try #require(s.upgradePlan, "Continue rebuilt the plan")
        try #require(rebuilt.rows.contains { $0.package.id == formula.id }, "the formula is in the rebuilt plan before the skip")
        let row = try #require(s.packages.first { $0.id == formula.id })
        try #require(row.versionSkipped != true)
        s.setVersionSkipped(row, true)
        let skippedNow = try #require(s.packages.first { $0.id == formula.id })
        try #require(skippedNow.versionSkipped == true)
        s.revalidateUpgradePlan()
        let after = try #require(s.upgradePlan)
        #expect(rebuilt.isUpgradeAll, "the rebuilt plan is still Upgrade All")
        #expect(after.isUpgradeAll)
        #expect(!after.rows.map(\.package.id).contains(formula.id), "a version skipped after the rebuild leaves an Upgrade All plan")
    }

    // Why: a package that gained a skip (or was left to its own updater)
    // is not "Homebrew's list changed" or "upgraded or removed". The same
    // words apply when that package was the only row.
    @Test func upgradeAllR3SkipDropNoteSaysSkipped_FIX() async throws {
        let s = await arm64Store()
        await s.requestUpgradeAllPlan()
        let opened = try #require(s.upgradePlan)
        try #require(opened.isUpgradeAll)
        try #require(opened.rows.count >= 2)
        try #require(opened.changedNote == nil)
        let victim = try #require(opened.rows.first { $0.package.kind == .formula }?.package)
        s.setVersionSkipped(victim, true)
        let skippedNow = try #require(s.packages.first { $0.id == victim.id })
        try #require(skippedNow.versionSkipped == true)
        s.revalidateUpgradePlan()
        let after = try #require(s.upgradePlan)
        #expect(!after.rows.map(\.package.id).contains(victim.id))
        #expect(!after.rows.isEmpty)
        #expect(after.changedNote == Self.skippedNote)
        #expect(after.changedNote != Self.listChangedNote)
        #expect(after.changedNote != Self.everythingNote)

        let alone = await arm64Store()
        let only = try #require(alone.upgradable.first { $0.kind == .formula })
        alone.upgradePlan = alone.makeUpgradePlan([only], explicit: false)
        alone.showUpgradeSheet = true
        try #require(alone.upgradePlan?.isUpgradeAll == true)
        try #require(alone.upgradePlan?.rows.count == 1)
        alone.setVersionSkipped(only, true)
        let onlyNow = try #require(alone.packages.first { $0.id == only.id })
        try #require(onlyNow.versionSkipped == true)
        alone.revalidateUpgradePlan()
        let empty = try #require(alone.upgradePlan)
        #expect(empty.rows.isEmpty)
        #expect(empty.changedNote == Self.skippedNote)
        #expect(empty.changedNote != Self.everythingNote)
        #expect(empty.changedNote != Self.listChangedNote)
    }

    // Why: a package upgraded meanwhile, with no skip, keeps the existing
    // list-changed note. A skip is the only reason to replace it.
    @Test func upgradeAllR3UpgradedMeanwhileKeepsOldNote() async throws {
        let s = await arm64Store()
        await s.requestUpgradeAllPlan()
        let opened = try #require(s.upgradePlan)
        try #require(opened.isUpgradeAll)
        try #require(opened.rows.count >= 2)
        try #require(opened.changedNote == nil)
        let victim = try #require(opened.rows.first { $0.package.kind == .formula }?.package)
        try #require(victim.versionSkipped != true)
        var report = try #require(s.report)
        let index = try #require(report.packages.firstIndex { $0.id == victim.id })
        report.packages[index].installedVersion = victim.currentVersion ?? "9"
        report.packages[index].installedVersions = [report.packages[index].installedVersion]
        report.packages[index].upgradeAvailable = false
        s.report = report
        s.revalidateUpgradePlan()
        let after = try #require(s.upgradePlan)
        #expect(!after.rows.map(\.package.id).contains(victim.id))
        #expect(!after.rows.isEmpty)
        #expect(after.changedNote == Self.listChangedNote)
    }
}
