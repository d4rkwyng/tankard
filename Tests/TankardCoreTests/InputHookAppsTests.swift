import Testing
@testable import TankardCore

/// 0.9.12: the input-hook list and the quit-ID matching it relies on.
struct InputHookAppsTests {
    // MARK: detection by list (test 9)

    @Test func listedTokensAreFlaggedWithOrWithoutATapPrefix() {
        for token in ["wispr-flow", "superwhisper", "karabiner-elements", "hammerspoon",
                      "bettertouchtool", "keyboard-maestro", "raycast", "alfred"] {
            #expect(InputHookApps.isFlagged(cask: token, quitBundleIDs: nil), "\(token)")
            #expect(InputHookApps.isFlagged(cask: "homebrew/cask/\(token)", quitBundleIDs: []), "tap form of \(token)")
        }
    }

    @Test func otherCasksAreNotFlagged() {
        for token in ["google-chrome", "iterm2", "visual-studio-code", "wispr-flow-extras", "alfred-workflows"] {
            #expect(!InputHookApps.isFlagged(cask: token, quitBundleIDs: ["com.google.Chrome"]), "\(token)")
        }
    }

    @Test func aCaskWhoseQuitIDIsListedIsFlaggedWhateverItsToken() {
        #expect(InputHookApps.isFlagged(cask: "some-renamed-cask", quitBundleIDs: ["com.electron.wispr-flow"]))
        #expect(InputHookApps.isFlagged(cask: "some-renamed-cask", quitBundleIDs: ["com.electron.wispr-flow*"]))
        #expect(!InputHookApps.isFlagged(cask: "some-renamed-cask", quitBundleIDs: ["com.electron.other"]))
    }

    @Test func aRunningAppIsFlaggedByItsBundleID() {
        #expect(InputHookApps.isFlagged(runningBundleID: "com.electron.wispr-flow"))
        #expect(!InputHookApps.isFlagged(runningBundleID: "com.google.Chrome"))
    }

    // MARK: wildcard quit IDs (test 7, HK-47 rule 3)

    @Test func exactIDsMatchExactlyIgnoringCase() {
        #expect(QuitID.matches(pattern: "com.example.App", bundleID: "com.example.App"))
        #expect(QuitID.matches(pattern: "com.example.App", bundleID: "COM.EXAMPLE.APP"))
        #expect(!QuitID.matches(pattern: "com.example.App", bundleID: "com.example.App.helper"))
        #expect(!QuitID.matches(pattern: "com.example.App", bundleID: "com.example.Ap"))
    }

    @Test func aTrailingWildcardMatchesTheIDAndItsChildren() {
        let p = "com.electron.wispr-flow*"
        #expect(QuitID.matches(pattern: p, bundleID: "com.electron.wispr-flow"))
        // The boundary: a dot-separated child (a helper) is the same app family.
        #expect(QuitID.matches(pattern: p, bundleID: "com.electron.wispr-flow.helper"))
        #expect(QuitID.matches(pattern: p, bundleID: "com.electron.Wispr-Flow"))
    }

    @Test func aTrailingWildcardMatchesNoUnrelatedID() {
        let p = "com.electron.wispr-flow*"
        #expect(!QuitID.matches(pattern: p, bundleID: "com.electron.other"))
        #expect(!QuitID.matches(pattern: p, bundleID: "com.electron.wispr-flowx-unrelated"))
        #expect(!QuitID.matches(pattern: p, bundleID: "com.electron.wispr"))
        #expect(!QuitID.matches(pattern: p, bundleID: "org.com.electron.wispr-flow"))
        #expect(!QuitID.matches(pattern: p, bundleID: ""))
    }

    @Test func aWildcardAfterADotIsAPlainPrefix() {
        #expect(QuitID.matches(pattern: "com.example.*", bundleID: "com.example.one"))
        #expect(!QuitID.matches(pattern: "com.example.*", bundleID: "com.example"))
        #expect(!QuitID.matches(pattern: "com.example.*", bundleID: "com.examplesother.one"))
    }

    @Test func onlyATrailingSingleWildcardIsSupported() {
        for p in ["*", "*.example.app", "com.*.app", "com.example.*.*", "com.exa*mple*"] {
            #expect(!QuitID.matches(pattern: p, bundleID: "com.example.app"), "\(p)")
            #expect(!QuitID.matches(pattern: p, bundleID: p), "\(p) never matches, not even itself")
        }
    }
}
