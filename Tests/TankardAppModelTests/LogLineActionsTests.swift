import Foundation
import Testing
@testable import TankardAppModel

/// 0.9.12: the clickable "Full log saved to ..." line.
final class LogLineRecorder: @unchecked Sendable {
    var exists = true
    var opened: [URL] = []
    var revealed: [URL] = []
    var copied: [String] = []
    var openResult = true
    func host() -> LogLineActions.Host {
        .init(fileExists: { _ in self.exists },
              open: { self.opened.append($0); return self.openResult },
              reveal: { self.revealed.append($0) },
              copy: { self.copied.append($0) })
    }
}

struct LogLineActionsTests {
    let log = URL(fileURLWithPath: "/Users/x/Library/Logs/Tankard/upgrade.log")

    @Test func logLineOpenOpensTheLogFile() {
        let r = LogLineRecorder()
        let a = LogLineActions(url: log, host: r.host())
        #expect(a.hasLog)
        #expect(a.perform(.open))
        #expect(r.opened == [log])
        #expect(r.revealed.isEmpty && r.copied.isEmpty)
    }

    @Test func logLineShowInFinderRevealsTheLogFile() {
        let r = LogLineRecorder()
        #expect(LogLineActions(url: log, host: r.host()).perform(.showInFinder))
        #expect(r.revealed == [log])
        #expect(r.opened.isEmpty && r.copied.isEmpty)
    }

    @Test func logLineCopyPathCopiesTheFullPathNotTheTildeForm() {
        let r = LogLineRecorder()
        #expect(LogLineActions(url: log, host: r.host()).perform(.copyPath))
        #expect(r.copied == ["/Users/x/Library/Logs/Tankard/upgrade.log"])
    }

    @Test func logLineDemoModeHasNothingToDo() {
        let r = LogLineRecorder()
        let a = LogLineActions(url: nil, host: r.host())
        #expect(!a.hasLog && !a.fileExists)
        for action in LogLineActions.Action.allCases {
            #expect(!a.isEnabled(action))
            #expect(!a.perform(action))
        }
        #expect(r.opened.isEmpty && r.revealed.isEmpty && r.copied.isEmpty)
    }

    @Test func logLineMissingFileDisablesOpenAndRevealButNotCopy() {
        let r = LogLineRecorder()
        r.exists = false
        let a = LogLineActions(url: log, host: r.host())
        #expect(!a.fileExists)
        #expect(!a.isEnabled(.open) && !a.isEnabled(.showInFinder))
        #expect(a.isEnabled(.copyPath))
        #expect(!a.perform(.open) && !a.perform(.showInFinder))
        #expect(r.opened.isEmpty && r.revealed.isEmpty)
        #expect(a.perform(.copyPath))
        #expect(r.copied.count == 1)
    }

    @Test func logLineChecksTheFileAgainEachTime() {
        let r = LogLineRecorder()
        r.exists = false
        let a = LogLineActions(url: log, host: r.host())
        #expect(!a.isEnabled(.open))
        r.exists = true
        #expect(a.isEnabled(.open) && a.isEnabled(.showInFinder))
        #expect(a.perform(.open))
    }

    @Test func logLineOpenReportsFailureWhenNoAppTakesIt() {
        let r = LogLineRecorder()
        r.openResult = false
        #expect(!LogLineActions(url: log, host: r.host()).perform(.open))
    }
    // 0.9.12 (dead link on a first run): the file is created after the line
    // was first evaluated.

    @Test func logLineActiveRunWithNoFileYetIsPendingNeverNoLongerThere() {
        let r = LogLineRecorder()
        r.exists = false
        let a = LogLineActions(url: log, runActive: true, host: r.host())
        #expect(a.state == .pending)
        #expect(a.tooltip == "Log will appear when the run starts")
        #expect(a.tooltip != "The log file is no longer there")
        #expect(!a.isEnabled(.open) && !a.isEnabled(.showInFinder))
        #expect(!a.perform(.open) && !a.perform(.showInFinder))
        #expect(r.opened.isEmpty && r.revealed.isEmpty)
        #expect(a.isEnabled(.copyPath))
    }

    @Test func logLineTheFileCreatedAfterTheFirstEvaluationEnablesTheLineAndTheClickActs() {
        let r = LogLineRecorder()
        r.exists = false
        let a = LogLineActions(url: log, runActive: true, host: r.host())
        #expect(a.state == .pending)
        r.exists = true   // the run's first write
        #expect(a.state == .available)
        #expect(a.tooltip == "Open the full log in its default app")
        #expect(a.perform(.open))
        #expect(r.opened == [log])
    }

    @Test func logLineAClickActsWithoutAnEnabledCheckFirstWhenTheFileIsThere() {
        let r = LogLineRecorder()
        r.exists = false
        let a = LogLineActions(url: log, runActive: true, host: r.host())
        _ = a.state            // evaluated while the file was missing
        r.exists = true
        #expect(a.perform(.showInFinder))
        #expect(r.revealed == [log])
    }

    @Test func logLineFinishedRunWithNoFileIsNoLongerThere() {
        let r = LogLineRecorder()
        r.exists = false
        let a = LogLineActions(url: log, runActive: false, host: r.host())
        #expect(a.state == .missing)
        #expect(a.tooltip == "The log file is no longer there")
        #expect(!a.isEnabled(.open) && a.isEnabled(.copyPath))
    }

    @Test func logLineFileThereIsAvailableWhetherOrNotTheRunIsActive() {
        let r = LogLineRecorder()
        for active in [true, false] {
            let a = LogLineActions(url: log, runActive: active, host: r.host())
            #expect(a.state == .available)
            #expect(a.isEnabled(.open) && a.isEnabled(.showInFinder) && a.isEnabled(.copyPath))
        }
    }

    @Test func logLineDemoModeHasNoStateAndNoTooltip() {
        let r = LogLineRecorder()
        let a = LogLineActions(url: nil, runActive: true, host: r.host())
        #expect(a.state == .noLog)
        #expect(a.tooltip == nil)
    }

    @Test func logLineNeutralStringIsInTheCatalogInEveryLanguage() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("Resources/Localizable.xcstrings"))
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let strings = try #require(json["strings"] as? [String: [String: Any]])
        let entry = try #require(strings["Log will appear when the run starts"], "key missing from the catalog")
        let locs = entry["localizations"] as? [String: [String: Any]] ?? [:]
        for lang in ["de", "fr", "es", "ja", "zh-Hans", "pt-BR", "it", "ko"] {
            let v = (locs[lang]?["stringUnit"] as? [String: Any])?["value"] as? String
            #expect(v?.isEmpty == false, "\(lang) missing")
            #expect(v != "Log will appear when the run starts", "\(lang) untranslated")
            #expect(!(v ?? "").contains("%"), "\(lang) has a placeholder")
        }
    }
}
