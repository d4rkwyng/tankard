import Foundation

/// 0.9.12: what the "Full log saved to ..." line in the upgrade sheet and the
/// progress panel can do with the log file: open it, show it in Finder, copy
/// its path. Which URL, whether the file is still there, and what each action
/// does live here; the view only renders the buttons and passes AppKit in as
/// `Host`.
public struct LogLineActions {
    public enum Action: CaseIterable, Equatable, Sendable {
        case open, showInFinder, copyPath
    }

    /// The side effects, injected so tests need no AppKit.
    public struct Host {
        public var fileExists: (URL) -> Bool
        public var open: (URL) -> Bool
        public var reveal: (URL) -> Void
        public var copy: (String) -> Void
        public init(fileExists: @escaping (URL) -> Bool, open: @escaping (URL) -> Bool,
                    reveal: @escaping (URL) -> Void, copy: @escaping (String) -> Void) {
            self.fileExists = fileExists; self.open = open; self.reveal = reveal; self.copy = copy
        }
    }

    /// What the line shows. Existence is read live every time `state` is asked.
    public enum State: Equatable, Sendable {
        /// Demo mode: no log file at all.
        case noLog
        /// The run is active and its log is not there yet.
        case pending
        /// The file exists.
        case available
        /// The run is over and the file is not there.
        case missing
    }

    public let url: URL?
    /// The run that writes the log is still going.
    public let runActive: Bool
    private let host: Host

    public init(url: URL?, runActive: Bool = false, host: Host) {
        self.url = url
        self.runActive = runActive
        self.host = host
    }

    /// Read live on every call, never cached: the file appears at the run's
    /// first write, after the line is first drawn (0.9.12 dead-link bug).
    /// "No longer there" is only said once the run is over; while it is
    /// active a missing file is just not written yet.
    public var state: State {
        guard hasLog else { return .noLog }
        if fileExists { return .available }
        return runActive ? .pending : .missing
    }

    /// The tooltip for `state`; nil in demo mode.
    public var tooltip: String? {
        switch state {
        case .noLog: return nil
        case .pending: return String(localized: "Log will appear when the run starts")
        case .available: return String(localized: "Open the full log in its default app")
        case .missing: return String(localized: "The log file is no longer there")
        }
    }

    /// Demo mode (no log file) has nothing to act on.
    public var hasLog: Bool { url != nil }

    /// The file exists right now (checked on every call, not cached).
    public var fileExists: Bool { url.map(host.fileExists) ?? false }

    public func isEnabled(_ action: Action) -> Bool {
        switch action {
        case .open, .showInFinder: return fileExists
        // The path is still worth copying when the file is gone.
        case .copyPath: return hasLog
        }
    }

    /// Runs the action; false when it was not possible (nothing happened).
    @discardableResult
    public func perform(_ action: Action) -> Bool {
        guard let url, isEnabled(action) else { return false }
        switch action {
        case .open: return host.open(url)
        case .showInFinder: host.reveal(url); return true
        case .copyPath: host.copy(url.path); return true
        }
    }
}
