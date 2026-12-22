import Foundation
import Testing
import TankardCore
@testable import TankardAppModel

// A second Quit while "Stop After Current and Quit" is waiting must not
// close sheets and terminate, and must not let applicationShouldTerminate
// return terminate-now, until prepareToQuit finishes.

private let packageRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

@MainActor
struct QuitPendingGracefulTests {
    static let prompt = QuitPrompt(name: "xz", index: 1, total: 3, isUpgrade: true)
    static let heldPrompt = QuitPrompt(name: "xz", index: 1, total: 3, isUpgrade: true, held: true)
    static let sources: [QuitSource] = [.menu] + QuitEventReason.allCases.map { .appleEvent($0) }

    /// The exemption QuitGuard uses: pending is checked before exempt, so
    /// an early exempt cannot skip a wait that is still going.
    func exemption(exempt: Bool, pendingGracefulQuit: Bool) -> QuitExemption {
        if pendingGracefulQuit { return .pendingGracefulQuit }
        if exempt { return .exempt }
        return .none
    }

    func deps(hold: Latch) -> AppStore.Dependencies {
        var deps = Demo.dependencies(.arm64, pace: 0.01)
        deps.appManagementGate = false
        deps.streamRunner = FakeStreamRunner(log: CallLog()) { args, _ in
            if args.first == "upgrade" { await hold.wait() }
            return 0
        }
        return deps
    }

