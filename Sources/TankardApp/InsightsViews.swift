import AppKit
import SwiftUI
import TankardAppModel
import TankardCore

// v0.4 (part B): the views for vulnerabilities, caveats, disk usage and
// the upgrade settings. The shared views (ContentView, DetailPane) only
// place these.

extension Theme {
    /// The vulnerability warning's colours for this theme.
    func warning(_ scheme: ColorScheme) -> (text: Color, tag: Color) {
        let s = VulnerabilityColors.style(kind, dark: scheme == .dark)
        return (Color(hex: s.text), Color(hex: s.tint, alpha: s.tintAlpha))
    }
}

/// The table's ⚠ tag next to a vulnerable formula's name: "⚠ High · 3".
struct VulnerabilityTag: View {
    var package: Package
    /// 0.8.6: the symbol only (a narrow Package column).
    var compact = false
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var scheme
    @Environment(\.backgroundProminence) private var prominence

    var body: some View {
        if let label = package.vulnerabilityBadge {
            let w = theme.warning(scheme)
            let selected = prominence == .increased && !theme.isCustom
            HStack(spacing: 2) {
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 8.5))
                if !compact { Text(label) }
            }
            .font(.system(size: 9.5, weight: .semibold))
            .foregroundStyle(selected ? Color.white : w.text)
            .padding(.horizontal, 4).padding(.vertical, 0.5)
            .background(RoundedRectangle(cornerRadius: 3).fill(selected ? Color.white.opacity(0.16) : w.tag))
            .fixedSize()
            .help(VulnerabilityText.help(package))
            // 0.8.6 (UI L6): read "Vulnerable: Vulnerable · 2" before.
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(VulnerabilityText.spoken(package)))
        }
    }
}

enum VulnerabilityText {
    /// "2 known vulnerabilities (High): CVE-…, CVE-…"
    static func help(_ p: Package) -> String {
        let list = p.vulnerabilities ?? []
        let ids = list.prefix(4).map(\.id).joined(separator: ", ") + (list.count > 4 ? ", …" : "")
        return String(localized: "\(list.count) known vulnerabilities (brew vulns): \(ids)", bundle: L10n.bundle)
    }

    /// 0.8.6 (UI L6): VoiceOver's words for the tag.
    static func spoken(_ p: Package) -> String {
        let n = p.vulnerabilities?.count ?? 0
        return String(localized: "\(n) known vulnerabilities", bundle: L10n.bundle)
    }

    /// "Scanned 5 min ago · partial scan".
    static func scanLine(_ scan: VulnerabilityScan) -> String {
        String(localized: "Scanned \(updatedAgo(scan.scannedAt, now: Date()))") + (scan.complete ? "" : String(localized: " · partial scan"))
    }
}

/// The Size column: brew's own measurement.
struct SizeCell: View {
    var package: Package

    var body: some View {
        if let b = package.diskBytes {
            // 0.8.6 (UI M8): a size never loses digits from its middle.
            VersionText(text: DiskSizes.format(b), same: true).fixedSize()
        } else {
            VersionText(text: "–", same: true)
        }
    }
}

/// The filters that don't fit the segmented control (Vulnerable, Pinned,
/// Installed by you, Has notes, Deprecated), as a standard menu picker next
/// to it. 0.6.1: a native pop-up (Picker, .menu) instead of the custom
/// styled Menu, after which the window could no longer be dragged by its
/// toolbar until the Installed tab was rebuilt. The scan moved to Settings,
/// the Homebrew menu and the status bar's progress line. 0.8.2: each item
/// shows its count, and items with nothing to show are greyed (except the
/// selected one).
struct MoreFiltersPicker: View {
    @Bindable var store: AppStore
    @Environment(\.theme) private var theme

