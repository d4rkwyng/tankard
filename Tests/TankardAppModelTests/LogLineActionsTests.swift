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
}
