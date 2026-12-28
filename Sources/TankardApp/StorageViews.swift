import AppKit
import Charts
import SwiftUI
import TankardAppModel
import TankardCore

// Homebrew ▸ Storage…: what uses the space, and what can go. The numbers and
// the removal are in Storage.swift and AppStore+Storage.swift.

struct StorageSheet: View {
    @Bindable var store: AppStore
    var storage: StorageStore
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var scheme

    static func binding(_ store: AppStore) -> Binding<Bool> {
        Binding(get: { store.storage.isShowing }, set: { if !$0 { store.closeStorage() } })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            if let item = storage.pendingRemoval {
                StorageRemovalView(store: store, item: item)
            } else {
                if let problem = storage.problem {
                    Text(problem)
                        .font(.system(size: 11.5, weight: .medium)).foregroundStyle(theme.warning(scheme).text)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(storage.groups) { g in
                            StorageGroupView(store: store, storage: storage, group: g)
                            Divider()
                        }
                    }
                    .padding(.trailing, 4)
                }
                StorageHistoryView(history: storage.history)
                Text("Copies on the same disk as their app share space with it at first, so these sizes can add up to more than is really used.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    if storage.isRemoving {
                        ProgressView().controlSize(.small)
                        Text("Removing the copy…").font(.system(size: 11.5)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Done") { store.closeStorage() }
                        .keyboardShortcut(.cancelAction)
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
        .sheetFrame(width: 640, height: 560, store: store)
        .background(theme.window ?? .clear)
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: "internaldrive").font(.system(size: 28)).foregroundStyle(theme.accent).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Storage").font(.system(size: 14, weight: .bold))
                Text("What your packages, Homebrew's downloads and Tankard's copies use.")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 12)
            if storage.isMeasuring { ProgressView().controlSize(.small).accessibilityLabel(Text("Measuring…")) }
            if !storage.groups.isEmpty {
                Text(StorageText.size(storage.total.bytes, partial: storage.total.partial))
                    .font(.system(size: 20, weight: .bold)).monospacedDigit()
                    .foregroundStyle(storage.isMeasuring ? .secondary : .primary)
                    .help(storage.total.partial ? String(localized: "Something couldn't be read, so the real total is higher.") : "")
            }
        }
    }
}

enum StorageText {
    /// "12.4 GB", "At least 12.4 GB", or that nothing could be measured.
    static func size(_ bytes: Int64?, partial: Bool) -> String {
        guard let bytes else { return String(localized: "Couldn't be measured") }
        return partial ? String(localized: "At least \(DiskSizes.format(bytes))") : DiskSizes.format(bytes)
    }

    static func title(_ kind: StorageGroup.Kind) -> String {
        switch kind {
        case .apps: return String(localized: "Apps")
        case .packages: return String(localized: "Command-line packages")
        case .cache: return String(localized: "Download cache")
        case .kept: return String(localized: "Kept previous versions")
        case .safety: return String(localized: "Safety copies")
        }
    }

    static func help(_ kind: StorageGroup.Kind) -> String {
        switch kind {
        case .apps: return String(localized: "Apps installed as casks")
        case .packages: return String(localized: "Formulae, with their older versions listed apart")
        case .cache: return String(localized: "Space used by Homebrew's downloaded files")
        case .kept: return String(localized: "Apps from before their last upgrade, for Put Back in Restore Points")
        case .safety: return String(localized: "Made before Replace with Homebrew's Version. One may be the only copy of an app, so Tankard never deletes them here.")
        }
    }
}

private struct StorageGroupView: View {
    var store: AppStore
    var storage: StorageStore
    var group: StorageGroup

    private var count: Int { group.items.count }
    private var expands: Bool { group.kind != .cache && count > 0 }
    private var isOpen: Bool { expands && storage.open.contains(group.kind) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                if expands {
                    Button {
                        if isOpen { storage.open.remove(group.kind) } else { storage.open.insert(group.kind) }
                    } label: { title.contentShape(Rectangle()) }
                        .buttonStyle(.plain)
                        .accessibilityValue(isOpen ? Text("Expanded") : Text("Collapsed"))
                } else {
                    title
                }
                if group.kind == .cache {
                    Button("Clean Up…") { store.cleanUpFromStorage() }
                        .controlSize(.small)
                        .disabled(store.isBusy)
                        .help("Opens Clean Up with its preview. Nothing is removed yet.")
                }
            }
            .padding(.vertical, 9)
            .help(StorageText.help(group.kind))
            if isOpen {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(group.items) { StorageRow(store: store, storage: storage, kind: group.kind, item: $0) }
                    if !group.oldVersions.isEmpty {
                        HStack {
                            Text("Old versions").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                            Spacer()
                            Text(StorageText.size(group.oldBytes, partial: group.oldVersions.contains { $0.partial }))
                                .font(.system(size: 11, weight: .semibold)).monospacedDigit().foregroundStyle(.secondary)
                        }
                        .padding(.top, 8).padding(.bottom, 2)
                        ForEach(group.oldVersions) { StorageRow(store: store, storage: storage, kind: group.kind, item: $0) }
                    }
                }
                .padding(.leading, 22)
                .padding(.bottom, 8)
            }
        }
    }

    private var title: some View {
        HStack(spacing: 8) {
            Image(systemName: isOpen ? "chevron.down" : "chevron.right")
                .font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                .frame(width: 14)
                .opacity(expands ? 1 : 0)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(StorageText.title(group.kind)).font(.system(size: 13, weight: .semibold))
                if let detail { Text(detail).font(.system(size: 11)).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 8)
            Text(StorageText.size(group.bytes, partial: group.isPartial))
                .font(.system(size: 13, weight: .semibold)).monospacedDigit()
        }
    }

    private var detail: String? {
        if group.kind == .cache { return cleanUp }
        if group.folderUnreadable { return String(localized: "The folder can't be read.") }
        guard count > 0 else { return String(localized: "None") }
        let items = String(localized: "\(count) items", bundle: L10n.bundle)
        guard !group.oldVersions.isEmpty else { return items }
        return items + " · " + String(localized: "\(DiskSizes.format(group.oldBytes)) in old versions")
    }

    private var cleanUp: String {
        switch storage.cleanUp {
        case .measuring: return String(localized: "Checking what Clean Up would free…")
        case .nothing: return String(localized: "Clean Up has nothing to remove.")
        case .unknown: return String(localized: "Homebrew couldn't say what Clean Up would free.")
        case .frees(let b, true): return String(localized: "Clean Up would free about \(DiskSizes.format(b)), logs included. Kept old versions stay.")
        case .frees(let b, false): return String(localized: "Clean Up would free about \(DiskSizes.format(b)), old versions and logs included.")
        }
    }
}

