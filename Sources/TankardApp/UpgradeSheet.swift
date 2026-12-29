import SwiftUI
import TankardAppModel
import TankardCore

struct UpgradeSheet: View {
    var session: UpgradeSession
    @Bindable var store: AppStore
    @Environment(\.theme) private var theme
    /// 0.8.5: shown in the progress panel (a menu-bar Upgrade), not the sheet.
    @Environment(\.inProgressPanel) private var inPanel
    @State private var restartOffers: [UUID: RestartOffer] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                BrandMark(size: 64, intelbrew: store.intelbrewMode)
                VStack(alignment: .leading, spacing: 2) {
                    Text(session.title).font(.system(size: 14, weight: .bold))
                    Text(session.subtitle).font(.system(size: 12)).foregroundStyle(.secondary)
                }
            }
            .panelButtonRow("session.title")
            .padding(.bottom, 14)

            HStack {
                // 0.9.4: while brew downloads, the line carries the speed and
                // time left, which change with no new bytes (a stall), so
                // it is redrawn every second then; otherwise as before.
                // The timeline only triggers the redraw: the time read is
                // the session's clock, once per render (SessionStatusText).
                // 0.9.7 (gate): and while a stop holds, for its "(0:35)".
                if session.statusTicks {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        SessionStatusText(session: session, behindBrewUpdate: store.sessionWaitsForBrewUpdate, tick: context.date)
                    }
                } else {
                    SessionStatusText(session: session, behindBrewUpdate: store.sessionWaitsForBrewUpdate, tick: nil)
                }
                Spacer()
                Text(session.countLine).foregroundStyle(.secondary).monospacedDigit()
            }
            .font(.system(size: 12))
            .padding(.bottom, 6)
            // Result notes (the recovery command, a kept copy, "Stop came
            // too late") in full. The log below still has them, one orange
            // line each, cut off at the sheet's width.
            if session.isFinished, !session.sessionNotes.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(session.sessionNotes) { note in
                        SessionNoteLine(note: note)
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.10)))
                .padding(.bottom, 8)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("session.notes")
            }
            if let line = session.uninstallStaysNote {
                Text(line).font(.system(size: 12)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.bottom, 8)
                    .accessibilityIdentifier("session.uninstallStays")
            }
            if session.isFinished, let line = session.restartUnverifiedLine {
                Text(line).font(.system(size: 11)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.bottom, 8)
                    .accessibilityIdentifier("session.restartUnverified")
            }
            // 0.8.5: a build from source: time so far, and an estimate from
            // this Mac's earlier builds when there is one.
            if !session.compilingItems.isEmpty, !session.isFinished {
                TimelineView(.periodic(from: .now, by: 15)) { context in
                    if let line = session.buildLine(at: context.date) {
                        Text(line)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .help(line)
                            .padding(.bottom, 6)
                    }
                }
            }
            // 0.8.8: a download that hasn't moved for a while (offline).
            if session.current != nil, !session.isFinished {
                TimelineView(.periodic(from: .now, by: 5)) { context in
                    if let hint = session.networkHint(at: context.date) {
                        Label(hint, systemImage: "wifi.exclamationmark")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.orange)
                            .lineLimit(2)
                            .help(hint)
                            .padding(.bottom, 6)
                    }
                }
            }
            // 0.8: while brew downloads, the bar is the download's (no total:
            // an indeterminate bar); the count stays on the right.
            Group {
                if let d = session.download {
                    if let f = d.fraction {
                        ProgressView(value: f)
                    } else {
                        ProgressView()
                    }
                } else {
                    ProgressView(value: session.fraction)
                }
            }
            .progressViewStyle(.linear)

            // 0.8.8 (gauntlet 15): a 15-step Restore's chips took 12 rows
            // and pushed Done below a 660 pt window. Past a few rows they
            // scroll; a short run's chips take only their own height.
            ScrollView(.vertical) {
                FlowLayout(spacing: 6) {
                    ForEach(session.items) { item in
                        Chip(item: item, action: session.action, title: session.chipName(item),
                             incomplete: session.sudoSkipped[item.id] != nil,
                             warning: session.replacedDespiteError.contains(item.id),
                             unsupported: session.failedForPlatformOnly(item))
                            .contextMenu {
                                // 0.8.3: one failed step again.
                                if session.retryableItems.contains(where: { $0.id == item.id }) {
                                    Button("Retry \(item.package.name)") { Task { await store.retryInSheet([item]) } }
                                        // 0.9.4 (bug hunt R1 review): an automatic update has the queue.
                                        .disabled(store.newRunBlocked)
                                }
                            }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: CGFloat(SessionSheetLayout.chipsMaxHeight))
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 12)
            .padding(.bottom, 10)

            if let cmd = session.current?.command.display ?? session.runningFetch?.display
                ?? session.items.last(where: { $0.state.isTerminal })?.command.display {
                CommandBox(command: cmd).padding(.bottom, 8)
            }

            // 0.8.3: the password dialog is up: keep the Terminal route in view.
            if session.awaitingPassword, let cmd = session.current?.command.display {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "key.fill").foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Waiting for your password in the Tankard dialog. Don't see it? Cancel it and run this in Terminal:")
                            .font(.system(size: 12))
                            .fixedSize(horizontal: false, vertical: true)
                        CommandBox(command: cmd)
                    }
                }
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.10)))
                .padding(.bottom, 8)
            }

            // An uninstall that stopped with its app out of Applications. The
            // Terminal command below would only fail on it.
            if session.isFinished, !session.halfRemoved.isEmpty {
                ForEach(session.halfRemoved, id: \.package.id) { note in
                    HalfRemovedSection(store: store, package: note.package, note: note)
                }
                .padding(.bottom, 8)
            }

            if session.halfRemoved.isEmpty, let sudo = session.sudoCommand {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "lock.fill").foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 4) {
                        Text((session.sudoOutcome ?? .noPrompt).message(lockCancelled: session.cancelledByScreenLock,
                                                                        retry: UpgradeSession.retriesInSheet(session.action)))
                            .font(.system(size: 12))
                            .fixedSize(horizontal: false, vertical: true)
                        CommandBox(command: sudo)
                    }
                }
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.10)))
                .padding(.bottom, 8)
            }

            // 0.8.8 (gauntlet 3, B2): done, but without the part that needed
            // the password (hiddenbar's background service stays).
            let skipped = session.items.compactMap { session.sudoSkippedLine($0) }
            if !skipped.isEmpty {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(skipped, id: \.self) { line in
                            Text(line).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.10)))
                .padding(.bottom, 8)
            }

            // 0.9.7 (round 3): while Stop Now waits for brew, quitting stays
            // possible and leaves the install running.
            if session.finishingBeforeStop || session.stillRunningAfterStop, store.quitAnywayOffered {
                HStack(alignment: .center, spacing: 8) {
                    Image(systemName: "hourglass").foregroundStyle(.secondary).accessibilityHidden(true)
                    // Round 4: the handoff failed: Tankard stays open.
                    Text(store.handoffFailed ? AppStore.handoffFailedText : AppStore.quitAnywayExplanation)
                        .font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    if !store.handoffFailed {
                        Button("Quit Anyway") { QuitGuard.quitAnyway() }
                            .controlSize(.small)
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.08)))
                .padding(.bottom, 8)
            }

            // 0.9.7: what each stopped package really is (read after brew and
            // everything it started had ended).
            let stopped = session.stopOutcomeLines
            if !stopped.isEmpty {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: session.stopLeftProblems ? "exclamationmark.triangle.fill" : "info.circle.fill")
                        .foregroundStyle(session.stopLeftProblems ? Color.orange : Color.secondary)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(stopped, id: \.self) { line in
                            Text(line).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(session.stopLeftProblems ? 0.10 : 0.04)))
                .padding(.bottom, 8)
            }

            // A rollback that removed the newer version and didn't link the
            // older one (stopped, or brew couldn't link it).
            if !session.unlinkedLines.isEmpty {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(session.unlinkedLines, id: \.self) { line in
                            Text(line).font(.system(size: 12)).textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .accessibilityIdentifier("session.unlinked")
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.10)))
                .padding(.bottom, 8)
            }

            // 0.9.16: brew exited 0 and the app is still the old one.
            // Restart quits it normally. A remote connection-critical cask
            // gets the sentence and no button.
            if session.isFinished {
                let restarts = session.items.filter { session.restartLine($0) != nil }
                if !restarts.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(restarts) { item in
                            let offer = restartOffers[item.id] ?? .none
                            HStack(alignment: .center, spacing: 8) {
                                Image(systemName: "arrow.clockwise").foregroundStyle(.orange)
                                    .accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 2) {
                                    if let line = session.restartLine(item) {
                                        Text(line).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                                    }
                                    if case .remote(let text) = offer {
                                        Text(text).font(.system(size: 12)).foregroundStyle(.secondary)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                                Spacer(minLength: 8)
                                if case .button(let title) = offer {
                                    Button(title) { Task { await store.restartStaleApp(item.id) } }
                                        .controlSize(.small)
                                        .accessibilityIdentifier("session.restart")
                                }
                            }
                        }
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.08)))
                    .padding(.bottom, 8)
                    .accessibilityIdentifier("session.restarts")
                    .task(id: session.id) {
                        var next: [UUID: RestartOffer] = [:]
                        for item in restarts {
                            next[item.id] = await store.restartOffer(for: item)
                        }
                        restartOffers = next
                    }
                }
            }

            // 0.9.12: input-hook apps Tankard closed for their upgrade (never
            // reopened), or held because one wouldn't quit.
            if !session.appNotices.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(session.appNotices, id: \.self) { line in
                        Text(line).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled) // the command in it can be copied
                    }
                }
                .accessibilityIdentifier("session.appNotices")
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.06)))
                .padding(.bottom, 8)
            }

            // 0.9.11: Tankard's own cask was upgraded (or replaced on disk)
            // during this run: the new version isn't running until a relaunch.
            if session.isFinished, store.selfReplaced {
                HStack(alignment: .center, spacing: 8) {
                    Image(systemName: "arrow.clockwise.circle.fill").foregroundStyle(Color.accentColor)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(AppStore.selfReplacedSheetLine)
                            .font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                        // 0.9.11 (hardening): which steps still need a run after the relaunch.
                        if let held = AppStore.selfReplacedHeldLine(session.waitingForRelaunchPackages) {
                            Text(held)
                                .font(.system(size: 12, weight: .medium)).fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("session.heldForRelaunch")
                        }
                    }
                    Spacer(minLength: 8)
                    Button(String(localized: "Relaunch Tankard")) { store.relaunchAfterSelfUpgrade() }
                        .controlSize(.small)
                        .accessibilityIdentifier("session.relaunchTankard")
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.accentColor.opacity(0.08)))
                .padding(.bottom, 8)
            }

            // 0.8.8: the log gives way first when the window is short.
            LogView(assembler: session.log)
                .frame(minHeight: CGFloat(SessionSheetLayout.logMinHeight), idealHeight: CGFloat(SessionSheetLayout.logHeight),
                       maxHeight: CGFloat(SessionSheetLayout.logHeight))

            // 0.8.3: what to do about a failure Tankard recognises.
            if let next = session.nextStep {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "arrow.uturn.forward.circle").foregroundStyle(.orange)
                    Text(next).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                    // 0.8.7: brew refused a package from an untrusted tap.
                    if session.failureKinds.last == .untrustedTap, let r = session.untrustedTap {
                        Spacer(minLength: 4)
                        TrustTapButton(store: store, refusal: r)
                    }
                }
                .padding(.top, 10)
            }

            HStack(spacing: 8) {
                LogLineView(url: session.logURL, runActive: !session.isFinished)
                Spacer()
                if session.isFinished {
                    let retry = session.retryableItems
                    if !retry.isEmpty {
                        Button(session.total == 1 ? String(localized: "Retry") : String(localized: "Retry Failed (\(retry.count))")) {
                            Task { await store.retryInSheet() }
                        }
                        .help("Run the failed steps again (the same checks as the Upgrade and Install buttons apply)")
                        // 0.9.4 (bug hunt R1 review): an automatic update has the queue.
                        .disabled(store.newRunBlocked)
                    }
                    if inPanel {
                        Button("Show in Tankard") { ProgressPanelController.showInTankard(store) }
                            .help("Open the Tankard window with this run in it")
                    }
                    // 0.8.5: the panel stays up only when something went
                    // wrong (a clean run closes it by itself): Close.
                    Button(inPanel ? String(localized: "Close") : String(localized: "Done")) { store.closeUpgrade() }
                        .buttonStyle(.primaryAction)
                        .keyboardShortcut(.defaultAction)
                } else {
                    // 0.8.3: every running sheet can stop now, one package
                    // or many; while brew changes a package it asks first.
                    if session.total > 1 && !session.stopRequested {
                        Button("Stop After Current") { session.stopAfterCurrent() }
                            .overlay { ActivatingClick { session.stopAfterCurrent() } }
                            .help("Let the current package finish, then skip the rest")
                    }
                    Button("Stop Now", role: .destructive) {
                        session.requestStopNow()
                    }
                    // The password dialog belongs to another process, so
                    // Tankard isn't active while it is open.
                    .overlay { ActivatingClick { session.requestStopNow() } }
                    // 0.9.7: a download stops at once, the password dialog
                    // closes (gate S3/B5: also mid-package); a package being
                    // installed finishes first.
                    .help("Stop at the next safe point: a download or brew update stops at once, an open password dialog closes, and a package being installed or uninstalled finishes first")
                    .disabled(!session.canStopNow)
                    if inPanel {
                        // 0.8.5: Esc and the close button hide the panel
                        // (the menu-bar panel's Show Upgrade Progress
                        // brings it back); this moves the run to the window.
                        Button("Show in Tankard") { ProgressPanelController.showInTankard(store) }
                            .help("Open the Tankard window with this run in it")
                    } else {
                        Button("Hide") { store.showUpgradeSheet = false }
                            .keyboardShortcut(.cancelAction)
                    }
                }
            }
            .panelButtonRow("session.buttons")
            .padding(.top, 14)
        }
        .padding(.horizontal, 20)
        .padding(.top, 20)
        .padding(.bottom, 16)
        .frame(width: 600)
        // 0.8.8 (gauntlet 15): never taller than the window (the 0.8.6
        // promise); the log shrinks to fit. The progress panel sizes
        // itself to the page and scrolls past the screen's height.
        .frame(maxHeight: inPanel ? nil : SessionSheetLayout.maxHeight(room: store.sheetRoom).map { CGFloat($0) }, alignment: .top)
        .background(theme.window ?? .clear)
        .alert("Stop now?", isPresented: Binding(get: { session.confirmingStop }, set: { session.confirmingStop = $0 })) {
            Button("Stop Now", role: .destructive) { session.stopNow() }
            Button("Keep Running", role: .cancel) {}
        } message: {
            Text(session.stopNowWarning)
        }
    }
}

