import Foundation
import Testing
@testable import TankardAppModel

/// The two-column Settings redesign: layout A is the only layout, Appearance
/// previews use `Theme.of`, and every setting control is still in source.
private let packageRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

private func appSource(_ file: String) throws -> String {
    try String(contentsOf: packageRoot.appendingPathComponent("Sources/TankardApp/\(file)"), encoding: .utf8)
}

private func source(_ file: String, from start: String) throws -> String {
    let src = try appSource(file)
    let begin = try #require(src.range(of: start), "\(start) not in \(file)")
    let rest = src[begin.upperBound...]
    let ends = ["\nstruct ", "\nenum ", "\nextension ", "\n// MARK:", "\n@MainActor\n", "\nfinal class "]
        .compactMap { rest.range(of: $0)?.lowerBound }
    return String(src[begin.lowerBound..<(ends.min() ?? src.endIndex)])
}

struct SettingsLayoutTests {
    /// No env-var layout switch and no variant B: one shared 760 pt width.
    @Test func layoutAIsTheOnlyLayout() throws {
        let settings = try appSource("SettingsView.swift")
        #expect(!settings.contains("TANKARD_SETTINGS_LAYOUT"))
        #expect(!settings.contains("SettingsLayout"))
        #expect(settings.contains("static let width: CGFloat = 760"))
        #expect(!settings.contains("case compact"))
        #expect(!settings.contains("case twoColumn"))

        let upgrades = try appSource("InsightsViews.swift")
        #expect(!upgrades.contains("SettingsLayout"))
        #expect(!upgrades.contains("TANKARD_SETTINGS_LAYOUT"))

        let auto = try appSource("AutoUpdateViews.swift")
        #expect(!auto.contains("SettingsLayout"))
        #expect(!auto.contains("layout == .compact"))
    }

    /// The Appearance preview draws with `Theme.of`, so Tankard/Dracula
    /// colours come from `TankardPalette` (and system themes from
    /// `Theme.standard`) instead of duplicated hex values.
    @Test func themePreviewUsesThemeOf() throws {
        let preview = try source("SettingsView.swift", from: "struct ThemePreview: View")
        #expect(preview.contains("Theme.of(theme)"))
        #expect(preview.contains("colors.badge(.bottle)"))
        #expect(preview.contains("accessibilityElement(children: .ignore)"))
        #expect(preview.contains("String(localized: \"Preview of the \\(theme.title) theme\")"))
        // No palette hex literals in the preview itself.
        #expect(!preview.contains("Color(hex:"))
        #expect(!preview.contains("0x"))

        #expect(TankardPalette.palette(for: .tankard)?.name == TankardPalette.active.name)
        #expect(TankardPalette.palette(for: .dracula)?.name == "dracula")
        #expect(TankardPalette.palette(for: .dark) == nil)
        #expect(TankardPalette.palette(for: .light) == nil)
        #expect(TankardPalette.palette(for: .system) == nil)
    }

    /// Every Settings control from before the redesign is still present.
    @Test func everySettingIsStillPresent() throws {
        let general = try source("SettingsView.swift", from: "struct GeneralSettings: View")
        for label in [
            "Show Tankard in the menu bar",
            "Show the number of upgrades in the menu bar",
            "Hide Dock icon when the window is closed",
            "Open Tankard at login",
            "Check for new package versions in the background",
            "Notify me about new upgrades",
            "Check every",
            "Open Notification Settings",
            "Menu bar and Dock",
            "Startup",
            "Updates and notifications",
        ] {
            #expect(general.contains(label), "\(label)")
        }

        let appearance = try source("SettingsView.swift", from: "struct AppearanceTab: View")
        #expect(appearance.contains("SettingsSectionHeader(\"Theme\")"))
        #expect(appearance.contains("ThemePreview(theme: appearance.theme)"))
        #expect(appearance.contains("appearance.theme.help"))
        #expect(appearance.contains("Picker(\"Appearance\""))

        let upgrades = try source("InsightsViews.swift", from: "struct UpgradeSettings: View")
        for label in [
            "When upgrading",
            "Include self-updating apps",
            "Don't quit running apps during upgrades",
            "Vulnerability scan",
            "Scan for vulnerabilities when refreshing",
            "Show new vulnerabilities in the menu bar",
            "Scan Now",
            "Automatic updates",
        ] {
            #expect(upgrades.contains(label), "\(label)")
        }
        #expect(upgrades.contains("InsightSettings.scanPrivacyNote"))
        #expect(upgrades.contains("KeepPreviousVersionToggle"))

        let auto = try source("AutoUpdateViews.swift", from: "struct AutoUpdateSettingsSection: View")
        for label in [
            "Upgrade packages automatically",
            "Safe mode: bottles only; skips pinned packages and running apps.",
            "Show Auto-update Log…",
        ] {
            #expect(auto.contains(label), "\(label)")
        }
        #expect(auto.contains("SettingsHelp.safeMode"))
        #expect(auto.contains("AutoUpdateSnoozeControl"))
        #expect(auto.contains("AutoUpdateScheduleRow"))
        #expect(auto.contains("AutoUpdateRulesRows"))
    }
}
