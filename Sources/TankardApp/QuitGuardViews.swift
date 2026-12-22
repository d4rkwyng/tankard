import AppKit
import os
import SwiftUI
import TankardAppModel

// 0.8.3: ⌘Q, Quit Tankard in the menu-bar panel, or a logout while brew
// runs asks first (QuitGuard.swift in TankardAppModel says why quitting
// can't leave brew finishing in the background).

private let quitLog = Logger(subsystem: "net.mindtricks.tankard", category: "quit")

@MainActor
enum QuitGuard {
    static var store: AppStore?
    /// Set by a quit that must not ask (the App Management relaunch, which
    /// only runs while nothing does). Set only after a graceful stop's
    /// wait has finished, never when that wait starts.
    static var exempt = false
    /// True from the moment a graceful quit starts waiting for brew until
    /// `prepareToQuit` calls back. A second ⌘Q during that wait must not
    /// skip the guard.
    static var pendingGracefulQuit = false

    /// The exemption the next quit decision should use. Pending is checked
    /// first so an early `exempt` cannot skip a wait that is still going.
    private static var exemption: QuitExemption {
        if pendingGracefulQuit { return .pendingGracefulQuit }
        if exempt { return .exempt }
        return .none
    }

    /// 0.8.6: Tankard ▸ Quit Tankard (⌘Q) and the menu-bar panel's Quit.
    /// AppKit refuses to terminate while a sheet is attached ("App
    /// termination blocked by modal sheet"), and it refuses before it asks
    /// applicationShouldTerminate, so neither the guard's question nor a
    /// plain quit got anywhere over a sheet.
    /// 0.8.8 (gauntlets 15 and 26): ⌘Q over a run's sheet, or over a
    /// finished "Install complete" or Post-install notes sheet, did
    /// nothing. With brew running, including an automatic run's download,
    /// the guard asks here (`AppStore.quitStep`); then, or with nothing
    /// running, every sheet is closed in the store (so SwiftUI doesn't put
    /// it back) and in AppKit, and Tankard quits.
    static func quitFromMenu() { quit(.menu) }

    /// 0.8.8 (final gauntlet, bug 1): every quit, from the menu or from
    /// outside (the quit Apple Event: the Dock, AppleScript, a logout,
    /// restart or shutdown; `handleQuitEvent`), decided here
    /// (QuitDecision). `decided(true)`: Tankard is quitting now (after the
    /// run, when the question was asked); `decided(false)`: Keep Running.
    static func quit(_ source: QuitSource, decided: @escaping @MainActor (Bool) -> Void = { _ in }) {
        let sheetOpen = NSApp.windows.contains { $0.attachedSheet != nil }
        let step = exemption == .exempt ? nil : store?.quitStep
        let decision = QuitDecision.decide(source, step: step, sheetOpen: sheetOpen, exemption: exemption)
        let from: String
        switch source {
        case .menu: from = "menu"
        case .appleEvent(let reason): from = "quit event (\(reason.logName))"
        }
        switch decision {
        case .ask(let prompt, let bringForward):
            quitLog.notice("quit from \(from, privacy: .public): brew is running, asking first")
            if bringForward { NSApp.activate(ignoringOtherApps: true) }
            let answer = ask(prompt)
            guard let store else { decided(false); return }
            // A second question while a graceful wait is already going:
            // Keep Running and the other wait choices keep waiting; Quit
            // Anyway is the escape hatch while Stop Now holds.
            if pendingGracefulQuit {
                switch answer {
                case .keepRunning, .runFinished:
                    quitLog.notice("quit from \(from, privacy: .public): still waiting after the second question")
                    decided(false)
                    return
                case .choice(.anyway):
                    quitLog.notice("quit from \(from, privacy: .public): Quit Anyway while a graceful stop is waiting")
                    quitAnyway()
                    decided(!pendingGracefulQuit)
                    return
                case .choice:
                    quitLog.notice("quit from \(from, privacy: .public): still waiting for the current package")
                    decided(false)
                    return
                }
            }
            let choice: QuitChoice
            switch answer {
            case .keepRunning:
                quitLog.notice("quit from \(from, privacy: .public): Keep Running")
                decided(false)
                return
            case .runFinished:
                // A logout, restart or shutdown isn't asked again.
                let system: Bool
                if case .appleEvent(let reason) = source { system = reason.isSystem } else { system = false }
                guard system || askAfterFinish() else {
                    quitLog.notice("quit from \(from, privacy: .public): the run finished with the alert open; Don't Quit")
                    decided(false)
                    return
                }
                quitLog.notice("quit from \(from, privacy: .public): the run finished with the alert open; quitting")
                decided(true)
                closeSheetsAndTerminate()
                return
            case .choice(let c):
                choice = c
            }
            // Wait first: `exempt` is set only once prepareToQuit finishes,
            // so a second ⌘Q during the wait cannot skip the guard.
            pendingGracefulQuit = true
            store.prepareToQuit(choice) {
                pendingGracefulQuit = false
                exempt = true
                quitLog.notice("quit from \(from, privacy: .public): the run has ended, quitting")
                decided(true)
                closeSheetsAndTerminate()
            }
        case .keepWaiting:
            quitLog.notice("quit from \(from, privacy: .public): still waiting for the current package")
            NSApp.activate(ignoringOtherApps: true)
            decided(false)
            return
        case .closeSheetsAndQuit:
            quitLog.notice("quit from \(from, privacy: .public): sheet open \(sheetOpen, privacy: .public)")
            decided(true)
            closeSheetsAndTerminate()
        }
    }

