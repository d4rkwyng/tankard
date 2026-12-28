import AppKit
import SwiftUI
import TankardAppModel
import TankardCore

// v0.3: right-click menus. Which items appear comes from
// `ContextMenus` (TankardAppModel, tested); here they're rendered and each
// action goes to the same store call the detail panes use.

/// Renders a `[MenuEntry]` as menu buttons and dividers.
struct MenuEntries: View {
    var entries: [MenuEntry]
    var perform: (MenuItemModel.Action) -> Void

    var body: some View {
        ForEach(Array(entries.enumerated()), id: \.offset) { _, entry in
            switch entry {
            case .separator:
                Divider()
            case .item(let item):
                Button(role: item.isDestructive ? .destructive : nil) {
                    perform(item.action)
                } label: {
                    Label(item.title, systemImage: item.systemImage)
                }
                .disabled(!item.isEnabled)
            }
        }
    }
}

@MainActor
enum ContextMenuActions {
    static func copy(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }

    static func open(_ url: URL) {
        // 0.8.8 (security review #4): menu links come from package data.
        guard WebURL.isWeb(url) else { return }
        NSWorkspace.shared.open(url)
    }

    static func reveal(_ paths: [String]) {
        NSWorkspace.shared.activateFileViewerSelecting(paths.map { URL(fileURLWithPath: $0) })
    }

    /// The Installed table's row menu: the clicked row, or (0.9.4) a
    /// right-click on a multi-selection: Upgrade N Selected.
    @ViewBuilder
    static func installed(store: AppStore, ids: Set<Package.ID>) -> some View {
        if ids.count > 1 {
            let selected = store.packages.filter { ids.contains($0.id) }
            let targets = store.upgradeTargets(ids)
            let reinstall = store.reinstallTargets(ids)
            MenuEntries(entries: ContextMenus.installedSelection(
                packages: selected, among: store.packages,
                busy: store.isBusy || store.progressPanelHoldsActivity)) { action in
                    performSelection(action, ids: ids, upgrade: targets, reinstall: reinstall, store: store)
                }
        } else if let id = ids.first, let p = store.packages.first(where: { $0.id == id }) {
            MenuEntries(entries: ContextMenus.installed(
                p,
                dependents: store.dependents(of: p),
                dependencies: Dependents.dependencies(of: p, among: store.packages),
                compileWarning: store.deps.classifier.upgradeWarning(p),
                busy: store.isBusy || store.progressPanelHoldsActivity || store.homebrewMutationsBlocked,
                kegPath: existingKegPath(p, store: store),
                appsOnDisk: ContextMenus.appsOnDisk(p, exists: store.pathExists),
                upgradeCommand: store.insights.upgradeDisplay(for: p),
                upgradeAnywayAllowed: PinnedUpgradeAnyway.visible(for: p, store: store))) { action in
                    perform(action, on: p, store: store)
                }
        }
    }

    private static func existingKegPath(_ p: Package, store: AppStore) -> String? {
        guard let host = store.report?.host, let path = ContextMenus.kegPath(p, host: host),
              store.pathExists(path) else { return nil }
        return path
    }

    static func perform(_ action: MenuItemModel.Action, on p: Package, store: AppStore) {
        switch action {
        case .upgrade: Task { await store.requestUpgrade([p]) }
        case .upgradeAnyway: store.requestPinnedUpgradeAnyway(p)
        case .replaceWithBottle: Task { await store.startReplaceWithBottle([p]) }
        case .reinstall: Task { await store.requestReinstall([p]) }
        case .uninstall:
            store.selection = p.id
            store.requestUninstall(p)
        case .copy(let s): copy(s)
        case .open(let url): open(url)
        case .revealInFinder(let paths): reveal(paths)
        case .showDependencies: store.showDependencies(of: p)
        case .showDependents: store.showDependents(of: p)
        case .pin: store.setPinned(p, true)
        case .unpin: store.setPinned(p, false)
        case .skipVersion(let on): store.setVersionSkipped(p, on)
        case .install, .showInInstalled: break // Discover only
        case .upgradeSelected, .reinstallSelected, .uninstallSelected, .replaceSelected, .pinSelected, .unpinSelected:
            break // a multi-selection's (installed(store:ids:))
        }
    }

    static func performSelection(_ action: MenuItemModel.Action, ids: Set<Package.ID>,
                                 upgrade: [Package], reinstall: [Package], store: AppStore) {
        switch action {
        case .upgradeSelected:
            if !upgrade.isEmpty { Task { await store.requestUpgrade(upgrade) } }
        case .reinstallSelected:
            if !reinstall.isEmpty { Task { await store.requestReinstall(reinstall) } }
        case .uninstallSelected:
            store.requestUninstall(store.packages.filter { ids.contains($0.id) })
        case .replaceSelected:
            Task { await store.startReplaceWithBottle(store.packages.filter { ids.contains($0.id) && BottleReplacement.isEligible($0) }) }
        case .pinSelected:
            for p in store.packages where ids.contains(p.id) && PinCommands.offered(for: p) && !p.pinned {
                store.setPinned(p, true)
            }
        case .unpinSelected:
            for p in store.packages where ids.contains(p.id) && PinCommands.offered(for: p) && p.pinned {
                store.setPinned(p, false)
            }
        case .copy(let s): copy(s)
        default: break
        }
    }

    /// Discover's row menu.
    @ViewBuilder
    static func discover(store: AppStore, discover: DiscoverStore, ids: Set<CatalogEntry.ID>) -> some View {
        if let id = ids.first, let e = discover.results.first(where: { $0.id == id }) {
            MenuEntries(entries: ContextMenus.discover(
                e,
                installed: store.installedIDs.contains(e.id),
                compileWarning: store.deps.classifier.installWarning(e),
                busy: store.windowBrewActionsBlocked,
                safetyConfirm: store.installNeedsSafetyConfirmation(e))) { action in
                    switch action {
                    case .install(let confirmCompile):
                        // The detail pane's button: the confirmation sheet
                        // hangs off the selected entry, so select it first.
                        if confirmCompile {
                            discover.selection = e.id
                            discover.confirmInstall = e.id
                        } else {
                            Task { await store.startInstall(e) }
                        }
                    case .showInInstalled:
                        store.showInInstalled(e.id)
                    case .copy(let s): copy(s)
                    case .open(let url): open(url)
                    default: break
                    }
                }
        }
    }
}
