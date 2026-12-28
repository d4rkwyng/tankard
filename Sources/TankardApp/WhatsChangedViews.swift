import AppKit
import SwiftUI
import TankardAppModel
import TankardCore

/// "What's Changed": a link beside an upgrade that downloads from GitHub.
/// Clicking it is what asks GitHub; nothing is fetched before. Nothing is
/// drawn for other packages.
struct WhatsChangedButton: View {
    var package: Package
    var store: WhatsChangedStore?
    /// In the upgrade plan: the smaller text of its rows.
    var plan = false
    private let shown = State(initialValue: false)
    @Environment(\.theme) private var theme

    var body: some View {
        if let store, let q = WhatsChangedQuestion(package) {
            Button("What's Changed") {
                shown.wrappedValue = true
                Task { await store.ask(q) }
            }
            .buttonStyle(.link)
            // A theme's text color would hide that it can be clicked.
            .foregroundStyle(theme.accent)
            .font(.system(size: plan ? 11 : 12))
            .fixedSize()
            .help("Asks GitHub for this project's release notes")
            .accessibilityLabel(Text("What's Changed") + Text(verbatim: ", \(package.name)"))
            .accessibilityIdentifier("whatsChanged.\(package.name)")
            .popover(isPresented: shown.projectedValue, arrowEdge: .bottom) {
                WhatsChangedList(question: q, store: store)
            }
            .onChange(of: shown.wrappedValue) { _, now in store.isShowing = now }
            .onDisappear { if shown.wrappedValue { store.isShowing = false } }
        }
    }
}

/// The popover: the versions, then each release's changes, or one line
/// that says why there are none; always with the way to GitHub's page.
struct WhatsChangedList: View {
    var question: WhatsChangedQuestion
    var store: WhatsChangedStore
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text("What's Changed").font(.system(size: 13, weight: .semibold))
                Text(verbatim: "\(question.name) \(question.installed) → \(question.new)")
                    .font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
            }
            switch store.answers[question] {
            case .loading?, nil:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Asking GitHub…").foregroundStyle(.secondary)
                }
                .font(.system(size: 12))
            case .notes(let n)?:
                notes(n)
            case .nothing(let why)?:
                line(why)
            case .failed(let why)?:
                line(why)
                Button("Retry") { Task { await store.ask(question) } }.controlSize(.small)
            }
            page(String(localized: "Open Releases Page"), question.project.releasesPage)
        }
        .padding(14)
        .frame(width: 380, alignment: .leading)
    }

    private func notes(_ n: WhatsChanged) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                ForEach(n.releases) { r in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(verbatim: r.tag).font(.system(size: 12, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            page(String(localized: "Full Release Notes"), r.page)
                        }
                        if r.summary.isEmpty {
                            Text("No notes for this release.").font(.system(size: 12)).foregroundStyle(.secondary)
                        } else {
                            ReleaseNotesList(summary: r.summary)
                        }
                    }
                }
                if n.mayMissOlder {
                    line(String(localized: "Older releases may be missing here. The releases page has them all."))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        // As tall as the notes, up to a limit: the longest scroll.
        .frame(maxHeight: 340)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier("whatsChanged.notes")
    }

    private func line(_ s: String) -> some View {
        Text(verbatim: s).font(.system(size: 12)).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func page(_ title: String, _ url: URL) -> some View {
        Button(title) { if WebURL.isWeb(url) { NSWorkspace.shared.open(url) } }
            .buttonStyle(.link)
            .foregroundStyle(theme.accent)
            .font(.system(size: 11))
            .help(url.absoluteString)
    }
}
