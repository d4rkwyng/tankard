import Foundation
import Testing
@testable import TankardCore
@testable import TankardAppModel

// The upgrade plan marks each app it will close with an icon, and one line
// explains the icon for all of them (Derek, 2026-12-29).
@MainActor
struct PlanClosingAppsIconTests {
    func plan(_ names: [String], open: [(cask: String, app: String)]) -> UpgradePlan {
        let packages = names.map { pkg($0, kind: .cask) }
        var plan = UpgradePlan(packages: packages, classifier: CompileClassifier())
        plan.runningApps = open.compactMap { o in
            packages.first { $0.name == o.cask }.map { RunningCaskApp(packageID: $0.id, name: o.app, identity: o.app) }
        }
        return plan
    }

    @Test func onlyTheOpenAppsRowIsMarked() {
        let p = plan(["chatgpt", "rectangle"], open: [("chatgpt", "ChatGPT")])
        #expect(p.closingMark("cask:homebrew/cask/chatgpt") == "Closed during the upgrade: ChatGPT")
        #expect(p.closingMark("cask:homebrew/cask/rectangle") == nil)
        #expect(p.closingIconNote == "The app with this icon will be closed during the upgrade and opened again afterwards. Save your work in it first.")
    }

    @Test func oneLineForSeveralAppsWithoutTheirNames() {
        let p = plan(["chatgpt", "slack", "rectangle"], open: [("chatgpt", "ChatGPT"), ("slack", "Slack")])
        #expect(p.closingIconNote == "The 2 apps with this icon will be closed during the upgrade and opened again afterwards. Save your work in them first.")
        // VoiceOver can't point at an icon: it still hears the names.
        #expect(p.runningAppsNote?.contains("ChatGPT and Slack") == true)
    }

    /// The count is of marked rows; the row names both apps.
    @Test func aCaskWithTwoOpenAppsIsOneMark() {
        let p = plan(["office"], open: [("office", "Word"), ("office", "Excel")])
        #expect(p.closingMark("cask:homebrew/cask/office") == "Closed during the upgrade: Word and Excel")
        #expect(p.closingIconNote?.hasPrefix("The app with this icon") == true)
    }

    @Test func nothingOpenShowsNeither() {
        let p = plan(["chatgpt"], open: [])
        #expect(p.closingIconNote == nil)
        #expect(p.closingMark("cask:homebrew/cask/chatgpt") == nil)
    }
}
