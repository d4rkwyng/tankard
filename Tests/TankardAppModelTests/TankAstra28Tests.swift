import Foundation
import Testing
import TankardCore
@testable import TankardAppModel

// tank-astra-28: a damaged formulae.brew.sh cache file stayed "fresh" for
// the TTL, so Discover's Try Again kept decoding the same bad bytes.
// A 200 whose body did not decode also overwrote a good saved copy.
extension APICacheTests {
    var damagedJSON: Data { Data("{".utf8) }

    func plantCache(_ dir: URL, clock: Clock, formula: Data = formulaJSON, cask: Data = caskJSON) throws {
        let cache = APICache(directory: dir)
        let meta = APICache.Meta(etag: "\"v1\"", fetchedAt: clock.now)
        try cache.save("formula.json", data: formula, meta: meta)
        try cache.save("cask.json", data: cask, meta: meta)
    }

    func catalog(_ dir: URL, _ clock: Clock) -> APICatalog {
        APICatalog(fetcher: fetcher(dir, clock),
                   platform: BottlePlatform(arch: .arm64, macOSVersion: "27", cellar: "/opt/homebrew/Cellar"))
    }

    @Test func damagedCatalogCacheIsAMissAndTryAgainRecovers() async throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let clock = Clock()
        try plantCache(dir, clock: clock)
        try damagedJSON.write(to: dir.appendingPathComponent("formula.json"))
        FakeURLProtocol.reset(apiHandler)

        let store = await DiscoverStore(provider: catalog(dir, clock), debounce: .zero)
        await store.activate()
        await MainActor.run {
            #expect(store.phase == .ready)
            #expect(store.totalCount == 3)
        }

        // Try Again is another activate(); it must not keep the damaged file.
        await store.activate()
        await MainActor.run { #expect(store.phase == .ready) }
        let sawFormula = FakeURLProtocol.seen.contains { $0.path == "/api/formula.json" }
        #expect(sawFormula)
        let savedFormula = APICache(directory: dir).load("formula.json")?.0
        #expect(savedFormula == formulaJSON)
    }

    @Test func damagedCaskCacheIsAMissToo() async throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let clock = Clock()
        try plantCache(dir, clock: clock)
        try damagedJSON.write(to: dir.appendingPathComponent("cask.json"))
        FakeURLProtocol.reset(apiHandler)

        let load = try await catalog(dir, clock).load()
        #expect(load.entries.count == 3)
        let sawCask = FakeURLProtocol.seen.contains { $0.path == "/api/cask.json" }
        #expect(sawCask)
        let savedCask = APICache(directory: dir).load("cask.json")?.0
        #expect(savedCask == caskJSON)
    }

    @Test func undecodable200DoesNotOverwriteAGoodCatalogCache() async throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let clock = Clock()
        FakeURLProtocol.reset { _ in (200, ["ETag": "\"v1\""], formulaJSON) }
        let f = fetcher(dir, clock)
        _ = try await f.fetch("formula.json")
        clock.advance(4000)

        FakeURLProtocol.reset { _ in (200, ["ETag": "\"bad\""], damagedJSON) }
        let (data, _, outcome) = try await f.fetch("formula.json")
        #expect(data == formulaJSON)
        if case .staleAfterError = outcome {} else {
            Issue.record("expected staleAfterError, got \(outcome)")
        }
        let saved = APICache(directory: dir).load("formula.json")
        #expect(saved?.0 == formulaJSON)
        #expect(saved?.1.etag == "\"v1\"")
    }

    @Test func undecodable200WithNoCacheDoesNotSaveTheBadBody() async throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let clock = Clock()
        FakeURLProtocol.reset { _ in (200, ["ETag": "\"bad\""], damagedJSON) }
        let f = fetcher(dir, clock)
        await #expect(throws: (any Error).self) { _ = try await f.fetch("formula.json") }
        #expect(APICache(directory: dir).load("formula.json") == nil)
    }

    @Test func damagedAnalyticsCacheIsAMiss() async throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let clock = Clock()
        FakeURLProtocol.reset(apiHandler)
        let cat = catalog(dir, clock)
        _ = try await cat.analytics()

        let damaged = dir.appendingPathComponent("analytics-install-30d.json")
        try damagedJSON.write(to: damaged)
        FakeURLProtocol.reset(apiHandler)
        let again = try #require(try await cat.analytics())
        #expect(again["formula:homebrew/core/xz"]?.days30 == 327_759)
        let sawAnalytics = FakeURLProtocol.seen.contains { $0.path == "/api/analytics/install/30d.json" }
        #expect(sawAnalytics)
        let savedAnalytics = APICache(directory: dir).load("analytics/install/30d.json")?.0
        #expect(savedAnalytics == analyticsJSON("/api/analytics/install/30d.json"))
    }

    @Test func undecodable200DoesNotOverwriteGoodAnalyticsCache() async throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let clock = Clock()
        FakeURLProtocol.reset(apiHandler)
        let f = APIFetcher(session: FakeURLProtocol.session(), cache: APICache(directory: dir),
                           ttl: APICatalog.analyticsTTL, now: { clock.now })
        let name = "analytics/install/30d.json"
        let good = try #require(analyticsJSON("/api/analytics/install/30d.json"))
        _ = try await f.fetch(name)
        clock.advance(APICatalog.analyticsTTL + 1)

        FakeURLProtocol.reset { _ in (200, ["ETag": "\"bad\""], damagedJSON) }
        let (data, _, outcome) = try await f.fetch(name)
        #expect(data == good)
        if case .staleAfterError = outcome {} else {
            Issue.record("expected staleAfterError, got \(outcome)")
        }
        #expect(APICache(directory: dir).load(name)?.0 == good)
    }

    @Test func truncatedCacheWriteIsAMissNotAGoodCopy() async throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let clock = Clock()
        try plantCache(dir, clock: clock)
        let truncated = formulaJSON.prefix(formulaJSON.count / 2)
        try Data(truncated).write(to: dir.appendingPathComponent("formula.json"))
        FakeURLProtocol.reset(apiHandler)

        let (data, _, outcome) = try await fetcher(dir, clock).fetch("formula.json")
        #expect(data == formulaJSON)
        #expect(outcome == .downloaded)
        #expect(APICache(directory: dir).load("formula.json")?.0 == formulaJSON)
    }
}
