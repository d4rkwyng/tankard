import Foundation
import Testing
import TankardCore

/// Homebrew 7.0.23 and later (curl_download_strategy.rb, `temporary_path`)
/// writes a cask's download to "<sha256(url)>.incomplete" and learns its name
/// when it is done: "<sha256(url)>--<name>".
struct DownloadDeferredNameTests {
    private let partial = hashA + ".incomplete"
    private let final = hashA + "--A.zip"
    private let other = hashB + ".incomplete"
    private let folder = FakeDownloadFolder()
    private let watcher: DownloadWatcher

    init() {
        watcher = DownloadWatcher(directory: "/downloads", reader: folder, since: .distantPast)
    }

    @Test func parsesTheNamelessPartial() {
        let n = BrewDownloadName.parse(partial)
        #expect(n?.urlHash == hashA)
        #expect(n?.basename == "")
        #expect(n?.incomplete == true)
        #expect(BrewDownloadName.parse(hashA) == nil)
        #expect(BrewDownloadName.parse("notes.incomplete") == nil)
    }

    @Test func showsTheDownload() async {
        folder.set(partial, size: 5_000_000)
        let p = await watcher.sample()
        #expect(p.progress == DownloadProgress(name: nil, bytes: 5_000_000, total: nil))
        #expect(p.traffic == 5_000_000)
        #expect(await watcher.sawDownload)
    }

    @Test func itsSizeComesFromTheURL() async throws {
        let url = "https://example.com/A.dmg"
        let w = DownloadWatcher(directory: "/downloads", reader: folder, lengths: FixedLength(), since: .distantPast, urls: [url])
        folder.set(BrewDownloadName.urlHash(url) + ".incomplete", size: 10)
        for _ in 0..<200 {
            if await w.sample().progress?.total != nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(await w.sample().progress?.total == 40)
    }

    @Test func aFinishedDownloadKeepsCountingWhileAnotherRuns() async {
        folder.set(partial, size: 20_000_000)
        folder.set(other, size: 10_000_000)
        let first = await watcher.sample()
        #expect(first.progress?.bytes == 30_000_000)
        folder.set(partial, size: 25_000_000)
        folder.rename(partial, final)

        for _ in 0..<2 {
            let next = await watcher.sample()
            #expect(next.progress?.bytes == 35_000_000)
            #expect(next.progress?.files == 1)
            #expect(next.traffic - first.traffic == 5_000_000)
        }
    }

    /// Renamed after the folder was listed and before the files are read.
    @Test func aRenameDuringThePollLosesNothing() async {
        folder.set(partial, size: 20_000_000)
        folder.set(other, size: 10_000_000)
        let first = await watcher.sample()
        let (folder, partial, final) = (folder, partial, final)
        folder.afterListing = { names in folder.rename(partial, final); return names }
        let next = await watcher.sample()
        folder.afterListing = nil
        #expect(next.progress?.bytes == 30_000_000)
        #expect(next.traffic == first.traffic)
        #expect(await watcher.sample().progress?.bytes == 30_000_000)
    }

    @Test func anOlderFileOfTheSameURLIsNotCounted() async {
        folder.set(final, size: 100_000_000)
        folder.set(partial, size: 20_000_000)
        folder.set(other, size: 10_000_000)
        let first = await watcher.sample()
        #expect(first.traffic == 30_000_000)
        folder.remove(partial)
        let next = await watcher.sample()
        #expect(next.progress?.bytes == 10_000_000)
        #expect(next.traffic == first.traffic)
    }

    private struct FixedLength: ContentLengthFetching {
        func contentLength(of url: String) async -> Int64? { 40 }
    }
}
