import Foundation

/// 0.4: one row of `brew services list --json`, with the extra fields
/// `brew services info --json <name>` adds when Tankard has asked for them.
/// Shapes from brew 7.0.14 (`Library/Homebrew/services/formula_wrapper.rb`
/// `to_hash`, and `list`'s JSON_FIELDS: name, status, user, file, exit_code),
/// checked against real output on the arm64 Mac and the Intel VM.
public struct BrewService: Decodable, Sendable, Equatable, Identifiable {
    public var name: String
    public var status: ServiceStatus
    /// Who it runs as when loaded ("root" when started with sudo); nil when not loaded.
    public var user: String?
    /// The plist: in ~/Library/LaunchAgents (or /Library/LaunchDaemons) when
    /// registered, otherwise the one the formula ships.
    public var file: String?
    public var exitCode: Int?

    // `brew services info --json` only.
    public var serviceName: String?
    public var running: Bool?
    public var loaded: Bool?
    public var pid: Int?
    public var registered: Bool?
    public var command: String?
    public var logPath: String?
    public var errorLogPath: String?
    public var schedulable: Bool?
    /// The file launchd runs it from (`brew services info` only).
    public var loadedFile: String?

    public var id: String { name }

    enum CodingKeys: String, CodingKey {
        case name, status, user, file, running, loaded, pid, registered, command, schedulable
        case exitCode = "exit_code"
        case serviceName = "service_name"
        case logPath = "log_path"
        case errorLogPath = "error_log_path"
        case loadedFile = "loaded_file"
    }

    public init(name: String, status: ServiceStatus, user: String? = nil, file: String? = nil, exitCode: Int? = nil) {
        self.name = name
        self.status = status
        self.user = user
        self.file = file
        self.exitCode = exitCode
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        status = ServiceStatus(rawValue: (try? c.decodeIfPresent(String.self, forKey: .status)) ?? "unknown")
        user = try? c.decodeIfPresent(String.self, forKey: .user)
        file = try? c.decodeIfPresent(String.self, forKey: .file)
        exitCode = try? c.decodeIfPresent(Int.self, forKey: .exitCode)
        serviceName = try? c.decodeIfPresent(String.self, forKey: .serviceName)
        running = try? c.decodeIfPresent(Bool.self, forKey: .running)
        loaded = try? c.decodeIfPresent(Bool.self, forKey: .loaded)
        pid = try? c.decodeIfPresent(Int.self, forKey: .pid)
        registered = try? c.decodeIfPresent(Bool.self, forKey: .registered)
        command = try? c.decodeIfPresent(String.self, forKey: .command)
        logPath = try? c.decodeIfPresent(String.self, forKey: .logPath)
        loadedFile = try? c.decodeIfPresent(String.self, forKey: .loadedFile)
        errorLogPath = try? c.decodeIfPresent(String.self, forKey: .errorLogPath)
        schedulable = try? c.decodeIfPresent(Bool.self, forKey: .schedulable)
    }

    /// The info fields from `brew services info --json` laid over this row.
    public func merging(info: BrewService) -> BrewService {
        var s = info
        s.name = name
        return s
    }

    /// Runs as someone else (root, after `sudo brew services start`), or its
    /// plist is a system LaunchDaemon: stopping or restarting it needs sudo,
    /// which Tankard never runs.
    public func needsSudo(currentUser: String) -> Bool {
        if let user, !user.isEmpty, user != currentUser { return true }
        if let file, file.hasPrefix("/Library/LaunchDaemons/") { return true }
        return false
    }

    /// Homebrew has this service's plist in LaunchAgents or LaunchDaemons.
    /// `brew services info --json` sets `registered`. `list --json` does not,
    /// so the list uses `file`: brew reports the LaunchAgents (or
    /// LaunchDaemons) dest when the plist is present, otherwise the formula's
    /// shipped plist. Status `none` means not loaded, which a registered
    /// service can be (plist on disk, launchd has not loaded it).
    public var isRegistered: Bool {
        if let registered { return registered }
        guard let file, !file.isEmpty else { return false }
        return file.contains("/Library/LaunchAgents/")
            || file.hasPrefix("/Library/LaunchDaemons/")
    }
}

/// brew's status symbols (`status_symbol`): started, scheduled, stopped,
/// error, unknown, other, none.
public enum ServiceStatus: Equatable, Sendable, Hashable {
    case started, scheduled, stopped, error, unknown, other, none
    case unrecognized(String)

