import Foundation
import Testing
import TankardCore
@testable import TankardAppModel

// 0.9.4 (QA hold, R3): a lone selection is kept when the filter or the
// search hides its row (by design: `reconcileSelectionWithVisibleRows`).
// The status bar then read "Upgrade 1 Selected" for a row the user could
// not see. Label only: the button (title, help, VoiceOver name), Homebrew ▸
// Upgrade (⌘U) and the plan page now name the hidden package(s), "Upgrade
// wget (hidden by filter)". The selection, the targets and what a click
// upgrades are as before.

private let packageRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

private let noMatch = "zzz-no-such-package-zzz"

@MainActor
struct V094HiddenSelectionLabelTests {
    /// The Intelbrew demo, recording every queued brew command.
    func store() async throws -> (AppStore, EnvLog) {
        var deps = Demo.dependencies(.intelbrew, pace: 0)
        let envs = EnvLog()
        deps.streamRunner = RecordingRunner(inner: deps.streamRunner, log: envs)
        let s = AppStore(deps: deps, settings: testSettings())
        await s.start()
        #expect(s.upgradable.count >= 4, "the demo needs several upgrades")
        return (s, envs)
    }

    func needsPlan(_ s: AppStore, _ p: Package) -> Bool {
        var plan = UpgradePlan(packages: [p], classifier: s.deps.classifier)
        plan.runningApps = s.runningCaskApps([p])
        return plan.needsConfirmation
    }

    /// What the click queued: the plan's rows, or the run's packages.
    func queued(_ s: AppStore) -> [Package.ID]? {
        s.upgradePlan.map { $0.rows.map(\.package.id) } ?? s.upgrade?.packages.map(\.id)
    }

    /// "a, b, c, and 2 more" as the system's list format writes it.
    func list(_ items: [String]) -> String { ListFormatter.localizedString(byJoining: items) }

    // MARK: a lone hidden selection

    @Test func aLoneSelectionHiddenByTheSearchIsNamedOnTheButton() async throws {
        let (s, _) = try await store()
        let up = try #require(s.upgradable.first)
        s.selectRows([up.id])
        #expect(s.upgradeBarButton.title == "Upgrade 1 Selected")
        s.search = noMatch
        #expect(s.visiblePackages.isEmpty)
        // The selection is as before: kept.
        #expect(s.selectedIDs == [up.id])
        #expect(s.selection == up.id)
        #expect(s.selectedUpgradeTargets.map(\.id) == [up.id])
        let b = s.upgradeBarButton
        #expect(b.scope == .selected)
        #expect(b.count == 1)
        #expect(b.targetIDs == [up.id])
        #expect(b.hiddenNames == [up.name])
        #expect(b.title == "Upgrade \(up.name) (hidden by filter)")
        #expect(b.accessibilityLabel == "Upgrade \(up.name) (hidden by filter)")
        #expect(b.help == "Upgrade only what is selected, including rows the list does not show: \(up.name) (hidden by filter)")
        #expect(!b.showsCountPill)
        #expect(!b.isUpToDate)
    }

    /// Changing the filter still drops a lone selection it hides (0.8.8,
    /// `dropSelectionHiddenByFilter`), so a filter hides a lone selection
    /// only when the selection comes after it (Show in Installed, a scan
    /// landing). Here: selected under the filter.
    @Test func aLoneSelectionHiddenByTheFilterIsNamedOnTheButton() async throws {
        let (s, _) = try await store()
        let up = try #require(s.upgradable.first)
        // An upgrade target is never pinned: the Pinned filter hides it.
        s.filter = .pinned
        s.selectRows([up.id])
        #expect(!s.visiblePackages.contains { $0.id == up.id })
        #expect(s.selectedIDs == [up.id])
        let b = s.upgradeBarButton
        #expect(b.title == "Upgrade \(up.name) (hidden by filter)")
        #expect(b.accessibilityLabel == "Upgrade \(up.name) (hidden by filter)")
        #expect(b.targetIDs == [up.id])
        // Back in view: the old label.
        s.filter = .all
        #expect(s.selectedIDs == [up.id])
        #expect(s.upgradeBarButton.title == "Upgrade 1 Selected")
        #expect(s.upgradeBarButton.hiddenNames.isEmpty)
        // As before: a filter change that hides a lone selection drops it.
        s.filter = .pinned
        #expect(s.selectedIDs.isEmpty)
        #expect(s.selection == nil)
        #expect(s.upgradeBarButton.scope == .all)
    }