    var body: some View {
        let active = store.moreFilterSelection != nil
        let items = store.moreFilterItems
        let vulnerable = items.first { $0.filter == .vulnerable }?.count ?? 0
        Picker("More filters", selection: Binding(get: { store.moreFilterSelection },
                                                 set: { store.moreFilterSelection = $0 })) {
            if !active {
                if vulnerable > 0 {
                    Label("\(vulnerable) vulnerable", systemImage: "exclamationmark.triangle.fill").tag(PackageFilter?.none)
                } else {
                    Text("More").tag(PackageFilter?.none)
                }
                Divider()
            }
            ForEach(items) { item in
                Text(verbatim: "\(item.filter.title)  \(item.count)")
                    .tag(PackageFilter?.some(item.filter))
                    // .disabled does nothing to a pop-up's items; this greys them.
                    .selectionDisabled(!item.isEnabled)
            }
        }
        .pickerStyle(.menu)
        .labelsHidden()
        // A pop-up sizes itself to its widest item ("Installed by you 123");
        // keep it compact so the summary beside it isn't cut off.
        .frame(width: 128)
        // The active look: the theme's accent ring. Colour only; the frame
        // is the same in every theme and state.
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(active ? theme.accent : Color.clear, lineWidth: 1.5)
            .allowsHitTesting(false))
        .help(Self.help(vulnerable: vulnerable, selected: store.moreFilterSelection))
    }

    /// The pop-up's tooltip: the selected filter's meaning, else what's
    /// in the menu.
    static func help(vulnerable: Int, selected: PackageFilter?) -> String {
        if let selected, let h = selected.help { return h }
        if vulnerable > 0 {
            return String(localized: "\(vulnerable) vulnerable packages; more filters", bundle: L10n.bundle)
        }
        return String(localized: "More filters: Vulnerable, Pinned (packages brew won't upgrade), Installed by you (packages you installed yourself, not ones pulled in as dependencies), Has notes, Deprecated")
    }
}

/// 0.6.1: the scan's progress: spinner, "Scanning N formulae…", elapsed
/// time and Stop; afterwards "Scanned N · found M" (or why it ended).
struct ScanProgressView: View {
    var store: AppStore
    var showOutcome = true

    var body: some View {
        let insights = store.insights
        if insights.scanState == .running {
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text(ScanProgressText.running(formulae: insights.scanFormulaCount))
                if let start = insights.scanStartedAt {
                    TimelineView(.periodic(from: start, by: 1)) { ctx in
                        Text(ScanProgressText.elapsed(ctx.date.timeIntervalSince(start))).monospacedDigit()
                            .foregroundStyle(.tertiary)
                    }
                }
                Button("Stop") { insights.stopScan() }
                    .controlSize(.small)
                    .help("Stop the security check. The last result is kept.")
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .fixedSize()
        } else if showOutcome, let o = insights.shownScanOutcome {
            Text(ScanProgressText.outcome(o))
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize()
                .help(insights.vulnerabilityScan?.partialReason.map { String(localized: "Some packages couldn't be checked: \($0).") } ?? String(localized: "From Homebrew's security check (OSV.dev)."))
        }
    }
}

/// 0.6.1: a small ⓘ that shows a setting's explanation on click (the
/// tooltip stays for hover).
struct InfoButton: View {
    var text: String
    private let shown: State<Bool>

    init(text: String) {
        self.text = text
        // Screenshots: TANKARD_DEMO_INFO=<start of a text> opens that one.
        shown = State(initialValue: Self.demoOpen.map { !$0.isEmpty && text.hasPrefix($0) } ?? false)
    }

    static let demoOpen = ProcessInfo.processInfo.environment["TANKARD_DEMO_INFO"]

    var body: some View {
        Button {
            shown.wrappedValue.toggle()
        } label: {
            Image(systemName: "info.circle")
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
        .help(text)
        .accessibilityLabel("Explain")
        .popover(isPresented: shown.projectedValue, arrowEdge: .trailing) {
            Text(text)
                .font(.system(size: 12))
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: 280, alignment: .leading)
                .padding(12)
        }
    }
}

/// A settings row: the control, then its ⓘ.
struct ExplainedRow<Content: View>: View {
    var help: String
    @ViewBuilder var content: Content

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            content.help(help)
                .fixedSize(horizontal: false, vertical: true)
            InfoButton(text: help)
        }
    }
}

