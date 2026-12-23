import AppKit
import os
import ServiceManagement
import SwiftUI
import TankardAppModel
import TankardCore
@preconcurrency import UserNotifications

/// The menu-bar extra's panel (`.menuBarExtraStyle(.window)`): the
/// upgrade count and list, Upgrade all, Open Tankard, Check now, Quit.
/// Reads the same AppStore (and so the same cache) as the window.
/// 0.8.3: the header, each package row and the scan line open the window
/// on what they show (MenuBarDestination); Upgrade All stays the panel's
/// only action.
struct MenuBarContent: View {
    @Bindable var store: AppStore
    var openMain: () -> Void
    /// 0.5: the "Last auto-update" line opens the log.
    var openAutoUpdateLog: () -> Void = {}
    @Environment(\.theme) private var theme

    var body: some View {
        let summary = MenuBarSummary(packages: store.report?.packages)
        VStack(alignment: .leading, spacing: 0) {
            // 0.8.3: "N upgrades ready" opens the window on the Upgrades list.
            MenuPanelLink(enabled: summary.count > 0, accessibilityLabel: String(localized: "Show all upgrades in Tankard"),
                          action: { show(.upgrades) }) {
                HStack(spacing: 8) {
                    BrandMark(size: 28, intelbrew: store.intelbrewMode)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(summary.title).font(.system(size: 13, weight: .semibold))
                        if let updated = store.lastUpdated {
                            TimelineView(.periodic(from: .now, by: 30)) { ctx in
                                Text(store.isRefreshing ? (store.refreshPhase ?? String(localized: "Checking…")) : String(localized: "Checked \(updatedAgo(updated, now: ctx.date))"))
                                    .font(.system(size: 11)).foregroundStyle(.secondary)
                            }
                        } else if store.isRefreshing {
                            Text(store.refreshPhase ?? String(localized: "Checking…")).font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    if store.isRefreshing { ProgressView().controlSize(.small) }
                }
            }
            .padding(.horizontal, 6)
            .padding(.top, 6)
            .padding(.bottom, 4)

            if !summary.rows.isEmpty {
                Divider()
                VStack(alignment: .leading, spacing: 0) {
                    // 0.8.3: a row opens the window with that package
                    // selected (its detail: Upgrade, compile warning).
                    ForEach(summary.rows) { row in
                        MenuPanelLink(accessibilityLabel: String(localized: "Show \(row.name) in Tankard"),
                                      action: { show(.package(row.id)) }) {
                            HStack(spacing: 6) {
                                Image(systemName: row.isCask ? "macwindow" : "shippingbox")
                                    .font(.system(size: 10)).foregroundStyle(.secondary).frame(width: 14)
                                // 0.8.8: the name keeps up to 110 pt; past that it is cut.
                                Text(row.name).font(.system(size: 12, weight: .medium)).lineLimit(1)
                                    .frame(maxWidth: 110, alignment: .leading)
                                    .fixedSize()
                                if row.compiles {
                                    Image(systemName: "hammer.fill").font(.system(size: 9))
                                        .foregroundStyle(theme.badge(.source).dot)
                                        .help(CompileWarning(context: .upgrade).label)
                                }
                                Spacer(minLength: 8)
                                // 0.8.4: shortened versions. 0.8.8 (owner report: "26.1111.71704…"
                                // cut off at the panel's edge): the new version is shown whole;
                                // the old one gives way first (cut in the middle).
                                HStack(spacing: 3) {
                                    Text(row.from).lineLimit(1).truncationMode(.middle)
                                    Text(verbatim: "→ " + row.to).lineLimit(1).truncationMode(.middle)
                                        .layoutPriority(1)
                                }
                                .font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary)
                                .layoutPriority(1)
                                .help(row.fullVersions)
                            }
                        }
                        .accessibilityValue(Text(row.fullVersions))
                        .contextMenu { menuBarRowMenu(row) }
                    }
                    if let more = summary.moreText {
                        // 0.5: opens the window on the Upgrades list.
                        MenuPanelLink(accessibilityLabel: String(localized: "Show all upgrades in Tankard"),
                                      action: { show(.upgrades) }) {
                            Text(more).font(.system(size: 11)).foregroundStyle(Color.accentColor)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 5)
            }

            // 0.6.1: a running scan, or how the last one ended.
            if store.insights.scanState == .running || store.insights.scanOutcome != nil {
                Divider()
                // 0.8.3: once it has ended, the line opens the Vulnerable
                // list (while it runs, it holds the Stop button).
                // 0.9.3: named by the scan sentence it shows; where it
                // goes is the hint (it was the name, hiding the sentence).
                MenuPanelLink(enabled: store.insights.scanState != .running,
                              accessibilityHint: String(localized: "Show vulnerable packages in Tankard"),
                              action: { show(.vulnerable) }) {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.shield")
                            .font(.system(size: 11)).foregroundStyle(.secondary).frame(width: 14)
                            .accessibilityHidden(true)
                        ScanProgressView(store: store)
                        Spacer(minLength: 0)
                    }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
            }
            VulnerabilityMenuNotice(store: store, openMain: openMain)
            BottleMenuNotice(store: store, openMain: openMain)
            AutoUpdateMenuLine(store: store, openLog: openAutoUpdateLog)
            AutoUpdateSnoozeMenuRow(updater: store.autoUpdate)

            Divider()
            VStack(alignment: .leading, spacing: 1) {
                if store.hasActivityToShow {
                    // 0.8.5: a run (going, or finished and not closed) or a
                    // plan: show it again (the panel, or the window's sheet).
                    // 0.8.5 review: Show Upgrade Plan / Progress / Results.
                    MenuRow(title: store.activityMenuTitle, systemImage: "arrow.up.circle", shortcut: nil,
                            enabled: true) {
                        closePanel()
                        if store.showActivity(windowInFront: MainWindowState.inFront) == .mainWindowSheet { openMain() }
                    }
                } else {
                    MenuRow(title: String(localized: "Upgrade All"), systemImage: "arrow.up.circle", shortcut: nil,
                            enabled: summary.count > 0 && !store.isUpgrading && !store.autoUpdate.isRunning && !store.isRefreshing) {
                        upgradeFromMenu(nil)
                    }
                }
                // 0.8.8 (owner report): the two upgrade actions together,
                // Open Tankard in its own section. (Gauntlets 15 and 26: Open
                // Tankard and Check Now left the panel open over the window.)
                MenuRow(title: String(localized: "Check Now"), systemImage: "arrow.clockwise", shortcut: nil,
                        enabled: !store.isRefreshing && !store.isUpgrading) {
                    closePanel()
                    Task { await store.refreshFromUser(windowInFront: { MainWindowState.inFront }) }
                }
                Divider().padding(.vertical, 3)
                MenuRow(title: String(localized: "Open Tankard"), systemImage: "macwindow", shortcut: nil, enabled: true) {
                    closePanel()
                    openMain()
                }
                Divider().padding(.vertical, 3)
                MenuRow(title: String(localized: "Quit Tankard"), systemImage: "power", shortcut: "Q", enabled: true) {
                    QuitGuard.quitFromMenu()
                }
            }
            .padding(.horizontal, 5)
            .padding(.vertical, 5)
        }
        .frame(width: 300)
        // 0.8.4: shrink the open panel when rows go (an upgrade finished):
        // SwiftUI's window-style extra grows with its content but kept its
        // height when it got shorter, leaving a gap until it was reopened.
        .background(GeometryReader { g in PanelHeightSync(height: g.size.height) })
        .background(theme.window ?? .clear)
        .task { if store.report == nil { await store.start() } }
        // tank-astra-22: opening the panel doesn't make Tankard active, so
        // a pin or upgrade done in Terminal went unseen here.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
            guard let w = note.object as? NSWindow, String(describing: type(of: w)).contains("MenuBarExtra") else { return }
            store.revalidateIfStale()
        }
    }
}

extension MenuBarContent {
    /// 0.8.5: Upgrade All (`nil`) and a row's Upgrade. The menu-bar panel
    /// closes at once; the run shows in the progress panel, not the whole
    /// main window, unless that window is already in front (then its
    /// sheet, as before).
    func upgradeFromMenu(_ packages: [Package]?) {
        closePanel()
        Task {
            if await store.requestUpgradeFromMenuBar(packages, windowInFront: MainWindowState.inFront) == .mainWindowSheet {
                openMain()
            }
        }
    }

