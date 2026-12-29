import Darwin
import Foundation
import TankardCore

// The welcome screen while Homebrew is being installed in Terminal: notice
// when brew appears, leave it alone until the installer is done, then go on
// without a click.
extension AppStore {
    /// A Homebrew with no packages at all, shown unfiltered: a new one.
    public var nothingInstalledYet: Bool {
        report != nil && packages.isEmpty && filter == .all && search.isEmpty && !homebrewMutationsBlocked
    }

    /// How long brew may lack its Ruby with no brew running before Tankard
    /// asks it anyway (brew then downloads Ruby itself): the installer has
    /// a short gap there, and a stopped installer never gets further.
    static let unfinishedSetupGrace: TimeInterval = 20

    func findLockedHomebrew() async -> LockedHomebrew? {
        guard let find = deps.lockedHomebrew else { return nil }
        return await Task.detached(priority: .userInitiated) { find() }.value
    }

    private func homebrewSetup(_ client: BrewClient) async -> HomebrewSetup? {
        guard let probe = deps.homebrewSetup else { return nil }
        return await Task.detached(priority: .userInitiated) { probe(client) }.value
    }

    func homebrewIsBusy(_ client: BrewClient) async -> Bool {
        await homebrewSetup(client)?.busy ?? false
    }

    /// The welcome screen opened this script in Terminal.
    public func installerOpened(_ script: URL) {
        installerFolder = script.deletingLastPathComponent()
    }

    /// The script Tankard opened is still running (it wrote its process id).
    var installerScriptRunning: Bool {
        guard let installerFolder,
              let text = try? String(contentsOf: installerFolder.appendingPathComponent(HomebrewInstaller.pidFileName), encoding: .utf8),
              let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)), pid > 1 else { return false }
        return kill(pid, 0) == 0 || errno == EPERM
    }

    /// True until the installer is done. Without its Ruby in place, any
    /// brew command could make the installer fail. After that, Intelbrew's
    /// installer still adds its tap for minutes: a package installed
    /// meanwhile would compile from source.
    func installerStillWorking(_ client: BrewClient) async -> Bool {
        if installerScriptRunning { return true }
        guard let setup = await homebrewSetup(client), setup.busy || !setup.rubyReady else {
            unfinishedSetupSince = nil
            return false
        }
        if setup.busy {
            unfinishedSetupSince = nil
            return true
        }
        let since = unfinishedSetupSince ?? deps.now()
        unfinishedSetupSince = since
        return deps.now().timeIntervalSince(since) < Self.unfinishedSetupGrace
    }

    /// The welcome screen, for as long as it is shown.
    public func watchForHomebrew(every interval: Duration = .seconds(3)) async {
        while homebrewState.needsWelcome {
            try? await Task.sleep(for: interval)
            if Task.isCancelled { return }
            await lookForHomebrew()
        }
    }

    /// One look: a few file checks, and a read once brew can answer.
    func lookForHomebrew() async {
        guard !isRefreshing else { return }
        switch homebrewState {
        case .missing, .otherAccount, .installing: break
        // A brew that doesn't run: only when the window comes to the front,
        // or on Check Again.
        case .broken, .checking, .ready: return
        }
        guard let client = try? deps.makeClient() else {
            // The installer was undone, or never got that far.
            if homebrewState == .installing { await checkAgain() }
            return
        }
        if homebrewState == .installing, await installerStillWorking(client) { return }
        // Not part of the caller's task: the screen that polls goes away
        // when brew answers, and the read must still finish.
        await Task { await self.checkAgain() }.value
    }
}
