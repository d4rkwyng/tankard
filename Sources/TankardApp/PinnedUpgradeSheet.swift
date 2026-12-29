import SwiftUI
import TankardAppModel
import TankardCore

/// "Upgrade xz anyway?" Unpin, upgrade, and pin again at the new version.
struct PinnedUpgradeSheet: View {
    @Bindable var store: AppStore
    var package: Package
    @Environment(\.theme) private var theme

    var body: some View {
        let upgrade = store.insights.upgradeDisplay(for: package)
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "pin.fill")
                    .font(.system(size: 26))
                    .foregroundStyle(Color.orange)
                    .frame(width: 40)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(PinnedUpgradeAnyway.confirmationTitle(for: package))
                        .font(.system(size: 14, weight: .bold))
                    Text(PinnedUpgradeAnyway.confirmationBody(for: package))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            CommandDetails(commands: PinnedUpgradeAnyway.commands(for: package, upgrade: upgrade))
            if AdminPassword.required(package) {
                AdminPasswordNote(names: [package.name], helper: store.deps.askpassHelper != nil,
                                  uninstall: false, foreign: store.foreignAskpass())
            }
            HStack {
                Spacer()
                Button("Cancel") { store.cancelPinnedUpgradeAnyway() }
                    .keyboardShortcut(.cancelAction)
                Button("Upgrade Anyway") { store.confirmPinnedUpgradeAnyway() }
                    .buttonStyle(.borderedProminent)
                    .disabled(store.windowBrewActionsBlocked || store.isBusy)
            }
        }
        .padding(20)
        .frame(width: 440)
        .background(theme.window ?? .clear)
    }
}