/// The sheet's status line ("Downloading 10 of 11 · 2.1 of 2.3 GB (91%) ·
/// 4.2 MB/s · about 50 sec left").
struct SessionStatusText: View {
    var session: UpgradeSession
    var behindBrewUpdate: Bool
    /// The TimelineView's date while a download runs, nil otherwise. Only
    /// a change of input, so SwiftUI redraws each second; never read as
    /// the time (0.9.4 review: a poll can land after it, and the newest
    /// bytes would go with an older rate).
    var tick: Date?

    var body: some View {
        // One time per render, for both the visible line and its label.
        let at = session.now()
        Text(session.statusLine(behindBrewUpdate: behindBrewUpdate, at: at))
            .monospacedDigit()
            .lineLimit(1)
            .truncationMode(.middle)
            // 0.9.4: read as a sentence (commas, units in words); VoiceOver
            // reads it again when asked, nothing is announced each second.
            .accessibilityLabel(Text(session.statusAccessibilityLabel(behindBrewUpdate: behindBrewUpdate, at: at)))
            .accessibilityAddTraits(.updatesFrequently)
    }
}

struct Chip: View {
    var item: UpgradeSession.Item
    var action: SessionAction = .upgrade
    /// 0.8.5: the session's name for the step ("xz 5.8.3" for one
    /// version of several); nil: the package's name.
    var title: String? = nil
    /// 0.8.8 (gauntlet 3, B2): done, but brew skipped the part that needed
    /// the password: a warning mark, not a ✓.
    var incomplete = false
    /// 0.8.10: done, but brew reported an error after the app was replaced.
    var warning = false
    /// Failed, but only because the update needs Linux: orange, not red.
    var unsupported = false
    @Environment(\.theme) private var theme

