import Foundation
import Observation
import TankardCore

/// 0.4 (part A): the Services tab. `brew services list --json` when the tab
/// opens (a read, off the queue), `brew services info --json <name>` for
/// the selected service, and start / stop / restart through the queue.
///
/// Only the user's own services (~/Library/LaunchAgents) are controlled.
/// One started with sudo runs as root; stopping it needs sudo, which Tankard
/// never runs, so it shows the command to run in Terminal instead.
@Observable @MainActor
public final class ServicesStore {
    public enum Phase: Equatable, Sendable {
        case idle, loading, ready
        case failed(String)
    }

    public private(set) var phase: Phase = .idle
    public private(set) var services: [BrewService] = []
    /// `brew services info` results by name (the detail pane's extras).
    public private(set) var info: [String: BrewService] = [:]
    /// 0.9.4 (bug hunt): another service selected clears the last
    /// action's problem (postgresql's "needs sudo" showed under redis).
    public var selection: BrewService.ID? {
        didSet { if selection != oldValue { actionProblem = nil } }
    }
    /// The toolbar search, on this tab: filters by name.
    public var query = ""
    /// The last action's problem (sudo, or brew's error), shown in the pane.
    /// 0.9.4 (bug hunt R3): only under the service it is about. An action
    /// still running when another row was selected wrote its problem back
    /// after the selection had cleared it, under the other service.
    public var actionError: StoreError? {
        guard let p = actionProblem, selection == nil || selection == p.service else { return nil }
        return p.error
    }
    /// The last action's problem and the service it ran on.
    private var actionProblem: (service: BrewService.ID, error: StoreError)?
    public private(set) var loadedAt: Date?

    @ObservationIgnored let client: BrewClient
    @ObservationIgnored let env: [String: String]
    /// The login name, to tell the user's services from root's.
    @ObservationIgnored public let currentUser: String

    public init(client: BrewClient, env: [String: String], currentUser: String) {
        self.client = client
        self.env = env
        self.currentUser = currentUser
    }

    public var selected: BrewService? {
        guard let selection, let s = services.first(where: { $0.id == selection }) else { return nil }
        return info[s.name].map { s.merging(info: $0) } ?? s
    }

    public var listCommand: String { BrewCommands.display(BrewServices.listArguments) }

    /// "2 services · 1 running · 1 error"
    public var summary: String {
        guard !services.isEmpty else { return String(localized: "No services") }
        var parts = [String(localized: "\(services.count) services", bundle: L10n.bundle)]
        let running = services.filter { $0.status == .started }.count
        if running > 0 { parts.append(String(localized: "\(running) running")) }
        let failed = services.filter { $0.status == .error }.count
        if failed > 0 { parts.append(String(localized: "\(failed) errors", bundle: L10n.bundle)) }
        return parts.joined(separator: " · ")
    }

    /// The command for an action, as the user would type it.
    public func command(_ action: ServiceAction, _ s: BrewService) -> String {
        BrewCommands.display(BrewServices.displayArguments(action, s.name, file: info[s.name].flatMap(BrewServices.customFile)))
    }

    /// What to run in Terminal instead, for a service only root can control.
    public func sudoCommand(_ action: ServiceAction, _ s: BrewService) -> String {
        "sudo " + command(action, s)
    }

    public func needsSudo(_ s: BrewService) -> Bool { s.needsSudo(currentUser: currentUser) }

    @ObservationIgnored private var loadToken = 0

    public func load() async {
        guard phase != .loading else { return }
        await read()
    }

