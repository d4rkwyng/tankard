import Foundation
import TankardCore

// 0.9.10: remote-session-safe upgrades, the store's side (RemoteSafe.swift
// holds the rules). See docs/architecture.md, "Remote-safe upgrades".

/// The real `open -b`.
enum RemoteSafeLive {
    /// Starts the app by bundle id. True when `open` exited 0.
    static func open(bundleID: String) async -> Bool {
        await Task.detached {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            p.arguments = ["-b", bundleID]
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            do { try p.run() } catch { return false }
            p.waitUntilExit()
            return p.terminationStatus == 0
        }.value
    }
}

extension AppStore {
    /// Who is connected, and how the settings classify casks, now. The probe
    /// is `netstat`, run when a plan or a run is built (never at launch, no
    /// polling); one reading serves calls within `remoteProbeTTL`.
    func remotePolicyNow() -> RemotePolicy {
        let remote = remoteReading?.1 ?? .none
        return RemotePolicy(remote: remote, userTokens: insights.settings.connectionCriticalTokens,
                            guiSession: deps.guiSession())
    }

    /// Fresh plan reading. The probe runs off the main actor.
    public func refreshRemotePolicy() async {
        let now = deps.now()
        if let (at, _) = remoteReading, now.timeIntervalSince(at) < deps.remoteProbeTTL { return }
        let probe = deps.remoteProbe
        // An unreadable probe is "not remote": it never blocks an upgrade.
        let remote = await OffPool.run { probe() } ?? .none
        remoteReading = (deps.now(), remote)
    }

    /// 0.9.16: the policy a Restart acts on. The FULL reading (an SSH peer
    /// counts, unlike the console-filtered plan policy), and a reading that
    /// can't be taken counts as remote for connection-critical casks.
    func restartPolicyNow() -> RemotePolicy {
        let remote = restartRemoteReading?.1 ?? RemoteSessionProbe.restartGuard(nil)
        return RemotePolicy(remote: remote, userTokens: insights.settings.connectionCriticalTokens,
                            guiSession: deps.guiSession())
    }

    /// Fresh Restart reading. The probe runs off the main actor.
    public func refreshRestartPolicy() async {
        let now = deps.now()
        if let (at, _) = restartRemoteReading, now.timeIntervalSince(at) < deps.remoteProbeTTL { return }
        let probe = deps.autoRemoteProbe
        let remote = RemoteSessionProbe.restartGuard(await OffPool.run { probe() })
        restartRemoteReading = (deps.now(), remote)
    }

    /// The plan page's rows and remote lists for `targets`.
    /// `upgradeAll`: whether apps set to Skip leave while they are open; by
    /// default whatever isn't an explicit selection.
    func makeUpgradePlan(_ targets: [Package], explicit: Bool, upgradeAll: Bool? = nil) -> UpgradePlan {
        let policy = remotePolicyNow()
        var safe: [Package] = [], deferred: [Package] = [], left: [Package] = [], leftRunnable: [Package] = []
        var run: [Package], openSkipped: [Package] = []
        if explicit {
            let split = RemoteUpgrade.splitExplicit(targets, policy: policy)
            (run, safe, deferred) = (split.run, split.safe, split.deferred)
        } else {
            let filtered = RemoteUpgrade.filterUpgradeAll(targets, policy: policy)
            (run, left) = (filtered.kept, filtered.leftOut)
            leftRunnable = left.filter { policy.effectiveClass($0) == .a }
        }
        if upgradeAll ?? !explicit {
            openSkipped = run.filter(skippedWhileOpen)
            let ids = Set(openSkipped.map(\.id))
            run.removeAll { ids.contains($0.id) }
        }
        var plan = UpgradePlan(packages: run, classifier: deps.classifier, among: packages)
        plan.openSkipped = openSkipped
        plan.remoteSafe = safe
        plan.remoteDeferred = deferred
        plan.remoteLeftOut = left
        plan.remoteLeftOutRunnable = leftRunnable
        plan.remoteExplicit = explicit
        // Upgrade All is the only plan that later drops a newly skipped or
        // self-update-held package. The baseline is every target at open,
        // including ones this split left out or deferred.
        plan.isUpgradeAll = explicit == false
        plan.skippedWhenOpened = Set(targets.filter { $0.versionSkipped == true }.map(\.id))
        plan.heldWhenOpened = Set(targets.filter { $0.selfUpdateHeld == true }.map(\.id))
        plan.waitingWhenOpened = Set(targets.filter { $0.waitingUntil != nil }.map(\.id))
        return plan
    }

