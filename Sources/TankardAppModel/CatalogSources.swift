import Foundation
import os
import TankardCore

/// What Discover searches, as one load.
public struct CatalogLoad: Sendable {
    public var entries: [CatalogEntry]
    /// "formulae.brew.sh · 8,733 formulae · 7,832 casks"
    public var source: String
    /// When the data was fetched (API) or read (taps).
    public var fetchedAt: Date?
    /// homebrew/cask is available to search.
    public var casksEnabled: Bool
    /// Something to say above the results that isn't an error (a stale
    /// cache after a failed refresh).
    public var warning: String?

    public init(entries: [CatalogEntry], source: String, fetchedAt: Date? = nil, casksEnabled: Bool = true, warning: String? = nil) {
        self.entries = entries
        self.source = source
        self.fetchedAt = fetchedAt
        self.casksEnabled = casksEnabled
        self.warning = warning
    }
}

/// Where Discover's packages come from: formulae.brew.sh (normal mode) or
/// the local taps plus `brew info` (Intelbrew mode).
public protocol CatalogProviding: Sendable {
    /// The searchable index.
    func load() async throws -> CatalogLoad
    /// Fills in details (version, bottle, licence, deps) for entries that
    /// lack them. Returns the entries it could fill.
    func details(_ entries: [CatalogEntry]) async -> [CatalogEntry]
    /// Intelbrew mode (labels say so).
    var isLocalTaps: Bool { get }
    /// Install counts (0.8), or nil where there are none to show (the local
    /// taps: formulae.brew.sh's numbers describe upstream Homebrew).
    func analytics() async throws -> InstallAnalytics?
    /// 0.8.6 (VM test M3): see the extension's default.
    func changeKey() -> String?
}

public extension CatalogProviding {
    func analytics() async throws -> InstallAnalytics? { nil }
    /// 0.8.6 (VM test M3): changes when what `load()` reads changes on
    /// this Mac (a tap added or removed in Terminal); nil: only the TTL.
    /// Cheap (a few stat calls), called on every Discover activation.
    func changeKey() -> String? { nil }
}

// MARK: formulae.brew.sh

/// The on-disk copy of formulae.brew.sh's JSON with its ETag.
/// ~/Library/Caches/net.mindtricks.tankard/api/<name>(.meta.json)
public struct APICache: Sendable {
    public struct Meta: Codable, Sendable, Equatable {
        public var etag: String?
        public var fetchedAt: Date
    }

    public var directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    public static var defaultDirectory: URL {
        directoryOverride.withLock { $0 }
            ?? StatusCache.defaultURL.deletingLastPathComponent().appendingPathComponent("api", isDirectory: true)
    }

    /// 0.8: a scripted run (Scripts/e2e.sh) keeps its own copy in its state
    /// folder, so a "first launch" really starts with no cache and never
    /// writes the user's. Set once at launch, before Discover or Adopt Apps
    /// make a fetcher (both use `defaultDirectory`).
    public static func redirect(to directory: URL?) {
        directoryOverride.withLock { $0 = directory }
    }

    private static let directoryOverride = OSAllocatedUnfairLock<URL?>(initialState: nil)

    /// "analytics/install/30d.json" is kept as "analytics-install-30d.json".
    func file(_ name: String) -> String { name.replacingOccurrences(of: "/", with: "-") }
    func dataURL(_ name: String) -> URL { directory.appendingPathComponent(file(name)) }
    func metaURL(_ name: String) -> URL { directory.appendingPathComponent(file(name) + ".meta.json") }

    public func load(_ name: String) -> (Data, Meta)? {
        guard let meta = try? Data(contentsOf: metaURL(name)),
              let m = try? StatusReport.jsonDecoder().decode(Meta.self, from: meta),
              let data = try? Data(contentsOf: dataURL(name)) else { return nil }
        return (data, m)
    }

    public func save(_ name: String, data: Data?, meta: Meta) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if let data { try data.write(to: dataURL(name), options: .atomic) }
        try StatusReport.jsonEncoder().encode(meta).write(to: metaURL(name), options: .atomic)
    }
}

public enum APIFetchOutcome: Equatable, Sendable {
    /// The cache is younger than the TTL: no request made.
    case cacheFresh
    /// 304 Not Modified: the cached copy is current.
    case notModified
    /// 200: new data, saved.
    case downloaded
    /// The request failed; the cached copy (older than the TTL) is used.
    case staleAfterError(String)
}