    /// 0.8.8: the quit Apple Event (kCoreEventClass/kAEQuitApplication),
    /// installed by AppDelegate.applicationWillFinishLaunching in place of
    /// AppKit's, which refused under a sheet (-128, "App termination
    /// blocked by modal sheet"). The event is suspended while Tankard
    /// decides, so the sender (AppleScript, loginwindow) hears back only
    /// then: no error once Tankard is quitting, -128 after Keep Running,
    /// as AppKit answers a cancelled quit.
    static func handleQuitEvent(reasonCode: UInt32?) {
        let manager = NSAppleEventManager.shared()
        nonisolated(unsafe) let suspension = manager.suspendCurrentAppleEvent()
        let reason = QuitEventReason(code: reasonCode)
        // Out of the event handler before any alert or terminate.
        // 0.8.9 (confirm run on 15, MED): as a run-loop block, not a
        // main-actor Task: the alert's modal loop inside a Task (a
        // main-queue job) held up every other main-actor job, so the run's
        // sheet froze and its events waited until the alert closed
        // (RunLoopPerform).
        RunLoopPerform.onMain {
            quit(.appleEvent(reason)) { quitting in
                guard let suspension else { return }
                if !quitting {
                    manager.replyAppleEvent(forSuspensionID: suspension)
                        .setParam(NSAppleEventDescriptor(int32: QuitDecision.cancelledReplyError),
                                  forKeyword: AEKeyword(keyErrorNumber))
                }
                manager.resume(withSuspensionID: suspension)
            }
        }
    }