    /// Closes the menu-bar panel (SwiftUI's window-style extra has no
    /// dismiss of its own here). Not in a snapshot, which has no extra.
    func closePanel() {
        if let w = PanelHeightSync.panelWindow, w.isVisible { w.close() }
        for w in NSApp.windows where w.isVisible && String(describing: type(of: w)).contains("MenuBarExtra") {
            w.close()
        }
    }

    /// Opens the main window (Dock icon first, as Open Tankard does), then
    /// shows `destination` in it.
    func show(_ destination: MenuBarDestination) {
        closePanel()
        openMain()
        store.showFromMenuBar(destination)
    }

    /// Upgrade (the window's path, so a compiling upgrade shows its plan
    /// first) and Copy Name.
    @ViewBuilder
    func menuBarRowMenu(_ row: MenuBarSummary.Row) -> some View {
        if let p = store.packages.first(where: { $0.id == row.id }) {
            MenuEntries(entries: ContextMenus.menuBarRow(p, compileWarning: store.deps.classifier.upgradeWarning(p),
                                                         busy: store.menuBarRowBusy)) { action in
                switch action {
                case .upgrade:
                    upgradeFromMenu([p])
                case .copy(let s): ContextMenuActions.copy(s)
                default: break
                }
            }
        }
    }
}

/// 0.8.3: a panel line that opens something in the main window, with a
/// menu row's hover highlight. `enabled: false` draws the same content,
/// at the same size, as plain text.
struct MenuPanelLink<Label: View>: View {
    var enabled = true
    /// Replaces the name VoiceOver takes from `label`; also the tooltip.
    var accessibilityLabel: String? = nil
    /// 0.9.3: for a line named by what it shows: where it goes, as the
    /// hint and the tooltip. Pass this or `accessibilityLabel`.
    var accessibilityHint: String? = nil
    var action: () -> Void
    @ViewBuilder var label: () -> Label
    private let hover = State(initialValue: false)

