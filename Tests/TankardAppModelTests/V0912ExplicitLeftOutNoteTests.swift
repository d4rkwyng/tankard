import Foundation
import Testing
import TankardCore
@testable import TankardAppModel

// tank-j1b: an explicit upgrade selection that includes rows Upgrade All
// leaves out shows a warning on the plan and always asks for confirmation.

private let packageRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

@MainActor
struct V0912ExplicitLeftOutNoteTests {
    func intelStore() async throws -> AppStore {
        var deps = Demo.dependencies(.intelbrew, pace: 0)
        deps.appManagementGate = false
        let s = AppStore(deps: deps, settings: testSettings())
        await s.start()
        #expect(s.upgradable.count >= 4, "the demo needs several upgrades")
        return s
    }

    func armStore() async throws -> AppStore {
        var deps = Demo.dependencies(.arm64, pace: 0)
        deps.appManagementGate = false
        let settings = testSettings()
        settings.appManagementExplained = true
        let s = AppStore(deps: deps, settings: settings)
        await s.start()
        return s
    }

    func quietFormula(_ s: AppStore) throws -> Package {
        try #require(s.upgradable.first {
            $0.kind == .formula && !UpgradePlan(packages: [$0], classifier: s.deps.classifier).needsConfirmation
        })
    }

    func skippedQuiet(_ s: AppStore) throws -> Package {
        let up = try quietFormula(s)
        s.setVersionSkipped(up, true)
        let skipped = try #require(s.packages.first { $0.id == up.id })
        #expect(skipped.versionSkipped == true)
        #expect(!skipped.isUpgradeTarget)
        #expect(skipped.isManualUpgradeTarget)
        return skipped
    }

    func note(for names: [String]) -> String {
        "Upgrade All leaves out skipped versions and self-updating apps. You selected \(UpgradeMenu.limitedNameList(names)) for this upgrade."
    }

    @Test func anExplicitSkippedVersionIsLeftOutAndForcesThePlan() async throws {
        let s = try await intelStore()
        let skipped = try skippedQuiet(s)
        var preview = UpgradePlan(packages: [skipped], classifier: s.deps.classifier)
        preview.runningApps = s.runningCaskApps([skipped])
        #expect(!preview.needsConfirmation, "without remoteExplicit the left-out clause stays off")
        await s.requestUpgrade([skipped])
        let plan = try #require(s.upgradePlan)
        #expect(s.showUpgradeSheet)
        #expect(s.upgrade == nil)
        #expect(plan.remoteExplicit)
        #expect(plan.upgradeAllLeftOut.map(\.id) == [skipped.id])
        #expect(plan.upgradeAllLeftOutNote == note(for: [skipped.name]))
        #expect(plan.needsConfirmation)
    }

    @Test func anExplicitSelfUpdatingAppIsLeftOutAndForcesThePlan() async throws {
        let s = try await armStore()
        let ts = try #require(s.packages.first { $0.name == "tailscale-app" && $0.isManualUpgradeTarget })
        #expect(ts.selfUpdateHeld == true)
        #expect(!ts.isUpgradeTarget)
        await s.requestUpgrade([ts])
        let plan = try #require(s.upgradePlan)
        #expect(plan.upgradeAllLeftOut.map(\.name) == ["tailscale-app"])
        #expect(plan.upgradeAllLeftOutNote == note(for: ["tailscale-app"]))
        #expect(plan.needsConfirmation)
    }

    @Test func upgradeAllHasNoLeftOutNote() async throws {
        let s = try await intelStore()
        _ = try skippedQuiet(s)
        let plan = s.makeUpgradePlan(s.upgradable, explicit: false)
        #expect(!plan.remoteExplicit)
        #expect(plan.upgradeAllLeftOut.isEmpty)
        #expect(plan.upgradeAllLeftOutNote == nil)
        await s.requestUpgrade(nil)
        if let shown = s.upgradePlan {
            #expect(shown.upgradeAllLeftOut.isEmpty)
            #expect(shown.upgradeAllLeftOutNote == nil)
        }
    }

    @Test func anExplicitUpgradeAllTargetHasNoLeftOutNote() async throws {
        let s = try await intelStore()
        let up = try quietFormula(s)
        await s.requestUpgrade([up])
        #expect(s.upgradePlan == nil)
        #expect(s.upgrade?.packages.map(\.id) == [up.id])
    }

    @Test func skipCompilingDropsACompilingLeftOutRowFromTheNote() async throws {
        let s = try await intelStore()
        let ruby = try #require(s.upgradable.first { $0.name == "ruby" })
        s.setVersionSkipped(ruby, true)
        let skipped = try #require(s.packages.first { $0.id == ruby.id })
        var plan = s.makeUpgradePlan([skipped], explicit: true)
        #expect(plan.compiling.map(\.name) == ["ruby"])
        #expect(plan.upgradeAllLeftOut.map(\.name) == ["ruby"])
        #expect(plan.upgradeAllLeftOutNote == note(for: ["ruby"]))
        plan.skipCompiling = true
        #expect(plan.toRun.isEmpty)
        #expect(plan.upgradeAllLeftOut.isEmpty)
        #expect(plan.upgradeAllLeftOutNote == nil)
    }

    @Test func skipCompilingKeepsANonCompilingLeftOutRow() async throws {
        let s = try await intelStore()
        let skipped = try skippedQuiet(s)
        let ruby = try #require(s.packages.first { $0.name == "ruby" && $0.isUpgradeTarget })
        var plan = s.makeUpgradePlan([skipped, ruby], explicit: true)
        #expect(Set(plan.upgradeAllLeftOut.map(\.id)) == [skipped.id])
        plan.skipCompiling = true
        #expect(plan.toRun.map(\.id) == [skipped.id])
        #expect(plan.upgradeAllLeftOut.map(\.id) == [skipped.id])
        #expect(plan.upgradeAllLeftOutNote == note(for: [skipped.name]))
        #expect(plan.needsConfirmation)
    }

    @Test func mixedExplicitSelectionNamesLeftOutRowsInRunOrder() async throws {
        let s = try await intelStore()
        let keep = try quietFormula(s)
        let victim = try #require(s.upgradable.first { $0.id != keep.id && $0.kind == .formula })
        s.setVersionSkipped(victim, true)
        let skipped = try #require(s.packages.first { $0.id == victim.id })
        await s.requestUpgrade([keep, skipped])
        let plan = try #require(s.upgradePlan)
        #expect(plan.upgradeAllLeftOut.map(\.id) == [skipped.id])
        #expect(plan.upgradeAllLeftOutNote == note(for: [skipped.name]))
        #expect(plan.rows.map(\.package.id).contains(keep.id))
        #expect(plan.rows.map(\.package.id).contains(skipped.id))
    }

    @Test func confirmingALeftOutPlanStartsTheUpgrade() async throws {
        let s = try await intelStore()
        let skipped = try skippedQuiet(s)
        await s.requestUpgrade([skipped])
        #expect(s.upgradePlan != nil)
        await s.confirmUpgradePlan()
        #expect(s.upgradePlan == nil)
        let session = try #require(s.upgrade)
        #expect(session.items.map(\.package.id) == [skipped.id])
        #expect(await waitUntil { session.isFinished })
    }

    @Test func thePlanViewRendersTheLeftOutNote() throws {
        let sheets = try String(contentsOf: packageRoot.appendingPathComponent("Sources/TankardApp/ActivitySheets.swift"), encoding: .utf8)
        #expect(sheets.contains("if let note = plan.upgradeAllLeftOutNote {"))
        #expect(sheets.contains("exclamationmark.triangle"))
        let hidden = try #require(sheets.range(of: "if let note = plan.hiddenNote {"))
        let left = try #require(sheets.range(of: "if let note = plan.upgradeAllLeftOutNote {"))
        let changed = try #require(sheets.range(of: "if let note = plan.changedNote {"))
        #expect(hidden.lowerBound < left.lowerBound)
        #expect(left.lowerBound < changed.lowerBound)
    }

    @Test func theNewPlanStringIsTranslated() throws {
        let data = try Data(contentsOf: packageRoot.appendingPathComponent("Resources/Localizable.xcstrings"))
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let strings = try #require(json["strings"] as? [String: [String: Any]])
        let key = "Upgrade All leaves out skipped versions and self-updating apps. You selected %@ for this upgrade."
        let locs = try #require(strings[key]?["localizations"] as? [String: Any], "\(key)")
        for lang in ["de", "fr", "es", "ja", "zh-Hans", "pt-BR", "it", "ko"] {
            #expect(locs[lang] != nil, "\(key): \(lang)")
        }
    }
}
