import Foundation
import Observation
import TankardCore

// v0.6 (part A): the Health sheet, the autoremove sheet, and the
// deprecated/disabled/keg-only details. Read-only brew runs go straight to
// the runner (as the Cleanup dry run does); the one that changes things,
// `brew autoremove`, goes through the queue and the activity sheet.

/// The sheets opened from the Homebrew menu in 0.6.
public enum ToolSheet: String, Identifiable, Sendable {
    case health, history, autoremove
    /// 0.7: Homebrew ▸ Taps… (TapsStore.swift).
    case taps
    /// 0.8: Homebrew ▸ Adopt Apps… (AdoptStore.swift).
    case adopt
    /// 0.8.1: the first-launch welcome (Onboarding.swift).
    case welcome
    public var id: String { rawValue }
}

/// 0.8.6 (M1): Health's words for packages brew can't read.
public enum HealthText {
    public static func unreadableTitle(_ n: Int) -> String {
        String(localized: "\(n) installed packages Homebrew can't read", bundle: L10n.bundle)
    }
}

/// `brew doctor`, `brew config` and `brew missing`, all read-only.
@Observable @MainActor
public final class HealthStore {
    public enum Phase: Equatable, Sendable {
        case idle, running, ready
        case failed(String)
    }

    public struct Missing: Equatable, Sendable, Identifiable {
        public var formula: String
        public var missing: [String]
        public var id: String { formula }
    }

    public private(set) var phase: Phase = .idle
    public private(set) var doctor: DoctorReport?
    public private(set) var doctorRaw = ""
    public private(set) var config = ""
    public private(set) var missing: [Missing] = []
    public private(set) var missingRaw = ""

    /// 0.8.3: Health ▸ Environment, the user's HOMEBREW_* settings and
    /// what Tankard does with each (EnvironmentPolicy). Read-only.
    public let environment: [EnvironmentPolicy.Entry]

    @ObservationIgnored let client: BrewClient
    @ObservationIgnored let env: [String: String]

    public static let doctorArguments = ["doctor"]
    public static let configArguments = ["config"]
    public static let missingArguments = ["missing"]

    public init(client: BrewClient, env: [String: String], environment: [EnvironmentPolicy.Entry] = []) {
        self.client = client
        self.env = env
        self.environment = environment
    }

    public func load() async {
        guard phase != .running else { return }
        phase = .running
        let path = client.installation.brewPath, runner = client.runner, env = self.env
        func text(_ r: ProcessResult) -> String {
            [r.stdoutString, r.stderrString].filter { !$0.isEmpty }.joined(separator: "\n")
        }
        do {
            // doctor writes its warnings to stderr and exits 1 when it has any.
            async let d = runner.run(path, Self.doctorArguments, environment: env)
            async let c = runner.run(path, Self.configArguments, environment: env)
            async let m = runner.run(path, Self.missingArguments, environment: env)
            let (dr, cr, mr) = try await (d, c, m)
            // brew prints the maintainers' note on stderr, the warnings after it.
            // 0.8.4: brew config prints proxy variables as they are; never
            // show a proxy's user:password (ProxySettings.maskText).
            doctorRaw = ProxySettings.maskText([dr.stderrString, dr.stdoutString].filter { !$0.isEmpty }.joined(separator: "\n"))
            doctor = DoctorReport.parse(doctorRaw)
            config = ProxySettings.maskText(text(cr).trimmingCharacters(in: .whitespacesAndNewlines))
            missingRaw = ProxySettings.maskText(text(mr).trimmingCharacters(in: .whitespacesAndNewlines))
            missing = MissingDependencies.parse(mr.stdoutString).map { Missing(formula: $0.formula, missing: $0.missing) }
            phase = .ready
        } catch {
            phase = .failed(ProxySettings.maskText(String(describing: error)))
        }
    }

    /// The summary line under the title.
    public var summary: String {
        guard let d = doctor else { return "" }
        // 0.8.8 (gauntlet 3, B6): brew doctor failed: say so, not "no warnings".
        if d.warnings.isEmpty, let failure = d.failure { return String(localized: "brew doctor couldn't finish: \(failure)") }
        if d.warnings.isEmpty { return d.ready ? String(localized: "brew doctor found nothing to fix.") : String(localized: "brew doctor printed no warnings.") }
        // 0.8.5 (newbie review H5): no alarm for notes that rarely matter.
        if d.warnings.allSatisfy(\.isHarmless) {
            return String(localized: "Homebrew's check-up has \(d.warnings.count) notes", bundle: L10n.bundle)
        }
        return String(localized: "Homebrew's check-up found \(d.warnings.count) things to look at", bundle: L10n.bundle)
    }