    var body: some View {
        let compiles = (action == .upgrade || action == .install) && item.package.kind == .formula && item.package.upgradeHasBottle != true && item.package.prebuiltDownload != true
        let name = (title ?? item.package.name) + (compiles ? String(localized: " · source") : "")
        HStack(spacing: 4) {
            switch item.state {
            case .done where incomplete:
                Image(systemName: "exclamationmark").font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.orange)
                    .accessibilityLabel(Text("Done, with a step skipped"))
            case .done where warning:
                Image(systemName: "exclamationmark").font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.orange)
                    .accessibilityLabel(Text("Done, with a warning"))
            case .done:
                Image(systemName: "checkmark").font(.system(size: 9, weight: .bold))
                    .accessibilityLabel(Text("Done"))
            case .running:
                ProgressView().controlSize(.mini).scaleEffect(0.7).frame(width: 11, height: 11)
            case .failed where unsupported:
                Image(systemName: "exclamationmark").font(.system(size: 9, weight: .bold))
                    .accessibilityLabel(Text(BrewFailureKind.unsupportedPlatform.title))
            case .failed:
                Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
                    .accessibilityLabel(Text("Failed"))
            case .cancelled, .skipped:
                Image(systemName: "minus").font(.system(size: 9, weight: .bold))
                    .accessibilityLabel(Text("Not run"))
            case .waiting:
                EmptyView()
            }
            Text(name)
            // 0.8.5: this step will ask for the password.
            if action == .upgrade, AdminPassword.required(item.package), !item.state.isTerminal {
                PasswordLockBadge(size: 8.5)
            }
        }
        .font(.system(size: 11, weight: item.state == .running ? .semibold : .regular))
        .foregroundStyle(foreground)
        .padding(.leading, 6)
        .padding(.trailing, 8)
        .padding(.vertical, 2)
        .background(Capsule().fill(background))
    }

    private var foreground: Color {
        switch item.state {
        case .done: return theme.badge(.bottle).foreground
        case .running: return theme.upgrade
        case .failed: return unsupported ? .orange : .red
        default: return .secondary
        }
    }

    private var background: Color {
        switch item.state {
        case .done: return theme.badge(.bottle).background
        case .running: return theme.upgrade.opacity(0.14)
        case .failed: return (unsupported ? Color.orange : .red).opacity(0.12)
        default: return theme.chip
        }
    }
}

