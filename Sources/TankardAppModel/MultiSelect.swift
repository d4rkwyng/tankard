import Foundation
import TankardCore

// 0.9.4: Cmd-click (and Shift-click) multi-select in the Installed table.
// `selectedIDs` holds every selected row; `selection` stays the one package
// the detail pane shows (the last clicked). The status bar's one Upgrade
// button adapts: with upgradable rows selected it upgrades only those
// ("Upgrade N Selected"), otherwise everything (as before).

extension AppStore {
    /// The table's selection changed to `ids` (a click, Cmd-click,
    /// Shift-click, Select All). The primary is the row just added when
    /// there is one, else the current primary if it is still selected, else
    /// the first selected row in `order` (the table's rows, top down).
    public func selectRows(_ ids: Set<Package.ID>, order: [Package.ID] = []) {
        let added = ids.subtracting(selectedIDs)
        let primary: Package.ID?
        if ids.isEmpty {
            primary = nil
        } else if added.count == 1 {
            primary = added.first
        } else if let s = selection, ids.contains(s) {
            primary = s
        } else {
            primary = order.first(where: ids.contains) ?? ids.sorted().first
        }
        adoptingRowSelection = true
        defer { adoptingRowSelection = false }
        if selectedIDs != ids { selectedIDs = ids }
        if selection != primary { selection = primary }
    }

    /// The Installed table's sort before a column header is clicked: by
    /// name, as the Finder sorts.
    public nonisolated static let defaultTableSort = [KeyPathComparator(\Package.name, comparator: .localizedStandard)]

    /// `packages` in the order the table shows them with `sort`. The
    /// table and the selection's fallback primary both use it.
    public nonisolated static func tableOrder(_ packages: [Package], sort: [KeyPathComparator<Package>]) -> [Package] {
        packages.sorted(using: sort)
    }

    /// The Installed table's rows, top down: the visible packages in the
    /// table's sort order.
    public var tableRows: [Package] { Self.tableOrder(visiblePackages, sort: tableSortOrder) }

    /// 0.9.4 (review): the rows a multi-selection keeps when the list
    /// changes (search, filter, refresh, a scan landing): only those the
    /// table still shows, so the status bar and ⌘U never upgrade a hidden
    /// row. The primary stays if it is visible, else the first kept row in
    /// the table's sort order (`tableRows`), else none. A lone selection is
    /// left as it was (Show in Installed may select a package before its row
    /// arrives; Show Dependencies lists rows other than the selected one).
    ///
    /// One pass, and the only one: it tells a multi-selection from a lone
    /// one by the count before it prunes anything, so removed rows and
    /// hidden ones go together. (A refresh that first dropped removed rows
    /// could shrink two selected rows to one hidden row, which the
    /// lone-selection rule then kept.)
    func reconcileSelectionWithVisibleRows() {
        guard selectedIDs.count > 1 else { return }
        let order = tableRows.map(\.id)
        let kept = selectedIDs.intersection(order)
        guard kept != selectedIDs else { return }
        selectRows(kept, order: order)
    }

    /// Esc in the Installed table: back to no selection. Not while a
    /// sheet, a plan or the progress panel's activity is up (Esc is
    /// theirs). Returns whether it cleared anything. Starts nothing.
    @discardableResult
    public func clearSelection() -> Bool {
        guard !isSheetPresented, upgradePlan == nil, !progressPanelHoldsActivity else { return false }
        guard selection != nil || !selectedIDs.isEmpty else { return false }
        selectRows([])
        return true
    }

    /// The selected packages (Installed tab) an Upgrade can run: upgrade
    /// available and not pinned, in the list's order. Rows without an
    /// upgrade don't count.
    public var selectedUpgradeTargets: [Package] {
        guard tab == .installed else { return [] }
        return upgradeTargets(selectedIDs)
    }

    /// The packages among `ids` an Upgrade can run (a right-click's rows).
    public func upgradeTargets(_ ids: Set<Package.ID>) -> [Package] {
        guard !ids.isEmpty else { return [] }
        return packages.filter { ids.contains($0.id) && $0.isManualUpgradeTarget }
    }

    /// 0.9.4 (QA hold, R3): the upgrade targets among `targets` that are
    /// selected but that the Installed table does not show now (the filter
    /// or the search hides them). A lone selection is kept when its row is
    /// hidden (`reconcileSelectionWithVisibleRows`), so the Upgrade button,
    /// Homebrew ▸ Upgrade and the plan name such a target instead of
    /// counting it. In the list's order. Reading it changes nothing.
    public func hiddenSelectedUpgradeTargets(among targets: [Package]) -> [Package] {
        guard tab == .installed else { return [] }
        let selected = targets.filter { selectedIDs.contains($0.id) }
        guard !selected.isEmpty else { return [] }
        let shown = Set(visiblePackages.map(\.id))
        return selected.filter { !shown.contains($0.id) }
    }