    /// 0.9.11: Confirm's own look at the session. The plan was split when the
    /// sheet opened; someone may have connected (or left) since. Takes a fresh
    /// reading (never the reused one) and splits the same targets the same
    /// way `makeUpgradePlan` did. Returns the plan to show instead when the
    /// split differs (nothing runs; the page shows the same remote wording as
    /// the original split), nil when it still holds.
    func resplitPlanForRemote(_ plan: UpgradePlan) async -> UpgradePlan? {
        remoteReading = nil
        await refreshRemotePolicy()
        let targets = plan.rows.map(\.package) + plan.remoteDeferred + plan.remoteLeftOut
        var fresh = makeUpgradePlan(targets, explicit: plan.remoteExplicit, upgradeAll: plan.isUpgradeAll)
        let openedSince = !fresh.openSkipped.isEmpty
        // Left out once is left out of this plan, open or not by now.
        fresh.openSkipped = plan.openSkipped + fresh.openSkipped
        func ids(_ ps: [Package]) -> Set<Package.ID> { Set(ps.map(\.id)) }
        guard ids(fresh.rows.map(\.package)) != ids(plan.rows.map(\.package))
            || ids(fresh.remoteSafe) != ids(plan.remoteSafe)
            || ids(fresh.remoteDeferred) != ids(plan.remoteDeferred)
            || ids(fresh.remoteLeftOut) != ids(plan.remoteLeftOut)
            || ids(fresh.remoteLeftOutRunnable) != ids(plan.remoteLeftOutRunnable) else { return nil }
        fresh.id = plan.id
        fresh.skipCompiling = plan.skipCompiling
        fresh.confirmedLeftOut = plan.confirmedLeftOut
        fresh.hiddenIDs = plan.hiddenIDs
        fresh.changedNote = openedSince ? UpgradePlan.openedMeanwhileNote : plan.changedNote
        // makeUpgradePlan just read the flags on these packages. A skip that
        // was cleared since open is not a new baseline, and an App Management
        // plan stays not-Upgrade-All even though remoteExplicit is false.
        fresh.isUpgradeAll = plan.isUpgradeAll
        fresh.skippedWhenOpened = plan.skippedWhenOpened
        fresh.heldWhenOpened = plan.heldWhenOpened
        fresh.waitingWhenOpened = plan.waitingWhenOpened
        fresh.runningApps = runningCaskApps(fresh.rows.map(\.package))
        noteAppsThatStayOpen(&fresh)
        return fresh
    }

