import Foundation
import TankardCore

// v0.7: restore points. The model is in RestorePoints.swift.

extension AppStore {
    /// Saves what is installed now. Called before every upgrade session
    /// and every auto-update run; skipped when there is no report yet.
    @discardableResult
    public func saveRestorePoint(_ reason: RestorePoint.Reason, upgrading: [Package] = []) -> RestorePoint? {
        guard report != nil, !packages.isEmpty else { return nil }
        let names = upgrading.map(\.name)
        let note: String? = names.isEmpty ? nil
            : names.count <= 3 ? names.joined(separator: ", ") : "\(names.prefix(3).joined(separator: ", ")) +\(names.count - 3)"
        return restorePoints.save(RestorePoint.capture(packages, at: deps.now(), reason: reason, note: note,
                                                          prefix: (try? resolvedClient())?.installation.prefix))
    }

    /// Homebrew → Restore Points…
    public func openRestorePoints() {
        restorePoints.isShowing = true
        reloadKeptApps()
    }

    /// What changed since `point`.
    public func restoreDiff(_ point: RestorePoint) -> RestoreDiff {
        RestoreDiff.between(point, packages)
    }

    /// 0.9.17: why `point` can't be restored here: it was saved from another
    /// Homebrew on this Mac (Intel's in /usr/local, Apple silicon's in
    /// /opt/homebrew). nil when it can, and for points saved before the
    /// Homebrew was recorded.
    public func otherHomebrewNote(_ point: RestorePoint) -> String? {
        guard let saved = point.prefix, let current = (try? resolvedClient())?.installation.prefix, saved != current else { return nil }
        return String(localized: "This restore point was saved from the Homebrew in \(saved). Tankard is using the one in \(current), so it can't be restored here.")
    }

    /// Opens the confirmation for restoring `point`. The confirmation is
    /// pinned to that restore point until it is cancelled, confirmed, or
    /// the point is removed from the saved list.
    public func requestRestore(_ point: RestorePoint, pinAfter: Bool) {
        if !restorePoints.points.isEmpty, !restorePoints.points.contains(where: { $0.id == point.id }) {
            return
        }
        let keep = restorePoints.settings.keepPreviousVersion
        let elsewhere = otherHomebrewNote(point)
        var plan = elsewhere.map { RestorePlan(notice: $0) }
            ?? RestorePlan.make(restoreDiff(point), installed: packages, pinAfter: pinAfter, keepPrevious: keep, kept: keptApps)
        plan.source = RestorePlan.Source(point: point, pinAfter: pinAfter, keepPrevious: keep, kept: keptApps)
        restorePoints.pendingPlan = plan
        restorePoints.selection = point.id
    }

    /// Runs the confirmed plan through the queue, as one sheet session.
    /// Each step is recorded in History by the queue's observer.
    ///
    /// The package list can be older than the last `brew cleanup` (run
    /// from Terminal, or brew's own periodic one), so the plan is made again
    /// from what is in the Cellar now. If that changed it, nothing runs:
    /// the confirmation shows the new plan and why, to confirm again.
    public func confirmRestore() {
        confirmRestore(shown: nil)
    }

    /// Confirms the pending restore. `shown` is the plan the confirmation
    /// view is displaying; a click from a stale view whose source is not
    /// the pending restore point is ignored.
    public func confirmRestore(shown: RestorePlan?) {
        guard let pending = restorePoints.pendingPlan else { return }
        if let shown, shown.source?.point.id != pending.source?.point.id { return }
        let shown = pending
        if let id = shown.source?.point.id, !restorePoints.points.isEmpty,
           !restorePoints.points.contains(where: { $0.id == id }) {
            restorePoints.pendingPlan = nil
            return
        }
        if !shown.steps.isEmpty, let source = shown.source, let note = otherHomebrewNote(source.point) {
            restorePoints.pendingPlan = RestorePlan(source: source, notice: note)
            return
        }
        // 0.9.12: not once Tankard replaced itself on disk: a cask reinstall
        // could fail its sudo after brew moved the old app aside.
        guard !refuseRestoreAfterSelfReplace() else { return }
        guard let client = try? resolvedClient() else { return }
        let live = Self.packagesWithLiveKegs(packages, client: client)
        let plan = shown.rechecked(installed: live) { client.fileExists(client.kegPath($0.name, $0.version)) }
        if plan.steps != shown.steps {
            restorePoints.pendingPlan = plan
            return
        }
        restorePoints.pendingPlan = nil
        guard !plan.steps.isEmpty else { return }
        restorePoints.isShowing = false
        startRestoreSession(plan.steps)
    }

