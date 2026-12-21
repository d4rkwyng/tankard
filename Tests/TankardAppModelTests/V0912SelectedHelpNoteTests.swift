import Foundation
import Testing
import TankardCore
@testable import TankardAppModel

// tank-j1: "Upgrade N Selected" can take skipped versions and self-updating
// apps that Upgrade All leaves out. The button help names those rows.

private let packageRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

private let noMatch = "zzz-no-such-package-zzz"

@MainActor
struct V0912SelectedHelpNoteTests {
    func intelStore() async throws -> AppStore {
        let s = AppStore(deps: Demo.dependencies(.intelbrew, pace: 0), settings: testSettings())
        await s.start()
        #expect(s.upgradable.count >= 4, "the demo needs several upgrades")
        return s
    }

    func armStore() async throws -> AppStore {
        let s = AppStore(deps: Demo.dependencies(.arm64, pace: 0), settings: testSettings())
        await s.start()
        return s
    }

    func list(_ items: [String]) -> String { ListFormatter.localizedString(byJoining: items) }

    func selectedHelp(_ count: Int) -> String {
        count == 1
            ? "Upgrade only the 1 selected package that has a newer version"
            : "Upgrade only the \(count) selected packages that have a newer version"
    }

    func leftOutHelp(_ selectionHelp: String, names: [String]) -> String {
        let listed = UpgradeMenu.limitedNameList(names)
        return "\(selectionHelp). Upgrade All leaves out \(names.count) of these (\(listed)) because they’re skipped versions or self-updating apps."
    }