    /// A run that waited after Confirm (the App Management check or page):
    /// someone may have connected meanwhile. When it would now touch a
    /// connection-critical cask the plan didn't name, the plan shows again,
    /// split for the session, and nothing runs until the next Confirm.
    /// Reads `remoteReading`; the caller takes a fresh one.
    func remoteSplitStillHolds(_ requested: [Package], origin: PlanOrigin) -> Bool {
        let policy = remotePolicyNow()
        guard policy.isRemote,
              requested.contains(where: { policy.effectiveClass($0) != nil && !origin.remoteNamed.contains($0.id) }) else { return true }
        let now = Dictionary(packages.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var fresh = makeUpgradePlan(requested.compactMap { now[$0.id] }.filter(\.isManualUpgradeTarget),
                                    explicit: !origin.isUpgradeAll)
        fresh.skippedWhenOpened = origin.skippedWhenOpened
        fresh.heldWhenOpened = origin.heldWhenOpened
        fresh.waitingWhenOpened = origin.waitingWhenOpened
        fresh.runningApps = runningCaskApps(fresh.rows.map(\.package))
        noteAppsThatStayOpen(&fresh)
        upgradePlan = fresh
        showUpgradeSheet = true
        return false
    }

    /// What a run may start: while remote, class B casks never do (the plan
    /// offered them "Upgrade when at this Mac"); the status bar says why.
    func withoutRemoteBlocked(_ action: SessionAction, _ targets: [Package], policy: RemotePolicy) -> [Package] {
        guard action == .upgrade, policy.isRemote else { return targets }
        let split = RemoteUpgrade.splitExplicit(targets, policy: policy)
        if !split.deferred.isEmpty {
            showBusyNotice(RemoteUpgrade.classBNote(split.deferred.map(\.name)), seconds: 12)
        }
        return split.run
    }

    // MARK: Upgrade when at this Mac

    /// The plan page's "Upgrade when at this Mac": the class B casks wait
    /// until the user brings Tankard forward at this Mac (see
    /// `appDidBecomeActive`). Nothing else offers or starts them.
    public func deferUpgradesUntilLocal(_ packages: [Package]) {
        for p in packages { deferredUpgrades[p.id] = p.name }
        upgradePlan = nil
        showUpgradeSheet = false
        guard !packages.isEmpty else { return }
        showBusyNotice(RemoteUpgrade.deferredNotice(packages.map(\.name)), seconds: 12)
    }

    /// Shows the plan for the deferred casks, if nobody is connected
    /// remotely right now. The caller is `appDidBecomeActive` only (a
    /// background status read must never come here: an upgrade that stops a
    /// connection's service may not start unasked). The remote check is a
    /// fresh netstat reading, not a reused one. While remote, or while a
    /// sheet or a run is in the way, or while a new run is blocked, nothing
    /// is shown and the casks stay deferred. When the plan is shown, the
    /// casks leave the waiting list, the sheet always opens (confirmation is
    /// forced, whatever the password and running-app state), and nothing
    /// runs until Confirm. Cancel leaves them cleared: they were offered
    /// once, and Upgrade offers them again like any outdated cask.
    func offerDeferredUpgradesIfLocal() async {
        guard !deferredUpgrades.isEmpty, !isSheetPresented, !isUpgrading, !progressPanelHoldsActivity else { return }
        remoteReading = nil
        await refreshRemotePolicy()
        guard !remotePolicyNow().isRemote else { return }
        let ids = Set(deferredUpgrades.keys)
        let packages = self.packages.filter { ids.contains($0.id) && $0.isManualUpgradeTarget }
        guard !packages.isEmpty else { deferredUpgrades = [:]; return }
        await requestUpgradeInActivity(packages, forceConfirmation: true)
        // Only a plan that is up ends the wait; a blocked or stale-list
        // request leaves the casks deferred for the next time Tankard comes forward.
        if showUpgradeSheet, upgradePlan != nil { deferredUpgrades = [:] }
    }

    /// Whether a look at the deferred casks is due: never looked, or at
    /// least `gap` since the last one. Pure, so the debounce is testable.
    nonisolated static func activationOfferDue(last: Date?, now: Date, gap: TimeInterval) -> Bool {
        guard let last else { return true }
        return now.timeIntervalSince(last) >= gap
    }

    /// The app came forward: the only place the deferred casks are offered.
    /// With casks waiting, at most once per `activationOfferGap`, it looks
    /// at the remote state afresh; if someone is still connected remotely it
    /// offers nothing and they stay deferred, otherwise it shows their plan
    /// sheet (always, and nothing runs until Confirm). With nothing waiting
    /// it does nothing, so there is no `netstat` at launch or on every
    /// switch to the app.
    public func appDidBecomeActive() async {
        // No list yet (just launched): not a look, and nothing to conclude from.
        guard !deferredUpgrades.isEmpty, report != nil else { return }
        let now = deps.now()
        guard Self.activationOfferDue(last: lastActivationOffer, now: now, gap: deps.activationOfferGap) else { return }
        lastActivationOffer = now
        await offerDeferredUpgradesIfLocal()
    }

    // MARK: reopen safety net

    /// When a run that had a connection-critical app open ends, look for the
    /// app (by bundle id) for about 15 s; if it isn't running, `open -b` it
    /// and say so in the finished sheet. If that fails, say which app and
    /// what to do. Covers a cancelled or timed-out password dialog after
    /// brew had already quit the app.
    func startReopenWatch(_ session: UpgradeSession) {
        guard let targets = reopenTargets.removeValue(forKey: session.id), !targets.isEmpty else { return }
        let deps = self.deps
        reopenWatchTask = Task { @MainActor [weak self, weak session] in
            for target in targets {
                guard let self else { return }
                let outcome = await ReopenWatch.run(
                    target, grace: deps.reopenGrace, poll: deps.reopenPoll, verify: deps.reopenVerify,
                    isRunning: { id in self.autoUpdate.conditions.runningApps().contains { $0.bundleID == id } },
                    reopen: deps.reopenApp, sleep: { try? await Task.sleep(for: $0) })
                self.reopenOutcomes[target.packageID] = outcome
                switch outcome {
                case .running: continue
                case .reopened:
                    let text = RemoteUpgrade.reopenedNote(target.appName)
                    session?.addNote(text)
                    self.showBusyNotice(text, seconds: 12)
                case .failed:
                    let text = RemoteUpgrade.reopenFailedNote(target.appName)
                    session?.addNote(text)
                    self.showBusyNotice(text, seconds: 60)
                }
            }
        }
    }

    // MARK: stale running app (0.9.16)

    /// Whether this cask's app or system extension is still the old one.
    /// nil: nothing to say (not running, current, or unknown).
    func staleUpgradeMark(_ package: Package) async -> StaleUpgradeMark? {
        await staleReading(package).mark
    }

    /// One look at a cask: the mark, and whether any running process matched
    /// the cask by the stale check's own rule. `cache` keeps the bundle read
    /// across the passes of one restart: the files on disk do not change
    /// between them.
    func staleReading(_ package: Package, cache: RestartFactsCache? = nil) async -> StaleReading {
        var running = autoUpdate.conditions.runningApps()
        let paths = Set((package.appPaths ?? []).map { ($0 as NSString).standardizingPath })
        let ids = package.quitBundleIDs ?? []
        // Only this cask's processes, and only the pids we hold. A pkg cask
        // (tailscale-app) has no appPaths: the running app's own path stands in.
        var extra: [String] = []
        var matched = false
        let read = deps.loadedVersion
        for i in running.indices where StaleRunningApp.matches(running[i], paths: paths, quitBundleIDs: ids) {
            matched = true
            if running[i].loadedVersion == nil, let pid = running[i].pid, pid > 0 {
                // lsappinfo runs for seconds at worst: not on the main actor, not on the cooperative pool.
                running[i].loadedVersion = await OffPool.run { read(pid) }
            }
            if let path = running[i].path, !paths.contains((path as NSString).standardizingPath) { extra.append(path) }
        }
        var withPaths = package
        withPaths.appPaths = Array(Set((package.appPaths ?? []) + extra))
        let target = withPaths
        let key = (target.appPaths ?? []).sorted()
        let bundles: [InstalledBundleFacts]
        if let cache, let hit = cache.bundles, cache.key == key {
            bundles = hit
        } else {
            let facts = deps.bundleFacts
            bundles = await OffPool.run { facts(target) }
            cache?.key = key
            cache?.bundles = bundles
        }
        let extensions = await deps.systemExtensionList()
        return StaleReading(mark: StaleUpgrade.mark(package: package, running: running, bundles: bundles, extensions: extensions),
                            matched: matched)
    }

    /// What the finished sheet offers for this step. Reads the remote
    /// session the way a plan does (the click itself reads it again).
    public func restartOffer(for item: UpgradeSession.Item) async -> RestartOffer {
        guard let session = upgrade else { return .none }
        await refreshRestartPolicy()
        let name = session.restartName(for: item.id) ?? StaleRunningApp.displayName(item.package)
        return RestartOffer.offer(appName: name, package: item.package, policy: restartPolicyNow(),
                                  needsRestart: session.needsRestart.contains(item.id))
    }

    /// Quit the old process the way Quit does, then open it again.
    /// A remote session at click time refuses a connection-critical cask
    /// and leaves it running. A quit that does not happen within
    /// `restartTimeout` leaves the app running and keeps the marker.
    public func restartStaleApp(_ id: UUID) async {
        guard let session = upgrade, session.needsRestart.contains(id),
              let item = session.items.first(where: { $0.id == id }) else { return }
        let name = session.restartName(for: id) ?? StaleRunningApp.displayName(item.package)
        let package = item.package
        // Click time, not the reading the sheet was built with.
        remoteReading = nil
        restartRemoteReading = nil
        await refreshRestartPolicy()
        let offer = RestartOffer.offer(appName: name, package: package, policy: restartPolicyNow(), needsRestart: true)
        if case .remote(let text) = offer {
            session.setRestartNote(text, for: id)
            return
        }
        guard case .button = offer else { return }
        let bundleID = session.restartBundleID(for: id)
        let cache = RestartFactsCache()
        // The sentence the last stale answer carried: the app, or only its system extension.
        var staleNote: String?
        let outcome = await AppRestart.run(
            requestQuit: { [weak self] in
                guard let self else { return }
                let running = self.autoUpdate.conditions.runningApps()
                for app in AutoUpdateSafeMode.matchingRunningApps(package, running: running) {
                    self.autoUpdate.conditions.requestQuit(app)
                }
            },
            isRunning: { [weak self] in
                guard let self else { return false }
                return !AutoUpdateSafeMode.matchingRunningApps(package, running: self.autoUpdate.conditions.runningApps()).isEmpty
            },
            reopen: { [deps] in
                guard let bundleID, !bundleID.isEmpty else { return false }
                return await deps.reopenApp(bundleID)
            },
            recheck: { [weak self] in
                guard let self else { return .unverified }
                let reading = await self.staleReading(package, cache: cache)
                // Running by the quit check but found by no process this check can read: unknown, never current.
                guard reading.matched else { return .unverified }
                guard let mark = reading.mark else { return .current }
                if mark.stale {
                    staleNote = mark.note
                    return .stale
                }
                return mark.unverified ? .unverified : .current
            },
            sleep: { try? await Task.sleep(for: $0) },
            timeout: deps.restartTimeout,
            poll: deps.restartPoll,
            recheckWindow: deps.restartRecheckWindow)
        switch outcome {
        case .restarted:
            session.clearNeedsRestart(id)
            session.setRestartNote(RestartCopy.restarted(name), for: id)
        case .didntQuit:
            session.setRestartNote(RestartCopy.didntQuit(name), for: id)
        case .reopenFailed:
            session.setRestartNote(RemoteUpgrade.reopenFailedNote(name), for: id)
        case .stillStale:
            session.setRestartNote(staleNote.flatMap { $0.isEmpty ? nil : $0 } ?? RestartCopy.stillRunning(name), for: id)
        case .unverified:
            session.setRestartNote(RestartCopy.cantCheck(name), for: id)
        case .notRunning:
            session.setRestartNote(RestartCopy.notRunning(name), for: id)
        case .cancelled:
            break
        }
    }
}

/// What one stale check found: the mark, and whether a running process matched the cask.
struct StaleReading {
    var mark: StaleUpgradeMark?
    var matched: Bool
}

/// The installed bundle's facts, read once for a restart's passes.
@MainActor
final class RestartFactsCache {
    var key: [String] = []
    var bundles: [InstalledBundleFacts]?
}
