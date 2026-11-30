import AskpassSupport
import Foundation

/// 0.9.5: how a session sets up the password cache (AskpassAgent): where it
/// allocates the agent's directory and capability, and how it starts the agent.
/// Tests inject a temporary base and an in-process agent.
public struct AskpassCacheSetup: Sendable {
    public var allocate: @Sendable () -> AskpassSession?
    public var launcher: AskpassSession.Launcher

    public init(allocate: @escaping @Sendable () -> AskpassSession?, launcher: @escaping AskpassSession.Launcher) {
        self.allocate = allocate
        self.launcher = launcher
    }

    /// The user's private temporary folder; the agent only from the running
    /// app's own bundle (`AskpassSession.liveLauncher`).
    public static let live = AskpassCacheSetup(allocate: { AskpassSession.allocate() },
                                               launcher: AskpassSession.liveLauncher)
    /// No cache at all: every sudo asks, as before 0.9.5.
    public static let off = AskpassCacheSetup(allocate: { nil }, launcher: { _, _ in nil })
}

extension UpgradeSession {
    /// A step whose brew may run `sudo -A` with Tankard's dialog: it has
    /// SUDO_ASKPASS and isn't told not to run sudo (automatic updates,
    /// brew.env's foreign helper: HOMEBREW_NO_SUDO). Formula steps have neither.
    nonisolated static func usesAskpassAgent(_ environment: [String: String]) -> Bool {
        guard let helper = environment[Askpass.askpassKey], !helper.isEmpty else { return false }
        return (environment[Askpass.noSudoKey] ?? "").isEmpty
    }

    /// The commands with the session's socket path merged into each one
    /// that may use the dialog; the session is allocated once, only when one
    /// does. Nothing else in a command changes.
    nonisolated static func attachAskpassSession(_ commands: [QueuedCommand], setup: AskpassCacheSetup)
        -> ([QueuedCommand], AskpassSession?) {
        var session: AskpassSession?
        var allocated = false
        let out = commands.map { command -> QueuedCommand in
            guard usesAskpassAgent(command.environment) else { return command }
            if !allocated {
                allocated = true
                session = setup.allocate()
            }
            guard let session else { return command }
            var c = command
            c.environment.merge(session.environment) { _, new in new }
            return c
        }
        return (out, session)
    }
}
