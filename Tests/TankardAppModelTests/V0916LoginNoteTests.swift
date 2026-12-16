import Foundation
import Testing
@testable import TankardAppModel

// tank-astra-68: Settings > Open Tankard at login kept a saved "Waiting for
// approval" note after the user approved it in System Settings, because the
// note saved at the click took precedence over the live status. The view is
// in the TankardApp target, which this test target cannot import, so the
// source is read (as SettingsLayoutTests does).

private let packageRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

struct V0916LoginNoteTests {
    @Test func theLoginNoteIsAlwaysTheLiveStatus() throws {
        let src = try String(contentsOf: packageRoot.appendingPathComponent("Sources/TankardApp/SettingsView.swift"), encoding: .utf8)
        let begin = try #require(src.range(of: "SettingsHelp.openAtLogin"))
        let end = try #require(src.range(of: "SettingsSectionHeader(\"Updates and notifications\")", range: begin.upperBound..<src.endIndex))
        let block = String(src[begin.upperBound..<end.lowerBound])
        #expect(block.contains("if let note = loginItem.statusNote {"), "the note is read from the login item each time")
        #expect(!block.contains("loginNote"), "no note saved at the click")
        #expect(!src.contains("loginNote"))
        // Grok round 1: nothing observes the status, so the note is also read
        // again when Tankard becomes active (the user returns from System Settings).
        #expect(src.contains("NSApplication.didBecomeActiveNotification"))
        #expect(src.contains("let _ = loginTick.wrappedValue") && src.contains("loginTick.wrappedValue += 1"), "the body reads the tick that the notification bumps")
        // The live source of the note: the status itself, nothing cached.
        let bar = try String(contentsOf: packageRoot.appendingPathComponent("Sources/TankardApp/MenuBarExtra.swift"), encoding: .utf8)
        #expect(bar.contains("switch SMAppService.mainApp.status {"))
    }
}
