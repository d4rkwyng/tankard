import Foundation
import Testing
import TankardCore
@testable import TankardAppModel

// Round 4. (1) The menu bar's Upgrade All, when no package
// needs the plan page, starts at once; if App Management's first-use prompt
// then comes up and an app opens meanwhile, Continue rebuilds the plan. That
// plan must still be Upgrade All. (2) The skip baseline carried by the plan
// survives the same rebuild: a package already skipped when Upgrade All
// opened stays in the plan, as it did before the rebuild.
@MainActor
struct UpgradePlanMenuBarRebuildTests {
    func arm64Store(running: [RunningApp] = []) async -> AppStore {
        await UpgradePlanSkipBaselineTests().arm64Store(running: running)
    }

    // Why: requestUpgradeInActivity started the run with startUpgrade, which
    // used the default hand-picked origin, so the prompt carried no Upgrade
    // All origin. Everything is trimmed to two plain formulas and Chrome
    // (not open), so the plan needs no confirmation and starts at once.
    @Test func upgradeAllR4MenuBarUpgradeAllKeepsOriginWithoutConfirmation_FIX() async throws {
        let s = await arm64Store()
        var report = try #require(s.report)
        let formulas = report.packages.filter { $0.isUpgradeTarget && $0.kind == .formula && $0.name != "ruby" }.prefix(2).map(\.id)
        let chromeID = try #require(report.packages.first { $0.name == "google-chrome" && $0.isUpgradeTarget }?.id)
        let keep = Set(formulas + [chromeID])
        for i in report.packages.indices where !keep.contains(report.packages[i].id) {
            report.packages[i].upgradeAvailable = false
        }
        s.report = report
        let chrome = try #require(s.upgradable.first { $0.name == "google-chrome" })
        let formula = try #require(s.upgradable.first { $0.kind == .formula })
        try #require(s.upgradable.count == keep.count)
        try #require(s.upgradable.count >= 2)
        let preview = s.makeUpgradePlan(s.upgradable, explicit: false)
        try #require(!preview.needsConfirmation, "nothing needs the plan page, so Upgrade All starts at once")
        try #require(s.runningCaskApps([chrome]).isEmpty)
        await s.requestUpgradeFromMenuBar(windowInFront: true)
        try #require(s.upgradePlan == nil, "no plan page was shown")
        let prompt = try #require(s.appManagementPrompt, "the first-use prompt came up")
        try #require(prompt.reason == .firstUse)
        try #require(prompt.action == .upgrade)
        #expect(prompt.origin.isUpgradeAll, "the prompt carries the Upgrade All origin")
        let conditions = try #require(s.autoUpdate.conditions as? FixedConditions)
        conditions.apps.append(V085RunningAppsTests.chrome)
        let chromeNow = try #require(s.packages.first { $0.id == chrome.id })
        try #require(!s.runningCaskApps([chromeNow]).isEmpty, "Chrome opened while the prompt was up")
        await s.appManagementContinue()
        try #require(s.upgrade == nil, "the newly open app shows the plan")
        let rebuilt = try #require(s.upgradePlan, "Continue rebuilt the plan")
        try #require(rebuilt.rows.contains { $0.package.id == formula.id })
        #expect(rebuilt.isUpgradeAll, "the rebuilt plan is still Upgrade All")
        let row = try #require(s.packages.first { $0.id == formula.id })
        s.setVersionSkipped(row, true)
        let skippedNow = try #require(s.packages.first { $0.id == formula.id })
        try #require(skippedNow.versionSkipped == true)
        s.revalidateUpgradePlan()
        let after = try #require(s.upgradePlan)
        #expect(!after.rows.map(\.package.id).contains(formula.id), "a skip after the rebuild leaves an Upgrade All plan")
    }

    // Why: n6. The rebuild copies skippedWhenOpened from the origin. Without
    // it, a package skipped before the plan opened looks newly skipped at
    // the next revalidation and leaves. Upgrade All's own list leaves a
    // skipped package out, so the plan is built from a list that holds one.
    @Test func upgradeAllR4AppManagementRebuildKeepsSkippedWhenOpenedBaseline_FIX() async throws {
        let s = await arm64Store(running: [V085RunningAppsTests.chrome])
        var report = try #require(s.report)
        let chromeIndex = try #require(report.packages.firstIndex { $0.name == "google-chrome" && $0.isManualUpgradeTarget })
        report.packages[chromeIndex].appPaths = ["/Applications/Google Chrome.app", UpgradePlanAppManagementOriginTests.canaryPath]
        report.packages[chromeIndex].quitBundleIDs = ["com.google.Chrome", "com.google.Chrome.canary"]
        s.report = report
        let chrome = report.packages[chromeIndex]
        let formula = try #require(s.upgradable.first { $0.kind == .formula })
        s.setVersionSkipped(formula, true)
        let skipped = try #require(s.packages.first { $0.id == formula.id })
        try #require(skipped.versionSkipped == true)
        var plan = s.makeUpgradePlan([skipped, chrome], explicit: false)
        plan.runningApps = s.runningCaskApps(plan.rows.map(\.package))
        s.upgradePlan = plan
        s.showUpgradeSheet = true
        let opened = try #require(s.upgradePlan)
        try #require(opened.isUpgradeAll)
        try #require(opened.skippedWhenOpened.contains(skipped.id))
        try #require(opened.rows.contains { $0.package.id == skipped.id }, "the plan holds the package skipped when it opened")
        try #require(opened.runningApps.contains { $0.packageID == chrome.id })
        await s.confirmUpgradePlan()
        let prompt = try #require(s.appManagementPrompt, "Confirm shows the first-use prompt")
        try #require(prompt.reason == .firstUse)
        try #require(prompt.origin.skippedWhenOpened.contains(skipped.id), "the prompt carries the baseline")
        let conditions = try #require(s.autoUpdate.conditions as? FixedConditions)
        conditions.apps.append(UpgradePlanAppManagementOriginTests.canary)
        await s.appManagementContinue()
        let rebuilt = try #require(s.upgradePlan, "Continue rebuilt the plan")
        try #require(rebuilt.rows.contains { $0.package.id == skipped.id })
        #expect(rebuilt.skippedWhenOpened.contains(skipped.id), "the rebuilt plan carries the baseline")
        s.revalidateUpgradePlan()
        let after = try #require(s.upgradePlan)
        #expect(after.rows.map(\.package.id).contains(skipped.id), "a package skipped when Upgrade All opened is not a new skip")
        #expect(after.isUpgradeAll)
    }
}