public enum APIFetchError: Error, CustomStringConvertible {
    case http(Int, String)
    public var description: String {
        switch self {
        case .http(let code, let name): return String(localized: "formulae.brew.sh answered \(code) for \(name)")
        }
    }
}

/// Fetches formulae.brew.sh/api/<name> with a 1 h TTL and
/// ETag/If-None-Match revalidation. Tankard's own requests in normal mode,
/// and only once Discover is opened.
public struct APIFetcher: Sendable {
    public static let baseURL = URL(string: "https://formulae.brew.sh/api/")!

    public var session: URLSession
    public var cache: APICache
    public var ttl: TimeInterval
    public var now: @Sendable () -> Date

    public init(session: URLSession = APIFetcher.makeSession(), cache: APICache = APICache(directory: APICache.defaultDirectory),
                ttl: TimeInterval = 3600, now: @escaping @Sendable () -> Date = { Date() }) {
        self.session = session
        self.cache = cache
        self.ttl = ttl
        self.now = now
    }

    /// Ephemeral: no cookies, no shared URLCache (Tankard keeps its own
    /// copy and ETag).
    public static func makeSession() -> URLSession {
        let c = URLSessionConfiguration.ephemeral
        c.urlCache = nil
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.timeoutIntervalForRequest = 60
        c.httpAdditionalHeaders = ["User-Agent": TankardVersion.userAgent]
        return URLSession(configuration: c)
    }

    public func fetch(_ name: String) async throws -> (Data, Date, APIFetchOutcome) {
        try await fetch(name, decode: { data in
            try APICatalogPayload.validate(name, data)
            return data
        })
    }

    /// Fetches and decodes once. A saved file that `decode` rejects is a
    /// cache miss, so Try Again asks formulae.brew.sh again. A 200 body
    /// that `decode` rejects is not written over a readable saved copy.
    public func fetch<Value: Sendable>(
        _ name: String,
        decode: @Sendable (Data) throws -> Value
    ) async throws -> (Value, Date, APIFetchOutcome) {
        let cached = readableCache(name, decode: decode)
        if let cached, now().timeIntervalSince(cached.meta.fetchedAt) < ttl {
            return (cached.value, cached.meta.fetchedAt, .cacheFresh)
        }
        var request = URLRequest(url: Self.baseURL.appendingPathComponent(name))
        request.cachePolicy = .reloadIgnoringLocalCacheData
        if let etag = cached?.meta.etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        do {
            let (body, response) = try await session.data(for: request)
            let http = response as? HTTPURLResponse
            let status = http?.statusCode ?? 0
            let t = now()
            if status == 304, let cached {
                try? cache.save(name, data: nil, meta: APICache.Meta(etag: cached.meta.etag, fetchedAt: t))
                return (cached.value, t, .notModified)
            }
            guard status == 200 else { throw APIFetchError.http(status, name) }
            let value = try decode(body)
            let etag = http?.value(forHTTPHeaderField: "ETag")
            try? cache.save(name, data: body, meta: APICache.Meta(etag: etag, fetchedAt: t))
            return (value, t, .downloaded)
        } catch {
            if let cached {
                return (cached.value, cached.meta.fetchedAt, .staleAfterError(String(describing: error)))
            }
            throw error
        }
    }

    /// The saved copy when it still decodes; otherwise a miss.
    func readableCache<Value>(_ name: String, decode: (Data) throws -> Value) -> (value: Value, meta: APICache.Meta)? {
        guard let (data, meta) = cache.load(name), let value = try? decode(data) else { return nil }
        return (value, meta)
    }
}

/// formulae.brew.sh payloads Tankard reads from the API cache.
enum APICatalogPayload {
    private static func decoder(_ tag: String?) -> JSONDecoder {
        let d = JSONDecoder()
        if let tag { d.userInfo[.bottleTag] = tag }
        return d
    }

    /// `tag`: the Mac it is for (nil: the one that made the file).
    static func formulae(_ data: Data, tag: String? = nil) throws -> [BrewInfoJSON.Formula] {
        try decoder(tag).decode([BrewInfoJSON.Formula].self, from: data)
    }

    static func casks(_ data: Data, tag: String? = nil) throws -> [BrewInfoJSON.Cask] {
        try decoder(tag).decode([BrewInfoJSON.Cask].self, from: data)
    }