    /// 0.8.5: every warning is a known, harmless one.
    public var onlyHarmless: Bool { doctor?.warnings.allSatisfy(\.isHarmless) ?? true }
}

/// `brew autoremove --dry-run`, then (on confirm) `brew autoremove`.
@Observable @MainActor
public final class AutoremoveStore {
    public enum Phase: Equatable, Sendable {
        case idle, running, ready
        case failed(String)
    }

    public private(set) var phase: Phase = .idle
    public private(set) var plan: AutoremovePlan?
    public private(set) var raw = ""
    /// 0.9.14: set when the list changed between the
    /// preview the user confirmed and the check made right before running.
    public private(set) var changedNote: String?
    /// 0.8.5 (newbie review H3): the formulae the user unticked. Removing
    /// the rest first marks these as installed by you (`brew tab`), so this
    /// and every later autoremove leaves them.
    public var keep: Set<String> = []

    /// The ticked ones: what Remove removes (directly; brew decides again).
    public var toRemove: [String] { (plan?.formulae ?? []).filter { !keep.contains($0) } }
    public var toKeep: [String] { (plan?.formulae ?? []).filter { keep.contains($0) } }

    public func setKeep(_ name: String, _ on: Bool) {
        if on { keep.insert(name) } else { keep.remove(name) }
    }

    @ObservationIgnored let client: BrewClient
    @ObservationIgnored let env: [String: String]

    public init(client: BrewClient, env: [String: String]) {
        self.client = client
        self.env = env
    }

    public var dryRunCommand: String { BrewCommands.display(AutoremovePlan.dryRunArguments) }
    public var command: String { BrewCommands.display(AutoremovePlan.runArguments) }

    public func load() async {
        guard phase != .running else { return }
        changedNote = nil
        await reload()
    }

    /// 0.9.14: the dry run again, right before Remove runs
    /// `brew autoremove` (which removes whatever is unused at that moment,
    /// not the list the user saw). True only when it lists exactly what the
    /// user confirmed. Otherwise nothing runs: the new list replaces the
    /// preview, with a note, and Remove needs a new click.
    public func confirmedListIsUnchanged() async -> Bool {
        guard phase == .ready, let confirmed = plan?.formulae else { return false }
        await reload()
        guard phase == .ready else { return false }   // the dry run failed: the sheet says so
        guard Set(plan?.formulae ?? []) == Set(confirmed) else {
            changedNote = String(localized: "The list changed while this sheet was open, so nothing was removed. Check the new list, then click Remove again.")
            return false
        }
        return true
    }

    private func reload() async {
        guard phase != .running else { return }
        phase = .running
        do {
            let r = try await client.runner.run(client.installation.brewPath, AutoremovePlan.dryRunArguments, environment: env)
            raw = [r.stdoutString, r.stderrString].filter { !$0.isEmpty }.joined(separator: "\n")
            if r.exitCode != 0 {
                let tail = ProxySettings.maskText(raw.split(separator: "\n").suffix(4).joined(separator: "\n"))
                phase = .failed(tail.isEmpty ? String(localized: "\(dryRunCommand) exited \(r.exitCode)") : tail)
                return
            }
            plan = AutoremovePlan.parse(r.stdoutString)
            keep.formIntersection(plan?.formulae ?? [])
            phase = .ready
        } catch {
            phase = .failed(ProxySettings.maskText(String(describing: error)))
        }
    }
}

public extension Package {
    /// 0.6: deprecated or disabled by Homebrew.
    var isRetired: Bool { deprecated || disabled }

    /// "disabled" / "deprecated" / nil: the list's badge.
    var retiredLabel: String? { disabled ? String(localized: "disabled") : deprecated ? String(localized: "deprecated") : nil }

    /// "Deprecated since 2026-10-30: is a versioned formula." / "Disabled
    /// …". nil when neither applies.
    var retiredDetail: String? {
        guard isRetired else { return nil }
        let l = lifecycle
        let date = disabled ? l?.disableDate : l?.deprecationDate
        let reason = PackageLifecycle.describe(reason: disabled ? l?.disableReason : l?.deprecationReason)
        let s: String
        switch (disabled, date) {
        case (true, let date?): s = String(localized: "Disabled since \(date)")
        case (true, nil): s = String(localized: "Disabled")
        case (false, let date?): s = String(localized: "Deprecated since \(date)")
        case (false, nil): s = String(localized: "Deprecated")
        }
        if let reason { return String(localized: "\(s): \(name) \(reason).") }
        return s + "."
    }

