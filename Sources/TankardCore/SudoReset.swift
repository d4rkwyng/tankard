import Foundation

/// 0.9.7 (option A): after a password group's brew has exited, `sudo -k`
/// ends the sudo credentials of Tankard's context. Not `-K` (it would also
/// drop the user's Terminal credentials). Needs no password; no askpass is
/// passed, stdin is /dev/null (ProcessRunner). S0 (scratch
/// tankard-sudo-S0.md): in sudo's default ppid mode the group's record
/// already dies with brew; `-k` matters for a `timestamp_type=global`
/// sudoers, where the record outlives brew for 5 minutes.
public enum SudoReset {
    public static let sudo = "/usr/bin/sudo"
    public static let arguments = ["-k"]

    /// true: sudo -k exited 0.
    public static func run(runner: CommandRunning = ProcessRunner()) async -> Bool {
        guard let r = try? await runner.run(sudo, arguments, environment: [:]) else { return false }
        return r.exitCode == 0
    }
}