    public func cancelRestore() {
        cancelPutBack()
        restorePoints.pendingPlan = nil
    }

    nonisolated static func restoreCommand(_ step: RestoreStep, brew: String, base: [String: String],
                                           askpass: String? = nil, foreign: ForeignAskpass? = nil) -> QueuedCommand {
        var env = base
        env["HOMEBREW_NO_AUTO_UPDATE"] = "1"
        // 0.8.3: a cask reinstall or uninstall may run sudo: the password dialog.
        // 0.8.4: not with brew.env's own helper (ForeignAskpass).
        let password = AdminPassword.environment(helper: askpass, arguments: step.arguments, display: step.display,
                                                 foreign: foreign)
        return QueuedCommand(executable: brew, arguments: step.arguments,
                             environment: env.merging(step.environment) { $1 }.merging(password) { $1 },
                             display: step.display)
    }

    static var selfReplacedRestoreText: String {
        String(localized: "The restore did not start: Tankard was upgraded and the new version isn't running yet. Relaunch Tankard, then restore again.")
    }

    /// 0.9.12: after Tankard replaced itself on disk (`selfReplaced`) no
    /// restore starts, formulae only included: the restore stays as it is,
    /// the notice says why and the relaunch is offered again. true: refused.
    func refuseRestoreAfterSelfReplace() -> Bool {
        guard selfReplaced else { return false }
        offerRelaunch = true
        showBusyNotice(Self.selfReplacedRestoreText, seconds: 12)
        return true
    }

    private func startRestoreSession(_ steps: [RestoreStep]) {
        guard !refuseRestoreAfterSelfReplace() else { return }
        guard !isUpgrading, !autoUpdate.isRunning, let client = try? resolvedClient(),
              let detection = report?.intelbrew else { return }
        let brew = client.installation.brewPath
        let runner = client.runner
        let base = client.environment(for: detection, readOnly: false)
        let askpass = deps.askpassHelper
        let foreign = foreignAskpass(client)
        let files = deps.brewEnvFiles
        let replaced = deps.selfBundleReplaced
        let installation = client.installation
        let resolve = deps.resolveBrewDirectory
        let read = deps.readBrewEnvFile
        let stepBase = base
        // One sheet row per step; a rollback's steps chain (a failed
        // uninstall skips its link and pin).
        var byID: [String: RestoreStep] = [:]
        let rows: [Package] = steps.map { s in
            let p = Package.command(s.display)
            byID[p.id] = s
            return p
        }
        // 0.9.15: the rollback's uninstall is checked before any step
        // runs, so a refusal can't leave the reinstalls before it done and the rest
        // not (the step's own check below is the last look).
        if let uninstall = steps.first(where: { $0.kind == .rollbackUninstall }) {
            let env = Self.restoreCommand(uninstall, brew: brew, base: stepBase, askpass: askpass, foreign: foreign).environment
            if let refusal = Self.rollbackAutoremoveRefusal(environment: env, installation: installation,
                                                            resolve: resolve, read: read) {
                showBusyNotice(refusal, seconds: 20)
                return
            }
        }
        startCustomSession(.restore, packages: rows, intelbrewMode: detection.detected,
                           makeCommand: { p in
                               guard let s = byID[p.id] else {
                                   return QueuedCommand(executable: brew, arguments: ["--version"], environment: base, display: "brew --version")
                               }
                               return Self.restoreCommand(s, brew: brew, base: base, askpass: askpass, foreign: foreign)
                           },
                           chainKey: { p in byID[p.id].flatMap { $0.kind == .reinstall ? nil : $0.package } },
                           precondition: { p in
                               Self.restoreStepCheck(p, byID: byID, client: client, brew: brew, askpass: askpass,
                                                     foreign: foreign, files: files, replaced: replaced,
                                                     stepBase: stepBase, installation: installation,
                                                     resolve: resolve, read: read)
                           },
                           // Same live look immediately before every start of
                           // brew, including the first start after the dry run
                           // and every retry after a Homebrew lock wait.
                           launchCheck: { p in
                               Self.restoreStepCheck(p, byID: byID, client: client, brew: brew, askpass: askpass,
                                                     foreign: foreign, files: files, replaced: replaced,
                                                     stepBase: stepBase, installation: installation,
                                                     resolve: resolve, read: read)
                           },
                           // 0.9.15: and brew is asked, right before the uninstall, what it would also
                           // remove (`--dry-run`, the step's own environment): the proof above reads
                           // files, this is brew's own answer.
                           skipCheck: { p in
                               guard let s = byID[p.id] else { return nil }
                               let env = Self.restoreCommand(s, brew: brew, base: stepBase, askpass: askpass, foreign: foreign).environment
                               return Self.rollbackStepSkipCheck(s, brew: brew, runner: runner, env: env)
                           },
                           // 0.9.15: a failed reinstall
                           // cancels the rollback steps after it, so a
                           // restore never uninstalls while a package it
                           // was putting back is still missing.
                           failureCancels: { failed, later in
                               byID[failed.id]?.kind == .reinstall && byID[later.id].map { $0.kind != .reinstall } == true
                           })
        upgrade?.foreignAskpass = foreign
        if let session = upgrade, session.action == .restore, !session.isFinished {
            quittingMidRun = false
            session.rollbackChains = Self.rollbackChains(steps, items: session.items)
            session.onItemsChanged = { [weak self] s in self?.saveUnlinkedRollbacks(s) }
        }
    }