/// The summary strip's size total: "· 4.1 GB on disk". Its explanation is
/// in the strip's tooltip, which also has the full text when the strip is short.
/// 0.9.3: the leading "·" is for the eye; VoiceOver gets the words without it.
struct DiskTotalText: View {
    var store: AppStore

    var body: some View {
        if let total = store.totalDiskBytes {
            Text("· \(DiskSizes.format(total)) on disk")
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .accessibilityLabel(Text("\(DiskSizes.format(total)) on disk"))
        } else if store.insights.sizesState == .running {
            Text("· measuring…").foregroundStyle(.tertiary).lineLimit(1)
                .accessibilityLabel(Text("measuring…"))
        }
    }
}

/// Filter actions for Vulnerable: Upgrade vulnerable packages (green, the
/// normal upgrade path) and the scan's state.
struct VulnerableFilterActions: View {
    @Bindable var store: AppStore
    @Environment(\.theme) private var theme

    var body: some View {
        let targets = store.vulnerableUpgradeTargets
        let scan = store.insights.vulnerabilityScan
        // Compact: the strip also holds the summary, the segments and the menu.
        HStack(spacing: 8) {
            if store.count(.vulnerable) > 0 {
                Button {
                    store.upgradeVulnerable()
                } label: {
                    Label("Upgrade \(targets.count)", systemImage: "arrow.up")
                        .lineLimit(1)
                }
                .buttonStyle(.primaryAction)
                .disabled(targets.isEmpty || store.windowBrewActionsBlocked || store.isRefreshing)
                .help(String(localized: "Upgrade vulnerable packages. ") + upgradeHelp(targets)
                      + (scan?.partialReason.map { String(localized: " Partial scan: \($0).") } ?? ""))
            }
            // Otherwise nothing: the scan's state and Scan Now are in the
            // filter's header (VulnerableScanBar).
        }
        .fixedSize()
    }

    private func upgradeHelp(_ targets: [Package]) -> String {
        let none = VulnerabilityUpgrades.withoutUpgrade(store.packages)
        var s = targets.isEmpty ? String(localized: "No vulnerable package has an upgrade yet.") : String(localized: "Upgrade \(targets.map(\.name).joined(separator: ", ")).")
        if !none.isEmpty { s += String(localized: " No upgrade yet for \(none.map(\.name).joined(separator: ", ")).") }
        return s
    }
}

/// "Partial scan · 5 min ago", "Scanning…", or what went wrong, with Scan now.
struct ScanStateLabel: View {
    var insights: InsightsStore

    var body: some View {
        HStack(spacing: 5) {
            switch insights.scanState {
            case .running:
                ProgressView().controlSize(.mini)
                Text("Scanning…")
            case .failed(let s):
                Image(systemName: "exclamationmark.circle").foregroundStyle(.orange)
                Text(s == InsightsStore.scanTimedOutMessage ? String(localized: "Scan timed out") : String(localized: "Scan failed")).help(s)
            case .unsupported(let s):
                Text("Security check not available").help(s)
            case .idle:
                if let scan = insights.vulnerabilityScan {
                    Text(scan.complete ? String(localized: "Full scan") : String(localized: "Partial scan"))
                        .help(scan.partialReason.map { String(localized: "Some packages couldn't be checked: \($0).") } ?? String(localized: "Every installed command-line tool was checked."))
                } else {
                    Text("Not scanned yet")
                        .help("Scan Now is in Settings → Upgrades and the Homebrew menu. " + InsightSettings.scanPrivacyNote)
                }
            }
        }
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }
}

// MARK: detail pane