    /// Closes every sheet (store first, then AppKit), terminates on the
    /// next turns of the run loop, and once more if a sheet still refused
    /// it (the relaunch's sequence, with no helper).
    private static func closeSheetsAndTerminate() {
        quitLog.notice("quit: closing sheets first")
        _ = RelaunchSequence(
            startHelper: { true },
            closeSheets: Relauncher.closeSheets,
            terminate: {
                exempt = true
                NSApp.terminate(nil)
            },
            after: { delay, work in
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(delay))
                    work()
                }
            },
            gaveUp: {
                quitLog.error("quit: still running after two terminate attempts")
                exempt = false
                pendingGracefulQuit = false
                store?.terminationCancelled()
            }).run()
    }

    enum Answer: Equatable {
        case keepRunning
        case choice(QuitChoice)
        /// The run ended while the alert was open (it closed itself).
        case runFinished
    }

    /// The alert open now, and the prompt it shows (the timer's state).
    private static var liveAlert: NSAlert?
    private static var liveShown: QuitPrompt?
    private static var liveFinished = false

    /// The guard's question. 0.8.9: it follows the run while it is open
    /// (QuitAlertUpdate): each new step's text, and when the run ends, the
    /// alert closes (`.runFinished`).
    private static func ask(_ prompt: QuitPrompt) -> Answer {
        let alert = NSAlert()
        alert.messageText = QuitAlertUpdate.title(prompt)
        alert.informativeText = prompt.held ? prompt.detail + "\n\n" + AppStore.quitAnywayExplanation : prompt.detail
        alert.alertStyle = .warning
        alert.addButton(withTitle: String(localized: "Keep Running"))
        alert.addButton(withTitle: String(localized: "Stop After Current and Quit"))
        alert.addButton(withTitle: String(localized: "Quit Now"))
        alert.buttons.last?.hasDestructiveAction = true
        // 0.9.7 (round 3): Stop Now holds: quitting can leave the install running.
        if prompt.held { alert.addButton(withTitle: String(localized: "Quit Anyway")) }
        liveAlert = alert
        liveShown = prompt
        liveFinished = false
        // Fires on the main run loop in the alert's modal loop, so
        // assumeIsolated holds; the closure itself is @Sendable.
        let timer = Timer(timeInterval: 0.25, repeats: true) { @Sendable _ in
            MainActor.assumeIsolated { refreshLiveAlert() }
        }
        RunLoop.main.add(timer, forMode: .modalPanel)
        let response = alert.runModal()
        timer.invalidate()
        let finished = liveFinished
        liveAlert = nil
        liveShown = nil
        liveFinished = false
        if finished { return .runFinished }
        switch response {
        case .alertSecondButtonReturn: return .choice(.afterCurrent)
        case .alertThirdButtonReturn: return .choice(.now)
        case NSApplication.ModalResponse(rawValue: NSApplication.ModalResponse.alertThirdButtonReturn.rawValue + 1):
            return .choice(.anyway)
        default: return .keepRunning
        }
    }

    private static func refreshLiveAlert() {
        guard let alert = liveAlert, let shown = liveShown, !liveFinished else { return }
        switch QuitAlertUpdate.next(shown: shown, current: store?.quitPrompt) {
        case .unchanged:
            break
        case .text(let p):
            liveShown = p
            setText(alert, title: QuitAlertUpdate.title(p), detail: p.detail)
        case .finished:
            quitLog.notice("quit: the run finished while the question was open; closing it")
            liveFinished = true
            NSApp.abortModal()
        }
    }

    /// Sets an open alert's text. NSAlert copies its strings into its own
    /// text fields when it lays out, so the fields showing the old strings
    /// are updated too, then the alert lays out again.
    private static func setText(_ alert: NSAlert, title: String, detail: String) {
        let oldTitle = alert.messageText, oldDetail = alert.informativeText
        alert.messageText = title
        alert.informativeText = detail
        if let content = alert.window.contentView {
            for field in textFields(in: content) {
                if field.stringValue == oldTitle { field.stringValue = title }
                else if field.stringValue == oldDetail { field.stringValue = detail }
            }
        }
        alert.layout()
    }

    private static func textFields(in view: NSView) -> [NSTextField] {
        view.subviews.flatMap { sub -> [NSTextField] in
            (sub as? NSTextField).map { [$0] } ?? textFields(in: sub)
        }
    }

    /// The run finished with "Quit anyway?" open: quitting now interrupts
    /// nothing, but the user hasn't said to quit yet. true: Quit.
    private static func askAfterFinish() -> Bool {
        let alert = NSAlert()
        alert.messageText = QuitAlertUpdate.finishedTitle
        alert.informativeText = QuitAlertUpdate.finishedDetail
        alert.addButton(withTitle: QuitAlertUpdate.finishedQuit)
        alert.addButton(withTitle: QuitAlertUpdate.finishedStay)
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// A quit that didn't come from the menu (the Dock, a logout): AppKit
    /// asks here when no sheet is attached.
    static func shouldTerminate() -> NSApplication.TerminateReply {
        switch QuitDecision.shouldTerminate(exempt: exempt, pendingGracefulQuit: pendingGracefulQuit,
                                            quitPrompt: store?.quitPrompt) {
        case .waitForPendingQuit:
            quitLog.notice("quit: terminate requested while a graceful stop is still waiting")
            return .terminateCancel
        case .terminateNow:
            return .terminateNow
        case .ask:
            break
        }
        guard let store, let prompt = store.quitPrompt else { return .terminateNow }
        let choice: QuitChoice
        switch ask(prompt) {
        case .keepRunning: return .terminateCancel
        case .runFinished: return askAfterFinish() ? .terminateNow : .terminateCancel
        case .choice(let c): choice = c
        }
        pendingTerminateReply = true
        pendingGracefulQuit = true
        store.prepareToQuit(choice) {
            pendingGracefulQuit = false
            pendingTerminateReply = false
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    /// A quit AppKit is waiting to hear about (`.terminateLater`).
    private static var pendingTerminateReply = false

    /// 0.9.7 (round 3): Quit Anyway from the run's sheet while Stop Now
    /// holds (also while a Quit Now waits for it): leave the install
    /// running, signal nothing, quit.
    static func quitAnyway() {
        guard let store else { return }
        quitLog.notice("quit: Quit Anyway while Stop Now holds; the install keeps running")
        pendingGracefulQuit = true
        store.prepareToQuit(.anyway) {
            pendingGracefulQuit = false
            exempt = true
            if pendingTerminateReply {
                pendingTerminateReply = false
                NSApp.reply(toApplicationShouldTerminate: true)
            } else {
                closeSheetsAndTerminate()
            }
        }
    }
}

/// "Upgrade the remaining N packages" at the launch after an interrupted run.
struct InterruptedRunSheet: View {
    @Bindable var store: AppStore
    var offer: InterruptedRunOffer
    @Environment(\.theme) private var theme

    var body: some View {
        let n = offer.packages.count
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 14) {
                BrandMark(size: 64, intelbrew: store.intelbrewMode)
                VStack(alignment: .leading, spacing: 4) {
                    Text("The last upgrade didn't finish")
                        .font(.system(size: 15, weight: .bold))
                    Text(offer.total > n
                         ? String(localized: "Tankard quit after \(offer.total - n) of \(offer.total). Still to upgrade: \(offer.packages.map(\.name).joined(separator: ", ")).")
                         : String(localized: "Still to upgrade: \(offer.packages.map(\.name).joined(separator: ", "))."))
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack {
                Button("Not Now") { store.interruptedRunDismiss() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button {
                    Task { await store.interruptedRunConfirm() }
                } label: {
                    Text(n == 1 ? String(localized: "Upgrade the Remaining Package") : String(localized: "Upgrade the Remaining \(n) Packages"))
                        .fontWeight(.semibold).modifier(OnAccentLabel(theme: theme))
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 480)
        .background(theme.window ?? .clear)
    }
}
