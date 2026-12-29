import SwiftUI
import TankardAppModel
import TankardCore

/// 0.9.15: "Homebrew will also remove other packages". The
/// user's brew.env turns brew's autoremove on and nothing Tankard passes can
/// undo it, so before an Uninstall Tankard asks brew (`brew uninstall
/// --dry-run`) what it would also remove and shows exactly that list.
/// Cancel is the default: Return and Escape both cancel.
struct UninstallAutoremoveSheet: View {
    @Bindable var store: AppStore
    var review: AppStore.UninstallAutoremoveReview
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 26))
                    .foregroundStyle(Color.orange)
                    .frame(width: 40)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Homebrew will also remove other packages")
                        .font(.system(size: 14, weight: .bold))
                    Text(String(localized: "Your Homebrew settings (brew.env) turn on autoremove, so uninstalling \(review.subject) also removes these packages, which nothing else needs. Tankard asked Homebrew for this list just now."))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(review.extras, id: \.self) { name in
                        HStack(spacing: 6) {
                            Image(systemName: "shippingbox").foregroundStyle(.secondary)
                            Text(name).font(.system(size: 12, weight: .medium))
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 180)
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 8).fill(theme.chip))
            if let note = review.staysNote {
                Text(note).font(.system(size: 12)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Cancel") { store.cancelUninstallAutoremoveReview() }
                    .keyboardShortcut(.defaultAction)
                Button("Uninstall and remove these", role: .destructive) { store.confirmUninstallAutoremoveReview(review.id) }
                    .disabled(store.windowBrewActionsBlocked)
            }
        }
        .padding(20)
        .frame(width: 440)
        .background(theme.window ?? .clear)
    }
}