    var body: some View {
        if enabled {
            if let accessibilityLabel {
                button.help(accessibilityLabel)
                    .accessibilityLabel(Text(accessibilityLabel))
            } else {
                button.help(accessibilityHint ?? "")
                    .accessibilityHint(Text(accessibilityHint ?? ""))
            }
        } else {
            content(highlighted: false)
        }
    }

    private var button: some View {
        Button(action: action) {
            content(highlighted: hover.wrappedValue)
        }
        .buttonStyle(.plain)
        .onHover { hover.wrappedValue = $0 }
    }

    private func content(highlighted: Bool) -> some View {
        label()
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
            .background(RoundedRectangle(cornerRadius: 5).fill(highlighted ? Color.accentColor.opacity(0.25) : .clear))
    }
}

/// A full-width, menu-like row.
struct MenuRow: View {
    var title: String
    var systemImage: String
    var shortcut: String?
    var enabled: Bool
    var action: () -> Void
    private let hover = State(initialValue: false)

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                // 0.9.3: decoration; otherwise the symbol's name is part
                // of the button's name, before the title.
                Image(systemName: systemImage).frame(width: 16).accessibilityHidden(true)
                Text(title)
                Spacer()
                if let shortcut { Text(verbatim: "⌘\(shortcut)").foregroundStyle(.secondary) }
            }
            .font(.system(size: 13))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
            .background(RoundedRectangle(cornerRadius: 5).fill(hover.wrappedValue && enabled ? Color.accentColor.opacity(0.25) : .clear))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.45)
        .onHover { hover.wrappedValue = $0 }
    }
}

/// The menu-bar label: a mug and the count.
struct MenuBarLabel: View {
    var store: AppStore

    var body: some View {
        let summary = MenuBarSummary(packages: store.report?.packages)
        // 0.8.6: the count only while Settings shows it.
        let label = summary.label(showCount: store.settings.showMenuBarCount)
        HStack(spacing: 2) {
            // A pixel tankard (handle on the left, like the logo); foam only
            // when upgrades are waiting.
            Image(nsImage: label.full ? MenuBarIcon.full : MenuBarIcon.empty)
            if let badge = label.badge { Text(badge) }
            // 0.4: the optional notice for new vulnerabilities.
            if !store.insights.newVulnerableFormulae.isEmpty { Image(systemName: "exclamationmark.triangle") }
        }
        .help(summary.title)
    }
}

// MARK: system integrations

/// UserNotifications. Permission is asked only when the user turns
/// notifications on in Settings. UNUserNotificationCenter needs a real app
/// bundle; under `swift run` this does nothing.
@MainActor
final class SystemNotifier: UpgradeNotifying {
    private static let log = Logger(subsystem: AppPaths.bundleID, category: "notifications")

    private var center: UNUserNotificationCenter? {
        Bundle.main.bundleURL.pathExtension == "app" ? UNUserNotificationCenter.current() : nil
    }