    static func validate(_ name: String, _ data: Data) throws {
        if name == "formula.json" {
            _ = try formulae(data)
        } else if name == "cask.json" {
            _ = try casks(data)
        } else if name.hasPrefix("analytics/") {
            _ = try InstallAnalytics.decodeDocument(data)
        }
    }
}

/// Discover in normal mode: formula.json and cask.json from formulae.brew.sh.
public final class APICatalog: CatalogProviding {
    public let fetcher: APIFetcher
    /// The install-count files: the same cache, kept for a day (they are
    /// regenerated daily).
    public let analyticsFetcher: APIFetcher
    public let builder: CatalogBuilder
    /// The last outcome per file (for tests and the status line).
    public let outcomes = OSAllocatedUnfairLock<[String: APIFetchOutcome]>(initialState: [:])

    public static let analyticsTTL: TimeInterval = 86_400

    public init(fetcher: APIFetcher, platform: BottlePlatform, analyticsFetcher: APIFetcher? = nil) {
        self.fetcher = fetcher
        var a = fetcher
        a.ttl = Self.analyticsTTL
        self.analyticsFetcher = analyticsFetcher ?? a
        self.builder = CatalogBuilder(platform: platform, intelbrewMode: false)
    }

    /// The six bulk analytics files, fetched together (a failed one is
    /// an error; a stale cached copy is fine).
    public func analytics() async throws -> InstallAnalytics? {
        let fetcher = analyticsFetcher
        let wanted = [PackageKind.formula, .cask].flatMap { k in AnalyticsPeriod.allCases.map { (k, $0) } }
        let files = try await withThrowingTaskGroup(of: (Int, InstallAnalytics.Document, APIFetchOutcome).self) { group in
            for (i, (kind, period)) in wanted.enumerated() {
                group.addTask {
                    let (doc, _, o) = try await fetcher.fetch(period.endpoint(kind), decode: InstallAnalytics.decodeDocument)
                    return (i, doc, o)
                }
            }
            var out: [(Int, InstallAnalytics.Document, APIFetchOutcome)] = []
            for try await r in group { out.append(r) }
            return out.sorted { $0.0 < $1.0 }
        }
        outcomes.withLock { o in
            for (i, _, outcome) in files { o[wanted[i].1.endpoint(wanted[i].0)] = outcome }
        }
        return InstallAnalytics.merge(files.map { (wanted[$0.0].0, wanted[$0.0].1, $0.1) })
    }

    public var isLocalTaps: Bool { false }

    public func load() async throws -> CatalogLoad {
        let tag = builder.platform.bottleTag
        async let f = fetcher.fetch("formula.json") { try APICatalogPayload.formulae($0, tag: tag) }
        async let c = fetcher.fetch("cask.json") { try APICatalogPayload.casks($0, tag: tag) }
        let (formulae, fDate, fOutcome) = try await f
        let (casks, cDate, cOutcome) = try await c
        outcomes.withLock { $0["formula.json"] = fOutcome; $0["cask.json"] = cOutcome }
        var load = Self.build(formulae: formulae, casks: casks, builder: builder)
        load.fetchedAt = min(fDate, cDate)
        for case .staleAfterError(let e) in [fOutcome, cOutcome] {
            load.warning = String(localized: "Couldn't refresh from formulae.brew.sh (\(e)); showing the saved copy.")
        }
        return load
    }

    /// Decodes formula.json and cask.json (top-level arrays) into entries.
    public static func build(formulaJSON: Data, caskJSON: Data, builder: CatalogBuilder) throws -> CatalogLoad {
        try build(formulae: APICatalogPayload.formulae(formulaJSON, tag: builder.platform.bottleTag),
                  casks: APICatalogPayload.casks(caskJSON, tag: builder.platform.bottleTag),
                  builder: builder)
    }

    /// Catalog entries from formula.json and cask.json already decoded once.
    public static func build(formulae: [BrewInfoJSON.Formula], casks: [BrewInfoJSON.Cask], builder: CatalogBuilder) -> CatalogLoad {
        CatalogLoad(entries: formulae.map(builder.entry) + casks.map(builder.entry),
                    source: String(localized: "formulae.brew.sh · \(formulae.count.formatted()) formulae · \(casks.count.formatted()) casks"),
                    casksEnabled: true)
    }

    public func details(_ entries: [CatalogEntry]) async -> [CatalogEntry] { entries }
}

// MARK: local taps (Intelbrew mode)

public protocol TapIndexing: Sendable {
    func index() -> TapIndex
}

