import SwiftUI
import TankardAppModel
import TankardCore

/// "Uninstall xz?" with the exact command. When installed packages still
/// need it, the sheet lists them and offers no Uninstall button. 0.8: a
/// pinned package (brew refuses it and still exits 0) offers Unpin and
/// Uninstall instead.
struct UninstallSheet: View {
    @Bindable var store: AppStore
    var package: Package
    @Environment(\.theme) private var theme

    var body: some View {
        if store.uninstallPackages.count > 1 {
            multiBody
        } else {
            singleBody
        }
    }

    @ViewBuilder
    private var singleBody: some View {
        let dependents = store.dependents(of: package)
        let pinned = dependents.isEmpty && package.pinned
        // 0.8: what nothing would need any more (only this package's own dependencies).
        let orphans = dependents.isEmpty ? store.uninstallOrphans(of: package) : []
        // With "Also remove its settings and data" on, the step brew will get.
        let step = store.uninstallAsConfirmed(package)
        let command = AppStore.uninstallDisplay(step)
        // An earlier uninstall stopped partway: this one finishes it, unless
        // there is an app at its place again.
        let half = dependents.isEmpty && !pinned ? store.halfRemoved[package.id] : nil
        let twoCopies = half?.canRecover == false
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                // 0.8.6 (UI L7): not the lock, which means "needs your password" elsewhere.
                Image(systemName: pinned ? "pin.fill" : dependents.isEmpty ? "trash" : "link.badge.plus")
                    .font(.system(size: 26))
                    .foregroundStyle(dependents.isEmpty && !pinned ? Color.red : Color.orange)
                    .frame(width: 40)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(pinned ? String(localized: "\(package.name) is pinned")
                         : twoCopies ? half.map(HalfRemovedText.title) ?? ""
                         : half != nil ? String(localized: "Finish uninstalling \(package.name)?")
                         : dependents.isEmpty ? String(localized: "Uninstall \(package.name)?") : String(localized: "\(package.name) can't be uninstalled"))
                        .font(.system(size: 14, weight: .bold))
                    Text(pinned
                         ? String(localized: "Homebrew doesn't uninstall pinned packages. Unpin \(package.name) first, or keep it.")
                         : twoCopies ? half.map(HalfRemovedText.body) ?? ""
                         : dependents.isEmpty
                         ? AppStore.uninstallSummary(step, dependenciesStay: orphans.isEmpty)
                         : String(localized: "These installed packages need it. Uninstall them first, or keep \(package.name)."))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if twoCopies {
                EmptyView()
            } else if dependents.isEmpty {
                if !pinned, let review = store.leftoverReview, review.packageID == package.id { LeftoverSection(store: store, review: review) }
                if !orphans.isEmpty { orphanSection(orphans) }
                // 0.8.5 (newbie review M3): the exact commands under Details.
                CommandDetails(commands: (pinned ? [PinCommands.display(pin: false, for: package)] : []) + [command]
                               + (store.uninstallRemovesOrphans && !orphans.isEmpty
                                  ? [orphans.map { AppStore.uninstallDisplay($0) }.joined(separator: "\n")] : []))
                // 0.8.3: a pkg cask's uninstall runs sudo (pkgutil, its files).
                if AdminPassword.required(step) {
                    AdminPasswordNote(names: [package.name], helper: store.deps.askpassHelper != nil, uninstall: true,
                                      foreign: store.foreignAskpass())
                    if let line = HalfRemovedText.passwordLine(step) {
                        Text(line).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(dependents) { d in
                        HStack(spacing: 6) {
                            Image(systemName: d.kind == .cask ? "macwindow" : "shippingbox").foregroundStyle(.secondary)
                            Text(d.name).font(.system(size: 12, weight: .medium))
                            if !d.requested {
                                Text("dependency").font(.system(size: 10.5)).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8).fill(theme.chip))
            }
            HStack {
                Spacer()
                if dependents.isEmpty, !twoCopies {
                    Button("Cancel") { store.dismissUninstallSheet() }
                        .keyboardShortcut(.cancelAction)
                    if pinned {
                        Button("Unpin and Uninstall", role: .destructive) { store.unpinAndUninstall(package) }
                            .disabled(store.isBusy)
                    } else {
                        Button("Uninstall", role: .destructive) { Task { await store.startUninstall(package) } }
                            .buttonStyle(.borderedProminent)
                            .tint(.red)
                            .disabled(store.windowBrewActionsBlocked || store.leftoversPending)
                    }
                } else {
                    Button("OK") { store.dismissUninstallSheet() }
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(20)
        .frame(width: 440)
        .background(theme.window ?? .clear)
    }

    /// A multi-selection: the packages that can go, those that cannot, and
    /// the same orphan toggle, commands, password note and dry-run path.
    @ViewBuilder
    private var multiBody: some View {
        let plan = UninstallSelectionPlan.make(store.uninstallPackages, among: store.packages)
        let orphans = plan.canUninstall ? plan.orphans : []
        let command = AppStore.uninstallDisplay(plan.removable)
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: plan.canUninstall ? "trash" : "link.badge.plus")
                    .font(.system(size: 26))
                    .foregroundStyle(plan.canUninstall ? Color.red : Color.orange)
                    .frame(width: 40)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(plan.canUninstall
                         ? String(localized: "Uninstall \(plan.removable.count) packages?")
                         : String(localized: "These packages can't be uninstalled"))
                        .font(.system(size: 14, weight: .bold))
                    Text(plan.canUninstall
                         ? String(localized: "Removes \(plan.removable.map(\.name).joined(separator: ", ")).")
                         : String(localized: "Unpin pinned packages, or uninstall what needs them first."))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if !plan.blocked.isEmpty {
                Text(String(localized: "Needed by other packages: \(plan.blocked.map(\.name).joined(separator: ", "))"))
                    .font(.system(size: 12))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !plan.pinned.isEmpty {
                Text(String(localized: "Pinned, so they stay installed: \(plan.pinned.map(\.name).joined(separator: ", "))"))
                    .font(.system(size: 12))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if plan.canUninstall {
                if !orphans.isEmpty { orphanSection(orphans, named: plan.removable.map(\.name).joined(separator: ", ")) }
                CommandDetails(commands: [command]
                               + (store.uninstallRemovesOrphans && !orphans.isEmpty
                                  ? [orphans.map { AppStore.uninstallDisplay($0) }.joined(separator: "\n")] : []))
                let needingPassword = plan.removable.filter(AdminPassword.required)
                if !needingPassword.isEmpty {
                    AdminPasswordNote(names: needingPassword.map(\.name), helper: store.deps.askpassHelper != nil, uninstall: true,
                                      foreign: store.foreignAskpass())
                }
            }
            HStack {
                Spacer()
                if plan.canUninstall {
                    Button("Cancel") { store.dismissUninstallSheet() }
                        .keyboardShortcut(.cancelAction)
                    Button("Uninstall", role: .destructive) { Task { await store.startUninstall(store.uninstallPackages) } }
                        .buttonStyle(.borderedProminent)
                        .tint(.red)
                        .disabled(store.windowBrewActionsBlocked)
                } else {
                    Button("OK") { store.dismissUninstallSheet() }
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(20)
        .frame(width: 440)
        .background(theme.window ?? .clear)
    }

    /// "No longer needed by anything: a, b" with "Also remove these".
    private func orphanSection(_ orphans: [Package]) -> some View {
        orphanSection(orphans, named: package.name)
    }

    private func orphanSection(_ orphans: [Package], named: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(String(localized: "No longer needed by anything: \(orphans.map(\.name).sorted().joined(separator: ", "))"))
                .font(.system(size: 12, weight: .medium))
                .fixedSize(horizontal: false, vertical: true)
            Toggle("Also remove these", isOn: $store.uninstallRemovesOrphans)
                .toggleStyle(.checkbox)
                .font(.system(size: 12))
            Text(String(localized: "Only what \(named) needed. Dependencies that were already unused stay installed."))
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(theme.chip))
    }
}