    /// Whether the status bar shows its Upgrade button and the pinned note
    /// beside it: on Installed only. On Discover it read as an action on
    /// the package in the detail pane, whose button is Install.
    public var showsUpgradeBarButton: Bool { tab == .installed }

    /// The status bar's Upgrade button: its label, help and VoiceOver name.
    /// The bar reads it when it renders and hands the same value to its
    /// click (`upgradeFromBar(_:)`). Reading it changes nothing.
    public var upgradeBarButton: UpgradeBarButton {
        let selected = selectedUpgradeTargets
        return selected.isEmpty
            ? UpgradeBarButton(scope: .all, count: upgradable.count, blockedNote: windowBrewActionsNote)
            : UpgradeBarButton(scope: .selected, count: selected.count, blockedNote: windowBrewActionsNote,
                               targetIDs: selected.map(\.id),
                               hiddenNames: hiddenSelectedUpgradeTargets(among: selected).map(\.name),
                               leftOutOfUpgradeAll: selected.filter { !$0.isUpgradeTarget }.map(\.name),
                               leftOutWaiting: selected.contains { $0.waitingUntil != nil })
    }

    /// The status bar's Upgrade, for the button the bar rendered (the one
    /// its label came from). "Upgrade": everything upgradable. "Upgrade N
    /// Selected": only the rows it named that are still upgradable, and
    /// nothing at all when none is (0.9.4, QA hold: a refresh, Auto-update
    /// or scan landing between the render and the click re-read the
    /// selection as empty, and the click became an Upgrade All, unconfirmed
    /// when nothing needed the plan). Never more than the button named,
    /// whatever the selection is now. The same plan and confirmation path
    /// either way (`requestUpgrade`).
    public func upgradeFromBar(_ button: UpgradeBarButton) async {
        switch button.scope {
        case .all:
            await requestUpgrade(nil)
        case .selected:
            let targets = upgradeTargets(Set(button.targetIDs))
            guard !targets.isEmpty else { return }
            await requestUpgrade(targets)
        }
    }

    /// The same with the button as it is now: the label and the action
    /// from one instant. No view calls it (the bar passes its own button).
    public func upgradeFromBar() async {
        await upgradeFromBar(upgradeBarButton)
    }
}

/// 0.9.4: the status bar's one Upgrade button, all upgrades or the selection.
public struct UpgradeBarButton: Equatable, Sendable {
    public enum Scope: Equatable, Sendable { case all, selected }
    public var scope: Scope
    /// How many packages it upgrades.
    public var count: Int
    /// Why brew buttons are off now (the progress panel), for the help.
    public var blockedNote: String?
    /// The rows "Upgrade N Selected" names (empty for all upgrades): its
    /// click upgrades no others.
    public var targetIDs: [Package.ID]
    /// 0.9.4 (QA hold, R3): the names of the rows among them that the
    /// filter or the search hides now (empty when every one is on screen).
    public var hiddenNames: [String]
    /// Selected rows Upgrade All leaves out (skipped versions or self-updating apps).
    public var leftOutOfUpgradeAll: [String]
    /// Some of them are still waiting (Wait before upgrading).
    public var leftOutWaiting: Bool

    public init(scope: Scope, count: Int, blockedNote: String? = nil, targetIDs: [Package.ID] = [],
                hiddenNames: [String] = [], leftOutOfUpgradeAll: [String] = [], leftOutWaiting: Bool = false) {
        self.scope = scope
        self.count = count
        self.blockedNote = blockedNote
        self.targetIDs = targetIDs
        self.hiddenNames = hiddenNames
        self.leftOutOfUpgradeAll = leftOutOfUpgradeAll
        self.leftOutWaiting = leftOutWaiting
    }

    /// Nothing to upgrade: "Up to date", disabled.
    public var isUpToDate: Bool { count == 0 }

    /// The button's text: "Upgrade" (the count pill beside it), "Upgrade
    /// N Selected", or "Up to date". 0.9.4 (QA hold, R3): "Upgrade wget
    /// (hidden by filter)" when the filter or the search hides the rows.
    public var title: String {
        if isUpToDate { return String(localized: "Up to date") }
        switch scope {
        case .all: return String(localized: "Upgrade")
        case .selected: return UpgradeMenu.hiddenTitle(count: count, hiddenNames: hiddenNames) ?? UpgradeMenu.selectionTitle(count: count)
        }
    }

    /// The count pill: only for all upgrades (the selection's title says N).
    public var showsCountPill: Bool { scope == .all && count > 0 }

    public var help: String { helpText }