extension TapIndexer: TapIndexing {}

/// Discover in Intelbrew mode: names and descriptions from the tap
/// checkouts, everything else from `brew info --json=v2` in batches for
/// the rows being looked at. formulae.brew.sh is never asked: it describes
/// upstream Homebrew, not the fork this Mac installs from.
public final class TapCatalog: CatalogProviding {
    public let client: BrewClient
    public let env: [String: String]
    public let indexer: TapIndexing
    public let builder: CatalogBuilder
    public let batchSize: Int

    public init(client: BrewClient, detection: IntelbrewDetection, indexer: TapIndexing? = nil, batchSize: Int = 40,
                intelbrewMode: Bool = true) {
        self.client = client
        self.env = client.environment(for: detection)
        self.indexer = indexer ?? TapIndexer(repository: client.installation.repository)
        self.builder = CatalogBuilder(platform: client.platform, intelbrewMode: intelbrewMode)
        self.batchSize = batchSize
    }

    public var isLocalTaps: Bool { true }

    public func load() async throws -> CatalogLoad {
        let index = indexer.index()
        let entries = index.entries.map { $0.catalogEntry(builder: builder) }
        let formulae = index.entries.filter { $0.kind == .formula }.count
        let casks = index.entries.count - formulae
        let tapList = index.taps.joined(separator: ", ")
        let source = casks > 0
            ? String(localized: "Local taps (\(tapList)) · \(formulae.formatted()) formulae · \(casks.formatted()) casks")
            : String(localized: "Local taps (\(tapList)) · \(formulae.formatted()) formulae")
        return CatalogLoad(entries: entries, source: source, fetchedAt: Date(), casksEnabled: index.hasCaskTap)
    }

    public func details(_ entries: [CatalogEntry]) async -> [CatalogEntry] {
        var out: [CatalogEntry] = []
        for kind in [PackageKind.formula, .cask] {
            let wanted = entries.filter { $0.kind == kind && !$0.detailsLoaded }
            var start = 0
            while start < wanted.count {
                let batch = Array(wanted[start..<min(start + batchSize, wanted.count)])
                start += batchSize
                out += await fill(batch, kind: kind)
            }
        }
        return out
    }

    /// One `brew info` for the batch. brew prints no JSON at all when one
    /// name is unknown, so the names it complains about are dropped and the
    /// rest asked again once; anything still unanswered comes back marked
    /// loaded with no details, so it isn't asked for again. 0.9.4 (bug hunt
    /// R3): and marked failed (`detailsFailed`): its bottle stays unknown.
    func fill(_ batch: [CatalogEntry], kind: PackageKind) async -> [CatalogEntry] {
        var names = batch.map(\.qualifiedName)
        // 0.8.6 (VM test L4): taps brew refused as untrusted (their names
        // are dropped and the rest asked again; the rows say so).
        var untrusted: Set<String> = []
        func mark(_ e: CatalogEntry) -> CatalogEntry {
            var e = e
            if let tap = e.tap?.lowercased(), untrusted.contains(tap) { e.untrustedTap = true }
            return e
        }
        for attempt in 0..<3 {
            do {
                let info = try await client.info(names, kind: kind, env: env)
                let built = (kind == .formula ? info.formulae.map(builder.entry) : info.casks.map(builder.entry))
                let byID = Dictionary(built.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
                return batch.map { e in
                    if let d = byID[e.id] { return e.merging(d) }
                    var none = mark(e)
                    none.detailsLoaded = true
                    none.detailsFailed = true
                    return none
                }
            } catch {
                guard attempt < 2, case BrewClientError.commandFailed(_, _, let stderr) = error else { break }
                let refused = Set(DiscoverTrust.untrustedTaps(in: stderr).map { $0.lowercased() })
                untrusted.formUnion(refused)
                let bad = Self.unavailableNames(stderr)
                let kept = names.filter { n in
                    !bad.contains { $0 == n || n.hasSuffix("/" + $0) }
                        && !refused.contains { n.lowercased().hasPrefix($0 + "/") }
                }
                if kept.isEmpty || kept.count == names.count { break }
                names = kept
            }
        }
        return batch.map { var e = mark($0); e.detailsLoaded = true; e.detailsFailed = true; return e }
    }

    /// Names in brew's `No available formula with the name "x"` lines.
    static func unavailableNames(_ stderr: String) -> [String] {
        stderr.split(separator: "\n").compactMap { line in
            guard line.contains("No available") || line.contains("unavailable"),
                  let open = line.firstIndex(where: { $0 == "\"" || $0 == "'" }) else { return nil }
            let rest = line[line.index(after: open)...]
            guard let close = rest.firstIndex(where: { $0 == "\"" || $0 == "'" }) else { return nil }
            return String(rest[..<close])
        }
    }
}

// MARK: formulae.brew.sh plus the user's own taps (0.8.6, H1)

/// Discover in normal mode with the user's own taps (anything outside
/// `homebrew/`) searched too. formulae.brew.sh only describes homebrew/core
/// and homebrew/cask, so a formula from `steipete/tap` or a tap added in
/// Tankard was never found.
///
/// The taps are read the Intelbrew way (file names and `desc` lines, no
/// Ruby, no brew), off the main actor, at most `maxEntries` packages, and
/// kept in memory until a tap changes (`TapIndexer.fingerprint`). Their
/// rows get version and bottle details from `brew info` when shown, like
/// Intelbrew mode.
public final class UserTapsCatalog: CatalogProviding {
    public let api: CatalogProviding
    public let taps: TapCatalog
    public let fingerprint: @Sendable () -> String

