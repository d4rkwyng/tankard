import Foundation
import Observation
import TankardCore

// 0.8.1: the first-launch welcome sheet (Homebrew ▸ … stays where it was).
// Shown on a real launch with a working brew until it is closed, never in
// demo, script or e2e runs (the app decides that; `TANKARD_DEMO_ONBOARDING`
// shows it in a demo). Done closes it for good. Quitting or a failed first
// read before Done leaves setup unfinished, so the next normal launch
// offers it again. The no-brew WelcomeView is a different screen: it
// replaces the window until brew runs; this sheet comes after, over the
// package list.

/// The welcome sheet's fixed text that tests check.
public enum OnboardingCopy {
    /// 0.9.4: on the App Management card. A cask's own installer can need
    /// sudo, which no permission given here covers. "May ask": it depends
    /// on the cask, and on how often a run has to ask.
    public static let passwordNote = String(localized: "Some installs and upgrades may still ask for your administrator password. Tankard never stores it, and this screen can't grant it ahead of time.")
}

/// A run waiting for the first-use App Management probe.
struct AppManagementGrantCheck {
    let action: SessionAction
}

/// What the welcome sheet shows besides its fixed text.
@Observable @MainActor
public final class OnboardingState {
    /// Apps the background Adopt scan found ready to adopt. Nil while it
    /// runs, and when it failed (the card stays hidden either way).
    public internal(set) var adoptable: Int?
    /// The App Management check's answer (nil: not checked yet).
    public internal(set) var check: AppManagementProbe.Result?
    /// True when there was no Homebrew app to check with.
    public internal(set) var nothingToCheck = false
    public internal(set) var isChecking = false

    public init() {}

    /// The Adopt card shows only for a finished scan that found something.
    public var showsAdopt: Bool { (adoptable ?? 0) > 0 }
}

public extension AppStore {
    /// The app, after the first status read: show the welcome sheet if
    /// setup was never closed. `allowed`: a real launch (not demo, script,
    /// e2e or snapshot). Starts the Adopt scan in the background; the
    /// sheet never waits for it. Once it has been closed, it stays closed.
    /// A later read that makes brew usable (Check Again after installing
    /// Homebrew) offers it too, on that same real launch.
    /// 0.9.8: no App Management probe at launch (the probe can bring up
    /// macOS's own notice, unprompted); the first-use gate probes right
    /// before a cask action that needs the permission.
    func showOnboardingIfFirstLaunch(allowed: Bool) {
        onboardingLaunchAllowed = allowed
        offerUnfinishedOnboarding()
    }

    /// Setup is finished only when the welcome sheet was closed. Showing
    /// the sheet, or dismissing it by quitting, does not count.
    func offerUnfinishedOnboarding() {
        guard onboardingLaunchAllowed, !settings.onboardingDone else { return }
        presentOnboarding()
    }

    /// Shows it regardless (TANKARD_DEMO_ONBOARDING).
    /// A cached relaunch inside the status cache's hour shows the list and
    /// leaves `homebrewState` at `.checking` (no status read). The welcome
    /// still belongs over that list until setup is closed.
    func presentOnboarding() {
        guard report != nil, toolSheet == nil, !homebrewState.needsWelcome else { return }
        let state = OnboardingState()
        onboarding = state
        toolSheet = .welcome
        guard prepareAdopt() else { return }
        let adopt = self.adopt
        Task { @MainActor in
            await adopt.load()
            state.adoptable = adopt.phase == .ready ? adopt.rows(.ready).count : nil
        }
    }

    /// Done: closes it for good.
    func finishOnboarding() {
        settings.onboardingDone = true
        if toolSheet == .welcome { toolSheet = nil }
    }

    /// "Adopt Apps…": the welcome is done; the Adopt sheet takes its place.
    func onboardingOpenAdopt() {
        settings.onboardingDone = true
        openAdopt()
    }

