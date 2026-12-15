import AppKit
import SwiftUI
import TankardCore
import TankardAppModel

/// Settings (⌘,): General (menu bar, notifications, login) and Appearance.
struct SettingsView: View {
    @Bindable var appearance: AppearanceSettings
    @Bindable var settings: AppSettings
    var notifier: SystemNotifier
    var loginItem: LoginItem
    /// 0.4: Settings → Upgrades.
    var insightSettings: InsightSettings?
    /// 0.5: Settings → Upgrades → Automatic updates.
    var autoUpdater: AutoUpdater?
    /// 0.7: Settings → Upgrades → Keep the previous version.
    var rollbackSettings: RollbackSettings?
    /// 0.6.1: Settings → Upgrades → Scan Now.
    var store: AppStore?
    private let tab: State<String>

    /// `initialTab`: which tab shows first ("general", "appearance"; snapshots).
    init(appearance: AppearanceSettings, settings: AppSettings, notifier: SystemNotifier, loginItem: LoginItem,
         insightSettings: InsightSettings? = nil, autoUpdater: AutoUpdater? = nil, store: AppStore? = nil,
         rollbackSettings: RollbackSettings? = nil,
         initialTab: String = ProcessInfo.processInfo.environment["TANKARD_SETTINGS_TAB"] ?? "general") {
        self.store = store
        self.rollbackSettings = rollbackSettings
        self.appearance = appearance
        self.settings = settings
        self.insightSettings = insightSettings
        self.autoUpdater = autoUpdater
        self.notifier = notifier
        self.loginItem = loginItem
        tab = State(initialValue: initialTab)
    }

    var body: some View {
        TabView(selection: tab.projectedValue) {
            GeneralSettings(settings: settings, notifier: notifier, loginItem: loginItem,
                            backgroundUpdateOptOut: store?.backgroundUpdateOptOut)
                .tabItem { Label("General", systemImage: "gearshape") }
                .tag("general")
            if let insightSettings {
                UpgradeSettings(settings: insightSettings, autoUpdater: autoUpdater, notifier: notifier, appSettings: settings,
                                rollbackSettings: rollbackSettings, store: store)
                    .tabItem { Label("Upgrades", systemImage: "arrow.up.circle") }
                    .tag("upgrades")
            }
            AppearanceTab(appearance: appearance)
            .tabItem { Label("Appearance", systemImage: "paintpalette") }
            .tag("appearance")
        }
        .frame(width: SettingsFit.width)
        .themed(Theme.of(appearance.theme))
    }
}

/// Settings → Appearance.
struct AppearanceTab: View {
    @Bindable var appearance: AppearanceSettings