    /// 0.8.2: makes macOS show Tankard's notifications as banners while
    /// Tankard is the active app too (without a delegate it only puts them
    /// in Notification Centre). Tankard posts while active only for a check
    /// the user can't see: the window closed or behind another window.
    /// Called once at launch; logs the permission state.
    static func install() {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        let center = UNUserNotificationCenter.current()
        center.delegate = NotificationPresenter.shared
        NotificationActions.registerCategories(center)
        Task {
            let status = await center.notificationSettings().authorizationStatus
            log.notice("authorization at launch: \(Self.describe(status), privacy: .public)")
        }
    }

    func requestAuthorization() async -> Bool {
        guard let center else { return false }
        let ok = (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
        Self.log.notice("authorization requested: \(ok ? "granted" : "not granted", privacy: .public)")
        return ok
    }

    /// Denied in System Settings (the toggle stays on, but nothing shows).
    func isDenied() async -> Bool {
        guard let center else { return false }
        return await center.notificationSettings().authorizationStatus == .denied
    }

    /// "Allowed", "Denied in System Settings", "Not asked yet", or "Unavailable".
    func authorizationText() async -> String {
        guard let center else { return String(localized: "Unavailable outside Tankard.app") }
        switch await center.notificationSettings().authorizationStatus {
        case .authorized, .provisional: return String(localized: "Allowed")
        case .denied: return String(localized: "Off for Tankard in System Settings → Notifications")
        case .notDetermined: return String(localized: "macOS will ask when you turn this on")
        default: return String(localized: "Unknown")
        }
    }

    func post(_ message: UpgradeNotificationDiff.Message) {
        guard let center else {
            Self.log.notice("post skipped: not running from Tankard.app")
            return
        }
        let content = UNMutableNotificationContent()
        content.title = message.title
        content.body = message.body
        NotificationActions.configure(content, for: message)
        let id = message.identifier
        Task {
            let status = await center.notificationSettings().authorizationStatus
            do {
                try await center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
                Self.log.notice("posted \(id.prefix(20), privacy: .public) (authorization: \(Self.describe(status), privacy: .public))")
            } catch {
                Self.log.error("post failed (authorization: \(Self.describe(status), privacy: .public)): \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    nonisolated static func describe(_ s: UNAuthorizationStatus) -> String {
        switch s {
        case .authorized: return "authorized"
        case .provisional: return "provisional"
        case .denied: return "denied"
        case .notDetermined: return "notDetermined"
        default: return "other(\(s.rawValue))"
        }
    }

    /// System Settings ▸ Notifications. Opens the pane itself: a `?id=<bundle id>`
    /// deep link to Tankard's own entry is unverified on current macOS, and
    /// NSWorkspace.open reports success even when the query is ignored.
    static func openSystemSettings() {
        let pane = "x-apple.systempreferences:com.apple.Notifications-Settings.extension"
        if let url = URL(string: pane) { NSWorkspace.shared.open(url) }
    }
}

/// The notification centre's delegate (it holds it weakly, hence `shared`).
final class NotificationPresenter: NSObject, UNUserNotificationCenterDelegate, Sendable {
    static let shared = NotificationPresenter()

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }
}

/// 0.8.2: whether the user can see the list right now: Tankard is the
/// active app and a main window is on screen (not minimized).
/// 0.8.5 review: and not entirely covered by other apps' windows, on the
/// Space being shown, and the user was last in it (a main window became
/// key since Tankard last became active), so the menu-bar click that
/// activates Tankard doesn't count by itself. The rule:
/// `MainWindowFront.inFront` (tested in TankardAppModel).
@MainActor
enum MainWindowState {
    static var inFront: Bool {
        MainWindowFront.inFront(appActive: NSApp.isActive, mainWindowHadFocus: mainWindowHadFocus,
                                windows: NSApp.windows.map(facts))
    }

    /// A main window was key since Tankard last became active.
    private(set) static var mainWindowHadFocus = false
    private static var observers: [NSObjectProtocol] = []

    /// The WindowGroup's id is "main" (its windows: "main-AppWindow-1"),
    /// as ScriptLaunch and openMain look it up.
    static func isMain(_ w: NSWindow) -> Bool { w.identifier?.rawValue.hasPrefix("main") == true }

    static func facts(_ w: NSWindow) -> MainWindowFront.Window {
        MainWindowFront.Window(isMain: isMain(w), isVisible: w.isVisible, isMiniaturized: w.isMiniaturized,
                               isUnoccluded: w.occlusionState.contains(.visible), isOnActiveSpace: w.isOnActiveSpace)
    }

    /// At launch (AppDelegate): follows which window the user is in.
    static func start() {
        guard observers.isEmpty else { return }
        mainWindowHadFocus = NSApp.isActive && (NSApp.keyWindow.map(isMain) ?? false)
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { note in
            let window = note.object as? NSWindow
            MainActor.assumeIsolated {
                if let window, isMain(window) { mainWindowHadFocus = true }
            }
        })
        observers.append(center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { mainWindowHadFocus = false }
        })
    }
}

/// SMAppService.mainApp (macOS 13+). With an ad-hoc signature the system
/// may refuse or forget the registration; `statusNote` says so.
@MainActor
final class LoginItem: LoginItemControlling {
    private var lastError: String?