    func quietFormula(_ s: AppStore) throws -> Package {
        try #require(s.upgradable.first {
            $0.kind == .formula && !UpgradePlan(packages: [$0], classifier: s.deps.classifier).needsConfirmation
        })
    }

    @Test func aSelectedSkippedVersionIsNamedInTheHelp() async throws {
        let s = try await intelStore()
        let up = try quietFormula(s)
        s.setVersionSkipped(up, true)
        let skipped = try #require(s.packages.first { $0.id == up.id })
        #expect(skipped.versionSkipped == true)
        #expect(skipped.isManualUpgradeTarget)
        #expect(!skipped.isUpgradeTarget)
        s.selectRows([skipped.id])
        let b = s.upgradeBarButton
        #expect(b.scope == .selected)
        #expect(b.leftOutOfUpgradeAll == [skipped.name])
        #expect(b.helpText == leftOutHelp(selectedHelp(1), names: [skipped.name]))
        #expect(b.help == b.helpText)
    }

    @Test func aSelectedSelfUpdatingAppIsNamedInTheHelp() async throws {
        let s = try await armStore()
        let ts = try #require(s.packages.first { $0.name == "tailscale-app" })
        #expect(ts.selfUpdateHeld == true)
        #expect(ts.isManualUpgradeTarget)
        #expect(!ts.isUpgradeTarget)
        s.selectRows([ts.id])
        let b = s.upgradeBarButton
        #expect(b.scope == .selected)
        #expect(b.leftOutOfUpgradeAll == [ts.name])
        #expect(b.helpText == leftOutHelp(selectedHelp(1), names: [ts.name]))
    }

    @Test func mixedSelectionNamesOnlyTheLeftOutRows() async throws {
        let s = try await intelStore()
        let keep = try quietFormula(s)
        let victim = try #require(s.upgradable.first { $0.id != keep.id && $0.kind == .formula })
        s.setVersionSkipped(victim, true)
        let skipped = try #require(s.packages.first { $0.id == victim.id })
        s.selectRows([keep.id, skipped.id])
        let b = s.upgradeBarButton
        #expect(b.count == 2)
        #expect(b.leftOutOfUpgradeAll == [skipped.name])
        #expect(b.helpText == leftOutHelp(selectedHelp(2), names: [skipped.name]))
        #expect(b.helpText.contains(keep.name) == false)
    }

    @Test func aVisibleUpgradeAllTargetKeepsTheOldHelp() async throws {
        let s = try await intelStore()
        let ups = Array(s.upgradable.prefix(2))
        s.selectRows(Set(ups.map(\.id)))
        let b = s.upgradeBarButton
        #expect(b.leftOutOfUpgradeAll.isEmpty)
        #expect(b.helpText == selectedHelp(2))
    }

    @Test func hiddenRowsAndLeftOutRowsBothAppearInTheHelp() async throws {
        let s = try await intelStore()
        let up = try quietFormula(s)
        s.setVersionSkipped(up, true)
        let skipped = try #require(s.packages.first { $0.id == up.id })
        s.selectRows([skipped.id])
        s.search = noMatch
        #expect(s.visiblePackages.isEmpty)
        let b = s.upgradeBarButton
        #expect(b.hiddenNames == [skipped.name])
        #expect(b.leftOutOfUpgradeAll == [skipped.name])
        let hiddenHelp = "Upgrade only what is selected, including rows the list does not show: \(skipped.name) (hidden by filter)"
        #expect(b.helpText == leftOutHelp(hiddenHelp, names: [skipped.name]))
    }

    @Test func moreThanThreeLeftOutNamesAreTruncated() {
        let names = ["wget", "curl", "git", "bat"]
        let b = UpgradeBarButton(scope: .selected, count: 4, leftOutOfUpgradeAll: names)
        #expect(b.helpText == leftOutHelp(selectedHelp(4), names: names))
        #expect(b.helpText.contains(list(["wget", "curl", "git", "1 more"])))
        #expect(!b.helpText.contains("bat"))
    }

    @Test func sixLeftOutNamesUseTheSameTruncation() {
        let names = ["wget", "curl", "git", "bat", "zstd", "hexyl"]
        let b = UpgradeBarButton(scope: .selected, count: 6, leftOutOfUpgradeAll: names)
        #expect(b.helpText.contains(list(["wget", "curl", "git", "3 more"])))
        for gone in ["bat", "zstd", "hexyl"] { #expect(!b.helpText.contains(gone)) }
    }

    @Test func hiddenAndLeftOutTruncationStayIndependent() {
        let hidden = ["bat", "curl", "git", "wget"]
        let left = ["hexyl", "xz", "zstd", "ruby"]
        let b = UpgradeBarButton(scope: .selected, count: 4, hiddenNames: hidden, leftOutOfUpgradeAll: left)
        let hiddenHelp = "Upgrade only what is selected, including rows the list does not show: "
            + "\(list(["bat", "curl", "git", "1 more"])) (hidden by filter)"
        #expect(b.helpText == leftOutHelp(hiddenHelp, names: left))
        #expect(!b.helpText.contains("wget"))
        #expect(!b.helpText.contains("ruby"))
    }

    @Test func blockedNoteStillWinsTheHelp() {
        let b = UpgradeBarButton(scope: .selected, count: 1, blockedNote: "Busy",
                                 leftOutOfUpgradeAll: ["sqlite"])
        #expect(b.helpText == "Busy")
        #expect(b.help == "Busy")
    }

    @Test func upgradeAllHelpIsUnchanged() {
        let b = UpgradeBarButton(scope: .all, count: 2, leftOutOfUpgradeAll: ["sqlite"])
        #expect(b.helpText == "Upgrade the 2 packages that have a newer version, one at a time")
    }

    @Test func limitedNameListDoesNotSort() {
        #expect(UpgradeMenu.limitedNameList(["wget", "curl"]) == list(["wget", "curl"]))
        #expect(UpgradeMenu.hiddenNameList(["wget", "curl"]) == list(["curl", "wget"]))
    }

    @Test func theNewHelpStringIsTranslated() throws {
        let data = try Data(contentsOf: packageRoot.appendingPathComponent("Resources/Localizable.xcstrings"))
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let strings = try #require(json["strings"] as? [String: [String: Any]])
        let key = "%@. Upgrade All leaves out %lld of these (%@) because they’re skipped versions or self-updating apps."
        let locs = try #require(strings[key]?["localizations"] as? [String: Any], "\(key)")
        for lang in ["de", "fr", "es", "ja", "zh-Hans", "pt-BR", "it", "ko"] {
            #expect(locs[lang] != nil, "\(key): \(lang)")
        }
    }
}
