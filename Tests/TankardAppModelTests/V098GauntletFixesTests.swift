import Foundation
import Testing
@testable import TankardCore
@testable import TankardAppModel

// 0.9.8 gauntlet fixes F1, F3, F4, F5, F6, F12 for an update that needs Linux.
@MainActor
struct V098GauntletFixesTests {
    func hcx(pinned: Bool = false) throws -> Package { try V098PlatformUpgradeTests().hcx(pinned: pinned) }

    // F1: the whole message, with the Pin advice, and no line clamp in the view.
    @Test func bannerKeepsThePinAdviceAndIsNotClamped() throws {
        let t = UpgradeBanner.text(try hcx())
        #expect(t.hasSuffix("Pin hcxtools to stop it being offered."))
        let src = try String(contentsOfFile: #filePath.replacingOccurrences(of: "Tests/TankardAppModelTests/V098GauntletFixesTests.swift",
                                                                              with: "Sources/TankardApp/DetailPane.swift"), encoding: .utf8)
        let block = try #require(src.range(of: "Text(UpgradeBanner.text(p))"))
        let next = src[block.upperBound...].prefix(400)
        #expect(!next.contains(".lineLimit("))
        #expect(next.contains("fixedSize(horizontal: false, vertical: true)"))
    }

    // F3: no compile warning, no "builds from source" text.
    @Test func noCompileWarningOrFromSourceTextForALinuxOnlyUpdate() throws {
        let p = try hcx()
        #expect(p.upgradeHasBottle != true)
        #expect(CompileClassifier().upgradeWarning(p) == nil)
        #expect(!p.noBottleDetail.contains("source") && !p.noBottleDetail.contains("compil"))
        #expect(p.subtitle == "Update needs Linux")
        // An ordinary no-bottle upgrade still warns.
        var q = p
        q.upgradeNeedsOS = nil
        #expect(CompileClassifier().upgradeWarning(q) != nil)
    }

    // F4
    @Test func pinnedPanelKeepsTheLinuxReason() throws {
        let t = PinnedNote.text(try hcx(pinned: true))
        #expect(t.contains("no longer supports macOS") && !t.contains("Unpin it to upgrade"))
        var q = try hcx(pinned: true)
        q.upgradeNeedsOS = nil
        #expect(PinnedNote.text(q).contains("Upgrade Anyway"))
        #expect(PinnedNote.text(q).contains("unpin it to upgrade"))
    }

    // F5
    @Test func notIncludedCountsTheLinuxOnlyUpdateToo() throws {
        var ready = try hcx(); ready.upgradeNeedsOS = nil; ready.id = "formula:ready"; ready.name = "ready"
        let linux = try hcx()
        var held = ready; held.pinned = true; held.id = "formula:held"; held.name = "held"
        let all = [ready, linux, held]
        let targets = all.filter(\.isUpgradeTarget)
        let s = StatusSummary(packages: all)
        let tab = all.filter(\.upgradeAvailable).count
        let (ready1, detail) = try #require(SummaryText.upgrades(s, targets: targets, unsupported: 1))
        #expect(ready1.hasPrefix("1 upgrade"))
        #expect(detail.hasSuffix("2 not included"))
        #expect(tab == 1 + 2)
        // Only a Linux-only one: nothing ready, one not included.
        let only = SummaryText.upgrades(StatusSummary(packages: [linux]), targets: [], unsupported: 1)
        #expect(only?.0 == "1 upgrade not included")
        // Without it the old numbers stay.
        #expect(SummaryText.upgrades(StatusSummary(packages: [linux]), targets: []) == nil)
    }

    // F6: a real run that fails with brew's Linux error offers no retry.
    @Test func noRetryAfterALinuxOnlyFailure() async throws {
        let r = try AppStoreTests().rig { args, output in
            if args.last == "homebrew/core/python@3.15" {
                output(Data("Error: Linux is required for this software.\n".utf8))
                return 1
            }
            if args.last == "homebrew/core/sqlite" {
                output(Data("Error: boom\n".utf8))
                return 1
            }
            return 0
        }
        defer { try? FileManager.default.removeItem(at: r.dir) }
        await r.store.start()
        await r.store.startUpgrade()
        let session = try #require(r.store.upgrade)
        #expect(await waitUntil { session.isFinished })
        let names = session.failedItems.map(\.package.name)
        #expect(names.contains("python@3.15"))
        let linuxItem = try #require(session.failedItems.first { $0.package.name == "python@3.15" })
        #expect(session.failureKindByItem[linuxItem.id] == .unsupportedPlatform)
        // Not red in the sheet; every other failure still is.
        #expect(session.failedForPlatformOnly(linuxItem))
        #expect(session.failedItems.filter { $0.id != linuxItem.id }.allSatisfy { !session.failedForPlatformOnly($0) })
        let retry = session.retryableItems.map(\.package.name)
        #expect(!retry.contains("python@3.15"))
        // A different failure is still retryable.
        if names.contains("sqlite") { #expect(retry.contains("sqlite")) }
    }

    // F12
    @Test func copyUpgradeCommandIsOffButEnabledElsewhere() throws {
        func copy(_ p: Package) throws -> MenuItemModel {
            let items = ContextMenus.installed(p, dependents: [], dependencies: [], compileWarning: nil, busy: false, kegPath: nil).compactMap(\.item)
            return try #require(items.first { $0.id == "copy-command" })
        }
        #expect(try !copy(try hcx()).isEnabled)
        var q = try hcx(); q.upgradeNeedsOS = nil
        #expect(try copy(q).isEnabled)
    }
}
