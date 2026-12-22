import SwiftUI
import TankardAppModel
import TankardCore

/// "Reinstall xz?" with the exact command. Shown when a formula would
/// compile or a cask would ask for the password.
struct ReinstallSheet: View {
    @Bindable var store: AppStore
    var plan: ReinstallPlan
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: plan.compiling.isEmpty ? "arrow.clockwise" : "hammer")
                    .font(.system(size: 26))
                    .foregroundStyle(plan.compiling.isEmpty ? Color.accentColor : Color.orange)
                    .frame(width: 40)
                VStack(alignment: .leading, spacing: 4) {
                    Text(plan.title)
                        .font(.system(size: 14, weight: .bold))
                    Text(summary)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if !plan.compiling.isEmpty {
                Text(String(localized: "No bottle for this Mac: \(plan.compiling.map(\.name).joined(separator: ", ")). Reinstalling builds from source."))
                    .font(.system(size: 12))
                    .fixedSize(horizontal: false, vertical: true)
            }
            CommandDetails(commands: [AppStore.reinstallDisplay(plan.packages)])
            if !plan.passwordPackages.isEmpty {
                AdminPasswordNote(names: plan.passwordPackages.map(\.name), helper: store.deps.askpassHelper != nil,
                                  uninstall: false, foreign: store.foreignAskpass(),
                                  batched: plan.passwordPackages.count > 1 && store.deps.askpassHelper != nil && store.foreignAskpass() == nil)
            }
            HStack {
                Spacer()
                Button("Cancel") { store.reinstallConfirmation = nil }
                    .keyboardShortcut(.cancelAction)
                Button("Reinstall") { Task { await store.startReinstall(plan.packages) } }
                    .buttonStyle(.borderedProminent)
                    .disabled(store.windowBrewActionsBlocked)
            }
        }
        .padding(20)
        .frame(width: 440)
        .background(theme.window ?? .clear)
    }

    private var summary: String {
        if plan.packages.count == 1, let p = plan.packages.first {
            return String(localized: "Reinstalls \(p.name) \(p.installedVersion).")
        }
        return String(localized: "Reinstalls \(plan.packages.map(\.name).joined(separator: ", ")).")
    }
}
