import Testing
@testable import TankardAppModel

// tank-astra-14: brew vulns sends each installed formula's source repository
// URL and version tag to OSV.dev, so the consent text names those.

struct ScanPrivacyNoteTests {
    @Test func scanPrivacyNoteNamesRepositoryURLAndTag() {
        #expect(InsightSettings.scanPrivacyNote.contains("source repository URL"))
        #expect(InsightSettings.scanPrivacyNote.contains("version tag"))
        #expect(InsightSettings.scanPrivacyNote.contains("OSV.dev"))
        #expect(!InsightSettings.scanPrivacyNote.contains("names and versions"))
    }

    @Test func scanOnRefreshHelpCarriesAccurateNote() {
        #expect(SettingsHelp.scanOnRefresh.contains(InsightSettings.scanPrivacyNote))
        #expect(!SettingsHelp.scanOnRefresh.contains("names and versions"))
    }
}
