import Foundation
import TankardCore

// v0.4 (part B): the store's side of the insights. Kept out of
// AppStore.swift so that file only gains the hooks.

extension AppStore {
    func wireInsights() {
        insights.installedPackages = { [weak self] in self?.report?.packages }
        insights.onUpdate = { [weak self] in self?.applyInsights() }
        insights.settings.onChange = { [weak self] change in
            guard let self else { return }
            switch change {
            case .selfUpdating:
                self.applyInsights()
                // Turned on: ask brew (`brew outdated --greedy`). Off needs no brew.
                // 0.9.4 (bug hunt R3): also while the launch's first read
                // runs with no report yet (no cache): it decided without
                // the list, and the follow-up was skipped on `report == nil`.
                if self.insights.settings.includeSelfUpdatingApps, self.report != nil || self.isRefreshing {
                    self.greedyFollowUp = Task { await self.refreshForGreedyList() }
                }
            case .notifyVulnerabilities:
                if self.insights.settings.notifyNewVulnerabilities { self.insights.noticeTurnedOn() }
            case .other:
                break
            }
        }
    }

    /// Lays the latest insights over the report on screen. 0.9.4 (review):
    /// then prunes a multi-selection to the rows still shown, as a refresh
    /// does (a scan that clears a selected row's vulnerability hides it
    /// from Vulnerable; its upgrade must leave the batch with it).
    func applyInsights() {
        if let r = report { report = insights.decorate(r) }
        reconcileSelectionWithVisibleRows()
        recordStorageIfDue()
    }

    /// Starts the background reads for this brew (sizes; the vulnerability
    /// scan when that setting is on).
    ///
    /// `measureSizes` false: the caller already started `brew info --sizes`
    /// (0.8: beside the status read) or nothing changed on disk.
    func startInsights(force: Bool, measureSizes: Bool = true) {
        guard let client = try? resolvedClient(), let detection = report?.intelbrew else { return }
        let env = client.environment(for: detection)
        insights.refresh(client: client, env: env, force: force, formulae: formulaCount,
                         measureSizes: measureSizes)
        // 0.8.8 (gauntlet 3, B10): sizes measured before packages the list
        // now has (installed in Terminal since): measure again, once, so
        // their Size isn't "–" until the next Refresh (~130 rows were).
        if insights.sizesState != .running, let report, Self.sizesIncomplete(report: report, sizes: insights.sizes) {
            insights.measureSizes(client: client, env: env)
        }
    }

    /// 0.8.8: the sizes are older than the list and miss some of its
    /// (readable) packages. Once measured after the list, never again for
    /// it (a package brew gives no size for doesn't cause a loop).
    nonisolated static func sizesIncomplete(report: StatusReport, sizes: DiskSizes?) -> Bool {
        guard let sizes, sizes.measuredAt < report.generatedAt else { return false }
        return report.packages.contains { $0.unreadable == nil && sizes.bytes(for: $0) == nil }
    }

    /// Tankard is about to exit: ends the background reads it started, and
    /// nothing that changes packages (the queue is the quit guard's).
    public func stopBackgroundReadsForQuit() {
        insights.stopForQuit()
        storage.stop()
    }

    /// "Scan now": `brew vulns --json`, whatever the setting.
    public func scanVulnerabilitiesNow() {
        guard insights.scanState != .running else { return }
        guard let client = try? resolvedClient(), let detection = report?.intelbrew else { return }
        insights.scanVulnerabilities(client: client, env: client.environment(for: detection), formulae: formulaCount)
    }

    /// With "Include self-updating apps" on: `brew outdated --greedy`, run
    /// beside the status read (0.8; it was run after it).
    nonisolated static func readGreedy(_ client: BrewClient, env: [String: String]) async -> GreedyRead {
        do {
            let (list, code) = try await client.greedyOutdatedCasksChecked(env: env)
            return GreedyRead(result: .success(list), exitedCleanly: code == 0)
        } catch {
            return GreedyRead(result: .failure(error), exitedCleanly: false)
        }
    }

    /// One `brew outdated --greedy` answer. Its list is used even when brew
    /// exited non-zero (as before); only skip pruning needs `exitedCleanly`.
    struct GreedyRead: Sendable {
        var result: Result<BrewOutdatedJSON, Error>
        var exitedCleanly: Bool
    }

    /// The casks `brew outdated --greedy` adds (nil: the setting is off).
    /// A failure keeps brew's normal list and says so.
    nonisolated static func markSelfUpdating(_ report: StatusReport, greedy: Result<BrewOutdatedJSON, Error>?) -> StatusReport {
        guard let greedy, report.packages.contains(where: { $0.kind == .cask }) else { return report }
        switch greedy {
        case .success(let g):
            return SelfUpdatingCasks.mark(report, greedy: g)
        case .failure(let error):
            var r = report
            r.warnings.append(CredentialMask.text(String(localized: "Self-updating apps not checked: \(String(describing: error))")))
            return r
        }
    }

    /// "Upgrade vulnerable packages": the vulnerable ones with an upgrade,
    /// through the normal upgrade path (plan sheet, queue), held ones left out.
    public var vulnerableUpgradeTargets: [Package] {
        VulnerabilityUpgrades.targets(packages, isHeld: insights.isHeld)
    }

    public func upgradeVulnerable() async {
        await requestUpgrade(vulnerableUpgradeTargets)
    }

    /// Total size of everything installed (nil before brew answered).
    public var totalDiskBytes: Int64? { insights.totalBytes(packages) }

    /// After a run: the caveats of what it installed or upgraded, once.
    func offerPostInstallNotes(for session: UpgradeSession) {
        // 0.8.8: not while quitting (a sheet would block the quit).
        guard !terminating else { return }
        let changed = session.items.filter { $0.state == .done }.map(\.package.id)
        let notes = PostInstallNotes.make(action: session.action, changedIDs: changed, packages: packages,
                                          prefix: report?.host.prefix)
        // 0.8.5 (review): a progress-panel run keeps them for its panel, even
        // hidden (the panel shows them when the run is closed).
        insights.offer(notes, sheetOpen: showUpgradeSheet || (runHome == .progressPanel && upgrade === session))
    }

    /// The menu-bar notice's "Show": the Vulnerable list, marked as seen.
    public func showVulnerable() {
        tab = .installed
        search = ""
        filter = .vulnerable
        insights.markVulnerabilitiesSeen()
    }

    /// 0.5: the menu-bar panel's "and N more…": the Upgrades list. Only a
    /// real change is written, so a click on an already-shown list
    /// invalidates nothing.
    public func showUpgrades() {
        if tab != .installed { tab = .installed }
        if !search.isEmpty { search = "" }
        if filter != .upgrades { filter = .upgrades }
    }
}
