import AskpassSupport
import Foundation
import os
import Testing
import TankardCore
@testable import TankardAppModel

/// 0.9.16: a run never hands the administrator password from one step to the
/// next. A short-lived design kept it in Tankard's memory and gave it out over
/// a Unix socket in the askpass ticket folder, to any process of the same user
/// that knew the socket's name. (In a real home folder the socket's path was too
/// long to bind, so no run ever started it, while the sheet still promised one
/// dialog.) Each `sudo -A` asks through the dialog instead;
/// only casks upgraded by one brew command share a password (`passwordGroup`).
@MainActor
struct V0916NoSharedPasswordTests {
    /// Unix sockets in the folder the askpass helper reads its tickets from.
    nonisolated static func ticketFolderSockets() -> [String] {
        guard let home = AskpassTicket.liveHome() else { return [] }
        let dir = AskpassTicket.directory(home: home)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []
        return names.filter { name in
            var st = stat()
            return lstat(dir + "/" + name, &st) == 0 && (st.st_mode & S_IFMT) == S_IFSOCK
        }
    }

    @Test(arguments: [SessionAction.upgrade, .reinstall])
    func aRunOfSeveralCasksSharesNoPasswordBetweenItsSteps(_ action: SessionAction) async throws {
        let sockets = OSAllocatedUnfairLock(initialState: Set<String>())
        let runner = EnvRecordingRunner { _, _ in
            let now = Self.ticketFolderSockets()
            sockets.withLock { $0.formUnion(now) }
            return 0
        }
        var deps = Demo.dependencies(.arm64, pace: 0)
        deps.appManagementGate = false
        deps.askpassHelper = AdminPasswordTests.helper
        deps.streamRunner = runner
        let store = AppStore(deps: deps, settings: testSettings())
        await store.start()
        let casks = Array(store.packages.filter { $0.kind == .cask && (action != .upgrade || $0.isManualUpgradeTarget) }.prefix(2))
        try #require(casks.count == 2, "the demo needs two casks to \(action.rawValue)")
        await store.startSession(action, packages: casks)
        let session = try #require(store.upgrade, "the run did not start: \(store.busyNotice ?? "no notice")")
        await #expect(waitUntil { session.isFinished })

        let steps = runner.calls.filter { $0.args.first == action.rawValue && $0.args.contains("--cask") }
        #expect(steps.count == 2, "both casks ran: \(runner.calls.map(\.args))")
        for step in steps {
            #expect(step.env[Askpass.askpassKey] == AdminPasswordTests.helper, "the dialog can still ask")
            // By shape too, so a renamed variable is caught: a session id is
            // 32 hex digits, and no step variable of ours looks like that.
            let shared = step.env.filter { key, value in
                key.contains("SUDO_BATCH") || (key.hasPrefix("HOMEBREW_TANKARD_") && value.count == 32 && value.allSatisfy(\.isHexDigit))
            }
            #expect(shared.isEmpty, "a password-sharing session id reached \(step.args)")
        }
        #expect(sockets.withLock { $0 }.isEmpty, "a socket was open in the askpass ticket folder during the run")
    }

    /// The sheets must not promise that one password covers a whole run.
    @Test func noSheetPromisesOnePasswordForAWholeRun() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("Resources/Localizable.xcstrings"))
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let strings = try #require(json["strings"] as? [String: Any])
        #expect(strings.count > 100)
        let promises = strings.keys.filter { $0.contains("One password dialog for this run") || $0.contains("reuse that password") }
        #expect(promises.isEmpty, "still promised: \(promises)")
    }
}
