import Foundation
import Testing
import TankardCore
@testable import TankardAppModel

// The Upgrades filter's bottle-only button and the skip-compiling plan
// must leave out a bottled formula whose upgrade would compile a
// dependency, using the same graph rules as auto-update.
@MainActor
struct BottleOnlyUpgradePlanTests {
    func formula(_ name: String, outdated: Bool = true, bottle: Bool = true,
                 deps: [String] = [], currentDeps: [String]? = nil) -> Package {
        var p = pkg(name, outdated: outdated, bottle: bottle, deps: deps)
        p.currentDependencies = currentDeps ?? deps
        p.currentHasBottle = bottle
        return p
    }

    func store(packages: [Package]) async -> AppStore {
        var deps = Demo.dependencies(.arm64, pace: 0)
        deps.appManagementGate = false
        deps.askpassHelper = AdminPasswordTests.helper
        deps.streamRunner = FakeStreamRunner(log: CallLog()) { _, _ in 0 }
        let store = AppStore(deps: deps, settings: testSettings())
        store.autoUpdate.conditions = FixedConditions(ac: nil, idle: nil, apps: [])
        await store.start()
        var report = store.report!
        report.packages = packages
        store.report = report
        return store
    }

    @Test func skipButtonExcludesBottledParentWithCompilingDependency() async throws {
        let lib = formula("lib", bottle: false)
        let app = formula("app", deps: ["lib"])
        let xz = formula("xz")
        let chrome = pkg("google-chrome", kind: .cask)
        let s = await store(packages: [app, lib, xz, chrome])
        let button = try #require(s.skipCompilesButton)
        #expect(button.count == 2)
        #expect(button.help.contains("app"))
        #expect(button.help.contains("lib"))
        #expect(!button.help.contains("xz"))

        await s.startUpgradeSkippingCompiles()
        let plan = try #require(s.upgradePlan)
        #expect(plan.skipCompiling)
        #expect(Set(plan.toRun.map(\.name)) == ["xz", "google-chrome"])
        #expect(plan.rows.first { $0.package.name == "app" }?.warning?.dependencyName == "lib")
        #expect(plan.compiling.map(\.name).sorted() == ["app", "lib"])
    }

    @Test func skipButtonKeepsBottledParentWhenDependenciesAreSatisfied() async throws {
        let lib = formula("lib", outdated: false)
        let app = formula("app", deps: ["lib"])
        let ruby = formula("ruby", bottle: false)
        let s = await store(packages: [app, lib, ruby])
        let button = try #require(s.skipCompilesButton)
        #expect(button.count == 1)
        await s.startUpgradeSkippingCompiles()
        let plan = try #require(s.upgradePlan)
        #expect(plan.toRun.map(\.name) == ["app"])
        #expect(plan.compiling.map(\.name) == ["ruby"])
        #expect(plan.rows.first { $0.package.name == "app" }?.warning == nil)
    }

    @Test func casksStayInTheBottleOnlyPlan() async throws {
        let ruby = formula("ruby", bottle: false)
        let chrome = pkg("google-chrome", kind: .cask)
        let s = await store(packages: [ruby, chrome])
        let button = try #require(s.skipCompilesButton)
        #expect(button.count == 1)
        #expect(button.title == "Upgrade 1 without building from source")
        await s.startUpgradeSkippingCompiles()
        #expect(s.upgradePlan?.toRun.map(\.name) == ["google-chrome"])
    }
}
