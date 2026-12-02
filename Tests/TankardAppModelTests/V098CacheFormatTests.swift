import Foundation
import Testing
@testable import TankardCore
@testable import TankardAppModel

// 0.9.8 gauntlet F2: a status cache written by 0.9.7 has no
// `upgradeNeedsOS`, so a Linux-only update looked ready until a refresh.
struct V098CacheFormatTests {
    /// What 0.9.7's encoder wrote for an outdated hcxtools: the 0.9.7
    /// Package has no `upgradeNeedsOS` key, and the file no `cacheFormat`.
    func cacheFrom097() throws -> (StatusCache, URL) {
        var p = try V098PlatformUpgradeTests().hcx()
        p.upgradeNeedsOS = nil   // 0.9.7 knew nothing of it
        p.dependencies = []
        let report = StatusReport(generatedAt: Date(), host: HostInfo(brewPath: "/opt/homebrew/bin/brew", prefix: "/opt/homebrew", repository: "/opt/homebrew",
                                                                      platform: BottlePlatform(arch: .arm64, macOSVersion: "15", cellar: "/opt/homebrew/Cellar"), bottleTag: "arm64_sequoia"),
                                  intelbrew: IntelbrewDetection(detected: false, reasons: [], env: [:], found: [:]),
                                  fork: ForkStatus(brewRepository: "/opt/homebrew"), packages: [p])
        let data = try StatusReport.jsonEncoder().encode(report)
        let obj = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(obj["cacheFormat"] == nil)
        #expect(!String(decoding: data, as: UTF8.self).contains("upgradeNeedsOS"))
        let dir = try tempDir()
        let url = dir.appendingPathComponent("status.json")
        try data.write(to: url)
        return (StatusCache(url: url), dir)
    }

    @Test func aCacheFrom097WithoutUpgradeNeedsOSNeverOffersALinuxOnlyUpgrade() throws {
        let (cache, dir) = try cacheFrom097()
        defer { try? FileManager.default.removeItem(at: dir) }
        // Read as plain JSON the old row WOULD be an upgrade target (the bug).
        let raw = try StatusReport.jsonDecoder().decode(StatusReport.self, from: Data(contentsOf: cache.url))
        #expect(raw.packages[0].isUpgradeTarget)
        #expect(raw.summary.upgrades == 1)
        // The cache refuses it, so nothing built from it offers the update.
        #expect(cache.load() == nil)
    }

    @MainActor
    @Test func aStoreLaunchedOnA097CacheReadsBrewInsteadAndCountsNothingStale() async throws {
        let (cache, dir) = try cacheFrom097()
        defer { try? FileManager.default.removeItem(at: dir) }
        let log = CallLog()
        let client = makeClient(FakeInfoRunner(log: log, info: demoIntelInfo()))
        let runner = FakeStreamRunner(log: log) { _, out in out(Data("ok\n".utf8)); return 0 }
        let deps = AppStore.Dependencies(makeClient: { client }, streamRunner: runner, cache: cache,
                                         logURL: nil, ttl: 3600, now: { Date() })
        let store = AppStore(deps: deps)
        await store.start()
        #expect(!store.reportFromCache)
        #expect(log.count("info") > 0)
        #expect(!store.packages.contains { $0.name == "hcxtools" })
        #expect(!store.upgradable.contains { $0.name == "hcxtools" })
        // And what it saved is in the new format, so the next launch uses it.
        #expect(cache.load() != nil)
    }

    @Test func aCacheWrittenNowRoundTripsWithItsLinuxReason() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let cache = StatusCache(url: dir.appendingPathComponent("status.json"))
        var p = try V098PlatformUpgradeTests().hcx()
        p.dependencies = []
        let (old, d2) = try cacheFrom097()
        defer { try? FileManager.default.removeItem(at: d2) }
        var report = try StatusReport.jsonDecoder().decode(StatusReport.self, from: Data(contentsOf: old.url))
        report.packages = [p]
        try cache.save(report)
        let back = try #require(cache.load())
        #expect(back.packages[0].upgradeNeedsOS == "Linux")
        #expect(!back.packages[0].isUpgradeTarget)
    }
}
