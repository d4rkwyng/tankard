import SwiftUI
import TankardAppModel
import TankardCore

/// "If it's open": what an upgrade does with this app while it is running.
struct OpenAppPolicyRow: View {
    var package: Package
    @Environment(AppStore.self) private var store: AppStore?

    var body: some View {
        if let store, !store.openAppChoices(package).isEmpty {
            // The label never wraps: beside the picker when both fit, else above it.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) {
                    label
                    Spacer(minLength: 4)
                    picker(store)
                }
                VStack(alignment: .leading, spacing: 3) {
                    label
                    picker(store)
                }
            }
        }
    }

    private var label: some View {
        Text("If it's open").font(.system(size: 12)).foregroundStyle(.secondary)
            .lineLimit(1).fixedSize().layoutPriority(1)
            .accessibilityHidden(true)
    }

    private func picker(_ store: AppStore) -> some View {
        let policy = store.openAppPolicy(package), leaves = store.defaultLeavesOpen(package)
        return Picker(selection: Binding(get: { policy }, set: { if $0 != policy { store.setOpenAppPolicy(package, $0) } })) {
            ForEach(store.openAppChoices(package)) { Text($0.title(defaultLeavesOpen: leaves)).tag($0) }
        } label: {
            EmptyView()
        }
        .pickerStyle(.menu)
        .labelsHidden()
        .fixedSize()
        .controlSize(.small)
        .help(policy.help)
        .accessibilityLabel(Text("If it's open"))
        .accessibilityIdentifier("detail.openAppPolicy")
    }
}
