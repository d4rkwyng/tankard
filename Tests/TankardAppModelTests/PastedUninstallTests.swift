import Foundation
import Testing
import TankardCore
@testable import TankardAppModel

// A pasted `brew uninstall` (and `rm` / `remove`) used to have no
// execution path of its own. Running one now opens the same confirmation
// as Uninstall… and, after that sheet, the same `brew uninstall --dry-run`
// check. brew.env `HOMEBREW_AUTOREMOVE` overrides HOMEBREW_NO_AUTOREMOVE=1,
// so extra removals must be listed and a dry run that cannot be read
// refuses the uninstall.
@MainActor
struct PastedUninstallTests {
    let confirm = UninstallDryRunPreviewTests()

    /// A formula the confirmation's Uninstall can start: nothing installed needs it.
    func rig(_ answers: [UninstallDryRunStub.Answer], brewEnv: String? = "HOMEBREW_NO_AUTOREMOVE=0\n") async throws
        -> (AppStore, CallLog, UninstallDryRunStub, Package) {
        try await confirm.rig(answers, pick: {
            $0.kind == .formula && !$0.pinned && $0.requested && Set($0.installedVersions).count <= 1
        }, brewEnv: brewEnv)
    }

    @Test func pastedUninstallOpensTheConfirmationAndDoesNotRunBrew() async throws {
        let (store, log, stub, p) = try await rig([.ok(extras: [])])
        #expect(store.runPastedCommand("brew uninstall \(p.name)"))
        #expect(store.uninstallCandidate?.id == p.id)
        #expect(store.uninstallPackages.map(\.id) == [p.id])
        #expect(store.upgrade == nil)
        #expect(store.uninstallAutoremoveReview == nil)
        #expect(log.count("uninstall") == 0)
        #expect(stub.dryRuns.isEmpty, "the dry run waits for the confirmation's Uninstall")
    }

    @Test func pastedRmAndRemoveOpenTheSameConfirmation() async throws {
        for verb in ["rm", "remove"] {
            let (store, log, _, p) = try await rig([.ok(extras: [])])
            #expect(store.runPastedCommand("brew \(verb) \(p.name)"))
            #expect(store.uninstallCandidate?.id == p.id)
            #expect(log.count("uninstall") == 0)
            #expect(store.upgrade == nil)
        }
    }

    @Test func cancelOnTheConfirmationUninstallsNothing() async throws {
        let (store, log, _, p) = try await rig([.ok(extras: ["extra-a"])], brewEnv: "HOMEBREW_AUTOREMOVE=1\n")
        #expect(store.runPastedCommand("brew uninstall \(p.name)"))
        store.dismissUninstallSheet()
        try await Task.sleep(for: .milliseconds(200))
        #expect(store.uninstallCandidate == nil)
        #expect(store.upgrade == nil)
        #expect(log.count("uninstall") == 0)
    }

    @Test func confirmingTheSheetAsksTheDryRunAndListsAutoremoveExtras() async throws {
        let (store, log, stub, p) = try await rig([.ok(extras: ["extra-a", "extra-b"])],
                                                 brewEnv: "HOMEBREW_AUTOREMOVE=1\n")
        #expect(store.runPastedCommand("brew uninstall \(p.name)"))
        #expect(store.uninstallCandidate?.id == p.id)
        await store.startUninstall(p)
        #expect(await waitUntil { store.uninstallAutoremoveReview != nil || store.busyNotice != nil || store.upgrade != nil })
        let review = try #require(store.uninstallAutoremoveReview, "no autoremove list: \(store.busyNotice ?? "no notice")")
        #expect(review.extras == ["extra-a", "extra-b"])
        #expect(review.subject.contains(p.name))
        #expect(store.upgrade == nil)
        #expect(log.count("uninstall") == 0)
        #expect(stub.dryRuns.count == 1)
        #expect(stub.dryRuns[0].contains("--dry-run"))
        #expect(stub.dryRunEnvironments.first?["HOMEBREW_NO_AUTOREMOVE"] == "1")
    }

    @Test func cancelOnTheAutoremoveSheetUninstallsNothing() async throws {
        let (store, log, _, p) = try await rig([.ok(extras: ["extra-a"])], brewEnv: "HOMEBREW_AUTOREMOVE=1\n")
        #expect(store.runPastedCommand("$ brew uninstall \(p.name)"))
        await store.startUninstall(p)
        #expect(await waitUntil { store.uninstallAutoremoveReview != nil })
        store.cancelUninstallAutoremoveReview()
        try await Task.sleep(for: .milliseconds(200))
        #expect(store.uninstallAutoremoveReview == nil)
        #expect(store.upgrade == nil)
        #expect(log.count("uninstall") == 0)
    }

    @Test func aDryRunThatFailsRefusesThePastedUninstall() async throws {
        for answer in [UninstallDryRunStub.Answer.failed, .blank, .noUninstallLines(extras: ["x"])] {
            let (store, log, _, p) = try await rig([answer], brewEnv: "HOMEBREW_AUTOREMOVE=1\n")
            #expect(store.runPastedCommand("brew uninstall \(p.name)"))
            await store.startUninstall(p)
            #expect(await waitUntil { store.uninstallAutoremoveReview != nil || store.busyNotice != nil })
            #expect(store.uninstallAutoremoveReview == nil)
            #expect(store.busyNotice?.contains("Uninstall did not start") == true, "\(answer): \(store.busyNotice ?? "no notice")")
            #expect(store.upgrade == nil)
            #expect(log.count("uninstall") == 0)
        }
    }

    @Test func forceAndUnknownPackagesDoNotUninstall() async throws {
        let (store, log, _, p) = try await rig([.ok(extras: [])])
        #expect(store.runPastedCommand("brew uninstall --force \(p.name)"))
        #expect(store.uninstallCandidate == nil)
        #expect(store.busyNotice?.contains("Uninstall did not start") == true)
        #expect(store.runPastedCommand("brew uninstall zzz-not-installed"))
        #expect(store.uninstallCandidate == nil)
        #expect(store.busyNotice?.contains("not installed") == true)
        #expect(log.count("uninstall") == 0)
        #expect(store.upgrade == nil)
    }

    @Test func nonUninstallPastedCommandsStaySearchOnly() async throws {
        let (store, log, stub, p) = try await rig([.ok(extras: [])])
        store.search = "brew install \(p.name)"
        #expect(store.searchTerm == p.name)
        #expect(!store.runPastedCommand("brew install \(p.name)"))
        #expect(!store.runPastedCommand("brew upgrade \(p.name)"))
        #expect(!store.runPastedCommand("brew info \(p.name)"))
        #expect(!store.runPastedCommand("brew reinstall \(p.name)"))
        #expect(store.uninstallCandidate == nil)
        #expect(store.upgrade == nil)
        #expect(log.count("uninstall") == 0)
        #expect(log.count("install") == 0)
        #expect(log.count("upgrade") == 0)
        #expect(stub.dryRuns.isEmpty)
        #expect(PastedCommand.searchTerm("brew install wget") == "wget")
        #expect(PastedCommand.searchTerm("brew upgrade jq") == "jq")
    }
}