    /// The skip check of one restore step: only a rollback's uninstall has one.
    nonisolated static func rollbackStepSkipCheck(_ s: RestoreStep, brew: String, runner: CommandRunning,
                                                  env: [String: String]) -> CommandQueue.SkipCheck? {
        guard s.kind == .rollbackUninstall else { return nil }
        // Without a recorded keg the step is still asked about (under the name in its arguments).
        return rollbackDryRunSkip(arguments: s.arguments, name: s.keg?.name ?? (s.arguments.last.map { ($0 as NSString).lastPathComponent } ?? s.package), brew: brew, runner: runner, env: env)
    }

    /// A rollback's uninstall runs only when brew's own dry run lists nothing beyond
    /// the package: the restore sheet did not show anything else going. A skip
    /// (nothing uninstalled) says why.
    nonisolated static func rollbackDryRunSkip(arguments: [String], name: String, brew: String, runner: CommandRunning,
                                               env: [String: String]) -> CommandQueue.SkipCheck {
        {
            let dry = ["uninstall", "--dry-run"] + arguments.dropFirst()
            let answer = await uninstallDryRunAnswer(dry, witness: { lines in
                Self.wouldUninstall(lines, name: name, cask: false) || Self.wouldUninstall(lines, name: name, cask: true)
            }, brew: brew, runner: runner, env: env)
            switch answer {
            case .extras(let extras) where extras.isEmpty:
                return nil
            case .extras(let extras):
                let list = extras.joined(separator: ", ")
                return String(localized: "Skipped: Homebrew would also remove \(list), which the restore does not list, so the rollback's uninstall did not run and the package stays as it is.")
            case .tooOld:
                return String(localized: "Skipped: this Homebrew is too old (brew uninstall --dry-run needs Homebrew 7.0.13 or later), so Tankard can't tell what the rollback's uninstall would also remove, and it did not run.")
            case .needed(_, let by):
                return String(localized: "Skipped: \(name) is needed by \(by), so Homebrew won't uninstall the newer version, and the package stays as it is.")
            case .unreadable:
                return String(localized: "Skipped: Tankard could not ask Homebrew what the rollback's uninstall would also remove, so it did not run.")
            }
        }
    }