private struct StorageRow: View {
    var store: AppStore
    var storage: StorageStore
    var kind: StorageGroup.Kind
    var item: StorageItem

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 8) {
                if item.packageID != nil {
                    Button { store.showFromStorage(item) } label: { line.contentShape(Rectangle()) }
                        .buttonStyle(.plain)
                        .help("Shows it in Installed")
                } else {
                    line
                    if let path = item.path {
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
                            .controlSize(.small)
                            .accessibilityLabel(Text("Show in Finder") + Text(verbatim: ", \(item.name)"))
                    }
                    if item.keptID != nil {
                        Button("Remove…") { store.requestKeptRemoval(item) }
                            .controlSize(.small)
                            .accessibilityLabel(Text("Remove…") + Text(verbatim: ", \(item.name)"))
                            .disabled(item.refusal != nil || store.isBusy || storage.isRemoving)
                    }
                }
            }
            if let why = item.refusal {
                Text(AppStore.refusalText(why, name: item.name)).font(.system(size: 11)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 3)
    }

    private var line: some View {
        HStack(spacing: 8) {
            Text(item.name).font(.system(size: 12)).lineLimit(1).truncationMode(.middle)
            Text(item.detail).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            Spacer(minLength: 8)
            Text(StorageText.size(item.bytes, partial: item.partial))
                .font(.system(size: 12)).monospacedDigit().foregroundStyle(.secondary)
        }
    }
}

/// Asks before a kept copy is deleted.
private struct StorageRemovalView: View {
    var store: AppStore
    var item: StorageItem
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Divider().padding(.bottom, 6)
            Text(AppStore.removalQuestion(item)).font(.system(size: 16, weight: .bold))
                .fixedSize(horizontal: false, vertical: true)
            Text(AppStore.removalWarning(item)).font(.system(size: 12.5))
                .foregroundStyle(item.appMissing ? theme.warning(scheme).text : Color.primary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            HStack {
                Spacer()
                Button("Back") { store.cancelKeptRemoval() }.keyboardShortcut(.cancelAction)
                // Not the default button: it can't be undone.
                Button("Remove") { Task { await store.confirmKeptRemoval() } }
                    .disabled(store.isBusy)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}

/// A small line of the total after each upgrade run.
private struct StorageHistoryView: View {
    var history: StorageHistory
    @Environment(\.theme) private var theme
    // `State(...)`, not `@State`: see CommandBox (the macro needs Xcode).
    private let pointed = State(initialValue: Date?.none)

    private var records: [StorageRecord] { history.records }

    private var shown: StorageRecord? {
        guard let d = pointed.wrappedValue else { return records.last }
        return records.min { abs($0.date.timeIntervalSince(d)) < abs($1.date.timeIntervalSince(d)) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text("Total after each upgrade run").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                Spacer()
                if let r = shown {
                    Text(verbatim: r.date.formatted(date: .abbreviated, time: .shortened) + " · " + StorageText.size(r.bytes, partial: r.partial))
                        .font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary)
                }
            }
            if records.count > 1 {
                chart
            } else {
                Text(records.isEmpty ? String(localized: "Nothing yet. Tankard adds a point after each upgrade run and keeps the last \(StorageHistory.maxRecords).")
                    : String(localized: "The line starts after the next upgrade run."))
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var chart: some View {
        Chart {
            ForEach(records) { r in
                LineMark(x: .value(String(localized: "Date"), r.date), y: .value(String(localized: "Size"), r.bytes))
                    .foregroundStyle(theme.accent)
                    .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                    .accessibilityLabel(Text(r.date, format: .dateTime.month().day().hour().minute()))
                    .accessibilityValue(Text(StorageText.size(r.bytes, partial: r.partial)))
            }
            if let r = shown {
                PointMark(x: .value(String(localized: "Date"), r.date), y: .value(String(localized: "Size"), r.bytes))
                    .foregroundStyle(theme.accent)
                    .symbolSize(50)
                    .accessibilityHidden(true)
            }
        }
        .chartYScale(domain: .automatic(includesZero: false))
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 2)) { v in
                AxisGridLine()
                AxisValueLabel { if let b = v.as(Int64.self) { Text(DiskSizes.format(b)) } }
            }
        }
        .chartXAxis { AxisMarks(values: .automatic(desiredCount: 4)) { _ in AxisValueLabel(format: .dateTime.month(.abbreviated).day()) } }
        .chartXSelection(value: pointed.projectedValue)
        .frame(height: 76)
        .padding(.top, 6)
    }
}
