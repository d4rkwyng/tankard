import Foundation
import os
import Testing
import TankardCore
@testable import TankardAppModel

private func entry(_ name: String, _ kind: PackageKind = .formula, bottle: CatalogBottle? = nil, tap: String? = nil,
                   deprecated: Bool = false, disabled: Bool = false) -> CatalogEntry {
    let home = kind == .cask ? "homebrew/cask" : "homebrew/core"
    return CatalogEntry(kind: kind, name: name, fullName: tap.map { "\($0)/\(name)" } ?? name, tap: tap ?? home, desc: "about \(name)",
                        deprecated: deprecated, disabled: disabled, bottle: bottle ?? (kind == .cask ? .cask : .forThisMac))
}

/// Discover before a search: the 50 packages with the most 30-day installs.
struct MostInstalledListTests {
    @Test func mostInstallsFirst() {
        let all = [entry("a"), entry("b", .cask), entry("c")]
        let got = CatalogSearch.mostInstalled(in: all, popularity: [all[0].id: 5, all[1].id: 50, all[2].id: 7])
        #expect(got.map(\.name) == ["b", "c", "a"])
    }

    @Test func fiftyAtMost() {
        let all = (0..<80).map { entry("p\($0)") }
        let got = CatalogSearch.mostInstalled(in: all, popularity: Dictionary(uniqueKeysWithValues: all.enumerated().map { ($1.id, 1000 - $0) }))
        #expect(got.map(\.name) == (0..<50).map { "p\($0)" })
    }

    @Test func goneAndUncountedPackagesAreLeftOut() {
        let all = [entry("old", deprecated: true), entry("off", disabled: true), entry("none"), entry("zero"), entry("ok")]
        var counts = Dictionary(uniqueKeysWithValues: all.map { ($0.id, 9) })
        counts[all[2].id] = nil
        counts[all[3].id] = 0
        #expect(CatalogSearch.mostInstalled(in: all, popularity: counts).map(\.name) == ["ok"])
        #expect(CatalogSearch.mostInstalled(in: all, popularity: [:]).isEmpty)
    }

    /// The same 50 are filled from what the filters leave.
    @Test func theFiltersAreSearchs() {
        let all = [entry("src", bottle: .fromSource), entry("unknown", bottle: .unknown), entry("app", .cask), entry("lib")]
        let counts = Dictionary(uniqueKeysWithValues: all.enumerated().map { ($1.id, 100 - $0) })
        func names(_ k: CatalogKindFilter, _ only: Bool, limit: Int = 50) -> [String] {
            CatalogSearch.mostInstalled(in: all, popularity: counts, kind: k, bottledOnly: only, limit: limit).map(\.name)
        }
        #expect(names(.all, false) == ["src", "unknown", "app", "lib"])
        #expect(names(.casks, false) == ["app"])
        #expect(names(.formulae, true) == ["unknown", "lib"])
        #expect(names(.all, true, limit: 3) == ["unknown", "app", "lib"])
    }

    @Test func tiesAlwaysComeOutTheSame() {
        let all = [entry("b"), entry("a", .cask), entry("a"), entry("a", tap: "x/y"), entry("a", tap: "u/v")]
        let counts = Dictionary(uniqueKeysWithValues: all.map { ($0.id, 3) })
        let want = ["formula:homebrew/core/a", "formula:u/v/a", "formula:x/y/a", "cask:homebrew/cask/a", "formula:homebrew/core/b"]
        for _ in 0..<20 {
            #expect(CatalogSearch.mostInstalled(in: all.shuffled(), popularity: counts).map(\.id) == want)
        }
    }
}

@MainActor
struct MostInstalledStoreTests {
    /// Counts arrive when let go.
    final class Provider: CatalogProviding, @unchecked Sendable {
        struct S { var open = false, fails = false, loads = 0, asks = 0 }
        let s = OSAllocatedUnfairLock(initialState: S())
        let entries: [CatalogEntry], counts: [String: Int]?, local: Bool
        init(_ entries: [CatalogEntry], counts: [String: Int]?, open: Bool = true, fails: Bool = false, local: Bool = false) {
            self.entries = entries; self.counts = counts; self.local = local
            s.withLock { $0.open = open; $0.fails = fails }
        }
        func load() async throws -> CatalogLoad { s.withLock { $0.loads += 1 }; return CatalogLoad(entries: entries, source: "test") }
        func details(_ entries: [CatalogEntry]) async -> [CatalogEntry] { entries }
        var isLocalTaps: Bool { local }
        func analytics() async throws -> InstallAnalytics? {
            s.withLock { $0.asks += 1 }
            while !s.withLock({ $0.open }) { try await Task.sleep(for: .milliseconds(5)) }
            if s.withLock({ $0.fails }) { throw URLError(.notConnectedToInternet) }
            return counts.map { InstallAnalytics(counts: $0.mapValues { InstallCounts(days30: $0) }) }
        }
    }
    static let all = [entry("wget"), entry("curl"), entry("firefox", .cask), entry("gcc", bottle: .fromSource)]
    static let counts = [all[0].id: 10, all[1].id: 30, all[2].id: 20, all[3].id: 40]

