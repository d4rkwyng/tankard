import Foundation
import Testing
@testable import TankardCore

/// Homebrew 7 cask-upgrade logs: `start_upgrade` backs the App up into
/// Caskroom and removes it from Applications before `started_upgrade` is
/// set. A later failure in that window skips `revert_upgrade`.
struct CaskUpgradeAppBackupTests {
    /// Realistic `brew upgrade --cask firefox` output: App moved, then a
    /// Binary unlink that needed sudo failed after the password dialog
    /// was cancelled. No `Reverting upgrade`.
    static let failedAfterBackup = """
    ==> Fetching downloads for: firefox
    ✔︎ Cask firefox (133.0.3)
    ==> Upgrading firefox
      133.0 -> 133.0.3
    ==> Backing up App 'Firefox.app' to '/opt/homebrew/Caskroom/firefox/133.0/Firefox.app'
    ==> Removing App '/Applications/Firefox.app'
    ==> Unlinking Binary '/usr/local/bin/firefox'
    Error: firefox: Failure while executing; `/usr/bin/sudo -u root -A -E -- /bin/rm -f /usr/local/bin/firefox` exited with 1.
    sudo: no password was provided
    sudo: 1 incorrect password attempt
    """

    static let failedAfterBackupThenReverted = """
    ==> Upgrading firefox
      133.0 -> 133.0.3
    ==> Backing up App 'Firefox.app' to '/opt/homebrew/Caskroom/firefox/133.0/Firefox.app'
    ==> Removing App '/Applications/Firefox.app'
    ==> Installing Cask firefox
    Error: firefox: It seems there is already an App at '/Applications/Firefox.app'.
    Warning: Reverting upgrade for Cask firefox
    ==> Moving App 'Firefox.app' to '/Applications/Firefox.app'
    """

    static let failedBeforeBackup = """
    ==> Fetching downloads for: firefox
    ==> Downloading https://download.mozilla.org/?product=firefox-133.0.3-SSL&os=osx&lang=en-US
    curl: (22) The requested URL returned error: 404
    Error: firefox: Download failed on Cask 'firefox' with message: Download failed: https://download.mozilla.org/?product=firefox-133.0.3-SSL&os=osx&lang=en-US
    """

    static let formulaFailure = """
    ==> Fetching downloads for: xz
    ==> Upgrading xz
      5.6.3 -> 5.6.4
    ==> Pouring xz--5.6.4.arm64_sequoia.bottle.tar.gz
    Error: xz: Failed to download resource "xz"
    curl: (22) The requested URL returned error: 404
    """

    static let intelBackup = """
    ==> Upgrading rectangle
      0.84 -> 0.85
    ==> Backing up App 'Rectangle.app' to '/usr/local/Caskroom/rectangle/0.84/Rectangle.app'
    ==> Removing App '/Applications/Rectangle.app'
    Error: rectangle: Failure while executing; `/usr/bin/sudo -u root -A -E -- /bin/ln -h -f /usr/local/Caskroom/rectangle/0.85/Rectangle.app/Contents/MacOS/Rectangle /usr/local/bin/rectangle` exited with 1.
    sudo: a password is required
    """

    @Test func failedUpgradeAfterBackupTriggersWarningAndExtractsCaskroomPath() {
        let lines = Self.failedAfterBackup.components(separatedBy: "\n")
        let backup = CaskUpgradeAppBackupParser.leftover(in: lines, caskName: "firefox")
        #expect(backup != nil)
        #expect(backup?.caskroomPath == "/opt/homebrew/Caskroom/firefox/133.0/Firefox.app")
        #expect(backup?.applicationsPath == "/Applications/Firefox.app")
        #expect(backup?.appFileName == "Firefox.app")
        let warning = backup!.warning(for: "firefox")
        #expect(warning.contains("may have been removed from Applications"))
        #expect(warning.contains("/opt/homebrew/Caskroom/firefox/133.0/Firefox.app"))
        #expect(warning.contains("Move that app back to Applications"))
        #expect(warning.contains("Reinstall"))
        #expect(warning.contains("brew reinstall --cask removes the Caskroom folder first"))
        #expect(!warning.localizedCaseInsensitiveContains("then retry"))
    }

    @Test func revertingUpgradeDoesNotTriggerWarning() {
        let lines = Self.failedAfterBackupThenReverted.components(separatedBy: "\n")
        #expect(CaskUpgradeAppBackupParser.leftover(in: lines, caskName: "firefox") == nil)
    }

    @Test func failureBeforeAppBackupDoesNotTriggerWarning() {
        let lines = Self.failedBeforeBackup.components(separatedBy: "\n")
        #expect(CaskUpgradeAppBackupParser.leftover(in: lines, caskName: "firefox") == nil)
    }

    @Test func formulaFailureDoesNotTriggerWarning() {
        let lines = Self.formulaFailure.components(separatedBy: "\n")
        #expect(CaskUpgradeAppBackupParser.leftover(in: lines, caskName: "xz") == nil)
    }

    @Test func intelCaskroomPathIsExtracted() {
        let lines = Self.intelBackup.components(separatedBy: "\n")
        let backup = CaskUpgradeAppBackupParser.leftover(in: lines, caskName: "rectangle")
        #expect(backup?.caskroomPath == "/usr/local/Caskroom/rectangle/0.84/Rectangle.app")
    }

    @Test func removingAppWithoutBackupLineStillTriggers() {
        let lines = [
            "==> Upgrading maccy",
            "==> Removing App '/Applications/Maccy.app'",
            "Error: maccy: Failure while executing; `/usr/bin/sudo -- /bin/rm` exited with 1.",
        ]
        let backup = CaskUpgradeAppBackupParser.leftover(in: lines, caskName: "maccy")
        #expect(backup != nil)
        #expect(backup?.caskroomPath == nil)
        #expect(backup?.applicationsPath == "/Applications/Maccy.app")
        #expect(backup!.warning(for: "maccy").contains("Look in Homebrew's Caskroom"))
    }

    @Test func groupLogAttributesBackupToTheFailedCaskOnly() {
        let lines = """
        ==> Upgrading 2 outdated packages:
        firefox 133.0 -> 133.0.3
        rectangle 0.84 -> 0.85
        ==> Upgrading firefox
          133.0 -> 133.0.3
        ==> Backing up App 'Firefox.app' to '/opt/homebrew/Caskroom/firefox/133.0/Firefox.app'
        ==> Removing App '/Applications/Firefox.app'
        ==> Moving App 'Firefox.app' to '/Applications/Firefox.app'
        ==> Upgrading rectangle
          0.84 -> 0.85
        ==> Backing up App 'Rectangle.app' to '/opt/homebrew/Caskroom/rectangle/0.84/Rectangle.app'
        ==> Removing App '/Applications/Rectangle.app'
        Error: rectangle: Failure while executing; `/usr/bin/sudo -- /bin/rm` exited with 1.
        sudo: no password was provided
        """.components(separatedBy: "\n")
        let firefox = CaskUpgradeAppBackupParser.leftover(in: lines, caskName: "firefox")
        #expect(firefox?.caskroomPath == "/opt/homebrew/Caskroom/firefox/133.0/Firefox.app")
        let rectangle = CaskUpgradeAppBackupParser.leftover(in: lines, caskName: "rectangle")
        #expect(rectangle?.caskroomPath == "/opt/homebrew/Caskroom/rectangle/0.84/Rectangle.app")
        #expect(CaskUpgradeAppBackupParser.section(lines, caskName: "firefox").contains { $0.contains("Rectangle.app") } == false)
    }
}
