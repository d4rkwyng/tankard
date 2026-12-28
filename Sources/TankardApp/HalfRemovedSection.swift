import AppKit
import SwiftUI
import TankardAppModel
import TankardCore

/// An uninstall that stopped partway: what is left, Put Back in Applications
/// and Finish Uninstalling. On the finished sheet and in the package's details.
struct HalfRemovedSection: View {
    let store: AppStore
    let package: Package
    /// What the run that just ended left (nil in the details).
    var note: HalfRemovedNote?

    var body: some View {
        let state = store.halfRemoved[package.id], message = store.halfRemovedMessage[package.id]
        if state != nil || message != nil {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: state == nil ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(state == nil ? Color.green : Color.orange)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 6) {
                    if let state {
                        Text(HalfRemovedText.title(state)).font(.system(size: 12, weight: .semibold))
                            .fixedSize(horizontal: false, vertical: true)
                        line(HalfRemovedText.body(state))
                        if state.canRecover, let data = HalfRemovedText.data(note) { line(data) }
                    }
                    if let message { line(message) }
                    if let state { buttons(state) }
                }
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8).fill((state == nil ? Color.green : Color.orange).opacity(0.10)))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("halfRemoved")
        }
    }

    private func buttons(_ state: HalfRemovedCask) -> some View {
        // The details can be narrow: under each other when they don't fit.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { actions(state) }
            VStack(alignment: .leading, spacing: 6) { actions(state) }
        }
        .controlSize(.small)
    }

    @ViewBuilder
    private func actions(_ state: HalfRemovedCask) -> some View {
        if state.canRecover {
            Button("Put Back in Applications") { Task { await store.putBackHalfRemoved(package) } }
                .disabled(store.isBusy)
                .accessibilityIdentifier("halfRemoved.putBack")
            Button("Finish Uninstalling…") { Task { await store.finishUninstalling(package) } }
                .disabled(store.newRunBlocked || package.pinned)
                .accessibilityIdentifier("halfRemoved.finish")
        }
        Button("Show in Finder") {
            NSWorkspace.shared.activateFileViewerSelecting(state.apps.flatMap { [$0.kept] + ($0.occupied ? [$0.target] : []) }
                .map { URL(fileURLWithPath: $0) })
        }
        .accessibilityLabel(Text("Show in Finder") + Text(verbatim: ", \(package.name)"))
    }

    private func line(_ text: String) -> some View {
        Text(text).font(.system(size: 12)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
    }
}

/// The same in a package's details, whatever left it that way.
struct HalfRemovedDetail: View {
    let package: Package
    @Environment(AppStore.self) private var store: AppStore?

    var body: some View { if let store { HalfRemovedSection(store: store, package: package) } }
}
