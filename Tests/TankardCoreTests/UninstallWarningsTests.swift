import Foundation
import Testing
@testable import TankardCore

/// brew's own words for what an uninstall could not do.
struct UninstallWarningsTests {
    /// Homebrew 7.0.22 uninstalling rectangle in a macOS 26 VM, with macOS's
    /// question about System Events left unanswered.
    static let rectangle = """
    ==> Zapping Cask rectangle
    ==> Removing login item /Applications/Rectangle.app
    36:103: execution error: System Events got an error: AppleEvent timed out. (-1712)
    Warning: Removal of login item /Applications/Rectangle.app failed. Enable Automation access for "Terminal → System Events" in:
      System Settings → Privacy & Security → Automation
    if you haven't already.
    ==> Removing login item Rectangle
    36:85: execution error: System Events got an error: AppleEvent timed out. (-1712)
    Warning: Removal of login item Rectangle failed. Enable Automation access for "Terminal → System Events" in:
      System Settings → Privacy & Security → Automation
    if you haven't already.
    ==> Backing up App 'Rectangle.app' to '/opt/homebrew/Caskroom/rectangle/2.0.7/Rectangle.app'
    ==> Removing App '/Applications/Rectangle.app'
    ==> Trashing files:
    ~/Library/Application Support/Rectangle
    ==> Removing all staged versions of Cask 'rectangle'
    """.components(separatedBy: "\n")

    @Test func aLoginItemIsNamedOnce() {
        var want = UninstallWarnings()
        want.loginItems = ["Rectangle"]
        #expect(UninstallWarnings.parse(Self.rectangle) == want)
    }

    @Test func differentLoginItemsAreAllNamed() {
        let w = UninstallWarnings.parse(["Warning: Removal of login item /Applications/Foo Bar.app failed. Enable",
                                         "Warning: Removal of login item Foo failed helper failed. Enable"])
        #expect(w.loginItems == ["Foo Bar", "Foo failed helper"])
    }

    @Test func anAppThatDidNotQuitIsNamed() {
        let w = UninstallWarnings.parse(["Warning: Application 'com.foo.app' did not quit. Enable Automation access for \"Terminal → System Events\" in:"])
        #expect(w.stillOpen == ["com.foo.app"] && w.other.isEmpty)
    }

    @Test func filesNotTrashedAreListed() {
        let w = UninstallWarnings.parse(["Warning: The following files could not be trashed, please do so manually:",
                                         "/Users/a/Library/Foo Bar", "/Users/a/Library/Baz", "==> Removing all staged versions of Cask 'foo'", "/not/this"])
        #expect(w.files == ["/Users/a/Library/Foo Bar", "/Users/a/Library/Baz"] && w.other.isEmpty)
    }

    @Test func anyOtherWarningKeepsItsWords() {
        let w = UninstallWarnings.parse(["Warning: Skipping trash for undeletable path '/Users/a/Library'.",
                                         "Warning: Skipping trash for undeletable path '/Users/a/Library'.",
                                         "Warning: Failed to kill com.foo PIDs 12 with signal TERM: Operation not permitted"])
        #expect(w.other == ["Skipping trash for undeletable path '/Users/a/Library'.",
                            "Failed to kill com.foo PIDs 12 with signal TERM: Operation not permitted"])
    }

    /// Said about the cask or brew, not about what is left on this Mac.
    @Test func deprecationsAreNotLeftovers() {
        #expect(UninstallWarnings.parse(["Warning: Calling `depends_on macos:` is deprecated! Use something else.",
                                         "==> Removing App '/Applications/Foo.app'"]).isEmpty)
    }
}
