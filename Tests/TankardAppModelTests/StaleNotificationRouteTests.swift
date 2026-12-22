import Foundation
import Testing
import TankardCore
@testable import TankardAppModel

// A late click on an upgrade-results notification used to
// open whichever run was current. The notification now carries the run's
// session ID; a click whose ID is no longer current opens History.
// Untagged (legacy) notifications keep the previous results route.

@MainActor
struct StaleNotificationRouteTests {
    let review = V085PanelReviewTests()
    let base = V085ProgressPanelTests()
    let defaultAction = "com.apple.UNNotificationDefaultActionIdentifier"
    let resultsKind = UpgradeNotificationDiff.Message.Kind.upgradeResults.rawValue

    /// A hidden menu-bar run that fails, so it posts a results notification
    /// and stays as the current session.
    func hiddenFailedRun(failing name: String? = nil) async throws -> (AppStore, UpgradeSession, FakeNotifier, Package) {
        let probe = await review.rig()
        let candidates = try base.plain(probe, count: 2)
        let target = name.flatMap { n in candidates.first { $0.name == n } } ?? candidates[0]
        let store = await review.rig(failing: [target.name])
        let notifier = FakeNotifier()
        store.notifier = notifier
        store.settings.notifyNewUpgrades = false
        await store.requestUpgradeFromMenuBar([target], windowInFront: false)
        let session = try #require(store.upgrade)
        store.closeProgressPanel()
        store.answerProgressPanelHideQuestion(close: true)
        #expect(await waitUntil { !notifier.posted.isEmpty })
        #expect(session.isFinished)
        #expect(store.upgrade === session)
        return (store, session, notifier, target)
    }

    func clickResults(_ store: AppStore, sessionID: String?) async {
        await store.handleNotificationClick(action: defaultAction, kind: resultsKind, sessionID: sessionID)
    }

    @Test func resultsNotificationCarriesTheRunSessionID() async throws {
        let (_, session, notifier, _) = try await hiddenFailedRun()
        let message = try #require(notifier.posted.last)
        #expect(message.kind == .upgradeResults)
        #expect(message.sessionID == session.id)
        let built = try #require(session.resultsNotification)
        #expect(built.sessionID == session.id)
    }

    @Test func matchingResultsNotificationOpensTheCurrentRun() async throws {
        let (store, session, notifier, _) = try await hiddenFailedRun()
        let message = try #require(notifier.posted.last)
        let sessionID = try #require(message.sessionID)
        #expect(sessionID == session.id)
        let route = NotificationRoute.route(action: defaultAction, kind: resultsKind,
                                            sessionID: sessionID.uuidString,
                                            currentSessionID: store.upgrade?.id)
        #expect(route == .showUpgradeResults)
        await clickResults(store, sessionID: sessionID.uuidString)
        #expect(store.showsActivitySheet)
        #expect(store.upgrade === session)
        #expect(store.toolSheet == nil)
    }

    @Test func staleResultsNotificationOpensHistory() async throws {
        let probe = await review.rig()
        let packages = try base.plain(probe, count: 2)
        let first = packages[0]
        let second = packages[1]
        let store = await review.rig(failing: [first.name, second.name])
        let notifier = FakeNotifier()
        store.notifier = notifier
        store.settings.notifyNewUpgrades = false

        await store.requestUpgradeFromMenuBar([first], windowInFront: false)
        let older = try #require(store.upgrade)
        store.closeProgressPanel()
        store.answerProgressPanelHideQuestion(close: true)
        #expect(await waitUntil { !notifier.posted.isEmpty })
        let staleMessage = try #require(notifier.posted.last)
        #expect(staleMessage.kind == .upgradeResults)
        let staleID = try #require(staleMessage.sessionID)
        #expect(staleID == older.id)

        store.showActivity(windowInFront: true)
        store.closeUpgrade()
        #expect(store.upgrade == nil)

        await store.requestUpgradeFromMenuBar([second], windowInFront: false)
        let newer = try #require(store.upgrade)
        store.closeProgressPanel()
        store.answerProgressPanelHideQuestion(close: true)
        #expect(await waitUntil { newer.isFinished && store.upgrade === newer })
        #expect(newer.id != staleID)

        let route = NotificationRoute.route(action: defaultAction, kind: resultsKind,
                                            sessionID: staleID.uuidString,
                                            currentSessionID: store.upgrade?.id)
        #expect(route == .showHistory)
        await clickResults(store, sessionID: staleID.uuidString)
        #expect(store.toolSheet == .history)
        #expect(store.upgrade === newer)
        #expect(!store.showsActivitySheet)
    }

    @Test func untaggedResultsNotificationKeepsExistingBehavior() async throws {
        let probe = await review.rig()
        let packages = try base.plain(probe, count: 2)
        let first = packages[0]
        let second = packages[1]
        let store = await review.rig(failing: [first.name, second.name])
        let notifier = FakeNotifier()
        store.notifier = notifier
        store.settings.notifyNewUpgrades = false

        await store.requestUpgradeFromMenuBar([first], windowInFront: false)
        let older = try #require(store.upgrade)
        store.closeProgressPanel()
        store.answerProgressPanelHideQuestion(close: true)
        #expect(await waitUntil { older.isFinished && !notifier.posted.isEmpty })

        store.showActivity(windowInFront: true)
        store.closeUpgrade()
        #expect(store.upgrade == nil)

        await store.requestUpgradeFromMenuBar([second], windowInFront: false)
        let newer = try #require(store.upgrade)
        store.closeProgressPanel()
        store.answerProgressPanelHideQuestion(close: true)
        #expect(await waitUntil { newer.isFinished && store.upgrade === newer })

        let route = NotificationRoute.route(action: defaultAction, kind: resultsKind,
                                            sessionID: nil, currentSessionID: store.upgrade?.id)
        #expect(route == .showUpgradeResults)
        await clickResults(store, sessionID: nil)
        #expect(store.showsActivitySheet)
        #expect(store.upgrade === newer)
        #expect(store.toolSheet == nil)
    }

    @Test func resultsRouteWithoutASessionIDStaysOnResults() {
        let current = UUID()
        #expect(NotificationRoute.route(action: defaultAction, kind: resultsKind) == .showUpgradeResults)
        #expect(NotificationRoute.route(action: defaultAction, kind: resultsKind, sessionID: nil,
                                        currentSessionID: current) == .showUpgradeResults)
        #expect(NotificationRoute.route(action: defaultAction, kind: resultsKind, sessionID: "",
                                        currentSessionID: current) == .showUpgradeResults)
    }

    @Test func resultsRouteWithAStaleOrMissingCurrentRunOpensHistory() {
        let tagged = UUID()
        let other = UUID()
        #expect(NotificationRoute.route(action: defaultAction, kind: resultsKind,
                                        sessionID: tagged.uuidString,
                                        currentSessionID: tagged) == .showUpgradeResults)
        #expect(NotificationRoute.route(action: defaultAction, kind: resultsKind,
                                        sessionID: tagged.uuidString,
                                        currentSessionID: other) == .showHistory)
        #expect(NotificationRoute.route(action: defaultAction, kind: resultsKind,
                                        sessionID: tagged.uuidString,
                                        currentSessionID: nil) == .showHistory)
    }
}
