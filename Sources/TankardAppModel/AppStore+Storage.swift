import Foundation
import TankardCore

// Homebrew ▸ Storage…. The model is in Storage.swift.

// MARK: the sheet

extension AppStore {
    /// Opens the sheet and measures. Closing it stops the measuring.
    public func openStorage() {
        guard report != nil, !storage.isShowing else { return }
        storage.isShowing = true
        storage.problem = nil
        measureStorage()
    }

    public func closeStorage() {
        storage.task?.cancel()
        if storage.isShowing { storage.isShowing = false }
        cancelKeptRemoval()
    }

    /// The sheet is gone (however it was closed).
    public func storageSheetClosed() {
        closeStorage()
        guard storage.opensCleanUp else { return }
        storage.opensCleanUp = false
        openCleanup()
    }

    /// Clean Up…: today's sheet and its preview, in place of this one.
    public func cleanUpFromStorage() {
        storage.opensCleanUp = true
        closeStorage()
    }

    /// A package was clicked: it is selected in Installed.
    public func showFromStorage(_ item: StorageItem) {
        guard let id = item.packageID else { return }
        closeStorage()
        showInInstalled(id)
    }

    private func storageMeter() -> StorageMeter? {
        guard let measure = deps.measureFolder, let client = try? resolvedClient(), let detection = report?.intelbrew else { return nil }
        let env = client.environment(for: detection)
        return StorageMeter(packages: packages, cellar: client.cellar, cachePath: { await client.cachePath(env: env) },
                            kept: deps.keptApps, safetyRoots: deps.appReplaceSafety?.roots ?? [], measure: measure)
    }

    private func measureStorage() {
        storage.task?.cancel()
        storage.isMeasuring = true
        storage.groups = []
        storage.cleanUp = .measuring
        storage.task = Task { [weak self] in
            await self?.readStorage()
            // A newer look, opened meanwhile, has its own end.
            if !Task.isCancelled || self?.storage.isShowing == false { self?.storage.isMeasuring = false }
        }
    }

    private func readStorage() async {
        if insights.sizes == nil, insights.sizesState != .running, let client = try? resolvedClient(), let detection = report?.intelbrew {
            insights.measureSizes(client: client, env: client.environment(for: detection))
        }
        async let estimate: Void = readCleanUpEstimate()
        await insights.waitForSizes()
        if !Task.isCancelled, let meter = storageMeter() {
            await withTaskGroup(of: StorageGroup?.self) { tasks in
                for kind in StorageGroup.Kind.allCases { tasks.addTask { try? await meter.group(kind) } }
                for await g in tasks { if let g, !Task.isCancelled { storage.set(g) } }
            }
        }
        await estimate
        storage.demoGroups.forEach(storage.set)
        if !Task.isCancelled { storage.sortGroups() }
    }

    /// `brew cleanup -n`, as the Clean Up sheet runs it.
    private func readCleanUpEstimate() async {
        guard let (cleanup, _) = cleanupStoreNow() else { return storage.cleanUp = .unknown }
        let cache = await cleanup.client.cachePath(env: cleanup.env)
        let run = try? await cleanup.client.cleanupDryRun(env: cleanup.dryRunEnvironment, cachePath: cache)
        guard !Task.isCancelled else { return }
        guard let (preview, code) = run, code == 0 || !preview.items.isEmpty else { return storage.cleanUp = .unknown }
        storage.cleanUp = preview.items.isEmpty ? .nothing : .frees(preview.totalBytes, oldStay: cleanup.keepPrevious)
    }
}

// MARK: removing a kept copy

extension AppStore {
    /// Asks first. Not while Homebrew is busy, or for a copy in use.
    public func requestKeptRemoval(_ item: StorageItem) {
        guard item.keptID != nil, item.refusal == nil, !isBusy, !storage.isRemoving else { return }
        storage.problem = nil
        storage.pendingRemoval = item
    }

    public func cancelKeptRemoval() {
        if storage.pendingRemoval != nil { storage.pendingRemoval = nil }
    }

