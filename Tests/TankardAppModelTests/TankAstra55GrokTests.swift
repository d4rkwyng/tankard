import Foundation
import Testing
import TankardCore
@testable import TankardAppModel

// tank-astra-55 / 97, after the Grok review of the confirmation flow: the ways
// the confirmed list could still differ from what brew removes, and the
// checks the change dropped.
@MainActor
struct TankAstra55GrokTests {
    let confirm = TankAstra55ConfirmTests()

    /// Not a runner at all: only the dry run is asked of the stub.
    struct NoRunner: CommandRunning {
        func run(_ executable: String, _ arguments: [String], environment: [String: String]) async throws -> ProcessResult {
            ProcessResult(exitCode: 1, stdout: Data(), stderr: Data())
        }
    }

    @Test func aFormulaWithTheNameOfTheCaskIsStillListed() async throws {
        let stub = UninstallDryRunStub(inner: NoRunner(), answers: [
            .raw("Would uninstall Cask google-chrome\n==> Would autoremove 1 unneeded formulae:\ngoogle-chrome\n")])
        let chrome = Package.placeholder(kind: .cask, name: "google-chrome")
        let extras = await AppStore.uninstallAutoremoveExtras([chrome], brew: "/opt/homebrew/bin/brew", runner: stub, env: [:])
        #expect(extras == ["google-chrome"], "a formula brew would remove was left off the list: \(String(describing: extras))")
    }

    @Test func aCaskOnlyNamedSomewhereInTheOutputIsNotAnUninstallLine() async throws {
        let stub = UninstallDryRunStub(inner: NoRunner(), answers: [
            .raw("Warning: google-chrome is mentioned here but nothing says it would be uninstalled\n")])
        let chrome = Package.placeholder(kind: .cask, name: "google-chrome")
        let extras = await AppStore.uninstallAutoremoveExtras([chrome], brew: "/opt/homebrew/bin/brew", runner: stub, env: [:])
        #expect(extras == nil, "an output without \"Would uninstall Cask google-chrome\" was trusted: \(String(describing: extras))")
    }

    /// Guard: the line brew prints for a cask is accepted.
    @Test func guardTheCaskLineBrewPrintsIsTrusted() async throws {
        let stub = UninstallDryRunStub(inner: NoRunner(), answers: [
            .raw("Would uninstall Cask google-chrome\n==> Would autoremove 1 unneeded formulae:\nsome-lib\n")])
        let chrome = Package.placeholder(kind: .cask, name: "google-chrome")
        let extras = await AppStore.uninstallAutoremoveExtras([chrome], brew: "/opt/homebrew/bin/brew", runner: stub, env: [:])
        #expect(extras == ["some-lib"])
    }

    // MARK: closing Grok round

    @Test func aListHeaderWithNoNamesUnderItIsNotAnEmptyList() async throws {
        let stub = UninstallDryRunStub(inner: NoRunner(), answers: [
            .raw("Would uninstall foo 1.0\n==> Would autoremove 2 unneeded formulae:\n")])
        let foo = Package.placeholder(kind: .formula, name: "foo")
        let extras = await AppStore.uninstallAutoremoveExtras([foo], brew: "/opt/homebrew/bin/brew", runner: stub, env: [:])
        #expect(extras == nil, "a header that says 2 formulae with none listed was read as nothing to remove: \(String(describing: extras))")
    }

    @Test func aListShorterThanItsHeaderIsNotTrusted() async throws {
        let stub = UninstallDryRunStub(inner: NoRunner(), answers: [
            .raw("Would uninstall foo 1.0\n==> Would autoremove 2 unneeded formulae:\nlib-a\n")])
        let foo = Package.placeholder(kind: .formula, name: "foo")
        let extras = await AppStore.uninstallAutoremoveExtras([foo], brew: "/opt/homebrew/bin/brew", runner: stub, env: [:])
        #expect(extras == nil, "2 formulae announced, 1 listed, and the list was trusted: \(String(describing: extras))")
    }

    /// Guard: a warning about the variable (brew.env sets HOMEBREW_AUTOREMOVE) is no list header.
    @Test func guardAWarningNamingTheVariableDoesNotRefuse() async throws {
        let stub = UninstallDryRunStub(inner: NoRunner(), answers: [
            .raw("Warning: HOMEBREW_AUTOREMOVE is now a no-op as it is the default behaviour.\nWould uninstall foo 1.0\n==> Would autoremove 1 unneeded formula:\nlib-a\n")])
        let foo = Package.placeholder(kind: .formula, name: "foo")
        let extras = await AppStore.uninstallAutoremoveExtras([foo], brew: "/opt/homebrew/bin/brew", runner: stub, env: [:])
        #expect(extras == ["lib-a"])
    }

