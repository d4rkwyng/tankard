import Foundation
import Testing
import TankardCore
@testable import TankardAppModel

// tank-astra-55, HK-47 option 2: no detector of autoremove configs decides
// whether brew is asked. Every Uninstall asks `brew uninstall --dry-run` with
// the environment the real run gets, and shows the sheet when the answer lists
// anything beyond the selection. brew autoremoves unless HOMEBREW_NO_AUTOREMOVE
// is set to a value other than false/no/off/nil/0 (env_config.rb, brew 7.0.21),
// whatever file or spelling set the rest, so only brew's own answer is exact.
@MainActor
struct TankAstra55AlwaysAskTests {
    let confirm = TankAstra55ConfirmTests()

    /// HOMEBREW_AUTOREMOVE=1 is a no-op in brew (cmd/uninstall.rb:164-167): with no
    /// NO_AUTOREMOVE line brew autoremoves all the same. The detector missed it.
    @Test func autoremoveSetWithoutANoAutoremoveLineStillGetsTheSheet() async throws {
        let (store, log, stub, p) = try await confirm.rig([.ok(extras: ["extra-a"])], brewEnv: "HOMEBREW_AUTOREMOVE=1\n")
        store.startSession(.uninstall, packages: [p])
        #expect(await waitUntil { store.uninstallAutoremoveReview != nil || store.upgrade != nil || store.busyNotice != nil })
        let review = try #require(store.uninstallAutoremoveReview, "no sheet: upgrade=\(store.upgrade != nil) notice=\(store.busyNotice ?? "none")")
        #expect(review.extras == ["extra-a"])
        #expect(log.count("uninstall") == 0)
        #expect(stub.dryRuns.count == 1)
    }

    /// No brew.env at all: brew still autoremoves (a system or prefix file, a profile, a
    /// spelling the detector does not read): the dry run is asked every time.
    @Test func aMachineWithNoBrewEnvIsAskedToo() async throws {
        let (store, log, stub, p) = try await confirm.rig([.ok(extras: ["extra-a"])], brewEnv: nil)
        store.startSession(.uninstall, packages: [p])
        #expect(await waitUntil { store.uninstallAutoremoveReview != nil || store.upgrade != nil || store.busyNotice != nil })
        #expect(store.uninstallAutoremoveReview?.extras == ["extra-a"], "no sheet: upgrade=\(store.upgrade != nil)")
        #expect(log.count("uninstall") == 0)
        #expect(stub.dryRuns.count == 1)
    }

    /// Nothing beyond the selection: no sheet, one list for the start and one before the step.
    @Test func nothingBeyondTheSelectionStartsWithoutASheetAfterAskingTwice() async throws {
        let (store, log, stub, p) = try await confirm.rig([.ok(extras: [])], brewEnv: nil)
        store.startSession(.uninstall, packages: [p])
        #expect(await waitUntil { store.upgrade?.isFinished == true || store.busyNotice != nil })
        #expect(store.uninstallAutoremoveReview == nil)
        #expect(log.count("uninstall") == 1)
        #expect(stub.dryRuns.count == 2, "asked \(stub.dryRuns.count) times")
    }

    @Test func theDryRunHasTheEnvironmentOfTheRealRun() async throws {
        let (store, _, stub, p) = try await confirm.rig([.ok(extras: ["extra-a"])], brewEnv: nil)
        store.startSession(.uninstall, packages: [p])
        #expect(await waitUntil { store.uninstallAutoremoveReview != nil })
        #expect(stub.dryRunEnvironments.first?["HOMEBREW_NO_AUTOREMOVE"] == "1", "\(stub.dryRunEnvironments)")
        #expect(stub.dryRunEnvironments.first?["HOMEBREW_NO_AUTO_UPDATE"] == "1")
    }

    /// HK-47 (tank-astra-124): no fallback on brew < 7.0.13. The uninstall does not start; the
    /// window says Homebrew is too old and offers Update Homebrew, which is the refresh button's
    /// `brew update`.
    @Test func aBrewWithoutDryRunLeadsToTheUpdateOfferAndTheUpdateAction() async throws {
        let (store, log, _, p) = try await confirm.rig([.tooOld], brewEnv: nil)
        store.startSession(.uninstall, packages: [p])
        #expect(await waitUntil { store.brewTooOldForUninstall })
        #expect(store.uninstallAutoremoveReview == nil)
        #expect(store.upgrade == nil)
        #expect(log.count("uninstall") == 0)
        #expect(AppStore.brewTooOldForUninstallText
            == "Homebrew is too old to preview what an uninstall removes. Update Homebrew first.")
        // The button: the existing manual refresh, `brew update` first; it clears the offer.
        await store.updateHomebrewForUninstall()
        #expect(log.count("update") == 1, "Update Homebrew did not run brew update")
        #expect(!store.brewTooOldForUninstall)
    }
}