    @Test func theHiddenTargetsAreTheSelectedOnesTheTableDoesNotShow() async throws {
        let (s, _) = try await store()
        let ups = Array(s.upgradable.prefix(2))
        s.selectRows([ups[0].id])
        #expect(s.hiddenSelectedUpgradeTargets(among: s.selectedUpgradeTargets).isEmpty)
        s.search = noMatch
        #expect(s.hiddenSelectedUpgradeTargets(among: s.selectedUpgradeTargets).map(\.id) == [ups[0].id])
        // Not a package that is hidden but not selected.
        #expect(s.hiddenSelectedUpgradeTargets(among: ups).map(\.id) == [ups[0].id])
        #expect(s.hiddenSelectedUpgradeTargets(among: [ups[1]]).isEmpty)
        #expect(s.hiddenSelectedUpgradeTargets(among: []).isEmpty)
        // Reading it changed nothing.
        #expect(s.selectedIDs == [ups[0].id])
        #expect(s.search == noMatch)
    }

    // MARK: visible selections read as before

    @Test func aVisibleSelectionKeepsItsLabel() async throws {
        let (s, _) = try await store()
        let ups = Array(s.upgradable.prefix(3))
        s.selectRows([ups[0].id])
        var b = s.upgradeBarButton
        #expect(b.title == "Upgrade 1 Selected")
        #expect(b.accessibilityLabel == "Upgrade 1 Selected")
        #expect(b.help == "Upgrade only the 1 selected package that has a newer version")
        #expect(b.hiddenNames.isEmpty)
        #expect(UpgradeMenu.selectedTitle(s.selectedUpgradeTargets, hidden: s.hiddenSelectedUpgradeTargets(among: s.selectedUpgradeTargets))
            == "Upgrade \(ups[0].name)")
        s.selectRows(Set(ups.map(\.id)))
        b = s.upgradeBarButton
        #expect(b.title == "Upgrade 3 Selected")
        #expect(b.accessibilityLabel == "Upgrade 3 Selected")
        #expect(b.help == "Upgrade only the 3 selected packages that have a newer version")
        #expect(b.hiddenNames.isEmpty)
        #expect(UpgradeMenu.selectedTitle(s.selectedUpgradeTargets, hidden: s.hiddenSelectedUpgradeTargets(among: s.selectedUpgradeTargets))
            == "Upgrade 3 Selected")
        #expect(UpgradeMenu.selectedTitle([], hidden: []) == "Upgrade Package")
    }

    // MARK: several hidden (the naming rule)

    @Test func severalHiddenAreNamedSortedUpToThreeThenAndNMore() {
        func button(_ names: [String], count: Int? = nil) -> UpgradeBarButton {
            UpgradeBarButton(scope: .selected, count: count ?? names.count, hiddenNames: names)
        }
        #expect(button(["wget"]).title == "Upgrade wget (hidden by filter)")
        #expect(button(["wget", "curl"]).title == "Upgrade \(list(["curl", "wget"])) (hidden by filter)")
        #expect(button(["wget", "curl", "git"]).title == "Upgrade \(list(["curl", "git", "wget"])) (hidden by filter)")
        // Four: three names and "1 more".
        let four = button(["wget", "curl", "git", "ack"])
        #expect(four.title == "Upgrade \(list(["ack", "curl", "git", "1 more"])) (hidden by filter)")
        #expect(!four.title.contains("wget"))
        // Six: three names and "3 more".
        let six = button(["wget", "curl", "git", "ack", "zstd", "jq"])
        #expect(six.title == "Upgrade \(list(["ack", "curl", "git", "3 more"])) (hidden by filter)")
        #expect(six.accessibilityLabel == six.title)
        #expect(six.help == "Upgrade only what is selected, including rows the list does not show: "
            + "\(list(["ack", "curl", "git", "3 more"])) (hidden by filter)")
        for gone in ["jq", "wget", "zstd"] { #expect(!six.title.contains(gone)) }
    }

    @Test func someHiddenAmongVisibleOnesAreNamedBesideTheCount() {
        let b = UpgradeBarButton(scope: .selected, count: 3, hiddenNames: ["wget"])
        #expect(b.title == "Upgrade 3 Selected, including wget (hidden by filter)")
        #expect(b.accessibilityLabel == "Upgrade 3 Selected, including wget (hidden by filter)")
        #expect(b.help == "Upgrade only what is selected, including rows the list does not show: wget (hidden by filter)")
        // Nothing hidden, nothing to upgrade, all upgrades: as before.
        #expect(UpgradeBarButton(scope: .selected, count: 3).title == "Upgrade 3 Selected")
        #expect(UpgradeBarButton(scope: .selected, count: 0, hiddenNames: ["wget"]).title == "Up to date")
        #expect(UpgradeBarButton(scope: .all, count: 2).title == "Upgrade")
        // The progress panel's note still wins the help.
        #expect(UpgradeBarButton(scope: .selected, count: 1, blockedNote: "Busy", hiddenNames: ["wget"]).help == "Busy")
    }

    /// A multi-selection is pruned to the rows on screen whenever the list
    /// changes, so several hidden rows only come from a selection made
    /// under the filter. The label names them all the same.
    @Test func severalHiddenRowsInTheStoreAreNamedByTheRule() async throws {
        let (s, _) = try await store()
        let ups = Array(s.upgradable.prefix(4))
        s.search = noMatch
        s.selectRows(Set(ups.map(\.id)))
        #expect(s.selectedUpgradeTargets.map(\.id) == ups.map(\.id))
        let b = s.upgradeBarButton
        #expect(b.count == 4)
        #expect(Set(b.hiddenNames) == Set(ups.map(\.name)))
        let sorted = ups.map(\.name).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        #expect(b.title == "Upgrade \(list(Array(sorted.prefix(3)) + ["1 more"])) (hidden by filter)")
        #expect(b.targetIDs == ups.map(\.id))
    }

    @Test func aMixedSelectionInTheStoreNamesOnlyTheHiddenRow() async throws {
        let (s, _) = try await store()
        let ups = Array(s.upgradable.prefix(2))
        // Only ups[0] is on screen.
        let term = try #require(([ups[0].fullName, ups[0].name]).first { q in
            AppStore.matches(ups[0], q.lowercased()) && !AppStore.matches(ups[1], q.lowercased())
        })
        s.search = term
        s.selectRows(Set(ups.map(\.id)))
        let b = s.upgradeBarButton
        #expect(b.count == 2)
        #expect(b.hiddenNames == [ups[1].name])
        #expect(b.title == "Upgrade 2 Selected, including \(ups[1].name) (hidden by filter)")
        #expect(UpgradeMenu.selectedTitle(s.selectedUpgradeTargets, hidden: s.hiddenSelectedUpgradeTargets(among: s.selectedUpgradeTargets))
            == "Upgrade 2 Selected, including \(ups[1].name) (hidden by filter)")
    }

    // MARK: Homebrew ▸ Upgrade (⌘U)

    @Test func theMenuTitleNamesAHiddenTarget() async throws {
        let (s, _) = try await store()
        let up = try #require(s.upgradable.first)
        s.selectRows([up.id])
        s.search = noMatch
        let shown = s.selectedUpgradeTargets
        #expect(UpgradeMenu.selectedTitle(shown, hidden: s.hiddenSelectedUpgradeTargets(among: shown))
            == "Upgrade \(up.name) (hidden by filter)")
        // The same words as the status bar.
        #expect(UpgradeMenu.selectedTitle(shown, hidden: s.hiddenSelectedUpgradeTargets(among: shown)) == s.upgradeBarButton.title)
    }

    @Test func theMenuAndThePlanPageShowTheHiddenNames() throws {
        let app = try String(contentsOf: packageRoot.appendingPathComponent("Sources/TankardApp/TankardApp.swift"), encoding: .utf8)
        #expect(app.contains("Button(UpgradeMenu.selectedTitle(shown, hidden: store.hiddenSelectedUpgradeTargets(among: shown))) {"))
        let sheets = try String(contentsOf: packageRoot.appendingPathComponent("Sources/TankardApp/ActivitySheets.swift"), encoding: .utf8)
        #expect(sheets.contains("if let note = plan.hiddenNote {"))
    }

    // MARK: the plan page (the confirmation)

    @Test func thePlanOfAHiddenSelectionNamesIt() async throws {
        let (s, envs) = try await store()
        let up = try #require(s.upgradable.first { needsPlan(s, $0) }, "the demo has an upgrade that shows the plan")
        s.selectRows([up.id])
        s.search = noMatch
        let b = s.upgradeBarButton
        #expect(b.title == "Upgrade \(up.name) (hidden by filter)")
        await s.upgradeFromBar(b)
        let plan = try #require(s.upgradePlan)
        #expect(s.showUpgradeSheet)
        #expect(plan.rows.map(\.package.id) == [up.id])
        #expect(plan.hiddenNote == "Selected but not shown in the list: \(up.name) (hidden by filter)")
        // Nothing ran before the confirmation, and the selection is as it was.
        #expect(s.upgrade == nil)
        #expect(envs.calls.isEmpty)
        #expect(s.selectedIDs == [up.id])
        #expect(s.search == noMatch)
        // A read while the plan is open keeps the line.
        s.revalidateUpgradePlan()
        #expect(s.upgradePlan?.hiddenNote == "Selected but not shown in the list: \(up.name) (hidden by filter)")
    }

    @Test func thePlanOfAVisibleSelectionHasNoHiddenLine() async throws {
        let (s, _) = try await store()
        let up = try #require(s.upgradable.first { needsPlan(s, $0) })
        s.selectRows([up.id])
        await s.upgradeFromBar(s.upgradeBarButton)
        let plan = try #require(s.upgradePlan)
        #expect(plan.rows.map(\.package.id) == [up.id])
        #expect(plan.hiddenNote == nil)
        #expect(plan.hiddenIDs.isEmpty)
    }

    /// A hidden package that is not selected (a Retry, an offer) is not
    /// called a hidden selection, and Upgrade All names none.
    @Test func aPlanForUnselectedOrAllPackagesHasNoHiddenLine() async throws {
        let (s, _) = try await store()
        let up = try #require(s.upgradable.first { needsPlan(s, $0) })
        s.search = noMatch
        await s.requestUpgrade([up])
        #expect(s.upgradePlan?.rows.map(\.package.id) == [up.id])
        #expect(s.upgradePlan?.hiddenNote == nil)
        s.cancelUpgradePlan()
        s.selectRows([up.id])
        await s.requestUpgrade(nil)
        let all = try #require(s.upgradePlan)
        #expect(all.rows.count == s.upgradable.count)
        #expect(all.hiddenNote == nil)
    }

    @Test func thePlanNamesSeveralHiddenByTheSameRule() async throws {
        let (s, _) = try await store()
        let ups = Array(s.upgradable.prefix(4))
        var plan = UpgradePlan(packages: ups, classifier: s.deps.classifier)
        #expect(plan.hiddenNote == nil)
        plan.hiddenIDs = Set(ups.map(\.id))
        let sorted = ups.map(\.name).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        #expect(plan.hiddenNote == "Selected but not shown in the list: \(list(Array(sorted.prefix(3)) + ["1 more"])) (hidden by filter)")
        // Only packages the plan has.
        plan.hiddenIDs = [ups[0].id, "not-in-the-plan"]
        #expect(plan.hiddenNote == "Selected but not shown in the list: \(ups[0].name) (hidden by filter)")
    }

    // MARK: the click upgrades what it did before

    /// A hidden lone selection whose upgrade needs no plan starts at once,
    /// as it did: the label named it before the click.
    @Test func aHiddenSelectionStillUpgradesTheSameTarget() async throws {
        let (s, _) = try await store()
        let up = try #require(s.upgradable.first { !needsPlan(s, $0) }, "the demo has an upgrade that starts at once")
        s.selectRows([up.id])
        s.search = noMatch
        let b = s.upgradeBarButton
        #expect(b.title == "Upgrade \(up.name) (hidden by filter)")
        #expect(b.targetIDs == [up.id])
        await s.upgradeFromBar(b)
        #expect(s.upgradePlan == nil)
        #expect(s.upgrade?.packages.map(\.id) == [up.id])
        #expect(s.selectedIDs == [up.id])
    }

    @Test func aHiddenAndAVisibleSelectionQueueTheSameTargets() async throws {
        let (visible, _) = try await store()
        let (hidden, _) = try await store()
        let up = try #require(visible.upgradable.first)
        visible.selectRows([up.id])
        hidden.selectRows([up.id])
        hidden.search = noMatch
        #expect(visible.upgradeBarButton.title == "Upgrade 1 Selected")
        #expect(hidden.upgradeBarButton.title == "Upgrade \(up.name) (hidden by filter)")
        #expect(visible.upgradeBarButton.targetIDs == hidden.upgradeBarButton.targetIDs)
        #expect(visible.upgradeBarButton.count == hidden.upgradeBarButton.count)
        await visible.upgradeFromBar(visible.upgradeBarButton)
        await hidden.upgradeFromBar(hidden.upgradeBarButton)
        #expect(queued(visible) == [up.id])
        #expect(queued(hidden) == queued(visible))
        #expect((visible.upgradePlan == nil) == (hidden.upgradePlan == nil))
        #expect(visible.upgradePlan?.needsConfirmation == hidden.upgradePlan?.needsConfirmation)
    }

    // MARK: localization

    @Test func theNewStringsAreTranslated() throws {
        let data = try Data(contentsOf: packageRoot.appendingPathComponent("Resources/Localizable.xcstrings"))
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let strings = try #require(json["strings"] as? [String: [String: Any]])
        for key in ["%@ (hidden by filter)", "%@, including %@", "%lld more",
                    "Upgrade only what is selected, including rows the list does not show: %@",
                    "Selected but not shown in the list: %@"] {
            let locs = try #require(strings[key]?["localizations"] as? [String: Any], "\(key)")
            for lang in ["de", "fr", "es", "ja", "zh-Hans", "pt-BR", "it", "ko"] {
                #expect(locs[lang] != nil, "\(key): \(lang)")
            }
        }
    }
}