    /// Two packages selected together, one needed by the other: brew's list for the
    /// first alone names the second, which the user is uninstalling anyway.
    @Test func aPackageTheUserSelectedIsNotASurpriseInAnotherStepsList() async throws {
        let (store, log, _, first) = try await confirm.rig([.ok(extras: []), .ok(extras: []), .ok(extras: [])])
        let second = try #require(store.packages.first {
            $0.kind == .formula && !$0.pinned && Set($0.installedVersions).count <= 1 && $0.qualifiedName != first.qualifiedName
        })
        // The list for the first step alone names the second package.
        let (store2, log2, _, first2) = try await confirm.rig([.ok(extras: []), .ok(extras: [second.name]), .ok(extras: [])])
        _ = (store, log)
        let second2 = try #require(store2.packages.first { $0.name == second.name })
        store2.startSession(.uninstall, packages: [first2, second2])
        #expect(await waitUntil { store2.upgrade?.isFinished == true || store2.uninstallAutoremoveReview != nil })
        #expect(store2.uninstallAutoremoveReview == nil)
        #expect(await waitUntil { store2.upgrade?.isFinished == true })
        #expect(log2.count("uninstall") == 2, "the first step was skipped over a package the user had selected: \(log2.count("uninstall")) uninstalls")
    }

    @Test func everyStepAsksAgainNotOnlyTheFirst() async throws {
        // review: both packages; step 1: nothing new; step 2: brew would now also remove "surprise".
        let (store, log, stub, first) = try await confirm.rig(
            [.ok(extras: ["extra-a"]), .ok(extras: ["extra-a"]), .ok(extras: ["extra-a", "surprise"])])
        let second = try #require(store.packages.first {
            $0.kind == .formula && !$0.pinned && Set($0.installedVersions).count <= 1 && $0.qualifiedName != first.qualifiedName
        })
        store.startSession(.uninstall, packages: [first, second])
        #expect(await waitUntil { store.uninstallAutoremoveReview != nil })
        store.confirmUninstallAutoremoveReview()
        #expect(await waitUntil { store.upgrade?.isFinished == true })
        #expect(log.count("uninstall") == 1, "the second uninstall ran although brew would now remove surprise too")
        #expect(stub.dryRuns.count == 3, "one list for the review, one before each step: \(stub.dryRuns.count)")
    }

    // MARK: what the change dropped

    @Test func anUninstallWithAnOkBrewEnvStillReadsItForAForeignHelperBeforeEachCask() async throws {
        let own = "/Applications/Tankard.app/Contents/MacOS/tankard-askpass"
        let helper = "/Users/me/.local/bin/not-tankard-askpass"
        let box = BrewEnvBox()
        let hold = Latch()
        let runner = EnvRecordingRunner { args, _ in
            if args.first == "uninstall", args.contains(where: { $0.hasSuffix("xz") }) { await hold.wait() }
            return 0
        }
        var deps = Demo.dependencies(.arm64, pace: 0)
        deps.appManagementGate = false
        deps.askpassHelper = own
        deps.streamRunner = runner
        deps.brewEnvFiles = { _ in box.files }
        let store = AppStore(deps: deps, settings: testSettings())
        await store.start()
        store.demoRequirePassword("google-chrome")
        let xz = try #require(store.packages.first { $0.kind == .formula && $0.name == "xz" })
        let chrome = try #require(store.packages.first { $0.name == "google-chrome" })
        store.startSession(.uninstall, packages: [xz, chrome])
        #expect(await waitUntil { store.upgrade != nil })
        let session = try #require(store.upgrade, "the uninstall did not start: \(store.busyNotice ?? "no notice")")
        box.files = [("~/.homebrew/brew.env", ["SUDO_ASKPASS": helper])]
        hold.release()
        await #expect(waitUntil { session.isFinished })
        #expect(!runner.calls.contains { $0.args.first == "uninstall" && $0.args.contains { $0.hasSuffix("google-chrome") } },
                "the cask uninstall started with a password helper that is not Tankard's")
    }

    @Test func aRollbackThatIsRefusedStartsNothing() async throws {
        var deps = Demo.dependencies(.intelbrew, pace: 0)
        let log = CallLog()
        deps.streamRunner = FakeStreamRunner(log: log) { _, _ in 0 }
        let disk = V094BrewEnvDisk(["/Users/demo/.homebrew/brew.env": .text("HOMEBREW_NO_AUTOREMOVE=0\n")])
        deps.readBrewEnvFile = { disk.read($0) }
        let store = AppStore(deps: deps, settings: testSettings())
        await store.start()
        let xz = try #require(store.packages.first { $0.name == "xz" })
        store.restorePoints.pendingPlan = RestorePlan(steps: [
            RestoreStep(kind: .reinstall, package: "b", arguments: ["reinstall", "--formula", "homebrew/core/bbb"], environment: [:]),
            RestoreStep(kind: .rollbackUninstall, package: xz.id, arguments: ["uninstall", "--formula", xz.qualifiedName],
                        environment: ["HOMEBREW_NO_AUTOREMOVE": "1"],
                        keg: RestoreStep.Keg(name: "xz", version: Demo.olderVersion(xz.installedVersion)),
                        removing: xz.installedVersion),
            RestoreStep(kind: .rollbackLink, package: xz.id, arguments: ["link", "--formula", xz.qualifiedName], environment: [:]),
        ])
        store.confirmRestore()
        try await Task.sleep(for: .milliseconds(500))
        #expect(log.count("reinstall") == 0, "a reinstall ran before the rollback's uninstall was refused: a half-done restore")
        #expect(log.count("uninstall") == 0)
        #expect(store.busyNotice?.contains("brew.env") == true || store.busyNotice?.contains("autoremove") == true,
                "no notice: \(store.busyNotice ?? "none")")
    }
}
