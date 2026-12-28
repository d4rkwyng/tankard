import Foundation
import TankardCore

// Adopt Apps where brew doesn't use Homebrew's API (Intelbrew mode): the
// casks come from the homebrew/cask tap on this Mac, the same files brew
// adopts from. formulae.brew.sh is never asked, as in Discover.

public enum AdoptUnavailable: Error, Equatable, CustomStringConvertible {
    /// homebrew/cask isn't tapped: brew has no casks at all here, so there
    /// is nothing to match and `brew install --cask --adopt` would fail too.
    case casksOff

    public var description: String {
        switch self {
        case .casksOff: return CasksBanner.title
        }
    }
}

/// `brew info` for the casks in a tap that may match an app.
struct TapCaskDetails: Sendable {
    let client: BrewClient
    let env: [String: String]
    var batchSize = 40
    /// One cask brew can't load fails its whole batch, which is then halved
    /// to find it. After this many failed commands brew itself is the
    /// problem, and the scan says so.
    var maxFailures = 24

    struct Result: Sendable {
        var casks: [BrewInfoJSON.Cask] = []
        /// Tokens brew gave nothing for.
        var unread: [String] = []
    }

    func load(_ tokens: [String]) async throws -> Result {
        var result = Result()
        var failures = 0
        var lastError: BrewClientError?
        var queue = stride(from: 0, to: tokens.count, by: batchSize).map { Array(tokens[$0..<min($0 + batchSize, tokens.count)]) }
        while !queue.isEmpty {
            try Task.checkCancellation()
            let batch = queue.removeFirst()
            do {
                let casks = try await client.info(batch.map { "\(CaskTapReader.tap)/\($0)" }, kind: .cask, env: env).casks
                result.casks += casks
                result.unread += Set(batch).subtracting(casks.map(\.token)).sorted()
            } catch let error as BrewClientError {
                failures += 1
                lastError = error
                if failures >= maxFailures { throw error }
                guard batch.count > 1 else {
                    result.unread.append(batch[0])
                    continue
                }
                let half = batch.count / 2
                queue.insert(contentsOf: [Array(batch[..<half]), Array(batch[half...])], at: 0)
            }
        }
        // Not one cask could be read: brew's reason, not an empty scan.
        if result.casks.isEmpty, let lastError { throw lastError }
        return result
    }
}

extension AppStore {
    /// The tap's casks, then the disk scan's apps against them. `scan` and
    /// `receipts` are the real ones, except in tests.
    nonisolated static func tapAdoptLoader(
        client: BrewClient, detection: IntelbrewDetection, receiptIDs: [String] = [],
        scan: @escaping @Sendable () -> [InstalledApp] = { AppScanner.scan() },
        receipts: @escaping @Sendable ([String]) async -> [String: [String]] = { await PkgReceipts.live(ids: $0) }
    ) -> AdoptLoader {
        let details = TapCaskDetails(client: client, env: client.environment(for: detection))
        let repository = client.installation.repository
        return { @Sendable in
            guard let directory = CaskTapReader.casksDirectory(repository: repository) else { throw AdoptUnavailable.casksOff }
            let apps = scan()
            let found = CaskTapReader.candidates(in: directory, apps: apps)
            let info = try await details.load(found.tokens)
            var source = [String(localized: "homebrew/cask on this Mac · \(found.total.formatted()) casks")]
            if !info.unread.isEmpty {
                // Their apps are listed under "No cask", so say why.
                source.append(String(localized: "Homebrew couldn't read: \(info.unread.sorted().joined(separator: ", "))"))
            }
            return AdoptInput(index: AdoptIndex(casks: info.casks.map(AdoptCask.init)), apps: apps,
                              source: source.joined(separator: " · "), receiptApps: await receipts(receiptIDs))
        }
    }
}
