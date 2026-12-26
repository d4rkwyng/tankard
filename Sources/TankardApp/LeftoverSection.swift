import SwiftUI
import TankardAppModel
import TankardCore

/// "Also remove its settings and data" in the uninstall sheet: the box and,
/// when it is on, everything `brew uninstall --zap` would remove.
struct LeftoverSection: View {
    let store: AppStore
    let review: LeftoverReview
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if case .unavailable(let why) = review.state {
                note(LeftoverText.unavailable(why))
            } else {
                Toggle("Also remove its settings and data", isOn: Binding(get: { store.removesLeftovers }, set: { store.setRemovesLeftovers($0) }))
                    .toggleStyle(.checkbox)
                    .font(.system(size: 12, weight: .medium))
                    .accessibilityIdentifier("uninstall.leftovers")
            }
            if review.state == .looking {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    note(String(localized: "Looking for its files…"))
                }
            }
            if let plan = review.plan { list(plan) }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(theme.chip))
    }

    @ViewBuilder
    private func list(_ plan: ZapPlan) -> some View {
        if review.changed { warning(String(localized: "The list changed. Look at it again before you click Uninstall.")) }
        if let app = review.openApp { warning(String(localized: "\(app) is open. Quit it, then click Uninstall.")) }
        if !plan.unreadable.isEmpty {
            warning(String(localized: "This list may not be complete. macOS doesn't let Tankard look at: \(plan.unreadable.joined(separator: ", "))"))
        }
        if plan.items.isEmpty, plan.unreadable.isEmpty { note(String(localized: "None of the files its cask names are on this Mac.")) }
        if !plan.items.isEmpty || !plan.removal.steps.isEmpty {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 3) {
                    ForEach(ZapFate.allCases.reversed(), id: \.self) { fate in
                        let items = plan.items.filter { $0.fate == fate }
                        if !items.isEmpty {
                            heading(LeftoverText.heading(fate, count: items.count), color: fate == .forGood ? .red : .secondary)
                            ForEach(items) { item in
                                Text(LeftoverText.short(item.path))
                                    .font(.system(size: 11))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .help(item.path)
                            }
                        }
                    }
                    if !plan.removal.steps.isEmpty {
                        heading(String(localized: "Homebrew also does this"), color: .secondary)
                        ForEach(plan.removal.steps, id: \.self) { step in
                            Text(LeftoverText.step(step)).font(.system(size: 11)).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
            }
            .frame(height: height(plan))
            .accessibilityIdentifier("uninstall.leftovers.list")
            if let ask = LeftoverText.systemEvents(plan) { note(ask) }
            if let ask = LeftoverText.otherQuestions(plan) { note(ask) }
            if !plan.items.isEmpty { note(String(localized: "Other apps may use some of these. You can put back what is in the Trash, but not what is deleted for good.")) }
        }
    }

    /// As tall as a short list, then it scrolls.
    private func height(_ plan: ZapPlan) -> CGFloat {
        let headings = Set(plan.items.map(\.fate)).count + (plan.removal.steps.isEmpty ? 0 : 1)
        return min(240, CGFloat(plan.items.count + plan.removal.steps.count * 2) * 17 + CGFloat(headings) * 24)
    }

    private func heading(_ text: String, color: Color) -> some View {
        Text(text).font(.system(size: 11, weight: .semibold)).foregroundStyle(color).padding(.top, 4)
            .accessibilityAddTraits(.isHeader)
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func warning(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text(text).font(.system(size: 11.5)).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}
