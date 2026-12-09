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

    public let url: URL?
    private let host: Host

    public init(url: URL?, host: Host) {
        self.url = url
        self.host = host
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
