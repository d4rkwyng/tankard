import Foundation
import Testing
import TankardCore
@testable import TankardAppModel

// tank-astra-55, Grok round on option 2.
struct TankAstra55Grok3Tests {
    struct NoRunner: CommandRunning {
        func run(_ executable: String, _ arguments: [String], environment: [String: String]) async throws -> ProcessResult {
            ProcessResult(exitCode: 1, stdout: Data(), stderr: Data())
        }
    }

    /// A selected cask is not a formula brew may autoremove: a formula that shares its token
    /// (cask hello, formula hello) is a surprise in the step's list, not a confirmed one.
    @Test func aSelectedCaskDoesNotVouchForAFormulaWithItsToken() {
        let cask = Package.placeholder(kind: .cask, name: "hello")
        let formula = Package.placeholder(kind: .formula, name: "bar")
        let vetted = AppStore.uninstallVettedSet(confirmed: [], targets: [cask, formula])
        #expect(!vetted.contains("hello"), "the cask token vouched for formula hello: \(vetted.sorted())")
    }

    /// Guard: a selected formula is no surprise in another step's list.
    @Test func guardASelectedFormulaIsVetted() {
        let formula = Package.placeholder(kind: .formula, name: "bar")
        #expect(AppStore.uninstallVettedSet(confirmed: ["x"], targets: [formula]).isSuperset(of: ["x", "bar"]))
    }

    /// A rollback step with no keg recorded is still asked: brew's answer is what decides.
    @Test func aRollbackUninstallWithoutAKegIsStillAskedAndSkippedOnExtras() async throws {
        let step = RestoreStep(kind: .rollbackUninstall, package: "wget", arguments: ["uninstall", "--formula", "wget"],
                               environment: [RestorePlan.noAutoremoveKey: "1"], keg: nil)
        let stub = UninstallDryRunStub(inner: NoRunner(), answers: [.ok(extras: ["lib-a"])])
        let check = AppStore.rollbackStepSkipCheck(step, brew: "/opt/homebrew/bin/brew", runner: stub, env: [:])
        let skip = try #require(check, "no dry run is asked for a rollback uninstall without a keg")
        #expect(await skip()?.contains("lib-a") == true)
    }

    /// brew.env can force color (HOMEBREW_COLOR); the headline then starts with an ANSI sequence,
    /// not `==>`. A list that is there must still be read: never "nothing else".
    @Test func aColouredAutoremoveHeadlineIsStillAList() async throws {
        let esc = "\u{1B}"
        let stub = UninstallDryRunStub(inner: NoRunner(), answers: [
            .raw("Would uninstall wget 1.0\n\(esc)[34m==>\(esc)[0m \(esc)[1mWould autoremove 1 unneeded formula:\(esc)[0m\nextra-a\n")])
        let wget = Package.placeholder(kind: .formula, name: "wget")
        let extras = await AppStore.uninstallAutoremoveExtras([wget], brew: "/opt/homebrew/bin/brew", runner: stub, env: [:])
        #expect(extras == ["extra-a"], "a coloured list was read as \(String(describing: extras))")
    }

    /// Guard: the plain headline is read as before.
    @Test func guardThePlainHeadlineIsAList() async throws {
        let stub = UninstallDryRunStub(inner: NoRunner(), answers: [
            .raw("Would uninstall wget 1.0\n==> Would autoremove 1 unneeded formula:\nextra-a\n")])
        let wget = Package.placeholder(kind: .formula, name: "wget")
        let extras = await AppStore.uninstallAutoremoveExtras([wget], brew: "/opt/homebrew/bin/brew", runner: stub, env: [:])
        #expect(extras == ["extra-a"])
    }
}
