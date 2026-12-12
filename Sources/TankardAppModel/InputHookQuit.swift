import Foundation
import TankardCore

/// 0.9.12: quits the running apps of an input-hook cask (`InputHookApps`)
/// before its upgrade.
public struct InputHookQuitResult: Equatable, Sendable {
    public var quit: [RunningApp]
    public var stillRunning: [RunningApp]
    public init(quit: [RunningApp], stillRunning: [RunningApp]) {
        self.quit = quit
        self.stillRunning = stillRunning
    }
}

public struct InputHookQuitTiming: Sendable {
    /// How long to wait for the apps to be gone, in seconds.
    public var timeout: TimeInterval
    public var poll: TimeInterval
    public var sleep: @Sendable (TimeInterval) async -> Void
    public init(timeout: TimeInterval, poll: TimeInterval, sleep: @escaping @Sendable (TimeInterval) async -> Void) {
        self.timeout = timeout
        self.poll = poll
        self.sleep = sleep
    }
    public static let live = InputHookQuitTiming(timeout: 15, poll: 0.25) { try? await Task.sleep(for: .seconds($0)) }
}

@MainActor
public enum InputHookQuit {
    /// Asks each app to quit (once, gracefully: `requestQuit`; there is no
    /// force) and waits until the list of running apps no longer has it, or
    /// `timing.timeout` runs out. "Gone" is read from the list, never
    /// assumed from the request having been sent.
    public static func run(_ apps: [RunningApp], conditions: AutoUpdateConditions,
                           timing: InputHookQuitTiming = .live) async -> InputHookQuitResult {
        guard !apps.isEmpty else { return InputHookQuitResult(quit: [], stillRunning: []) }
        for app in apps { conditions.requestQuit(app) }
        var waited: TimeInterval = 0
        var remaining = apps
        while true {
            let open = conditions.runningApps()
            remaining = apps.filter { a in open.contains { same($0, a) } }
            if remaining.isEmpty || waited >= timing.timeout || Task.isCancelled { break }
            await timing.sleep(timing.poll)
            waited += timing.poll
        }
        return InputHookQuitResult(quit: apps.filter { a in !remaining.contains(a) }, stillRunning: remaining)
    }

    /// The same running app: the same path, or (no path) the same bundle ID.
    static func same(_ a: RunningApp, _ b: RunningApp) -> Bool {
        if let pa = a.path, let pb = b.path { return (pa as NSString).standardizingPath == (pb as NSString).standardizingPath }
        if let ia = a.bundleID, let ib = b.bundleID { return ia == ib }
        return false
    }
}