/// The detail pane's vulnerability list: severity, linked advisory ids,
/// brew's summary and "fixed in".
struct VulnerabilitySection: View {
    var package: Package
    var scan: VulnerabilityScan?
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if let list = package.vulnerabilities, !list.isEmpty {
            let w = theme.warning(scheme)
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                    Text(String(localized: "\(list.count) known vulnerabilities", bundle: L10n.bundle))
                        .font(.system(size: 12, weight: .semibold))
                }
                .foregroundStyle(w.text)
                ForEach(list) { v in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            if let url = v.url, WebURL.isWeb(url) {
                                Link(v.id, destination: url)
                                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                    .help(url.absoluteString)
                            } else {
                                Text(v.id).font(.system(size: 11, weight: .semibold, design: .monospaced))
                            }
                            Text(v.severity.label)
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(v.severity >= .high ? w.text : Color.secondary)
                        }
                        if let summary = v.summary {
                            Text(summary).font(.system(size: 11)).lineLimit(3)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Text(v.fixText).font(.system(size: 11)).foregroundStyle(.secondary)
                            .help(v.fixedIn.joined(separator: "\n"))
                    }
                }
                if let scan {
                    Text(VulnerabilityText.scanLine(scan) + String(localized: ". From brew vulns (OSV.dev)."))
                        .font(.system(size: 10.5)).foregroundStyle(.secondary)
                        .help(scan.partialReason ?? "")
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8).fill(w.tag))
        } else if package.kind == .formula, let scan {
            let note: String = {
                if scan.skipped.contains(package.fullName) { return String(localized: "Not checked by brew vulns: no source repository it can match.") }
                if let reason = scan.unscanned[package.fullName] {
                    return reason == "untrusted_tap" ? String(localized: "Not checked by brew vulns: untrusted tap.") : String(localized: "Not checked by brew vulns.")
                }
                return String(localized: "No known vulnerabilities (brew vulns).")
            }()
            Label(note, systemImage: "checkmark.shield")
                .font(.system(size: 11)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// brew's caveats for the package, collapsible, with this Mac's prefix.
struct CaveatsSection: View {
    var package: Package
    var prefix: String?
    private let expanded = State(initialValue: true)

    var body: some View {
        if let raw = package.caveats {
            let text = Caveats.display(raw, prefix: prefix)
            DisclosureGroup(isExpanded: expanded.projectedValue) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(text)
                        .font(.system(size: 11, design: .monospaced))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button {
                        copyToPasteboard(text)
                    } label: {
                        Label("Copy Notes", systemImage: "doc.on.doc")
                    }
                    .controlSize(.small)
                }
                .padding(.top, 4)
            } label: {
                Label("Notes from brew", systemImage: "note.text")
                    .font(.system(size: 12, weight: .semibold))
            }
        }
    }
}

// MARK: post-install notes

/// After an install or upgrade: the caveats of what changed, once.
struct PostInstallNotesSheet: View {
    var notes: PostInstallNotes
    var done: () -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "note.text").font(.system(size: 22)).foregroundStyle(theme.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Post-install notes").font(.system(size: 15, weight: .bold))
                    Text(notes.subtitle + String(localized: ". brew printed these; they are also in each package's details."))
                        .font(.system(size: 11.5)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(notes.notes) { n in
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 6) {
                                Image(systemName: n.kind == .cask ? "macwindow" : "shippingbox").foregroundStyle(.secondary)
                                Text(n.name).font(.system(size: 12.5, weight: .semibold))
                                Text(n.version).font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit()
                            }
                            Text(n.text)
                                .font(.system(size: 11, design: .monospaced))
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(8)
                                .background(RoundedRectangle(cornerRadius: 6).fill(theme.logBackground))
                                .foregroundStyle(theme.logText)
                        }
                    }
                }
            }
            .frame(maxHeight: 360)
            HStack {
                Button("Copy All") {
                    copyToPasteboard(notes.notes.map { "\($0.name) \($0.version)\n\($0.text)" }.joined(separator: "\n\n"))
                }
                Spacer()
                Button("Done", action: done)
                    .buttonStyle(.primaryAction)
                    .keyboardShortcut(.defaultAction)
            }
            .panelButtonRow("notes.buttons")
        }
        .padding(20)
        .frame(width: 520)
    }
}

// MARK: settings

