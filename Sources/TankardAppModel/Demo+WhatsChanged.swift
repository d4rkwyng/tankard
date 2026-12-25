import Foundation
import TankardCore

// The demo's release notes: made up, read by the same code as GitHub's.
extension Demo {
    /// What the demo's fixtures leave out: where these download from.
    static let githubDownloads: [String: @Sendable (_ version: String) -> String] = [
        "cmake": { "https://github.com/Kitware/CMake/releases/download/v\($0)/cmake-\($0).tar.gz" },
        "libffi": { "https://github.com/libffi/libffi/releases/download/v\($0)/libffi-\($0).tar.gz" },
        "openssl@4": { "https://github.com/openssl/openssl/releases/download/openssl-\($0)/openssl-\($0).tar.gz" },
        "xz": { "https://github.com/tukaani-project/xz/releases/download/v\($0)/xz-\($0).tar.gz" },
    ]

    static func addDownload(_ f: inout [String: Any], name: String, version: String) {
        guard let url = githubDownloads[name] else { return }
        f["urls"] = ["stable": ["url": url(version)]]
    }

    static func releaseNotes(_ info: Data, pace: Double) -> ReleaseNotesFeed {
        let formulae = (try? JSONDecoder().decode(BrewInfoJSON.self, from: info))?.formulae ?? []
        let answers = Dictionary(formulae.compactMap { f -> (URL, Data)? in
            guard let project = githubDownloads[f.name].flatMap({ GitHubProject(download: $0(f.versions.stable ?? "")) }), let tag = project.tag else { return nil }
            let body = """
            ## What's Changed
            * Faster start on Macs with many files (#1204)
            * New `--quiet` option for scripts (#1198)
            * Clearer message when a file can't be read (#1187)

            ## Fixed
            * A crash when a folder name has an emoji in it (#1211)
            * Wrong times in the log after the clocks change (#1190)
            """
            let list: [[String: Any]] = [["tag_name": tag, "body": body]]
            return (try? JSONSerialization.data(withJSONObject: list)).map { (project.releasesRequest(count: ReleaseNotesFeed.pageSize), $0) }
        }, uniquingKeysWith: { a, _ in a })
        return ReleaseNotesFeed { url in
            try await Task.sleep(for: .milliseconds(Int(600 * pace)))
            return answers[url].map { ($0, 200) } ?? (Data(), 404)
        }
    }
}
