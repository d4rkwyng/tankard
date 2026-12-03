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
        let now = deps.now()
        let remote: RemoteSession
        if let (at, seen) = remoteReading, now.timeIntervalSince(at) < deps.remoteProbeTTL {
            remote = seen
        } else {
            // An unreadable probe is "not remote": it never blocks an upgrade.
            remote = deps.remoteProbe() ?? .none
            remoteReading = (now, remote)
        }
        return RemotePolicy(remote: remote, userTokens: insights.settings.connectionCriticalTokens,
                            guiSession: deps.guiSession())
    }

    /// The plan page's rows and remote lists for `targets`.
    func makeUpgradePlan(_ targets: [Package], explicit: Bool) -> UpgradePlan {
        let policy = remotePolicyNow()
        var safe: [Package] = [], deferred: [Package] = [], left: [Package] = []
        let run: [Package]
        if explicit {
            let split = RemoteUpgrade.splitExplicit(targets, policy: policy)
            (run, safe, deferred) = (split.run, split.safe, split.deferred)
        } else {
            let filtered = RemoteUpgrade.filterUpgradeAll(targets, policy: policy)
            (run, left) = (filtered.kept, filtered.leftOut)
        }
        var plan = UpgradePlan(packages: run, classifier: deps.classifier)
        plan.remoteSafe = safe
        plan.remoteDeferred = deferred
        plan.remoteLeftOut = left
        return plan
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
    /// until the session isn't remote, then are offered as a plan.
    public func deferUpgradesUntilLocal(_ packages: [Package]) {
        for p in packages { deferredUpgrades[p.id] = p.name }
        upgradePlan = nil
        showUpgradeSheet = false
        guard !packages.isEmpty else { return }
        showBusyNotice(RemoteUpgrade.deferredNotice(packages.map(\.name)), seconds: 12)
    }

    /// Called after a status read and when the app comes forward: when
    /// nobody is connected remotely any more, the deferred casks are offered
    /// as a plan (they still ask to be started).
    public func offerDeferredUpgradesIfLocal() {
        guard !deferredUpgrades.isEmpty, !remotePolicyNow().isRemote, !isSheetPresented, !isUpgrading else { return }
        let ids = Set(deferredUpgrades.keys)
        deferredUpgrades = [:]
        let packages = self.packages.filter { ids.contains($0.id) && $0.isManualUpgradeTarget }
        guard !packages.isEmpty else { return }
        requestUpgrade(packages)
    }

    /// Whether a look at the deferred casks is due: never looked, or at
    /// least `gap` since the last one. Pure, so the debounce is testable.
    nonisolated static func activationOfferDue(last: Date?, now: Date, gap: TimeInterval) -> Bool {
        guard let last else { return true }
        return now.timeIntervalSince(last) >= gap
    }

    /// The app came forward (the user is back at this Mac). With casks
    /// waiting, at most once per `activationOfferGap`, offer them if nobody
    /// is connected remotely now. With nothing waiting it does nothing, so
    /// there is no `netstat` at launch or on every switch to the app.
    public func appDidBecomeActive() {
        guard !deferredUpgrades.isEmpty else { return }
        let now = deps.now()
        guard Self.activationOfferDue(last: lastActivationOffer, now: now, gap: deps.activationOfferGap) else { return }
        lastActivationOffer = now
        offerDeferredUpgradesIfLocal()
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
}