/// Settings → Upgrades: self-updating apps, quitting apps, vulnerabilities.
struct UpgradeSettings: View {
    @Bindable var settings: InsightSettings
    /// 0.5: the Automatic updates section (nil: not shown).
    var autoUpdater: AutoUpdater? = nil
    var notifier: SystemNotifier? = nil
    var appSettings: AppSettings? = nil
    /// 0.7: "Keep the previous version after upgrades" (nil: not shown).
    var rollbackSettings: RollbackSettings? = nil
    /// 0.6.1: Scan Now and its progress (nil: not shown).
    var store: AppStore? = nil
    private let showLog = State(initialValue: false)

    var body: some View {
        let layout = SettingsLayout.active
        Group {
            if layout == .twoColumn {
                HStack(alignment: .top, spacing: 20) {
                    VStack(alignment: .leading, spacing: 8) {
                        whenUpgrading(captions: true)
                        SettingsSectionDivider()
                        vulnerability(layout)
                    }
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    Divider()
                    VStack(alignment: .leading, spacing: 8) {
                        if let autoUpdater {
                            SettingsSectionHeader("Automatic updates")
                            AutoUpdateSettingsSection(updater: autoUpdater, notifier: notifier, appSettings: appSettings) {
                                showLog.wrappedValue = true
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    whenUpgrading(captions: layout == .current)
                    if let autoUpdater {
                        SettingsSectionDivider()
                        if layout == .compact {
                            HStack {
                                SettingsSectionHeader("Automatic updates")
                                Spacer()
                                Button("Show Auto-update Log…") { showLog.wrappedValue = true }
                                    .controlSize(.small)
                            }
                        } else {
                            SettingsSectionHeader("Automatic updates")
                        }
                        AutoUpdateSettingsSection(updater: autoUpdater, notifier: notifier, appSettings: appSettings) {
                            showLog.wrappedValue = true
                        }
                    }
                    SettingsSectionDivider()
                    vulnerability(layout)
                }
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .settingsFitProbe("upgrades")
        .sheet(isPresented: showLog.projectedValue) {
            if let autoUpdater {
                AutoUpdateLogView(log: autoUpdater.log, done: { showLog.wrappedValue = false }, store: store)
            }
        }
    }

    @ViewBuilder private func whenUpgrading(captions: Bool) -> some View {
        SettingsSectionHeader("When upgrading")
        ExplainedRow(help: SettingsHelp.includeSelfUpdatingApps) {
            Toggle("Include self-updating apps", isOn: $settings.includeSelfUpdatingApps)
        }
        ExplainedRow(help: SettingsHelp.dontQuitApps) {
            Toggle("Don't quit running apps during upgrades", isOn: $settings.dontQuitAppsDuringUpgrade)
        }
        if let rollbackSettings {
            KeepPreviousVersionToggle(settings: rollbackSettings, showNote: captions)
        }
    }

    @ViewBuilder private func vulnerability(_ layout: SettingsLayout) -> some View {
        SettingsSectionHeader("Vulnerability scan")
        let toggle = ExplainedRow(help: SettingsHelp.scanOnRefresh) {
            Toggle("Scan for vulnerabilities when refreshing", isOn: $settings.scanVulnerabilitiesOnRefresh)
        }
        if layout == .compact {
            // One row: checkbox, Scan Now, status; two lines when one is too narrow.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { toggle; Spacer(minLength: 8); scanControls }
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) { toggle; Spacer(minLength: 8); scanButton }
                    scanStatus.padding(.leading, SettingsNote.indent)
                }
            }
        } else {
            toggle
            SettingsNote(InsightSettings.scanPrivacyNote)
            if store != nil { scanControls.padding(.leading, SettingsNote.indent) }
        }
        ExplainedRow(help: SettingsHelp.notifyNewVulnerabilities) {
            Toggle("Show new vulnerabilities in the menu bar", isOn: $settings.notifyNewVulnerabilities)
        }
        .padding(.leading, layout == .compact ? SettingsNote.indent : 0)
    }

    @ViewBuilder private var scanButton: some View {
        if let store, store.insights.scanState != .running {
            Button("Scan Now") { store.scanVulnerabilitiesNow() }
                .controlSize(.small)
                .disabled(store.report == nil)
                .help(String(localized: "Checks for known security problems once now.") + " " + InsightSettings.scanPrivacyNote)
        }
    }

    @ViewBuilder private var scanStatus: some View {
        if let store {
            HStack(spacing: 8) {
                ScanProgressView(store: store)
                if store.insights.scanState != .running, store.insights.shownScanOutcome == nil,
                   let scan = store.insights.vulnerabilityScan {
                    // 0.9.3: localized (was English "Vulnerabilities: " in every language).
                    Text("Vulnerabilities: \(VulnerabilityText.scanLine(scan))")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                        .lineLimit(1)
                        .help(scan.partialReason ?? "")
                }
            }
        }
    }

    @ViewBuilder private var scanControls: some View {
        if store != nil {
            HStack(spacing: 8) {
                scanButton
                scanStatus
            }
        }
    }
}

/// A Settings section's title ("Automatic updates").
struct SettingsSectionHeader: View {
    var title: LocalizedStringKey
    init(_ title: LocalizedStringKey) { self.title = title }

    var body: some View {
        Text(title)
            .font(.system(size: 13, weight: .semibold))
            .accessibilityAddTraits(.isHeader)
    }
}

/// The line between two Settings sections.
struct SettingsSectionDivider: View {
    var body: some View { Divider().padding(.vertical, 6) }
}

/// A setting's small note, under its checkbox and lined up with the
/// checkbox's title. Wraps rather than truncating (German).
struct SettingsNote: View {
    /// A checkbox's width plus its gap: where its title starts.
    static let indent: CGFloat = 20
    var text: String
    var color: Color = .secondary
    init(_ text: String, color: Color = .secondary) {
        self.text = text
        self.color = color
    }

    var body: some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.leading, Self.indent)
    }
}