    var body: some View {
        HStack(alignment: .top, spacing: 20) {
            VStack(alignment: .leading, spacing: 8) {
                SettingsSectionHeader("Theme")
                Picker("Appearance", selection: $appearance.theme) {
                    ForEach(AppTheme.allCases) { t in
                        Text(t.title + (t == .default ? String(localized: " (default)") : "")).tag(t)
                    }
                }
                .pickerStyle(.radioGroup)
                .labelsHidden()
                .accessibilityLabel(Text("Appearance"))
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                ThemePreview(theme: appearance.theme)
                Text(appearance.theme.help)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .settingsFitProbe("appearance")
    }
}

/// A miniature main-window mock of the selected theme, drawn with
/// `Theme.of` so palette and system themes share one colour source.
struct ThemePreview: View {
    var theme: AppTheme
    private static let cornerRadius: CGFloat = 8
    /// Narrow column: icon + a short text-like bar per main tab.
    private static let stripWidth: CGFloat = 40

    var body: some View {
        let colors = Theme.of(theme)
        let table = colors.table ?? colors.pane
        // Custom themes map primary text to `logText`; system themes use the label colour.
        let rowText = colors.isCustom ? colors.logText : Color(nsColor: .labelColor)
        let badge = colors.badge(.bottle)
        let card = RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
        // Table pane only in the card body; the sidebar (with its mini tab
        // rows) is painted after clipShape so a sharp strip under the clip
        // can't leave a window-coloured gutter at the rounded left edge.
        VStack(alignment: .leading, spacing: 6) {
            previewRow(name: "wget", version: "1.21 → 1.25",
                       text: rowText, upgrade: colors.upgrade, badge: badge, table: table)
            previewRow(name: "node", version: "22.11.0",
                       text: rowText, upgrade: colors.versionSame, badge: badge, table: table)
            HStack {
                Spacer(minLength: 0)
                Text("Upgrade")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(colors.isCustom ? colors.onAction : Color.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(colors.isCustom ? colors.action : colors.accent))
            }
        }
        .padding(8)
        .padding(.leading, Self.stripWidth)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(table)
        .frame(height: 96)
        .clipShape(card)
        .overlay(alignment: .leading) {
            sidebar(colors)
                .allowsHitTesting(false)
        }
        .overlay(card.strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "Preview of the \(theme.title) theme"))
    }

    /// Mini Installed / Discover / Services: SF Symbol + a short bar (no
    /// labels, so no new strings). Colours come from `Theme.of`: primary /
    /// secondary text and the selection fill.
    @ViewBuilder
    private func sidebar(_ colors: Theme) -> some View {
        let primary = colors.isCustom ? colors.logText : Color(nsColor: .labelColor)
        UnevenRoundedRectangle(
            topLeadingRadius: Self.cornerRadius,
            bottomLeadingRadius: Self.cornerRadius,
            bottomTrailingRadius: 0,
            topTrailingRadius: 0,
            style: .continuous
        )
        .fill(colors.strip)
        .frame(width: Self.stripWidth)
        .overlay(alignment: .topLeading) {
            VStack(alignment: .leading, spacing: 2) {
                sidebarRow(icon: "shippingbox", bar: 14, selected: true,
                           primary: primary, secondary: colors.secondary, selection: colors.selection)
                sidebarRow(icon: "magnifyingglass", bar: 12, selected: false,
                           primary: primary, secondary: colors.secondary, selection: colors.selection)
                sidebarRow(icon: "gearshape.2", bar: 10, selected: false,
                           primary: primary, secondary: colors.secondary, selection: colors.selection)
            }
            .padding(.top, 7)
            .padding(.horizontal, 3)
        }
    }

    private func sidebarRow(icon: String, bar: CGFloat, selected: Bool,
                            primary: Color, secondary: Color, selection: Color) -> some View {
        let fg = selected ? primary : secondary
        return HStack(spacing: 3) {
            Image(systemName: icon)
                .font(.system(size: 7, weight: .semibold))
                .foregroundStyle(fg)
                .frame(width: 8, height: 8)
            RoundedRectangle(cornerRadius: 1, style: .continuous)
                .fill(fg.opacity(selected ? 0.9 : 0.55))
                .frame(width: bar, height: 3)
        }
        .padding(.horizontal, 3)
        .padding(.vertical, 3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(selected ? selection : Color.clear)
        )
    }

    private func previewRow(name: String, version: String, text: Color, upgrade: Color,
                            badge: BadgePalette, table: Color) -> some View {
        HStack(spacing: 6) {
            Text(name)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(text)
                .lineLimit(1)
            Spacer(minLength: 4)
            Text(version)
                .font(.system(size: 9).monospacedDigit())
                .foregroundStyle(upgrade)
                .lineLimit(1)
            HStack(spacing: 3) {
                Circle().fill(badge.dot).frame(width: 4, height: 4)
                Text("Bottle")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(badge.foreground)
            }
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(Capsule().fill(badge.background))
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 4).fill(table.opacity(0.001)))
    }
}