    func plain(_ store: AppStore) throws -> Package {
        try #require(store.packages.first {
            $0.isManualUpgradeTarget && $0.kind == .formula && $0.caveats == nil
                && !UpgradePlan(packages: [$0], classifier: store.deps.classifier).needsConfirmation
        })
    }

    /// While a graceful wait is pending, every quit source keeps waiting
    /// instead of closing sheets and quitting, even if the store's step
    /// has already cleared.
    @Test func aPendingWaitNeverClosesSheetsAndQuits() {
        for source in Self.sources {
            for sheet in [false, true] {
                #expect(QuitDecision.decide(source, step: .ask(Self.prompt), sheetOpen: sheet,
                                            exemption: .pendingGracefulQuit) == .keepWaiting,
                        "\(source) sheet=\(sheet)")
                #expect(QuitDecision.decide(source, step: .closeSheetsAndQuit, sheetOpen: sheet,
                                            exemption: .pendingGracefulQuit) == .keepWaiting,
                        "cleared step \(source) sheet=\(sheet)")
                #expect(QuitDecision.decide(source, step: nil, sheetOpen: sheet,
                                            exemption: .pendingGracefulQuit) == .keepWaiting,
                        "nil step \(source) sheet=\(sheet)")
            }
        }
    }

    /// Stop Now holding: a second Quit asks again so Quit Anyway stays
    /// available. It still does not close sheets and quit.
    @Test func aPendingWaitAsksAgainWhenStopNowHolds() {
        for source in Self.sources {
            let d = QuitDecision.decide(source, step: .ask(Self.heldPrompt), sheetOpen: true,
                                        exemption: .pendingGracefulQuit)
            #expect(d == .ask(Self.heldPrompt, bringForward: source != .menu), "\(source)")
            #expect(d != .closeSheetsAndQuit)
        }
    }

    /// applicationShouldTerminate must not return terminate-now while the
    /// graceful wait is pending, even if exempt was set too early or the
    /// prompt has already cleared.
    @Test func terminateNowIsRefusedWhileTheWaitIsPending() {
        #expect(QuitDecision.shouldTerminate(exempt: false, pendingGracefulQuit: true,
                                             quitPrompt: Self.prompt) == .waitForPendingQuit)
        #expect(QuitDecision.shouldTerminate(exempt: true, pendingGracefulQuit: true,
                                             quitPrompt: Self.prompt) == .waitForPendingQuit)
        #expect(QuitDecision.shouldTerminate(exempt: true, pendingGracefulQuit: true,
                                             quitPrompt: nil) == .waitForPendingQuit)
        #expect(QuitDecision.shouldTerminate(exempt: false, pendingGracefulQuit: true,
                                             quitPrompt: nil) == .waitForPendingQuit)
        #expect(QuitDecision.shouldTerminate(exempt: false, pendingGracefulQuit: true,
                                             quitPrompt: Self.prompt) != .terminateNow)
    }

    /// After the wait finishes, the agreed quit may close sheets and
    /// terminate, and applicationShouldTerminate may return terminate-now.
    @Test func afterTheWaitTheAgreedQuitMayTerminate() {
        #expect(QuitDecision.decide(.menu, step: nil, sheetOpen: true, exemption: .exempt) == .closeSheetsAndQuit)
        #expect(QuitDecision.decide(.menu, step: .closeSheetsAndQuit, sheetOpen: true,
                                    exemption: .none) == .closeSheetsAndQuit)
        #expect(QuitDecision.shouldTerminate(exempt: true, pendingGracefulQuit: false,
                                             quitPrompt: nil) == .terminateNow)
        #expect(QuitDecision.shouldTerminate(exempt: false, pendingGracefulQuit: false,
                                             quitPrompt: nil) == .terminateNow)
    }

    /// Reproduces a second ⌘Q during Stop After Current and Quit: the
    /// upgrade is held, prepareToQuit is waiting, and the second decision
    /// must not close sheets or terminate-now until that wait finishes.
    @Test func aSecondQuitDuringStopAfterCurrentDoesNotTerminateUntilTheWaitFinishes() async throws {
        let hold = Latch()
        let store = AppStore(deps: deps(hold: hold), settings: testSettings())
        await store.start()
        let p = try plain(store)
        await store.startUpgrade([p])
        let session = try #require(store.upgrade)
        #expect(await waitUntil { session.current != nil })
        guard case .ask = store.quitStep else {
            Issue.record("expected the quit guard's question, got \(store.quitStep)")
            hold.release()
            return
        }

        // The user chose Stop After Current and Quit. The wait starts
        // before exempt is set.
        var pendingGracefulQuit = true
        var exempt = false
        var prepareFinished = false
        store.prepareToQuit(.afterCurrent) {
            pendingGracefulQuit = false
            exempt = true
            prepareFinished = true
        }
        try await Task.sleep(for: .milliseconds(100))
        #expect(!prepareFinished, "waits for the running package")
        #expect(session.current != nil)

        let waiting = exemption(exempt: exempt, pendingGracefulQuit: pendingGracefulQuit)
        #expect(waiting == .pendingGracefulQuit)
        for source in Self.sources {
            let second = QuitDecision.decide(source, step: store.quitStep, sheetOpen: true, exemption: waiting)
            #expect(second != .closeSheetsAndQuit, "second quit from \(source) must not close sheets and quit")
            #expect(second == .keepWaiting, "second quit from \(source) keeps waiting, got \(second)")
        }
        #expect(QuitDecision.shouldTerminate(exempt: exempt, pendingGracefulQuit: pendingGracefulQuit,
                                             quitPrompt: store.quitPrompt) != .terminateNow)
        #expect(QuitDecision.shouldTerminate(exempt: true, pendingGracefulQuit: pendingGracefulQuit,
                                             quitPrompt: store.quitPrompt) == .waitForPendingQuit,
                "even an early exempt must not terminate-now while the wait is pending")

        hold.release()
        #expect(await waitUntil { prepareFinished })
        #expect(!pendingGracefulQuit)
        #expect(exempt)
        #expect(store.quitStep == .closeSheetsAndQuit)
        let after = exemption(exempt: exempt, pendingGracefulQuit: pendingGracefulQuit)
        #expect(QuitDecision.decide(.menu, step: store.quitStep, sheetOpen: true, exemption: after) == .closeSheetsAndQuit)
        #expect(QuitDecision.shouldTerminate(exempt: exempt, pendingGracefulQuit: pendingGracefulQuit,
                                             quitPrompt: store.quitPrompt) == .terminateNow)
    }

    /// The AppKit handler must start the wait without setting exempt, and
    /// must treat a pending wait as keep-waiting rather than skipping the
    /// guard.
    @Test func quitGuardViewsKeepsExemptUntilPrepareToQuitFinishes() throws {
        let src = try String(contentsOf: packageRoot.appendingPathComponent("Sources/TankardApp/QuitGuardViews.swift"),
                             encoding: .utf8)
        let begin = try #require(src.range(of: "static func quit(_ source: QuitSource"))
        let end = try #require(src.range(of: "static func handleQuitEvent", range: begin.upperBound..<src.endIndex))
        let body = String(src[begin.upperBound..<end.lowerBound])
        let code = body.split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }.joined(separator: "\n")
        #expect(code.contains("exemption: exemption"), "the decision uses the pending/exempt state")
        #expect(code.contains("pendingGracefulQuit = true"), "the wait is marked pending before prepareToQuit")
        let pending = try #require(code.range(of: "pendingGracefulQuit = true"))
        let prepare = try #require(code.range(of: "store.prepareToQuit(choice)"))
        #expect(pending.lowerBound < prepare.lowerBound, "pending is set before prepareToQuit")
        let prepareCall = String(code[prepare.lowerBound...])
        let done = try #require(prepareCall.range(of: "{"))
        let beforeDone = String(prepareCall[prepareCall.startIndex..<done.lowerBound])
        #expect(!beforeDone.contains("exempt = true"), "exempt is not set before prepareToQuit's wait")
        #expect(prepareCall.contains("exempt = true"), "exempt is set once the wait finishes")
        #expect(code.contains("case .keepWaiting:"), "a second quit during the wait keeps waiting")

        let terminateBegin = try #require(src.range(of: "static func shouldTerminate()"))
        let terminateEnd = try #require(src.range(of: "static func quitAnyway()", range: terminateBegin.upperBound..<src.endIndex))
        let terminate = String(src[terminateBegin.upperBound..<terminateEnd.lowerBound])
        #expect(terminate.contains("pendingGracefulQuit"), "applicationShouldTerminate honors the pending wait")
        #expect(terminate.contains(".waitForPendingQuit") || terminate.contains("waitForPendingQuit"))
        #expect(!terminate.contains("return .terminateNow }\n        guard !exempt"),
                "shouldTerminate does not fall through to terminate-now while pending")
    }
}