    /// Reads now, also over a read begun before an action: that one's answer
    /// is old, and dropped.
    private func read() async {
        loadToken += 1
        let mine = loadToken
        phase = .loading
        do {
            let r = try await client.runner.run(client.installation.brewPath, BrewServices.listArguments, environment: env)
            guard mine == loadToken else { return }
            guard r.exitCode == 0 else {
                let text = (r.stderrString + "\n" + r.stdoutString).trimmingCharacters(in: .whitespacesAndNewlines)
                phase = .failed(text.isEmpty ? String(localized: "brew services list exited \(r.exitCode)") : text)
                return
            }
            services = try BrewServices.decode(r.stdout)
            info = [:]
            loadedAt = Date()
            if let s = selection, !services.contains(where: { $0.id == s }) { selection = nil }
            phase = .ready
        } catch {
            guard mine == loadToken else { return }
            phase = .failed(String(describing: error))
        }
        if let s = selected { await loadInfo(s.name) }
    }

    /// `brew services info --json <name>`: plist, logs, pid, the command.
    public func loadInfo(_ name: String) async {
        guard info[name] == nil else { return }
        guard let r = try? await client.runner.run(client.installation.brewPath, BrewServices.infoArguments(name), environment: env),
              r.exitCode == 0, let row = try? BrewServices.decode(r.stdout).first else { return }
        info[name] = row
    }

    /// Start, stop or restart through the queue (`store.runQuick`), then
    /// re-read the list. A root service never reaches brew: the pane shows
    /// the sudo command instead.
    public func perform(_ action: ServiceAction, on s: BrewService, store: AppStore) async {
        actionProblem = nil
        if needsSudo(s) {
            actionProblem = (s.id, Self.sudoError(action, s, command: sudoCommand(action, s)))
            return
        }
        // tank-astra-66: a restart keeps the file the service runs from. Read
        // now: the pane's row may be from before it was started in Terminal.
        if action == .restart {
            info[s.name] = nil
            await loadInfo(s.name)
            // brew stops the service before it looks for the file.
            if let file = info[s.name].flatMap(BrewServices.customFile), !client.fileExists(file) {
                actionProblem = (s.id, StoreError(title: String(localized: "Couldn't restart \(s.name)"),
                                                  detail: String(localized: "It runs from \(file), and that file is gone. A restart would stop it and not start it again. To use Homebrew's own settings for it, click Stop and then Start.")))
                return
            }
        }
        let args = BrewServices.arguments(action, s.name, file: info[s.name].flatMap(BrewServices.customFile))
        guard let r = await store.runQuick(args) else { return }
        if r.failed {
            let sudo = Self.outputNeedsSudo(r.lines, currentUser: currentUser) ? sudoCommand(action, s) : nil
            actionProblem = (s.id, sudo.map { Self.sudoError(action, s, command: $0) }
                ?? AppStore.quickError(verb: action.title, name: s.name, args: args, result: r))
        }
        info[s.name] = nil
        await read()
    }

    static func sudoError(_ action: ServiceAction, _ s: BrewService, command: String) -> StoreError {
        let user = s.user ?? "root"
        return StoreError(title: String(localized: "\(s.name) runs as \(user): \(action.rawValue) needs sudo"),
                   detail: String(localized: "Tankard only controls your own services and never runs sudo. Run this in Terminal:"),
                   terminalCommand: command)
    }

    /// brew's own words when a service belongs to root: "Service `x` is
    /// started as `root`. Try: sudo brew services stop x"
    /// (services/cli.rb), or sudo's prompts.
    public static func outputNeedsSudo(_ lines: [String], currentUser: String) -> Bool {
        if SudoDetector.needsSudo(lines) { return true }
        return lines.contains { l in
            (l.contains("is started as `") && !l.contains("is started as `\(currentUser)`"))
                || l.contains("sudo brew services ")
        }
    }
}

public extension AppStore {
    /// The Services tab's store, made on first use (nothing runs at launch).
    @discardableResult
    func openServices() -> ServicesStore? {
        if let services {
            // 0.9.17: the packages were read again since: a service may be gone.
            if let read = services.loadedAt, let packages = lastUpdated, packages > read { Task { await services.load() } }
            return services
        }
        guard let client = try? resolvedClient(), let detection = report?.intelbrew else { return nil }
        let s = ServicesStore(client: client, env: client.environment(for: detection),
                              currentUser: client.sources.process["USER"] ?? NSUserName())
        services = s
        return s
    }
}