struct GeneralSettings: View {
    @Bindable var settings: AppSettings
    var notifier: SystemNotifier
    var loginItem: LoginItem
    /// 0.8: where HOMEBREW_NO_AUTO_UPDATE is set, when it is.
    var backgroundUpdateOptOut: String?
    private let notificationNote = State<String?>(initialValue: nil)
    private let notificationsDenied = State<Bool>(initialValue: false)
    private let loginOn = State<Bool?>(initialValue: nil)
    /// tank-astra-68: bumped when Tankard becomes active again (the user comes
    /// back from System Settings after approving), so the note is read again.
    private let loginTick = State<Int>(initialValue: 0)

    /// Two columns: menu bar / Dock and Startup on the left, updates and
    /// notifications on the right. Same controls and popovers as before;
    /// a Form put "Check every" past the window's edge in every language.
    var body: some View {
        HStack(alignment: .top, spacing: 20) {
            VStack(alignment: .leading, spacing: 8) {
                SettingsSectionHeader("Menu bar and Dock")
                ExplainedRow(help: SettingsHelp.showMenuBarIcon) {
                    Toggle("Show Tankard in the menu bar", isOn: $settings.showMenuBarIcon)
                }
                // 0.8.6: the count next to the icon.
                ExplainedRow(help: SettingsHelp.showMenuBarCount) {
                    Toggle("Show the number of upgrades in the menu bar", isOn: $settings.showMenuBarCount)
                        .disabled(!settings.showMenuBarIcon)
                }
                // 0.8.1: only with the menu-bar icon (else Tankard would be unreachable).
                ExplainedRow(help: SettingsHelp.hideDockIcon) {
                    Toggle("Hide Dock icon when the window is closed", isOn: $settings.hideDockIconWhenClosed)
                        .disabled(!DockIconPolicy.optionAvailable(showMenuBarIcon: settings.showMenuBarIcon))
                }

                SettingsSectionDivider()
                SettingsSectionHeader("Startup")
                let _ = loginTick.wrappedValue // read, so the body is evaluated again when it is bumped
                ExplainedRow(help: SettingsHelp.openAtLogin) {
                    Toggle("Open Tankard at login", isOn: Binding(
                        get: { loginOn.wrappedValue ?? loginItem.isEnabled },
                        set: { on in
                            do { try loginItem.setEnabled(on) } catch {}
                            loginOn.wrappedValue = loginItem.isEnabled
                        }))
                }
                // tank-astra-68: the live status, always. A note saved at the
                // click kept "Waiting for approval" up after the approval.
                if let note = loginItem.statusNote {
                    SettingsNote(note)
                }
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
            // The approval happens in System Settings; coming back makes
            // Tankard active and the toggle and the note are read again.
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                loginOn.wrappedValue = nil
                loginTick.wrappedValue += 1
            }
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                SettingsSectionHeader("Updates and notifications")
                // 0.8.8 (gauntlet 3, B9): with HOMEBREW_NO_AUTO_UPDATE the
                // checkbox showed checked (and dimmed) under "Off: …"; it now
                // shows what happens: unchecked and dimmed. The saved choice is
                // kept for when the setting goes away.
                ExplainedRow(help: SettingsHelp.backgroundUpdate) {
                    Toggle("Check for new versions in the background", isOn: Binding(
                        get: { BackgroundUpdateSetting.shownOn(saved: settings.backgroundUpdate, optOut: backgroundUpdateOptOut) },
                        set: { if backgroundUpdateOptOut == nil { settings.backgroundUpdate = $0 } }))
                        .disabled(backgroundUpdateOptOut != nil)
                }
                if let source = backgroundUpdateOptOut {
                    SettingsNote(String(localized: "Off: your Homebrew settings turn this off (in \(source))."))
                }
                ExplainedRow(help: SettingsHelp.notifyNewUpgrades) {
                    Toggle("Notify me about new upgrades", isOn: Binding(
                        get: { settings.notifyNewUpgrades },
                        set: { on in
                            if on {
                                // Ask macOS only now, when the user turns it on.
                                Task {
                                    let ok = await notifier.requestAuthorization()
                                    settings.notifyNewUpgrades = ok
                                    notificationNote.wrappedValue = ok ? nil : await notifier.authorizationText()
                                    notificationsDenied.wrappedValue = await notifier.isDenied()
                                }
                            } else {
                                settings.notifyNewUpgrades = false
                            }
                        }))
                }
                HStack(spacing: 6) {
                    // 0.8.9 (confirm run on 26): VoiceOver read "Check every,
                    // Check every": the picker's own label and its
                    // accessibilityLabel, joined. The picker has no label of its
                    // own now, and this text is for the eye only.
                    Text("Check every").accessibilityHidden(true)
                    Picker(selection: $settings.checkIntervalHours) {
                        ForEach([1, 3, 6, 12, 24, 48], id: \.self) { h in Text(String(localized: "\(h) hours", bundle: L10n.bundle)).tag(h) }
                    } label: { EmptyView() }
                    .labelsHidden()
                    .fixedSize()
                    .accessibilityLabel(Text("Check every"))
                    .help(SettingsHelp.checkInterval)
                    InfoButton(text: SettingsHelp.checkInterval)
                }
                .disabled(!BackgroundUpdateSetting.intervalEnabled(notify: settings.notifyNewUpgrades, saved: settings.backgroundUpdate,
                                                                   optOut: backgroundUpdateOptOut))
                // 0.8.2: also when it was allowed once and later turned off in
                // System Settings (the toggle stays on, but nothing would show).
                if let note = notificationNote.wrappedValue
                    ?? (notificationsDenied.wrappedValue && settings.notifyNewUpgrades
                        ? String(localized: "Off for Tankard in System Settings → Notifications") : nil) {
                    HStack(spacing: 8) {
                        Text(note).font(.system(size: 11)).foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                        if notificationsDenied.wrappedValue {
                            Button("Open Notification Settings") { SystemNotifier.openSystemSettings() }
                                .controlSize(.small)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .settingsFitProbe("general")
        .task { notificationsDenied.wrappedValue = await notifier.isDenied() }
    }
}

/// 0.8.8 (gauntlet 3, B3): whether each Settings tab fits the window's
/// width. A tab's content wider than the window (a row that can't wrap) is
/// centred and cut at both edges, which is how French lost the first
/// letters of its labels. Each tab reports its laid-out width here; the
/// snapshot hook prints it (TANKARD_SETTINGS_CHECK=1, Scripts/settings-check.sh).
@MainActor
enum SettingsFit {
    /// Shared width for every Settings tab (two-column layout).
    static let width: CGFloat = 760
    static var widths: [String: CGFloat] = [:]
    /// 0.8.9: each tab's height too (French Upgrades was 629 pt).
    static var heights: [String: CGFloat] = [:]

    static func report() -> String {
        var ok = !widths.isEmpty
        var lines: [String] = []
        for (tab, w) in widths.sorted(by: { $0.key < $1.key }) {
            let fits = w <= width + 0.5
            if !fits { ok = false }
            lines.append(String(format: "settings-check: tab %@ width %.1f of %.0f %@, height %.1f", tab, w, width,
                                fits ? "fits" : "OVERFLOWS", heights[tab] ?? -1))
        }
        lines.append(ok ? "settings-check: OK" : "settings-check: FAIL")
        return lines.joined(separator: "\n") + "\n"
    }
}

extension View {
    /// Reports this tab content's width to `SettingsFit` (after its
    /// padding and a `.frame(maxWidth: .infinity)`: a child too wide to
    /// fit makes it wider than the window).
    func settingsFitProbe(_ tab: String) -> some View {
        background(GeometryReader { g in
            Color.clear
                .onAppear { SettingsFit.widths[tab] = g.size.width; SettingsFit.heights[tab] = g.size.height }
                .onChange(of: g.size) { _, s in SettingsFit.widths[tab] = s.width; SettingsFit.heights[tab] = s.height }
        })
    }
}
