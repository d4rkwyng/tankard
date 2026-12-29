import Foundation
import Testing
import TankardCore
@testable import TankardAppModel

/// The first run on a Mac without a Homebrew this account can use: coming
/// back while the installer works, and Homebrew that another account owns.
/// Everything is faked; no test looks at this Mac's Homebrew.
@MainActor
struct FirstRunTests {
    /// The faked Mac, changed by a test while the store watches it.
    final class Mac: @unchecked Sendable {
        private let lock = NSLock()
        private var _found = false, _ruby = false, _busy = false, _now = Date(timeIntervalSince1970: 1_800_000_000)
        private var _locked: LockedHomebrew?
        var found: Bool { get { lock.withLock { _found } } set { lock.withLock { _found = newValue } } }
        var ruby: Bool { get { lock.withLock { _ruby } } set { lock.withLock { _ruby = newValue } } }
        var busy: Bool { get { lock.withLock { _busy } } set { lock.withLock { _busy = newValue } } }
        var now: Date { get { lock.withLock { _now } } set { lock.withLock { _now = newValue } } }
        var locked: LockedHomebrew? { get { lock.withLock { _locked } } set { lock.withLock { _locked = newValue } } }
    }

    /// brew as it is during its own setup: every read fails until Ruby is there.
    struct SettingUp: CommandRunning {
        var mac: Mac
        var brew: FakeInfoRunner
        func run(_ executable: String, _ arguments: [String], environment: [String: String]) async throws -> ProcessResult {
            if !mac.ruby, arguments != ["--version"] {
                _ = try await brew.run(executable, arguments, environment: environment)
                return ProcessResult(exitCode: 1, stdout: Data(),
                                     stderr: Data("Error: Another `brew vendor-install ruby` process is already running.\n".utf8))
            }
            return try await brew.run(executable, arguments, environment: environment)
        }
    }

    func rig(_ mac: Mac) -> (AppStore, CallLog) {
        let log = CallLog()
        let client = makeClient(SettingUp(mac: mac, brew: FakeInfoRunner(log: log, info: demoIntelInfo())))
        var deps = AppStore.Dependencies(
            makeClient: {
                guard mac.found else { throw BrewClientError.brewNotFound(searched: BrewInstallation.candidates) }
                return client
            },
            streamRunner: FakeStreamRunner(log: log) { _, _ in 0 }, cache: nil, logURL: nil, now: { mac.now })
        deps.lockedHomebrew = { mac.locked }
        deps.homebrewSetup = { _ in HomebrewSetup(rubyReady: mac.ruby, busy: mac.busy) }
        return (AppStore(deps: deps, settings: testSettings()), log)
    }

    @Test func comingBackWhileTheInstallerWorksWaitsAndRunsNoBrew() async {
        let mac = Mac()
        let (store, log) = rig(mac)
        await store.start()
        #expect(store.homebrewState.needsWelcome)
        let before = log.calls.count
        mac.found = true
        mac.busy = true
        await store.checkAgain()
        #expect(store.homebrewState == .installing)
        #expect(log.calls.count == before) // a brew now could make the installer fail
        mac.ruby = true
        mac.busy = false
        mac.now = mac.now.addingTimeInterval(AppStore.installerQuiet + 1)
        await store.checkAgain()
        #expect(store.homebrewState == .ready)
        #expect(store.packages.count == 20)
        #expect(store.error == nil)
    }

    @Test func theShortGapBeforeTheInstallersFirstBrewCountsAsWorking() async {
        let mac = Mac()
        let (store, _) = rig(mac)
        await store.start()
        mac.found = true
        await store.checkAgain()
        #expect(store.homebrewState == .installing)
        // An installer that stopped there: Tankard asks brew after all.
        mac.now = mac.now.addingTimeInterval(AppStore.unfinishedSetupGrace + 1)
        await store.lookForHomebrew()
        #expect(store.homebrewState != .installing)
    }