    /// The live check for one restore step: kegs, autoremove, and sudo.
    /// Used as both the queue precondition and the launch check, so a
    /// delayed retry after a lock wait cannot uninstall from a Cellar
    /// that changed while the step was waiting.
    nonisolated static func restoreStepCheck(_ p: Package, byID: [String: RestoreStep], client: BrewClient,
                                             brew: String, askpass: String?, foreign: ForeignAskpass?,
                                             files: @escaping @Sendable (BrewClient) -> [(String, [String: String])],
                                             replaced: (@Sendable () -> SelfBundleIdentity.State)?,
                                             stepBase: [String: String], installation: BrewInstallation,
                                             resolve: @escaping @Sendable (String) -> String?,
                                             read: @escaping @Sendable (String) -> BrewEnvFileRead)
        -> CommandQueue.Precondition? {
        guard let s = byID[p.id] else { return nil }
        let base = restorePrecondition(s, client: client, brew: brew, askpass: askpass,
                                       foreign: foreign, files: files, replaced: replaced)
        // 0.9.15: a rollback's `brew uninstall` is
        // started with HOMEBREW_NO_AUTOREMOVE=1, which a brew.env
        // line beats: it runs only when autoremove is sure to stay off.
        guard s.kind == .rollbackUninstall else { return base }
        let env = restoreCommand(s, brew: brew, base: stepBase, askpass: askpass, foreign: foreign).environment
        return {
            if let refusal = base?() { return refusal }
            return rollbackAutoremoveRefusal(environment: env, installation: installation,
                                             resolve: resolve, read: read)
        }
    }

    /// Overlay live Cellar kegs and the `opt` link onto the last refresh,
    /// so a confirmation made from a stale package list still sees kegs
    /// that appeared or disappeared since.
    nonisolated static func packagesWithLiveKegs(_ packages: [Package], client: BrewClient) -> [Package] {
        guard let listKegs = client.listKegs else { return packages }
        return packages.map { p in
            guard p.kind == .formula, let versions = listKegs(p.name) else { return p }
            var q = p
            q.installedVersions = versions
            if let linked = linkedKegVersion(p.name, versions: versions, client: client) {
                q.installedVersion = linked
            } else if !versions.contains(q.installedVersion), let newest = versions.max(by: { RollbackPolicy.isOlder($0, than: $1) }) {
                q.installedVersion = newest
            }
            return q
        }
    }

    /// The keg `opt/<name>` points at, when that keg is one of `versions`.
    nonisolated static func linkedKegVersion(_ name: String, versions: [String], client: BrewClient) -> String? {
        guard let kegIdentity = client.kegIdentity, let followedIdentity = client.followedIdentity else { return nil }
        let optLink = client.installation.prefix + "/opt/" + name
        guard let linked = followedIdentity(optLink) else { return nil }
        return versions.first { kegIdentity(client.kegPath(name, $0)) == linked }
    }

    /// A restore step's precondition: its keg check (a rollback's
    /// uninstall), and for a step that may run sudo, brew.env read again
    /// right before it starts (0.8.4, AdminPassword.refusal). nil: none.
    /// 0.9.12: one factory, for the restore sheet and its tests.
    nonisolated static func restorePrecondition(_ s: RestoreStep, client: BrewClient, brew: String, askpass: String?,
                                                foreign: ForeignAskpass?,
                                                files: @escaping @Sendable (BrewClient) -> [(String, [String: String])],
                                                replaced: (@Sendable () -> SelfBundleIdentity.State)? = nil)
        -> CommandQueue.Precondition? {
        let keg = kegCheck(s, client: client)
        guard AdminPassword.mayNeedSudo(s.arguments) else { return keg }
        // 0.8.4: brew.env read again right before the step.
        let env = restoreCommand(s, brew: brew, base: [:], askpass: askpass, foreign: foreign).environment
        return {
            if let refusal = keg?() { return refusal }
            let foreignNow = ForeignAskpass.detect(brewEnvFiles: files(client), own: askpass)
            if let refusal = AdminPassword.refusal(arguments: s.arguments, package: nil, environment: env, foreign: foreignNow) {
                return refusal
            }
            // 0.9.12: Tankard replaced itself while the restore ran: a cask
            // step is held (as in an upgrade run), not started.
            return AdminPassword.selfReplacedHold(holds: true, foreign: foreignNow, replaced: replaced,
                                                  alsoWhenUnreadable: false)
        }
    }