    var isEnabled: Bool {
        let s = SMAppService.mainApp.status
        return s == .enabled || s == .requiresApproval
    }

    var statusNote: String? {
        if let lastError { return lastError }
        switch SMAppService.mainApp.status {
        case .requiresApproval: return String(localized: "Waiting for approval in System Settings → General → Login Items.")
        case .notFound: return Bundle.main.bundleURL.pathExtension == "app" ? nil : String(localized: "Only available in Tankard.app.")
        default: return nil
        }
    }

    func setEnabled(_ on: Bool) throws {
        lastError = nil
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            lastError = String(localized: "macOS refused: \(error.localizedDescription)")
            throw error
        }
    }
}

// MARK: About and Help

@MainActor
enum AboutPanel {
    static func show(intelbrew: Bool = false) {
        let versions = AboutInfo.panelVersions(bundle: Bundle.main.infoDictionary)
        NSApp.activate(ignoringOtherApps: true)
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationName: "Tankard",
            .applicationVersion: versions.application,
            .version: versions.build,
            .credits: credits(intelbrew: intelbrew),
            NSApplication.AboutPanelOptionKey(rawValue: "Copyright"): AboutInfo.copyright,
        ])
    }

    static func credits(intelbrew: Bool) -> NSAttributedString {
        let para = NSMutableParagraphStyle()
        para.alignment = .center
        para.paragraphSpacing = 3
        let base: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11),
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: para,
        ]
        let s = NSMutableAttributedString(string: AboutInfo.author + "\n", attributes: base)
        func link(_ text: String, _ url: URL) {
            var a = base
            a[.link] = url
            s.append(NSAttributedString(string: text, attributes: a))
            s.append(NSAttributedString(string: "\n", attributes: base))
        }
        link("github.com/d4rkwyng/tankard", AboutInfo.repository)
        link(intelbrew ? AboutInfo.intelbrewBottlesLine : "Intelbrew: d4rkwyng/intelbrew", AboutInfo.intelbrew)
        var dim = base
        dim[.foregroundColor] = NSColor.secondaryLabelColor
        s.append(NSAttributedString(string: AboutInfo.licence + "\n", attributes: dim))
        // Homebrew: three short lines (the panel is narrow), "brew.sh" linked.
        var small = dim
        small[.font] = NSFont.systemFont(ofSize: 10)
        let line = NSMutableAttributedString(string: AboutInfo.homebrewLine + "\n", attributes: small)
        if let r = AboutInfo.homebrewLine.range(of: "brew.sh") {
            line.addAttribute(.link, value: AboutInfo.homebrew, range: NSRange(r, in: AboutInfo.homebrewLine))
        }
        s.append(line)
        s.append(NSAttributedString(string: AboutInfo.homebrewCopyright + "\n" + AboutInfo.notAffiliated, attributes: small))
        return s
    }
}

/// 0.8.4: makes the menu-bar panel's window as tall as its content when
/// the content gets shorter while it is open, keeping its top edge under
/// the menu bar (`MenuBarPanelFrame`). Only the extra's own window: not the
/// main window, nor a titled one; a snapshot's window already fits.
struct PanelHeightSync: NSViewRepresentable {
    var height: CGFloat
    /// 0.8.5: the extra's window, as last seen (closed by a menu-bar Upgrade).
    @MainActor static weak var panelWindow: NSWindow?

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        let height = height
        DispatchQueue.main.async { [weak view] in
            guard let w = view?.window, !w.styleMask.contains(.titled),
                  w.identifier?.rawValue.hasPrefix("main") != true else { return }
            Self.panelWindow = w
            guard let content = w.contentView,
                  let frame = MenuBarPanelFrame.shrunk(frame: w.frame, contentHeight: content.frame.height, fitting: height)
            else { return }
            w.setFrame(frame, display: true)
        }
    }
}