/// One result note, wrapped and selectable. A note with a command gets
/// a Copy button for that command (several: one per line). The command
/// is the note's own field. The sentence is not scanned for backticks.
struct SessionNoteLine: View {
    var note: SessionNote
    // `State(...)`, not `@State`: see CommandBox (the macro needs Xcode).
    private let copiedState = State(initialValue: false)
    private var copied: Bool {
        get { copiedState.wrappedValue }
        nonmutating set { copiedState.wrappedValue = newValue }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Text(note.attributed)
                .font(.system(size: 12))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let command = note.copyText {
                Button {
                    copyToPasteboard(command)
                    copied = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.5))
                        copied = false
                    }
                } label: {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        .frame(width: 14)
                }
                .buttonStyle(.borderless)
                .help(note.commands.count > 1 ? Text("Copy the commands") : Text("Copy command"))
                .accessibilityLabel(copyLabel)
            }
        }
    }

    private var copyLabel: Text {
        if copied { return Text("Copied") }
        if note.commands.count > 1 { return Text("Copy the commands") }
        return Text("Copy command")
    }
}

/// brew's output, monospace, following the end.
struct LogView: View {
    var assembler: LineAssembler
    @Environment(\.theme) private var theme

    var body: some View {
        let lines = assembler.displayLines
        let offset = assembler.droppedCount
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { i, line in
                        // 0.8.4: never a URL's user:password on screen.
                        LogLine(text: ProxySettings.maskText(line), isCurrent: i == lines.count - 1, theme: theme)
                            .id(offset + i)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onChange(of: lines.count + offset) { _, _ in
                proxy.scrollTo(offset + lines.count - 1, anchor: .bottom)
            }
            .onChange(of: lines.last) { _, _ in
                proxy.scrollTo(offset + lines.count - 1, anchor: .bottom)
            }
        }
        .font(.system(size: 11, design: .monospaced))
        .foregroundStyle(theme.logText)
        .background(RoundedRectangle(cornerRadius: 8).fill(theme.logBackground))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.primary.opacity(0.1), lineWidth: 0.5))
        .textSelection(.enabled)
    }
}

struct LogLine: View {
    var text: String
    var isCurrent: Bool
    var theme: Theme

    var body: some View {
        styled
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 1.5)
    }

    private var styled: Text {
        if text.hasPrefix("$ ") {
            return Text(text).fontWeight(.semibold).foregroundColor(.secondary)
        }
        if text.hasPrefix("tankard: ") {
            return Text(text).foregroundColor(.orange)
        }
        if text.hasPrefix("Error:") {
            return Text(text).foregroundColor(.red)
        }
        let dim = text.hasPrefix("==> Fetching") || text.hasPrefix("==> Downloading") || text.hasPrefix("Removing:")
            || text.hasPrefix("#") || text.hasPrefix("Already up-to-date")
        if dim {
            return Text(text).foregroundColor(theme.logText.opacity(0.62))
        }
        if text.hasPrefix("==>") {
            return Text(verbatim: "==>").foregroundColor(theme.logArrow).fontWeight(.bold) + Text(text.dropFirst(3))
        }
        if text.hasPrefix("🍺") {
            return Text(verbatim: "🍺").foregroundColor(theme.logGood) + Text(text.dropFirst(1))
        }
        return Text(text)
    }
}