// MARK: menu bar

/// The menu-bar menu's notice: formulae built from source that newly have
/// a bottle (the same list as the window's banner). Show opens Installed ▸
/// Bottle available; replacing stays a click in the window.
/// 0.9.3: a plain button is named by every part of its label, so the
/// icon's symbol name and the trailing "Show" were part of its name. It is
/// now named by the sentence alone, with where it goes as its hint.
struct BottleMenuNotice: View {
    var store: AppStore
    var openMain: () -> Void

    var body: some View {
        if let text = store.bottleNoticeText {
            Divider()
            Button {
                openMain()
                store.showBottleAvailable()
            } label: {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "shippingbox").foregroundStyle(.secondary)
                    Text(text).font(.system(size: 12.5, weight: .semibold)).lineLimit(2)
                    Spacer()
                    Text("Show").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(text))
            .accessibilityHint(Text(AccessibilityText.showBottleAvailableHint))
            .accessibilityIdentifier(AccessibilityText.ID.bottleMenuNotice)
        }
    }
}

/// The menu-bar menu's notice: vulnerabilities found since the last look.
struct VulnerabilityMenuNotice: View {
    var store: AppStore
    var openMain: () -> Void
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let names = store.insights.newVulnerableFormulae
        if !names.isEmpty {
            let list = names.prefix(4).joined(separator: ", ") + (names.count > 4 ? String(localized: " and \(names.count - 4) more") : "")
            Divider()
            Button {
                openMain()
                store.showVulnerable()
            } label: {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(theme.warning(scheme).text)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("New vulnerabilities").font(.system(size: 12.5, weight: .semibold))
                        Text(list)
                            .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2)
                    }
                    Spacer()
                    Text("Show").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            // 0.9.3: like the bottle notice, named by its sentence (the
            // title and the names), then where it goes as the hint. The icon
            // and the trailing "Show" are also hidden from VoiceOver above.
            .accessibilityLabel(Text(verbatim: String(localized: "New vulnerabilities") + ", " + list))
            .accessibilityHint(Text(AccessibilityText.showVulnerableHint))
            .accessibilityIdentifier(AccessibilityText.ID.vulnerabilityMenuNotice)
        }
    }
}
