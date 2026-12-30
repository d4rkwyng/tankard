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

    /// How long no brew may run before an installer Tankard didn't start
    /// itself counts as done: there are seconds between its brew commands.
    static let installerQuiet: TimeInterval = 10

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

    enum InstallerScript { case unknown, running, ended }

    /// The script Tankard opened (it wrote its process id). Unknown: the
    /// command was pasted into Terminal, or the script has not started.
    var installerScript: InstallerScript {
        guard let installerFolder,
              let text = try? String(contentsOf: installerFolder.appendingPathComponent(HomebrewInstaller.pidFileName), encoding: .utf8),
              let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)), pid > 1 else { return .unknown }
        return kill(pid, 0) == 0 || errno == EPERM ? .running : .ended
    }

    /// True until the installer is done. Without its Ruby in place, any
    /// brew command could make the installer fail. After that, Intelbrew's
    /// installer still adds its tap for minutes: a package installed
    /// meanwhile would compile from source.
    func installerStillWorking(_ client: BrewClient) async -> Bool {
        let script = installerScript
        let setup = await homebrewSetup(client)
        if script == .running || setup?.busy == true {
            installerLastSeen = deps.now()
            return true
        }
        guard let setup else { return false }
        // Homebrew that wasn't there at the last look: someone is
        // installing it now, even if no brew runs at this moment.
        if case .missing = homebrewState, installerLastSeen == nil { installerLastSeen = deps.now() }
        if !setup.rubyReady, installerLastSeen == nil { installerLastSeen = deps.now() }
        guard let seen = installerLastSeen, !(script == .ended && setup.rubyReady) else {
            installerLastSeen = nil
            return false
        }
        // Kept when it is over: the read that follows asks again.
        return deps.now().timeIntervalSince(seen) < (setup.rubyReady ? Self.installerQuiet : Self.unfinishedSetupGrace)
    }

    /// The welcome screen, for as long as it is shown.
    public func watchForHomebrew(every interval: Duration = .seconds(3)) async {
        while homebrewState.needsWelcome {
            try? await Task.sleep(for: interval)
            if Task.isCancelled { return }
            await lookForHomebrew()
        }
    }

    /// The welcome screen offers Homebrew's installer. Not over a Homebrew
    /// another account installed, broken or not: the installer would take it
    /// away from that account.
    public var offersHomebrewInstaller: Bool {
        switch homebrewState {
        case .otherAccount: return false
        case .broken:
            guard let tree = accountRunability?.tree else { return true }
            return tree.repositoryOwnedByCurrentUser != false || tree.repository == .writable
        default: return true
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