    public init(rawValue: String) {
        switch rawValue {
        case "started": self = .started
        case "scheduled": self = .scheduled
        case "stopped": self = .stopped
        case "error": self = .error
        case "unknown": self = .unknown
        case "other": self = .other
        case "none": self = .none
        default: self = .unrecognized(rawValue)
        }
    }

    public var rawValue: String {
        switch self {
        case .started: return "started"
        case .scheduled: return "scheduled"
        case .stopped: return "stopped"
        case .error: return "error"
        case .unknown: return "unknown"
        case .other: return "other"
        case .none: return "none"
        case .unrecognized(let s): return s
        }
    }
}

/// `brew services` subcommands Tankard runs. start, stop and restart
/// change launchd state, so they go through the queue; list and info are
/// reads.
public enum ServiceAction: String, Sendable, CaseIterable, Identifiable {
    case start, stop, restart
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .start: return String(localized: "Start")
        case .stop: return String(localized: "Stop")
        case .restart: return String(localized: "Restart")
        }
    }
}

public enum BrewServices {
    public static let listArguments = ["services", "list", "--json"]

    // `--` ends the options, so a name can never be read as one. brew's
    // CLI parser (cli/parser.rb, split_non_options) takes everything after
    // `--` as named arguments; checked with `brew services info --json -- php`
    // on brew 7.0.14.

    public static func infoArguments(_ name: String) -> [String] {
        ["services", "info", "--json", "--", name]
    }

    /// `file`: restart only, `brew services restart --file=`. Without it
    /// brew starts the formula's own file instead (services/subcommand/restart.rb).
    public static func arguments(_ action: ServiceAction, _ name: String, file: String? = nil) -> [String] {
        ["services", action.rawValue] + fileOption(action, file) + ["--", name]
    }

    private static func fileOption(_ action: ServiceAction, _ file: String?) -> [String] {
        guard action == .restart, let file else { return [] }
        return ["--file=" + file]
    }

    /// The file of a service started with `brew services run --file=`: the
    /// one launchd runs, when it is neither the registered copy nor a
    /// formula's own (in opt or the Cellar, of any version). `s` is an
    /// `info` row; nil from a `list` row, which has no loaded file.
    public static func customFile(of s: BrewService) -> String? {
        guard let loaded = s.loadedFile, loaded.hasPrefix("/"), loaded != s.file else { return nil }
        let own = ["/Cellar/", "/opt/\(s.name)/", "/LaunchAgents/", "/LaunchDaemons/"]
        return own.contains(where: loaded.contains) || isBrewTemporary(loaded) ? nil : loaded
    }

    /// `brew services run` can load a file it writes for that moment and
    /// then deletes (services/cli/start.rb, Tempfile.create), such as
    /// "homebrew.mxcl.redis20261230-812-x1y2z3.plist" (sh.brew.redis… in
    /// newer versions).
    static func isBrewTemporary(_ path: String) -> Bool {
        let name = (path as NSString).lastPathComponent
        return (name.hasPrefix("homebrew.") || name.hasPrefix("sh.brew.")) && name.range(of: #"[0-9]{8}-[0-9]+-[0-9a-z]+\.plist$"#, options: .regularExpression) != nil
    }

    /// 0.8.5 (bug hunt L12): the command as the user would type it, for the
    /// Command box: no `--` unless the name could be read as an option
    /// (a formula name never starts with "-"). brew treats both the same:
    /// `brew services info --json <name>` and `… -- <name>` print the same.
    public static func displayArguments(_ action: ServiceAction, _ name: String, file: String? = nil) -> [String] {
        name.hasPrefix("-") ? arguments(action, name, file: file) : ["services", action.rawValue] + fileOption(action, file) + [name]
    }

    /// `brew services list --json` (brew prints `[]` when there are none,
    /// and nothing at all from `info --all` then).
    public static func decode(_ data: Data) throws -> [BrewService] {
        let trimmed = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return [] }
        return try JSONDecoder().decode([BrewService].self, from: Data(trimmed.utf8))
    }

    /// Which buttons a service gets. Not registered: Start. Registered but
    /// not loaded (status `none`): Start, and Stop, which unregisters it.
    /// Loaded (running, scheduled, exited, failed): Restart, and Stop, which
    /// also unregisters it from launching at login.
    public static func actions(for s: BrewService) -> [ServiceAction] {
        switch s.status {
        case .none: return s.isRegistered ? [.start, .stop] : [.start]
        case .started, .scheduled, .stopped, .error, .unknown, .other: return [.stop, .restart]
        case .unrecognized: return [.start, .stop, .restart]
        }
    }
}