    /// "Relaunch Tankard" (after allowing App Management): done, then
    /// relaunch. Nothing is pending.
    func onboardingRelaunch() {
        guard canRelaunch, let relaunch = deps.relaunch else { return }
        settings.onboardingDone = true
        settings.appManagementExplained = true
        if relaunchRefused() { return }
        if !relaunch() {
            error = StoreError(title: String(localized: "Couldn't relaunch Tankard"),
                               detail: String(localized: "Quit Tankard and open it again, then run it again."))
        }
    }

    /// "Check": brew's own write test on an installed cask's app (never an
    /// app brew doesn't manage), off the main thread. The attempt is also
    /// what makes macOS list Tankard in App Management and show its notice.
    func checkAppManagement() {
        guard let state = onboarding, !state.isChecking else { return }
        guard let path = AppManagementProbe.target(packages, exists: deps.appManagementProbeExists) else {
            state.nothingToCheck = true
            state.check = .unknown
            return
        }
        state.isChecking = true
        enqueueAppManagementProbe(path) { result in
            state.check = result
            state.isChecking = false
            if result == .allowed { self.settings.appManagementExplained = true }
        }
    }
}

// MARK: grant refresh (0.9.4)

// `appManagementExplained` alone says only what was clicked: Done after
// allowing it left it off (the explainer still showed), and Relaunch
// Tankard turned it on whether or not macOS then allowed it. So a later
// launch and the first-use gate can run the probe again.
extension AppStore {
    /// The installed app to probe after onboarding, when refreshes are enabled.
    func appManagementRefreshTarget() -> String? {
        guard settings.onboardingDone, deps.refreshesAppManagementGrant else { return nil }
        return AppManagementProbe.target(packages, exists: deps.appManagementProbeExists)
    }

    /// The probe's answer decides the flag; "couldn't tell" leaves it.
    private func applyAppManagementGrant(_ result: AppManagementProbe.Result) {
        switch result {
        case .allowed: settings.appManagementExplained = true
        case .blocked: settings.appManagementExplained = false
        case .unknown: break
        }
    }

    /// Reserve the gate while the probe is queued or running.
    func refreshAppManagementGrant(_ path: String, before action: SessionAction, targets: [Package],
                                   resume: @escaping @MainActor () async -> Void) {
        appManagementGrantCheck = AppManagementGrantCheck(action: action)
        enqueueAppManagementProbe(path) { result in
            self.appManagementGrantCheck = nil
            self.applyAppManagementGrant(result)
            guard !self.terminating else { return }
            let prompt = self.appManagementPrompt?.id
            let run = self.upgrade?.id
            await resume()
            // Neither the explainer nor a new run.
            if self.appManagementPrompt?.id == prompt, self.upgrade?.id == run {
                self.grantCheckedRunDidNotStart(action, targets: targets)
            }
        }
    }

    /// Each probe and its result handler finish before the next probe starts.
    private func enqueueAppManagementProbe(_ path: String,
                                           apply: @escaping @MainActor (AppManagementProbe.Result) async -> Void) {
        let previous = appManagementProbeTask
        let probe = deps.appManagementProbe
        appManagementProbeTask = Task { @MainActor in
            await previous?.value
            await apply(await probe(path))
        }
    }

    /// startSession refused after the probe. Brew taken meanwhile (an
    /// automatic update): say so, so the click isn't silently lost. And a
    /// sheet left open for the run (an upgrade plan's) with nothing to show
    /// closes.
    private func grantCheckedRunDidNotStart(_ action: SessionAction, targets: [Package]) {
        if isUpgrading || autoUpdate.isRunning, let first = targets.first {
            let what = BrewCommands.display(BrewCommands.arguments(action, for: first))
            showBusyNotice(Self.notStartedNotice(what, running: quickAction, upgrading: true))
        }
        if upgrade == nil, upgradePlan == nil, appManagementPrompt == nil, appManagementResume == nil,
           interruptedRun == nil, progressPanelNotes == nil {
            showUpgradeSheet = false
        }
    }
}