    public var helpText: String {
        if isUpToDate { return String(localized: "Nothing to upgrade") }
        if let blockedNote { return blockedNote }
        switch scope {
        case .all:
            return count == 1 ? String(localized: "Upgrade the 1 package that has a newer version")
                : String(localized: "Upgrade the \(count) packages that have a newer version, one at a time")
        case .selected:
            let selectionHelp: String
            if !hiddenNames.isEmpty {
                selectionHelp = String(localized: "Upgrade only what is selected, including rows the list does not show: \(UpgradeMenu.hiddenMarked(hiddenNames))",
                                       bundle: L10n.bundle)
            } else {
                selectionHelp = String(localized: "Upgrade only the \(count) selected packages that have a newer version", bundle: L10n.bundle)
            }
            if leftOutWaiting {
                return String(localized: "\(selectionHelp). Upgrade All leaves out \(leftOutOfUpgradeAll.count) of these (\(UpgradeMenu.limitedNameList(leftOutOfUpgradeAll))) because they’re waiting or skipped versions, or self-updating apps.",
                              bundle: L10n.bundle)
            }
            if !leftOutOfUpgradeAll.isEmpty {
                return String(localized: "\(selectionHelp). Upgrade All leaves out \(leftOutOfUpgradeAll.count) of these (\(UpgradeMenu.limitedNameList(leftOutOfUpgradeAll))) because they’re skipped versions or self-updating apps.",
                              bundle: L10n.bundle)
            }
            return selectionHelp
        }
    }

    /// What VoiceOver reads for the button ("Upgrade, 5" read the pill as
    /// a bare number).
    public var accessibilityLabel: String {
        if isUpToDate { return String(localized: "Up to date") }
        switch scope {
        case .all: return String(localized: "Upgrade all \(count) packages", bundle: L10n.bundle)
        case .selected: return title
        }
    }
}

extension UpgradeMenu {
    /// 0.9.4: "Upgrade 3 Selected" (also "Upgrade 1 Selected").
    public static func selectionTitle(count: Int) -> String {
        String(localized: "Upgrade \(count) Selected", bundle: L10n.bundle)
    }

    /// 0.9.4: Homebrew ▸ Upgrade (⌘U) follows the selection: "Upgrade wget"
    /// for one target, "Upgrade 3 Selected" for several, "Upgrade Package"
    /// (off) for none.
    public static func selectedTitle(_ targets: [Package]) -> String {
        targets.count > 1 ? selectionTitle(count: targets.count) : selectedTitle(targets.first)
    }

    /// 0.9.4 (QA hold, R3): the same, naming the targets the filter or the
    /// search hides (`hidden`, among `targets`).
    public static func selectedTitle(_ targets: [Package], hidden: [Package]) -> String {
        hiddenTitle(count: targets.count, hiddenNames: hidden.map(\.name)) ?? selectedTitle(targets)
    }

    /// 0.9.4 (QA hold, R3): the title that names upgrade targets the filter
    /// or the search hides, nil when none is hidden. Every target hidden:
    /// "Upgrade wget (hidden by filter)". Some of `count`: "Upgrade 3
    /// Selected, including wget (hidden by filter)".
    public static func hiddenTitle(count: Int, hiddenNames: [String]) -> String? {
        guard !hiddenNames.isEmpty else { return nil }
        let marked = hiddenMarked(hiddenNames)
        return hiddenNames.count >= count
            ? String(localized: "Upgrade \(marked)")
            : String(localized: "\(selectionTitle(count: count)), including \(marked)", bundle: L10n.bundle)
    }

    /// "wget (hidden by filter)": the names by `hiddenNameList`'s rule,
    /// with the marker every surface uses (the button, ⌘U, the plan).
    public static func hiddenMarked(_ names: [String]) -> String {
        let sorted = names.sorted {
            let order = $0.localizedStandardCompare($1)
            return order == .orderedSame ? $0 < $1 : order == .orderedAscending
        }
        return String(localized: "\(limitedNameList(sorted)) (hidden by filter)", bundle: L10n.bundle)
    }

    /// The most names a label lists before "N more".
    public static let hiddenNamesShown = 3

    /// The names sorted as the Finder sorts, the first three, then "N
    /// more" for the rest, as the system writes a list: "ack, curl, git,
    /// and 2 more".
    public static func hiddenNameList(_ names: [String]) -> String {
        let sorted = names.sorted {
            let order = $0.localizedStandardCompare($1)
            return order == .orderedSame ? $0 < $1 : order == .orderedAscending
        }
        return limitedNameList(sorted)
    }

    /// The first `hiddenNamesShown` names, then "N more" for the rest, as
    /// the system writes a list. `names` is already in the order to show.
    public static func limitedNameList(_ names: [String]) -> String {
        var items = Array(names.prefix(hiddenNamesShown))
        let more = names.count - items.count
        if more > 0 { items.append(String(localized: "\(more) more", bundle: L10n.bundle)) }
        return ListFormatter.localizedString(byJoining: items)
    }
}
