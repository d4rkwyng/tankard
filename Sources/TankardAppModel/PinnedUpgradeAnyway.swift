import Foundation
import TankardCore

extension AppStore {
    static let pinnedUpgradeRestoreKey = "pinnedUpgradeRestore"

    /// Opens the Upgrade Anyway confirmation for one pinned package.
    public func requestPinnedUpgradeAnyway(_ p: Package) {
        guard PinnedUpgradeAnyway.visible(for: p, store: self) else { return }
        guard !windowBrewActionsBlocked, !isBusy else { return }
        pinnedUpgradeConfirmation = packages.first { $0.id == p.id } ?? p
    }

    public func cancelPinnedUpgradeAnyway() {
        pinnedUpgradeConfirmation = nil
    }

    /// Confirmed: unpin, run the normal upgrade, then pin again.
    public func confirmPinnedUpgradeAnyway() {
        guard let p = pinnedUpgradeConfirmation else { return }
        pinnedUpgradeConfirmation = nil
        Task { await executePinnedUpgradeAnyway(p) }
    }

    /// Retry of a one-shot pinned upgrade: the package was pinned again
    /// after the failed run, so the normal Upgrade path would skip it.
    func retryPinnedUpgradeAnyway(_ p: Package) {
        Task { await executePinnedUpgradeAnyway(p) }
    }

    func executePinnedUpgradeAnyway(_ captured: Package) async {
        guard !terminating else { return }
        if refuseIfAccountCannotMutate() { return }
        let p = packages.first { $0.id == captured.id } ?? captured
        guard PinnedUpgradeAnyway.offered(for: p) else { return }
        if sudoOperationsBlocked && AdminPassword.required(p) {
            error = StoreError(title: AccountRunabilityCopy.sudoBlockedTitle,
                               detail: AccountRunabilityCopy.sudoBlockedDetail)
            return
        }
        let args = PinCommands.arguments(pin: false, for: p)
        guard let r = await runQuick(args) else { return }
        markStatusStale()
        await refreshAfterChange()
        if r.failed {
            error = Self.quickError(verb: String(localized: "Unpin"), name: p.name, args: args, result: r)
            return
        }
        guard let now = packages.first(where: { $0.id == p.id }), !now.pinned else {
            error = StoreError(title: String(localized: "Unpin \(p.name) failed (exit \(r.exitCode))"),
                               detail: String(localized: "Homebrew still lists \(p.name) as pinned, so it was not upgraded."),
                               terminalCommand: PinCommands.display(pin: false, for: p))
            return
        }
        rememberPendingPinRestore(now.id)
        lastPinnedAnywayID = now.id
        await requestUpgrade([now])
        if statusStale {
            await refreshAfterChange()
            if let again = packages.first(where: { $0.id == now.id }), !again.pinned, again.upgradeAvailable {
                await requestUpgrade([again])
            }
        }
        await settlePinnedUpgradeIfIdle()
    }

    /// After the upgrade path stops without a running session, pin again.
    func settlePinnedUpgradeIfIdle() async {
        guard pendingPinRestoreID != nil else { return }
        if upgradePlan != nil || appManagementPrompt != nil || appManagementGrantCheck != nil { return }
        if interruptedRun != nil { return }
        if let u = upgrade, !u.isFinished { return }
        if isUpgrading { return }
        await restorePendingPin()
    }

    func rememberPendingPinRestore(_ id: Package.ID) {
        pendingPinRestoreID = id
        settings.defaults.set(id, forKey: Self.pinnedUpgradeRestoreKey)
    }

    func clearPendingPinRestore() {
        pendingPinRestoreID = nil
        settings.defaults.removeObject(forKey: Self.pinnedUpgradeRestoreKey)
    }

    func loadPendingPinRestore() {
        pendingPinRestoreID = settings.defaults.string(forKey: Self.pinnedUpgradeRestoreKey)
    }

    /// Pins the package Upgrade Anyway unpinned, including after a failed
    /// or stopped upgrade. A failure is shown in the result and in `error`.
    func restorePendingPin() async {
        guard let id = pendingPinRestoreID else { return }
        guard !isUpgrading, quickAction == nil, !homebrewMutationsBlocked else { return }
        if upgradePlan != nil || appManagementPrompt != nil || appManagementGrantCheck != nil { return }
        if interruptedRun != nil { return }
        guard let p = packages.first(where: { $0.id == id }) else {
            clearPendingPinRestore()
            return
        }
        if p.pinned {
            clearPendingPinRestore()
            return
        }
        let args = PinCommands.arguments(pin: true, for: p)
        guard let r = await runQuick(args) else {
            notePinRestoreFailed(p, detail: String(localized: "The pin command didn't start. Pin \(p.name) so Upgrade All and automatic updates leave it out."))
            return
        }
        markStatusStale()
        await refreshAfterChange()
        let pinnedNow = packages.first(where: { $0.id == id })?.pinned == true
        if r.failed || !pinnedNow {
            let tail = r.lines.suffix(6).joined(separator: "\n")
            let detail = r.failed
                ? (tail.isEmpty
                   ? String(localized: "Pin \(p.name) again so Upgrade All and automatic updates leave it out.")
                   : tail)
                : String(localized: "Homebrew still lists \(p.name) as unpinned. Pin it so Upgrade All and automatic updates leave it out.")
            notePinRestoreFailed(p, detail: detail, result: r, args: args)
            return
        }
        clearPendingPinRestore()
    }

    func notePinRestoreFailed(_ p: Package, detail: String, result: QuickResult? = nil, args: [String]? = nil) {
        let command = PinCommands.display(pin: true, for: p)
        if let result, let args {
            error = Self.quickError(verb: String(localized: "Pin"), name: p.name, args: args, result: result)
            if error?.title.contains(p.name) != true {
                error = StoreError(title: String(localized: "Couldn't pin \(p.name) again"),
                                   detail: detail, terminalCommand: command)
            }
        } else {
            error = StoreError(title: String(localized: "Couldn't pin \(p.name) again"),
                               detail: detail, terminalCommand: command)
        }
        let warning = String(localized: "Couldn't pin \(p.name) again. Pin it so Upgrade All and automatic updates leave it out.")
        upgrade?.addNote(warning, command: command)
    }

    /// Launch: restore a pin left off by Upgrade Anyway, unless an
    /// interrupted run still needs the package unpinned to resume.
    func restorePendingPinAfterLaunch() async {
        loadPendingPinRestore()
        guard pendingPinRestoreID != nil else { return }
        if settings.defaults.data(forKey: RunJournal.key) != nil { return }
        if interruptedRun != nil { return }
        await restorePendingPin()
    }
}
