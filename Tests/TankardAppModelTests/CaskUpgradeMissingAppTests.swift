import Foundation
import Testing
@testable import TankardCore
@testable import TankardAppModel

@MainActor
struct CaskUpgradeMissingAppTests {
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

    func cask(_ name: String) -> Package {
        var p = Package.command(name)
        p.id = "cask:\(name)"
        p.kind = .cask
        p.installedVersion = "1"
        p.installedVersions = ["1"]
        p.currentVersion = "2"
        p.upgradeAvailable = true
        return p
    }

    func formula(_ name: String) -> Package {
        var p = Package.command(name)
        p.id = "formula:\(name)"
        p.installedVersion = "1.0"
        p.currentVersion = "1.1"
        p.upgradeAvailable = true
        p.upgradeHasBottle = true
        return p
    }

    func session(_ package: Package, output: String, code: Int32 = 1) -> UpgradeSession {
        UpgradeSession(packages: [package], intelbrewMode: false, action: .upgrade,
                       queue: CommandQueue(runner: FakeStreamRunner(log: CallLog()) { _, out in
                           out(Data(output.utf8))
                           return code
                       }),
                       makeCommand: { p in QueuedCommand(executable: "/x/brew", arguments: ["upgrade", p.name], environment: [:],
                                                         display: "brew upgrade \(p.name)") },
                       logURL: nil, onFinish: { _ in })
    }

    @Test func failedCaskUpgradeAfterBackupShowsMissingAppWarning() async throws {
        let s = session(cask("firefox"), output: Self.failedAfterBackup)
        #expect(await waitUntil { s.isFinished })
        #expect(s.failedItems.map(\.package.name) == ["firefox"])
        let failed = try #require(s.failedItems.first)
        let backup = try #require(s.missingAppBackups[failed.id])
        #expect(backup.caskroomPath == "/opt/homebrew/Caskroom/firefox/133.0/Firefox.app")
        #expect(s.sessionNotes.contains { $0.text.contains("may have been removed from Applications") })
        #expect(s.sessionNotes.contains { $0.text.contains("/opt/homebrew/Caskroom/firefox/133.0/Firefox.app") })
        #expect(s.subtitle == CaskUpgradeAppBackup.subtitle)
        #expect(s.nextStep == CaskUpgradeAppBackup.recoveryStep)
        #expect(s.retryableItems.isEmpty)
        #expect(!s.passwordCancelledOnly)
    }

    @Test func revertedCaskUpgradeDoesNotShowMissingAppWarning() async {
        let s = session(cask("firefox"), output: Self.failedAfterBackupThenReverted)
        #expect(await waitUntil { s.isFinished })
        #expect(s.failedItems.count == 1)
        #expect(s.missingAppBackups.isEmpty)
        #expect(!s.sessionNotes.contains { $0.text.contains("may have been removed from Applications") })
        #expect(s.retryableItems.count == 1)
    }

    @Test func caskFailureBeforeBackupDoesNotShowMissingAppWarning() async {
        let s = session(cask("firefox"), output: Self.failedBeforeBackup)
        #expect(await waitUntil { s.isFinished })
        #expect(s.missingAppBackups.isEmpty)
        #expect(!s.sessionNotes.contains { $0.text.contains("may have been removed from Applications") })
    }

    @Test func formulaFailureDoesNotShowMissingAppWarning() async {
        let s = session(formula("xz"), output: Self.formulaFailure)
        #expect(await waitUntil { s.isFinished })
        #expect(s.failedItems.map(\.package.name) == ["xz"])
        #expect(s.missingAppBackups.isEmpty)
        #expect(!s.sessionNotes.contains { $0.text.contains("may have been removed from Applications") })
    }

    @Test func cancelledPasswordAfterAppRemovalIsNotASimpleCancel() async {
        let s = session(cask("firefox"), output: Self.failedAfterBackup)
        #expect(await waitUntil { s.isFinished })
        #expect(s.sudoOutcome == .cancelled)
        #expect(!s.passwordCancelledOnly)
        #expect(s.title == "Upgrade finished with problems")
        #expect(s.subtitle == CaskUpgradeAppBackup.subtitle)
    }
}