    public func confirmKeptRemoval() async {
        guard let item = storage.pendingRemoval, let id = item.keptID, let kept = deps.keptApps, !storage.isRemoving else { return }
        storage.pendingRemoval = nil
        guard !isBusy else {
            storage.problem = Self.removalProblem(.refused(.inUse), item)
            return
        }
        storage.isRemoving = true
        defer { storage.isRemoving = false }
        let packageID = keptApps.copies.first { $0.id == id }?.record.packageID
        let recorded = packages.first { $0.id == packageID }?.installedVersion
        let outcome = await Task.detached(priority: .userInitiated) { kept.remove(id, recorded: recorded) }.value
        storage.problem = Self.removalProblem(outcome, item)
        // The launch or upgrade notice about it leads nowhere now.
        if let path = item.path, !FileManager.default.fileExists(atPath: path) { keptAppNotices.removeAll { $0.paths.contains(path) } }
        reloadKeptApps()
        await keptAppsTask?.value
        if storage.isShowing, let g = try? await storageMeter()?.group(.kept) { storage.set(g) }
    }

    public static func removalQuestion(_ item: StorageItem) -> String {
        String(localized: "Remove Tankard's copy of \(item.name) \(item.detail)?")
    }

    public static func removalWarning(_ item: StorageItem) -> String {
        item.appMissing
            ? String(localized: "\(item.name) isn't installed where this copy came from, so this may be the only one you have. It is deleted, not moved to the Trash.")
            : String(localized: "Restore Points can't put this version back afterwards. The installed app stays. The copy is deleted, not moved to the Trash.")
    }

    public static func refusalText(_ why: KeptApps.RemovalRefusal, name: String) -> String {
        switch why {
        case .inUse: return String(localized: "An upgrade or a Put Back is using this copy.")
        case .unfinishedPutBack: return String(localized: "Putting \(name) back was interrupted, and this copy may still be needed. Move the extra app next to it to the Trash first.")
        case .putBack: return String(localized: "\(name) was put back from this copy. Reinstall it first to get the newer version again.")
        case .gone: return String(localized: "This copy isn't there any more.")
        }
    }

    static func removalProblem(_ outcome: KeptApps.RemovalOutcome, _ item: StorageItem) -> String? {
        switch outcome {
        case .removed, .refused(.gone): return nil
        case .refused(let why): return String(localized: "The copy of \(item.name) wasn't removed.") + " " + refusalText(why, name: item.name)
        case .failed(let why): return String(localized: "The copy of \(item.name) wasn't removed: \(why)")
        case .partly(_, let why):
            return String(localized: "The copy of \(item.name) can't be put back any more, but some of its files couldn't be deleted (\(why)). Tankard tries again after the next refresh.")
        }
    }
}

// MARK: size over time

extension AppStore {
    /// An upgrade run ended in which brew ran. Its total is recorded once the
    /// list and the sizes have been read again.
    func noteUpgradeRunForStorage(automatic: Bool) {
        guard deps.measureFolder != nil else { return }
        storage.recording?.cancel()
        storage.recording = nil
        storage.pendingRun = .init(finished: deps.now(), automatic: automatic)
    }

    /// Asked after every status read and every size read.
    func recordStorageIfDue() {
        guard let run = storage.pendingRun, storage.recording == nil, !statusStale, !inventoryUnsettled, !isUpgrading,
              insights.sizesState == .idle, let sizes = insights.sizes, sizes.measuredAt >= run.finished else { return }
        let settling = keptAppsTask
        storage.recording = Task { [weak self] in
            // An older copy goes only when the upgrade is settled.
            await settling?.value
            // Not recorded: the next read tries again.
            defer { if let self, self.storage.pendingRun == run { self.storage.recording = nil } }
            guard let meter = self?.storageMeter() else { return }
            var groups: [StorageGroup] = []
            for kind in StorageGroup.Kind.allCases {
                guard let g = try? await meter.group(kind) else { return }
                groups.append(g)
            }
            // Another run began: its own total comes after it.
            guard let self, !Task.isCancelled, self.storage.pendingRun == run, !self.isUpgrading else { return }
            let total = StorageMeter.total(groups)
            self.storage.history.record(StorageRecord(id: run.id, date: run.finished, bytes: total.bytes, automatic: run.automatic, partial: total.partial))
            self.storage.pendingRun = nil
            self.storage.recording = nil
        }
    }
}