    @Test func aReadThatFailsWhileBrewIsBusyStaysOnTheWelcomeScreen() async {
        struct Fails: CommandRunning {
            func run(_ executable: String, _ arguments: [String], environment: [String: String]) async throws -> ProcessResult {
                arguments == ["--version"] ? ProcessResult(exitCode: 0, stdout: Data("Homebrew 7.0.24\n".utf8), stderr: Data())
                    : ProcessResult(exitCode: 1, stdout: Data(), stderr: Data("Error: already locked\n".utf8))
            }
        }
        let found = Switch()
        let client = makeClient(Fails())
        var deps = AppStore.Dependencies(
            makeClient: {
                guard found.isOn else { throw BrewClientError.brewNotFound(searched: []) }
                return client
            },
            streamRunner: FakeStreamRunner(log: CallLog()) { _, _ in 0 }, cache: nil, logURL: nil)
        deps.homebrewSetup = { _ in HomebrewSetup(rubyReady: true, busy: true) }
        let store = AppStore(deps: deps, settings: testSettings())
        await store.start()
        found.set(true)
        await store.checkAgain()
        #expect(store.homebrewState == .installing)
    }

    /// Intelbrew's installer adds its tap for minutes after brew works.
    @Test func aWorkingBrewStillWaitsForTheInstallersOwnBrew() async {
        let mac = Mac()
        let (store, _) = rig(mac)
        await store.start()
        mac.found = true
        mac.ruby = true
        mac.busy = true
        await store.checkAgain()
        #expect(store.homebrewState == .installing)
        mac.busy = false
        mac.now = mac.now.addingTimeInterval(AppStore.installerQuiet + 1)
        await store.checkAgain()
        #expect(store.homebrewState == .ready)
    }

    /// Seen on an Intel Mac with the command pasted into Terminal: for two
    /// seconds between the installer's brew commands, none is running.
    @Test func aPauseBetweenTheInstallersBrewCommandsIsNotTheEnd() async {
        let mac = Mac()
        let (store, log) = rig(mac)
        await store.start()
        let before = log.calls.count
        mac.found = true
        mac.ruby = true
        await store.checkAgain()
        #expect(store.homebrewState == .installing)
        mac.busy = true
        mac.now = mac.now.addingTimeInterval(60)
        await store.checkAgain()
        mac.busy = false
        mac.now = mac.now.addingTimeInterval(3)
        await store.checkAgain()
        #expect(store.homebrewState == .installing)
        #expect(log.calls.count == before)
        mac.now = mac.now.addingTimeInterval(AppStore.installerQuiet)
        await store.checkAgain()
        #expect(store.homebrewState == .ready)
    }

    /// Another account's Homebrew that this account may open now is no
    /// installation: nothing to wait for.
    @Test func anotherAccountsHomebrewThatOpensIsReadAtOnce() async {
        let mac = Mac()
        mac.locked = LockedHomebrew(prefix: "/opt/homebrew", ownerName: "Pat Jones")
        let (store, _) = rig(mac)
        await store.start()
        mac.found = true
        mac.ruby = true
        await store.checkAgain()
        #expect(store.homebrewState == .ready)
    }

    /// Between its brew commands only the script itself is running.
    @Test func theScriptOpenedInTerminalIsWaitedFor() async throws {
        let base = try tempDir()
        defer { try? FileManager.default.removeItem(at: base) }
        // The real script, with the download replaced by a wait.
        let script = base.appendingPathComponent("install.command")
        let text = HomebrewInstaller.intelbrew.script.replacingOccurrences(of: HomebrewInstaller.intelbrew.command, with: "read -r line")
        try text.write(to: script, atomically: true, encoding: .utf8)
        let process = Process(), input = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [script.path]
        process.standardInput = input
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        defer { if process.isRunning { process.terminate() } }

        let mac = Mac()
        let (store, _) = rig(mac)
        await store.start()
        store.installerOpened(script)
        #expect(await waitUntil { store.installerScript == .running })
        mac.found = true
        mac.ruby = true
        await store.checkAgain()
        #expect(store.homebrewState == .installing)
        try input.fileHandleForWriting.close()
        #expect(await waitUntil { store.installerScript == .ended })
        await store.checkAgain()
        #expect(store.homebrewState == .ready)
    }

