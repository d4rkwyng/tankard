import Foundation

extension AutoUpdater {
    /// Settings → Upgrades, under the schedule: "Next run: tomorrow 03:00" or
    /// "Due now: …". nil while automatic updates are off (the checkbox says
    /// so). Schedule only: no IOKit reads in a view body.
    public func settingsLine(now: Date) -> String? {
        let s = settings
        guard s.enabled else { return nil }
        // 0.8.3: brew.env turned brew's dependents check off.
        if let paused = pausedReason { return paused }
        if rules.isSnoozed(now: now) { return AutoUpdateText.snoozed(until: rules.snoozeEnds, now: now) }
        let d = AutoUpdatePolicy.decide(enabled: true, schedule: s.schedule, since: s.since, lastRun: s.lastRun,
                                        launchedAt: .distantPast, now: now, onAC: true, idle: .infinity, busy: false)
        if case .notDue(let next) = d { return String(localized: "\(s.schedule.text()). Next run: \(AutoUpdateText.when(next, now: now))") }
        return String(localized: "\(s.schedule.text()). Due now: runs when the Mac is on AC power and idle")
    }
}
