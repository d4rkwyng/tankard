import Foundation
import Testing
import os
import TankardCore
@testable import TankardAppModel

// "Stop upgrading at": no automatic upgrade starts after the end time, and a
// missed run doesn't start outside its hours.

struct AutoUpdateEndScheduleTests {
    let night = AutoUpdateSchedule(hour: 3, end: 6 * 60)

    @Test func theEndIsTheFirstOneAfterTheSlot() {
        #expect(night.end(ofSlot: at(3), calendar: utc) == at(6))
        #expect(AutoUpdateSchedule(hour: 23, end: 2 * 60).end(ofSlot: at(23), calendar: utc) == at(2, days: 1))
        // The same time as the start: a whole day.
        #expect(AutoUpdateSchedule(hour: 3, end: 3 * 60).end(ofSlot: at(3), calendar: utc) == at(3, days: 1))
        #expect(AutoUpdateSchedule(hour: 3).end(ofSlot: at(3), calendar: utc) == nil)
    }

    func decide(_ s: AutoUpdateSchedule, now: Date, onAC: Bool = true) -> AutoUpdateDecision {
        AutoUpdatePolicy.decide(enabled: true, schedule: s, since: at(0, days: -10), lastRun: at(3, 1, days: -1),
                                launchedAt: at(0, days: -1), now: now, onAC: onAC, idle: 3600, busy: false, calendar: utc)
    }

    @Test func aMissedRunWaitsForTheNextSlotOnceTheEndHasPassed() {
        #expect(decide(night, now: at(5, 59)) == .run(slot: at(3)))
        #expect(decide(night, now: at(6)) == .notDue(next: at(3, days: 1)))
        #expect(decide(night, now: at(9), onAC: false) == .notDue(next: at(3, days: 1)))
        #expect(decide(AutoUpdateSchedule(hour: 3), now: at(9)) == .run(slot: at(3)), "no end: at the next chance, as before")
    }

    @Test func aWindowPastMidnight() {
        let late = AutoUpdateSchedule(hour: 23, end: 2 * 60)
        #expect(decide(late, now: at(1)) == .run(slot: at(23, days: -1)))
        #expect(decide(late, now: at(2)) == .notDue(next: at(23)))
    }

    @Test func text() {
        #expect(night.text(calendar: utc) == "Every day from 03:00 to 06:00")
        #expect(AutoUpdateSchedule(frequency: .weekly, hour: 23, weekday: 2, end: 125).text(calendar: utc) == "Every Monday from 23:00 to 02:05")
    }
}

@MainActor
struct AutoUpdateEndTimeRunTests {
    final class Clock: Sendable {
        private let t: OSAllocatedUnfairLock<Date>
        init(_ d: Date) { t = .init(initialState: d) }
        var now: Date { get { t.withLock { $0 } } set { t.withLock { $0 = newValue } } }
    }

    /// Intelbrew demo with ruby pinned: four formulae upgrade, 03:00 to 06:00.
    func rig(_ clock: Clock, hold: @escaping @Sendable ([String]) async throws -> Void) async -> (AppStore, CallLog) {
        var deps = Demo.dependencies(.intelbrew, pace: 0, pinned: ["ruby"])
        let calls = CallLog(), demo = deps.streamRunner
        deps.streamRunner = FakeStreamRunner(log: calls) { args, out in
            try await hold(args)
            return try await demo.stream("/usr/local/bin/brew", args, environment: [:], output: out)
        }
        let store = AppStore(deps: deps, settings: testSettings())
        await store.start()
        store.autoUpdate.calendar = utc
        store.autoUpdate.settings.enabled = true
        store.autoUpdate.settings.hour = 3
        store.autoUpdate.settings.end = 6 * 60
        return (store, calls)
    }
    func upgrades(_ calls: CallLog) -> [String] { calls.calls.filter { $0.first == "upgrade" }.map { $0.last ?? "" } }

    @Test func thePackageUnderwayFinishesAndTheRestAreListed() async throws {
        let clock = Clock(at(5))
        let (store, calls) = await rig(clock) { args in
            if args.first == "upgrade" { clock.now = at(6, 1) }
        }
        let run = try #require(await store.autoUpdate.run(store: store, notifier: nil, now: { clock.now }))
        #expect(upgrades(calls) == ["homebrew/core/openssl@4"])
        #expect(run.upgraded.map(\.name) == ["openssl@4"] && run.failed.isEmpty)
        #expect(run.note == "Stopped: the end time was reached")
        let left = run.skipped.filter { $0.detail == AutoUpdateSkip.endTime.text }.map(\.name)
        #expect(Set(left) == ["python@3.15", "sqlite", "xz"], "\(left)")
    }

    /// A download changes nothing, so it doesn't run past the end.
    @Test(.timeLimit(.minutes(1))) func aDownloadStopsAtTheEnd() async throws {
        let clock = Clock(at(5, 59).addingTimeInterval(59.5))
        let (store, calls) = await rig(clock) { args in
            guard args.first == "fetch" else { return }
            clock.now = at(6, 1)
            try await sleepUntilCancelled()
        }
        let run = try #require(await store.autoUpdate.run(store: store, notifier: nil, now: { clock.now }))
        #expect(upgrades(calls).isEmpty && run.upgraded.isEmpty)
        #expect(run.note == "Stopped: the end time was reached")
        #expect(run.skipped.filter { $0.detail == AutoUpdateSkip.endTime.text }.count == 4)
    }

    @Test func withoutAnEndEverythingRuns() async throws {
        let clock = Clock(at(5))
        let (store, calls) = await rig(clock) { args in
            if args.first == "upgrade" { clock.now = at(6, 1) }
        }
        store.autoUpdate.settings.end = nil
        let run = try #require(await store.autoUpdate.run(store: store, notifier: nil, now: { clock.now }))
        #expect(upgrades(calls).count == 4 && run.note == nil)
    }
}

@MainActor
struct AutoUpdateEndSettingTests {
    func settings(_ d: UserDefaults, now: Date) -> AutoUpdateSettings { AutoUpdateSettings(defaults: d, now: { now }) }

    @Test func offByDefaultAndKept() {
        let d = testSettings().defaults
        let s = settings(d, now: Date())
        #expect(s.end == nil && s.schedule.end == nil)
        s.end = 6 * 60
        #expect(settings(d, now: Date()).end == 360)
        s.end = nil
        #expect(settings(d, now: Date()).end == nil)
    }

    /// 03:00 to 04:00 was missed; at noon the end goes away. That slot must
    /// not run now, in the middle of the day.
    @Test func removingTheEndDoesNotReviveAClosedSlot() {
        let noon = Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: at(12))!
        let s = settings(testSettings().defaults, now: noon)
        s.enabled = true
        s.hour = 3
        s.since = noon.addingTimeInterval(-10 * 86400)
        s.end = 4 * 60
        // The slot was open (no end) until now, so it is still from before.
        #expect(s.since == noon.addingTimeInterval(-10 * 86400))
        s.end = nil
        #expect(s.since == noon)
    }
}