    public static let maxEntries = 20_000

    public convenience init(api: CatalogProviding, client: BrewClient, detection: IntelbrewDetection,
                            indexer: TapIndexing? = nil, fingerprint: (@Sendable () -> String)? = nil) {
        self.init(api: api, client: client, detection: detection, indexer: indexer, fingerprint: fingerprint,
                  indexCache: Self.cache)
    }

    /// `indexCache`: where the last index is kept; the app's is the one per
    /// process (`cache`). Tests pass their own, so concurrent tests don't
    /// replace each other's entry.
    init(api: CatalogProviding, client: BrewClient, detection: IntelbrewDetection,
         indexer: TapIndexing?, fingerprint: (@Sendable () -> String)?, indexCache: IndexCache) {
        self.indexCache = indexCache
        self.api = api
        var live = TapIndexer(repository: client.installation.repository)
        live.userTapsOnly = true
        live.maxEntries = Self.maxEntries
        self.taps = TapCatalog(client: client, detection: detection, indexer: indexer ?? live, intelbrewMode: false)
        let liveIndexer = live
        let injected = indexer != nil
        let key: @Sendable () -> String = { injected ? UUID().uuidString : liveIndexer.fingerprint() }
        self.fingerprint = fingerprint ?? key
    }

    public var isLocalTaps: Bool { false }

    /// The last index, by fingerprint (one per process: Discover is made
    /// again when it reopens).
    typealias IndexCache = OSAllocatedUnfairLock<(key: String, index: TapIndex)?>
    static let cache = IndexCache(initialState: nil)
    let indexCache: IndexCache

    func userTapsIndex() -> TapIndex {
        let key = fingerprint()
        if let hit = indexCache.withLock({ $0 }), hit.key == key { return hit.index }
        let index = taps.indexer.index()
        indexCache.withLock { $0 = (key, index) }
        return index
    }

    public func load() async throws -> CatalogLoad {
        let indexTask = Task.detached(priority: .utility) { [self] in userTapsIndex() }
        var load = try await api.load()
        let index = await indexTask.value
        let mine = index.entries.filter { !TapIndexer.isHomebrewTap($0.tap) }
        guard !mine.isEmpty else { return load }
        load.entries += mine.map { $0.catalogEntry(builder: taps.builder) }
        let tapNames = Array(Set(mine.map(\.tap))).sorted()
        load.source += " · " + String(localized: "your taps (\(tapNames.joined(separator: ", "))) · \(mine.count.formatted())")
        return load
    }

    /// Tap rows from `brew info`; formulae.brew.sh rows are already complete.
    public func details(_ entries: [CatalogEntry]) async -> [CatalogEntry] {
        let fromTaps = entries.filter { e in e.tap.map { !TapIndexer.isHomebrewTap($0) } ?? false }
        let rest = entries.filter { e in !(e.tap.map { !TapIndexer.isHomebrewTap($0) } ?? false) }
        return await api.details(rest) + (fromTaps.isEmpty ? [] : taps.details(fromTaps))
    }

    public func analytics() async throws -> InstallAnalytics? { try await api.analytics() }

    /// 0.8.6 (VM test M3): the taps' fingerprint.
    public func changeKey() -> String? { fingerprint() }
}
