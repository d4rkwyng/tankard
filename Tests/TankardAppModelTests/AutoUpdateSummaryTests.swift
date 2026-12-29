import Foundation
import Testing
import TankardCore
@testable import TankardAppModel

// The window's card after automatic upgrades.
struct AutoUpdateSummaryTests {
    func run(_ day: Int, up: [String] = [], failed: [String] = [], skipped: Int = 0, dry: Bool = false) -> AutoUpdateRun {
        AutoUpdateRun(startedAt: at(3, days: day), upgraded: up.map { .init(name: $0, isCask: false, detail: "1 → 2") },
                      skipped: (0..<skipped).map { .init(name: "s\($0)", isCask: false, detail: "pinned") },
                      failed: failed.map { .init(name: $0, isCask: false, detail: "x") }, dryRun: dry)
    }

    @Test func severalNightsAreOneCard() throws {
        let s = try #require(AutoUpdateSummary(runs: [run(2, up: ["curl"], skipped: 2), run(1, up: ["git"], failed: ["curl", "jq"], skipped: 5)], seen: at(0)))
        #expect(s.upgraded == ["curl", "git"] || s.upgraded == ["git", "curl"])
        #expect(s.failed == ["jq"], "curl worked the next night")
        #expect(s.skipped == 2 && s.newest == at(3, days: 2))
        #expect(s.title == "Tankard upgraded 2 packages")
        #expect(s.lines == ["git, curl", "Failed: jq", "2 skipped (see the Auto-update log)"])
    }

    @Test func nothingToSayIsNoCard() {
        #expect(AutoUpdateSummary(runs: [], seen: at(0)) == nil)
        #expect(AutoUpdateSummary(runs: [run(1, skipped: 3)], seen: at(0)) == nil)
        #expect(AutoUpdateSummary(runs: [run(1, up: ["git"], dry: true)], seen: at(0)) == nil)
        #expect(AutoUpdateSummary(runs: [run(1, up: ["git"])], seen: at(3, days: 1)) == nil, "seen")
    }

    @Test func aLongListIsCut() throws {
        let s = try #require(AutoUpdateSummary(runs: [run(1, up: (1...12).map { "p\($0)" })], seen: at(0)))
        #expect(s.lines == ["p1, p2, p3, p4, p5, p6, p7, p8 and 4 more"])
        let nine = try #require(AutoUpdateSummary(runs: [run(1, up: (1...9).map { "p\($0)" })], seen: at(0)))
        #expect(nine.lines.first?.hasSuffix("p9") == true)
    }

    @Test func onlyAFailure() throws {
        let s = try #require(AutoUpdateSummary(runs: [run(1, failed: ["jq"])], seen: at(0)))
        #expect(s.title == "Auto-update failed" && s.lines == ["Failed: jq"])
    }

    /// Closing it lasts, and the next run shows again. An older Tankard's
    /// runs are not news.
    @MainActor @Test func closingItLasts() {
        let d = testSettings().defaults
        let log = AutoUpdateLog(url: nil)
        log.record(run(0, up: ["old"]))
        let updater = AutoUpdater(settings: AutoUpdateSettings(defaults: d), log: log)
        #expect(updater.summary == nil)
        log.record(run(1, up: ["git"]))
        #expect(updater.summary?.upgraded == ["git"])
        updater.dismissSummary()
        #expect(updater.summary == nil)
        let again = AutoUpdater(settings: AutoUpdateSettings(defaults: d), log: log)
        #expect(again.summary == nil)
        log.record(run(2, up: ["jq"]))
        #expect(again.summary?.upgraded == ["jq"])
    }

    @MainActor @Test func aRealRunShowsTheCard() async throws {
        let store = AppStore(deps: Demo.dependencies(.intelbrew, pace: 0, pinned: ["ruby"]), settings: testSettings())
        await store.start()
        store.autoUpdate.settings.enabled = true
        #expect(store.autoUpdate.summary == nil)
        _ = await store.autoUpdate.run(store: store, notifier: nil)
        #expect(store.autoUpdate.summary?.upgraded.count == 4)
    }
}