    /// For a rollback's uninstall: checked by the queue right before it
    /// runs, immediately before every start of brew, and again before
    /// every lock-wait retry. Fail-closed: anything the check cannot prove
    /// (no keg, no identity readers, an unreadable Cellar rack, a missing
    /// keg, the target as the only or active keg, an `opt` link that does
    /// not point at the version being removed, or a keg that would be
    /// linked instead of the restore target) refuses the uninstall so the
    /// version being restored stays.
    nonisolated static func kegCheck(_ step: RestoreStep, client: BrewClient) -> (@Sendable () -> String?)? {
        guard step.kind == .rollbackUninstall else { return nil }
        let name = step.keg?.name ?? RestorePlan.shortName(step.package)
        guard let keg = step.keg else {
            return {
                String(localized: "The uninstall of \(name) does not say which version to keep, so it was not run. \(name) stays installed as it is.")
            }
        }
        let path = client.kegPath(keg.name, keg.version)
        let stays = String(localized: "\(keg.name) stays installed as it is.")
        let kegIdentity = client.kegIdentity
        let followedIdentity = client.followedIdentity
        let listKegs = client.listKegs
        let removingVersion = step.removing
        let optLink = client.installation.prefix + "/opt/" + keg.name
        let removingPath = removingVersion.map { client.kegPath(keg.name, $0) }
        return {
            guard let kegIdentity, let followedIdentity, let listKegs else {
                return String(localized: "Can't read the Cellar, so the uninstall might remove \(keg.name) \(keg.version).") + " " + stays
            }
            guard let live = listKegs(keg.name) else {
                return String(localized: "Can't list the kegs of \(keg.name) in the Cellar, so the uninstall might remove \(keg.name) \(keg.version).") + " " + stays
            }
            guard let kept = kegIdentity(path) else {
                return String(localized: "\(keg.name) \(keg.version) is no longer in the Cellar (\(path) is gone or is not a keg folder; brew cleanup removed it).") + " " + stays
            }
            guard live.contains(keg.version) else {
                return String(localized: "\(keg.name) \(keg.version) is no longer in the Cellar (\(path) is gone or is not a keg folder; brew cleanup removed it).") + " " + stays
            }
            guard let removingVersion, let removingPath else {
                return String(localized: "The plan does not say which \(keg.name) version the uninstall removes.") + " " + stays
            }
            guard let going = kegIdentity(removingPath), going != kept, live.contains(removingVersion) else {
                return String(localized: "\(keg.name) \(removingVersion) is no longer in the Cellar (\(removingPath) is gone or is not a keg folder), so \(keg.name) \(keg.version) is the only version left.") + " " + stays
            }
            guard live.count >= 2 else {
                return String(localized: "\(keg.name) \(keg.version) is the only version left in the Cellar.") + " " + stays
            }
            guard let linked = followedIdentity(optLink) else {
                return String(localized: "Can't read where \(optLink) points, so the uninstall might remove \(keg.name) \(keg.version).") + " " + stays
            }
            guard linked == going else {
                let points = linked == kept
                    ? String(localized: "\(optLink) already points at \(keg.name) \(keg.version), the version being restored, so the uninstall might remove it.")
                    : String(localized: "\(optLink) points at a folder the plan did not show, so the uninstall might remove \(keg.name) \(keg.version).")
                return points + " " + stays
            }
            // `brew uninstall` removes the linked keg; `brew link` then
            // picks the newest keg left. That keg must be the restore target.
            let left = live.filter { $0 != removingVersion }
            let scheme = Dictionary(left.map { ($0, KegFiles.versionScheme(client.kegPath(keg.name, $0))) }, uniquingKeysWith: { a, _ in a })
            let newestLeft = left.max {
                let a = scheme[$0] ?? 0, b = scheme[$1] ?? 0
                return a == b ? RollbackPolicy.isOlder($0, than: $1) : a < b
            }
            guard newestLeft == keg.version else {
                let other = newestLeft ?? String(localized: "another version")
                return String(localized: "Another \(keg.name) keg (\(other)) is in the Cellar, so linking after the uninstall would not restore \(keg.name) \(keg.version).") + " " + stays
            }
            return nil
        }
    }
}