    /// The replacement brew names, if any (disable first, then deprecate).
    var replacement: PackageReplacement? {
        guard isRetired, let l = lifecycle else { return nil }
        let pairs: [(String?, PackageKind)] = disabled
            ? [(l.disableReplacementFormula, .formula), (l.disableReplacementCask, .cask),
               (l.deprecationReplacementFormula, .formula), (l.deprecationReplacementCask, .cask)]
            : [(l.deprecationReplacementFormula, .formula), (l.deprecationReplacementCask, .cask)]
        for (name, kind) in pairs { if let name, !name.isEmpty { return PackageReplacement(name: name, kind: kind) } }
        return nil
    }

    /// 0.6, formulae: "keg-only: macOS provides BSD libedit" and "not
    /// linked" lines for the detail pane. Empty for casks.
    var linkNotes: [String] {
        guard kind == .formula else { return [] }
        var out: [String] = []
        if kegOnly == true {
            if let kegOnlyReason {
                out.append(String(localized: "Keg-only: \(kegOnlyReason). Deliberately left out of Homebrew's shared folders, so your shell doesn't find its commands by default."))
            } else {
                out.append(String(localized: "Keg-only: deliberately left out of Homebrew's shared folders, so your shell doesn't find its commands by default."))
            }
        } else if linked == false {
            out.append(String(localized: "Not linked: its commands aren't in Homebrew's bin. `brew link \(name)` links it."))
        }
        return out
    }

    /// A row for a package that isn't installed yet (a replacement), for
    /// the install flow.
    static func placeholder(kind: PackageKind, name: String) -> Package {
        var p = Package.command(name)
        p.id = "\(kind.rawValue):\(name)"
        p.kind = kind
        p.name = name.split(separator: "/").last.map(String.init) ?? name
        p.fullName = name
        p.statusLabel = kind == .cask ? "cask" : "bottle"
        return p
    }
}

public extension AppStore {
    /// The installed package a replacement name refers to, if any.
    func installedReplacement(_ r: PackageReplacement) -> Package? {
        packages.first { $0.kind == r.kind && ($0.name == r.name || $0.fullName == r.name) }
    }

    /// "Install <replacement>": the same install flow as Discover (queue
    /// and the activity sheet).
    func installReplacement(for p: Package) {
        guard let r = p.replacement, installedReplacement(r) == nil else { return }
        Task { await startSession(.install, packages: [Package.placeholder(kind: r.kind, name: r.name)]) }
    }

    /// Homebrew ▸ Health…: doctor, config and missing, read-only.
    func openHealth() {
        guard let client = try? resolvedClient(), let detection = report?.intelbrew else { return }
        let h = HealthStore(client: client, env: client.environment(for: detection),
                            environment: EnvironmentPolicy.entries(sources: client.sources, intelbrew: detection, readOnly: true,
                                                                   ownAskpass: deps.askpassHelper))
        health = h
        toolSheet = .health
        Task {
            await refreshAccountRunability()
            await h.load()
        }
    }

    /// Homebrew ▸ Remove Unused Dependencies…: the dry run first.
    func openAutoremove() {
        guard let client = try? resolvedClient(), let detection = report?.intelbrew else { return }
        let a = AutoremoveStore(client: client, env: client.environment(for: detection))
        autoremove = a
        toolSheet = .autoremove
        Task { await a.load() }
    }

    /// 0.8.5: Health's Clean Up… button: closes Health, then opens Clean Up
    /// (one sheet at a time).
    func openCleanupFromHealth() {
        closeToolSheet()
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(350))
            openCleanup()
        }
    }

    /// The confirmed `brew autoremove`, through the queue and the live log.
    func startAutoremove() async {
        guard let a = autoremove, !a.toRemove.isEmpty else { return }
        // 0.9.14: brew autoremove removes what is unused when
        // it runs. Look again now; a changed list is shown, not removed.
        guard await a.confirmedListIsUnchanged() else { return }
        // The wait may have let something else start or close the sheet.
        guard autoremove === a, toolSheet == .autoremove, !a.toRemove.isEmpty else { return }
        toolSheet = nil
        // 0.8.5: the unticked ones are marked as installed by you first.
        let keep = a.toKeep
        let rows = (keep.isEmpty ? [] : [Package.autoremoveKeep(keep)]) + [Package.command("brew autoremove")]
        await startSession(.autoremove, packages: rows)
    }

    /// The installed package an autoremove line names ("homebrew/core/m4"
    /// or "libyaml"), for its description.
    func autoremovePackage(_ name: String) -> Package? {
        packages.first { $0.kind == .formula && ($0.fullName == name || $0.name == name) }
    }

    /// Closes a 0.6 sheet. Only a real change is written.
    func closeToolSheet() {
        if toolSheet != nil { toolSheet = nil }
    }
}
