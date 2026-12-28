import Foundation
import Testing
@testable import TankardAppModel

struct SmallLeftoversTextTests {
    @Test func brewsRefusalIsRead() throws {
        let one = try #require(AppStore.uninstallNeeded(SmallLeftoversTests.refusal("/opt/homebrew/Cellar/xz/5.8.1", by: "python@3.13")))
        #expect(one.names == ["xz"])
        #expect(one.by == "python@3.13")
        let three = try #require(AppStore.uninstallNeeded(SmallLeftoversTests.refusal(
            "/opt/homebrew/Cellar/a/1, /opt/homebrew/Cellar/b/2_1 and some-cask", by: "x and y", are: true)))
        #expect(three.names == ["a", "b", "some-cask"])
        #expect(three.by == "x and y")
        #expect(AppStore.uninstallNeeded("Error: Refusing to uninstall something else") == nil)
        #expect(AppStore.uninstallNeeded("") == nil)
    }

    /// VoiceOver read raw symbol names ("internaldrive image") for the big
    /// pictures beside a title or an empty list.
    @Test func bigPicturesAreHiddenFromVoiceOver() throws {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/TankardApp")
        var seen = 0
        for f in try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) where f.pathExtension == "swift" {
            let lines = try String(contentsOf: f, encoding: .utf8).components(separatedBy: "\n")
            for (i, l) in lines.enumerated() where l.contains("Image(systemName:") {
                let next = lines[i..<min(i + 5, lines.count)].joined()
                guard next.contains(/\.system\(size: (2[2-9]|3[0-9])\)/) else { continue }
                seen += 1
                #expect(next.contains("accessibilityHidden(true)") || next.contains("accessibilityLabel"), "\(f.lastPathComponent):\(i + 1)")
            }
        }
        #expect(seen > 5)
    }
}