    func opened(_ p: Provider) async -> DiscoverStore {
        let d = DiscoverStore(provider: p, debounce: .zero, bottledOnly: false)
        await d.activate()
        return d
    }

    /// The counts come after the catalog, with nothing typed.
    @Test func theListAppearsWhenTheCountsArrive() async {
        let p = Provider(Self.all, counts: Self.counts, open: false)
        let d = await opened(p)
        #expect(d.phase == .ready && d.results.isEmpty && !d.showsMostInstalled)
        p.s.withLock { $0.open = true }
        await d.waitForAnalytics()
        #expect(d.results.map(\.name) == ["gcc", "curl", "firefox", "wget"])
        #expect(d.showsMostInstalled && d.searchedNothing)
    }

    @Test func aSearchReplacesItAndClearingBringsItBack() async {
        let d = await opened(Provider(Self.all, counts: Self.counts))
        await d.waitForAnalytics()
        let list = d.results.map(\.name)
        d.query = "wget"
        await d.searchNow()
        #expect(d.results.map(\.name) == ["wget"] && !d.showsMostInstalled)
        d.query = "nothing like it"
        await d.searchNow()
        #expect(d.results.isEmpty && !d.showsMostInstalled)
        for cleared in ["", "   "] {
            d.query = cleared
            await d.searchNow()
            #expect(d.results.map(\.name) == list && d.showsMostInstalled && !list.isEmpty)
        }
    }

    /// Counts that arrive during a search don't replace its results.
    @Test func lateCountsLeaveASearchAlone() async {
        let p = Provider(Self.all, counts: Self.counts, open: false)
        let d = await opened(p)
        d.query = "wget"
        await d.searchNow()
        p.s.withLock { $0.open = true }
        await d.waitForAnalytics()
        #expect(d.results.map(\.name) == ["wget"] && !d.showsMostInstalled)
    }

    @Test func theFiltersApply() async {
        let d = await opened(Provider(Self.all, counts: Self.counts))
        await d.waitForAnalytics()
        d.kind = .casks
        #expect(await waitUntil { d.results.map(\.name) == ["firefox"] })
        d.kind = .all
        d.bottledOnly = true
        #expect(await waitUntil { d.results.map(\.name) == ["curl", "firefox", "wget"] })
        #expect(d.showsMostInstalled)
    }

    @Test func withoutCountsTheSearchPromptStays() async {
        for p in [Provider(Self.all, counts: nil), Provider(Self.all, counts: Self.counts, fails: true), Provider(Self.all, counts: [:])] {
            let d = await opened(p)
            await d.waitForAnalytics()
            #expect(d.results.isEmpty && !d.showsMostInstalled)
        }
    }

    /// Intelbrew mode reads the local taps: no list, even if something had counts.
    @Test func notInIntelbrewMode() async {
        let d = await opened(Provider(Self.all, counts: Self.counts, local: true))
        await d.waitForAnalytics()
        #expect(d.results.isEmpty && !d.showsMostInstalled)
    }

    /// The list is made from what Discover already loads.
    @Test func nothingMoreIsDownloaded() async {
        let p = Provider(Self.all, counts: Self.counts)
        let d = await opened(p)
        await d.waitForAnalytics()
        d.query = "wget"
        await d.searchNow()
        d.query = ""
        await d.searchNow()
        await d.activate()
        await d.waitForAnalytics()
        #expect(d.showsMostInstalled)
        let seen = p.s.withLock { $0 }
        #expect(seen.loads == 1 && seen.asks == 1)
    }

    /// The size of Homebrew's catalog.
    @Test func fastOnAFullCatalog() {
        let all = (0..<17_000).map { entry("package-\($0)", $0 % 2 == 0 ? .formula : .cask) }
        let counts = Dictionary(uniqueKeysWithValues: all.enumerated().map { ($1.id, ($0 * 7919) % 100_003 + 1) })
        let took = ContinuousClock().measure { #expect(CatalogSearch.mostInstalled(in: all, popularity: counts).count == 50) }
        #expect(took < .seconds(2), "\(took)")
    }
}