    @Test func theWelcomeScreenGoesOnByItselfWhenHomebrewIsReady() async {
        let mac = Mac()
        let (store, _) = rig(mac)
        await store.start()
        #expect(store.homebrewState.needsWelcome)
        mac.found = true
        mac.ruby = true
        let watch = Task { await store.watchForHomebrew(every: .milliseconds(5)) }
        #expect(await waitUntil { store.homebrewState == .installing })
        mac.now = mac.now.addingTimeInterval(AppStore.installerQuiet + 1)
        #expect(await waitUntil { store.homebrewState == .ready })
        #expect(store.homebrewState == .ready)
        watch.cancel()
    }

    /// The screen that polls goes away as brew answers: its task ends then,
    /// and the read must finish all the same.
    @Test func endingTheWatchDoesNotEndTheRead() async {
        let mac = Mac()
        let (store, _) = rig(mac)
        await store.start()
        mac.found = true
        mac.ruby = true
        let watch = Task { await store.watchForHomebrew(every: .milliseconds(5)) }
        #expect(await waitUntil { store.homebrewState == .installing })
        mac.now = mac.now.addingTimeInterval(AppStore.installerQuiet + 1)
        #expect(await waitUntil { store.isRefreshing || store.homebrewState == .ready })
        watch.cancel()
        #expect(await waitUntil { store.homebrewState == .ready && !store.isRefreshing })
        #expect(store.packages.count == 20)
    }

    @Test func anotherAccountsClosedHomebrewIsNotCalledMissing() async {
        let mac = Mac()
        let locked = LockedHomebrew(prefix: "/opt/homebrew", ownerName: "Pat Jones")
        mac.locked = locked
        let (store, _) = rig(mac)
        await store.start()
        #expect(store.homebrewState == .otherAccount(locked))
        #expect(store.homebrewState.needsWelcome)
        #expect(AccountRunabilityCopy.anotherAccountTitle("Pat Jones").contains("Pat Jones"))
        #expect(AccountRunabilityCopy.lockedDetail(locked).contains("/opt/homebrew"))
    }

    @Test func anAdministratorIsToldThatAnotherAccountOwnsHomebrew() async {
        let mac = Mac()
        mac.found = true
        mac.ruby = true
        let (_, log) = rig(mac)
        let client = makeClient(FakeInfoRunner(log: log, info: demoIntelInfo()))
        var deps = AppStore.Dependencies(makeClient: { client }, streamRunner: FakeStreamRunner(log: log) { _, _ in 0 },
                                         cache: nil, logURL: nil)
        deps.accountRunability = AccountRunabilityProbe(
            userKind: { .administrator }, pathAccess: { _ in .notWritable }, ownerUID: { _ in 502 },
            currentUID: { 501 }, fileExists: { _ in false }, accountName: { _ in "Pat Jones" })
        let store = AppStore(deps: deps, settings: testSettings())
        await store.start()
        #expect(store.accountRunabilityBanner?.title.contains("Pat Jones") == true)
        #expect(store.homebrewMutationsBlocked)
        #expect(!store.sudoOperationsBlocked)
        await store.startUpgrade()
        #expect(store.upgrade == nil)
        #expect(store.error?.title.contains("Pat Jones") == true)
    }

    @Test func aNewHomebrewPointsToDiscover() async {
        let log = CallLog()
        let client = makeClient(FakeInfoRunner(log: log, info: Data(#"{"formulae":[],"casks":[]}"#.utf8)))
        let store = AppStore(deps: AppStore.Dependencies(makeClient: { client }, streamRunner: FakeStreamRunner(log: log) { _, _ in 0 },
                                                         cache: nil, logURL: nil), settings: testSettings())
        #expect(!store.nothingInstalledYet) // not read yet
        await store.start()
        #expect(store.nothingInstalledYet)
        store.filter = .upgrades
        #expect(!store.nothingInstalledYet)
    }
}
