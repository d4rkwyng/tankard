// tankard-askpass: Tankard's password dialog for `sudo -A`.
//
// sudo runs this as the user (never as root) with its prompt as argv[1]
// and reads one line from stdout as the password. Exit 0 after OK, 1 after
// Cancel, a timeout, or when the calling sudo has gone away.
//
// Rules (see Sources/AskpassSupport/Askpass.swift and docs/architecture.md):
// - the password is written only to stdout (the pipe sudo reads), once,
//   followed by a newline; never to stderr, a file, a log or defaults;
// - stdout must not be a terminal (it would show the password);
// - NSSecureTextField: no echo, no copy, secure keyboard entry while it
//   has focus;
// - the context text comes from HOMEBREW_TANKARD_ASKPASS_CONTEXT, cleaned
//   to one short line; nothing from the environment is ever executed.
import AppKit
import AskpassSupport
import Darwin
import OSLog
import Security

/// The kernel's view of a process: its parent and start time.
func procInfo(_ pid: pid_t) -> kinfo_proc? {
    var info = kinfo_proc()
    var size = MemoryLayout<kinfo_proc>.stride
    var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
    guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0, info.kp_proc.p_pid == pid else { return nil }
    return info
}

/// The executable a process runs, as the kernel resolved it (symlinks
/// followed): what `exec` actually loaded, not argv[0] or p_comm.
func executablePath(_ pid: pid_t) -> String? {
    var buf = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
    let n = proc_pidpath(pid, &buf, UInt32(buf.count))
    guard n > 0 else { return nil }
    return String(cString: buf)
}

/// How long the calling sudo has been running (the retry wording).
func parentAge(_ pid: pid_t) -> TimeInterval? {
    guard let info = procInfo(pid) else { return nil }
    let start = info.kp_proc.p_un.__p_starttime
    let started = TimeInterval(start.tv_sec) + TimeInterval(start.tv_usec) / 1_000_000
    return Date().timeIntervalSince1970 - started
}

/// sudo's parent, its parent, …: (pid, resolved path), at most `limit`.
func ancestors(above pid: pid_t, limit: Int) -> [(pid: pid_t, path: String?)] {
    var out: [(pid_t, String?)] = []
    var current = procInfo(pid)?.kp_eproc.e_ppid ?? 0
    while current > 1 && out.count < limit {
        out.append((current, executablePath(current)))
        current = procInfo(current)?.kp_eproc.e_ppid ?? 0
    }
    return out
}

/// The Team ID a code object is signed with; nil when there is none or
/// the signature doesn't check out.
func teamID(_ code: SecStaticCode) -> String? {
    OffMain.assertOffMain("teamID")
    var info: CFDictionary?
    guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
          let dict = info as? [String: Any] else { return nil }
    return dict[kSecCodeInfoTeamIdentifier as String] as? String
}

func ownTeamID() -> String? {
    OffMain.assertOffMain("ownTeamID")
    var code: SecCode?
    var staticCode: SecStaticCode?
    guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
          SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
    return teamID(staticCode)
}

/// A running process's Team ID, only after its dynamic signature is valid.
/// 0.9.11: also whether the check failed because the code on disk no longer
/// matches the running code (-67049 from the guest lookup, or -67034 from
/// the validity check: brew replaced Tankard.app under the running
/// Tankard; AskpassGate.isCodeChanged). That only picks the refusal's
/// wording; the Team ID is still nil, so the gate still refuses.
func runningTeamID(_ pid: pid_t) -> (team: String?, codeChanged: Bool) {
    OffMain.assertOffMain("runningTeamID")
    var code: SecCode?
    let attributes = [kSecGuestAttributePid: NSNumber(value: pid)] as CFDictionary
    let guest = SecCodeCopyGuestWithAttributes(nil, attributes, [], &code)
    guard guest == errSecSuccess, let code else { return (nil, AskpassGate.isCodeChanged(guest)) }
    let validity = SecCodeCheckValidity(code, [], nil)
    guard validity == errSecSuccess else { return (nil, AskpassGate.isCodeChanged(validity)) }
    var staticCode: SecStaticCode?
    guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return (nil, false) }
    return (teamID(staticCode), false)
}

/// 0.9.7 (review round 2): the one decision about how the dialog ends.
/// First writer wins; every path that ends the modal goes through it.
var endDecision = AskpassDecision()

/// 0.9.7: state transitions only, in the app's bundle id, category "askpass".
/// Never the password, the field's contents or the prompt text.
let askpassLog = Logger(subsystem: "net.mindtricks.tankard", category: "askpass")

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data(("tankard-askpass: " + message + "\n").utf8))
    exit(1)
}

/// Writes the password and a newline to stdout, then overwrites the bytes.
/// (The NSSecureTextField's own string can't be wiped; this process exits
/// right after.)
func sendPassword(_ password: String) -> Bool {
    var bytes = Array(password.utf8)
    defer { _ = bytes.withUnsafeMutableBytes { memset_s($0.baseAddress, $0.count, 0, $0.count) } }
    return sendPasswordBytes(&bytes)
}

/// Writes `bytes` and a newline to stdout, then overwrites the bytes.
func sendPasswordBytes(_ bytes: inout [UInt8]) -> Bool {
    bytes.append(0x0A)
    defer { _ = bytes.withUnsafeMutableBytes { memset_s($0.baseAddress, $0.count, 0, $0.count) } }
    var written = 0
    while written < bytes.count {
        let n = bytes.withUnsafeBytes { write(STDOUT_FILENO, $0.baseAddress! + written, $0.count - written) }
        if n > 0 { written += n } else if n < 0 && errno == EINTR { continue } else { return false }
    }
    return true
}

func wipeBytes(_ bytes: inout [UInt8]) {
    _ = bytes.withUnsafeMutableBytes { memset_s($0.baseAddress, $0.count, 0, $0.count) }
    bytes.removeAll(keepingCapacity: false)
}

// 0.8.8 (security review #1): the TANKARD_ASKPASS_* debug hooks only in a
// build without a Team ID (TestHooks).
let env = TestHooks.filtered(ProcessInfo.processInfo.environment, allowed: TestHooks.liveAllowed)
let ppid = getppid()

// The gate (AskpassGate): before anything is drawn or read, including the
// debug hooks. Refused: exit 1, one line on stderr, no window.
let helperPath = executablePath(getpid()) ?? ""
let parentPath = executablePath(ppid)
let above = ancestors(above: ppid, limit: AskpassGate.maxAncestors)
// 0.8.10: the signature checks on a worker thread (OffMain), waited for
// here: same order, same answer, nothing drawn before the gate decides.
let (helperTeam, tankardTeam, tankardCodeChanged): (String?, String?, Bool) = OffMain.run { [helperPath, above] in
    let helperTeam = ownTeamID()
    let tankard = helperTeam == nil ? nil : AskpassGate.expectedTankard(helperPath: helperPath)
        .flatMap { expected in above.first { $0.path == expected } }
        .map { runningTeamID($0.pid) }
    return (helperTeam, tankard?.team, tankard?.codeChanged ?? false)
}
// 0.8.8 (security review #3): one of the ancestors must be the brew run
// Tankard ticketed for this step (AskpassTicket), same pid and start time.
let ticketDir = AskpassTicket.liveHome().map { AskpassTicket.directory(home: $0) }
// 0.8.9 (F5): only dir/<pid> for each ancestor is read.
let tickets = ticketDir.map { AskpassTicket.read(in: $0, pids: above.map(\.pid)) } ?? []
let matchedTicket = AskpassTicket.matching(tickets: tickets,
                                           ancestors: above.map { (pid: $0.pid, start: AskpassTicket.processStart($0.pid)) })
let ticketMatched = matchedTicket != nil
let decision = AskpassGate.decide(parentPath: parentPath, ancestorPaths: above.map(\.path), helperPath: helperPath,
                                  helperTeam: helperTeam, tankardTeam: tankardTeam, ticketMatched: ticketMatched)
// The parent must still be the one checked (not exited and replaced).
guard decision == .allow, getppid() == ppid else {
    if case .deny(let why) = decision {
        // 0.9.11 (hardening): tell Tankard through the ticket folder, not
        // only on stderr (brew's output, which a cask can print anything
        // into): the step's mark with the reason `helperRefused`. Only for
        // a request from sudo itself (the one whose failure the step
        // reports) under a ticketed brew of Tankard's.
        if parentPath == AskpassGate.sudoPath, let matchedTicket, let ticketDir {
            AskpassTicket.markRefused(matchedTicket, in: ticketDir)
        }
        fail(AskpassGate.refusal(why, tankardCodeChanged: tankardCodeChanged))
    }
    fail("refused: the calling sudo went away.")
}

// 0.8.8 (gauntlet 3, B2): the user already cancelled this step's dialog:
// no dialog again for its next sudo (brew runs several for one step).
// 0.9.11: or an earlier sudo of the step was refused.
if let matchedTicket, let ticketDir, AskpassTicket.isCancelled(matchedTicket, in: ticketDir) {
    if AskpassTicket.cancelReason(matchedTicket, in: ticketDir) == .helperRefused {
        fail("refused: an earlier password request of this step was refused.")
    }
    fail("the password dialog was already cancelled for this step.")
}
// 0.9.7 (gate S3/B5): Stop Now in Tankard is waiting for this step's
// dialog: the decision is Stop Now's before any dialog shows, and it ends
// the way every cancel does (the mark, with its reason).
if let matchedTicket, let ticketDir, AskpassTicket.stopRequested(matchedTicket, in: ticketDir) {
    endDecision.decideCancel(.stopNow)
    AskpassTicket.markCancelled(matchedTicket, in: ticketDir, reason: endDecision.cancelReason)
    askpassLog.info("cancelled by Tankard (Stop Now) before the dialog showed")
    fail("Stop Now in Tankard cancelled the password dialog for this step.")
}

let request = Askpass.request(arguments: CommandLine.arguments, environment: env, parentAge: parentAge(ppid))

if env[Askpass.describeKey] == "1" {
    // Text only, to stderr: nothing on stdout, so sudo could never take it
    // for a password.
    FileHandle.standardError.write(Data(AskpassText.describe(request).utf8))
    exit(1)
}
let snapshotPath = env[Askpass.snapshotKey].flatMap { $0.isEmpty ? nil : $0 }
if snapshotPath == nil && isatty(STDOUT_FILENO) == 1 {
    fail("this is sudo's password helper (SUDO_ASKPASS); its output is a password, so it won't write to a terminal.")
}

// Run-scoped reuse: a later sudo of the same upgrade/install/reinstall/
// uninstall run gets the password already typed, without another dialog.
// A retry after a wrong password never reuses the cache.
let batchID = env[SudoBatch.sessionKey].flatMap { SudoBatch.isSessionID($0) ? $0 : nil }
let batchDir = ticketDir
if snapshotPath == nil, request.isRetry, let batchID, let batchDir {
    SudoBatch.Client.forget(sessionID: batchID, directory: batchDir)
}
if snapshotPath == nil, let batchID, let batchDir, !request.isRetry,
   var cached = SudoBatch.Client.fetch(sessionID: batchID, directory: batchDir) {
    defer { wipeBytes(&cached) }
    if SudoBatch.cacheDecision(sessionPresent: true, isRetry: false, cacheHit: true) == .reuse {
        askpassLog.info("reused the password already given for this run")
        exit(sendPasswordBytes(&cached) ? 0 : 1)
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)

// 0.8.4: a small panel laid out like a modern macOS alert: centered app
// icon, bold centered title, two short centered lines, the secure field
// (sudo's prompt as its placeholder, and as a label only when it isn't the
// usual "Password:"), a collapsed "Details" with the brew command in small
// monospaced text, then Cancel and OK side by side. Not NSAlert: with an
// accessory view it left-aligns everything.
let panelWidth: CGFloat = 260
let inset: CGFloat = 20
let width = panelWidth - 2 * inset

@MainActor func centeredLabel(_ text: String, font: NSFont) -> NSTextField {
    let l = NSTextField(wrappingLabelWithString: text)
    l.font = font
    l.alignment = .center
    l.isSelectable = false
    l.preferredMaxLayoutWidth = width
    l.translatesAutoresizingMaskIntoConstraints = false
    l.widthAnchor.constraint(equalToConstant: width).isActive = true
    return l
}

let icon = NSImageView(image: NSApplication.shared.applicationIconImage)
icon.imageScaling = .scaleProportionallyUpOrDown
icon.translatesAutoresizingMaskIntoConstraints = false
icon.widthAnchor.constraint(equalToConstant: 64).isActive = true
icon.heightAnchor.constraint(equalToConstant: 64).isActive = true
let titleLabel = centeredLabel(request.isRetry ? AskpassText.retryTitle : AskpassText.title, font: .boldSystemFont(ofSize: 13))
let bodyLabel = centeredLabel(AskpassText.body(request), font: .systemFont(ofSize: NSFont.smallSystemFontSize))

let field = NSSecureTextField(frame: .zero)
field.placeholderString = AskpassText.promptLabel(request.prompt).trimmingCharacters(in: CharacterSet(charactersIn: ":： "))
field.bezelStyle = .roundedBezel
field.translatesAutoresizingMaskIntoConstraints = false
field.widthAnchor.constraint(equalToConstant: width).isActive = true

/// The panel's buttons and the Details toggle.
@MainActor final class Actions: NSObject {
    var disclosure: NSButton?
    var command: NSTextField?
    @objc func ok(_ sender: Any?) {
        guard endDecision.decideOK() else { return }
        askpassLog.info("OK pressed")
        NSApplication.shared.stopModal(withCode: .OK)
    }
    @objc func cancel(_ sender: Any?) {
        guard endDecision.decideCancel() else { return }
        askpassLog.info("Cancel pressed")
        NSApplication.shared.stopModal(withCode: .cancel)
    }
    /// From the triangle (its state already flipped) or the "Details" word:
    /// show or hide the command, and grow or shrink the panel downwards.
    @objc func toggle(_ sender: NSButton) {
        guard let disclosure, let command else { return }
        if sender !== disclosure { disclosure.state = disclosure.state == .on ? .off : .on }
        command.isHidden = disclosure.state != .on
        fitPanel()
    }
}
let actions = Actions()
// Return in the field is OK even before the panel is key (focus can arrive
// late; see bringToFront), not only through the default button. Only on
// Return: with sendsActionOnEndEditing the field would also send `ok` when
// editing merely ends (Tab, a click on Cancel or Details, the watchdog),
// and the password would go to sudo. Set explicitly, never the default.
field.target = actions
field.action = #selector(Actions.ok(_:))
guard let fieldCell = field.cell as? NSTextFieldCell else { fail("no text field cell") }
fieldCell.sendsActionOnEndEditing = false

var rows: [NSView] = [icon, titleLabel, bodyLabel]
if request.prompt != "Password:" {
    rows.append(centeredLabel(request.prompt, font: .systemFont(ofSize: NSFont.smallSystemFontSize)))
}
rows.append(field)
if let commandText = AskpassText.command(request) {
    let disclosure = NSButton(title: "", target: actions, action: #selector(Actions.toggle(_:)))
    disclosure.bezelStyle = .disclosure
    disclosure.setButtonType(.pushOnPushOff)
    disclosure.state = .off
    let word = NSButton(title: AskpassText.details, target: actions, action: #selector(Actions.toggle(_:)))
    word.isBordered = false
    word.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
    word.contentTintColor = .secondaryLabelColor
    for b in [disclosure, word] { b.refusesFirstResponder = true }
    let header = NSStackView(views: [disclosure, word])
    header.orientation = .horizontal
    header.spacing = 2
    let command = NSTextField(wrappingLabelWithString: commandText)
    command.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize - 1, weight: .regular)
    command.textColor = .secondaryLabelColor
    command.isSelectable = true
    command.preferredMaxLayoutWidth = width
    command.translatesAutoresizingMaskIntoConstraints = false
    command.widthAnchor.constraint(equalToConstant: width).isActive = true
    command.isHidden = true
    actions.disclosure = disclosure
    actions.command = command
    rows += [header, command]
}

let cancelButton = NSButton(title: AskpassText.cancel, target: actions, action: #selector(Actions.cancel(_:)))
cancelButton.keyEquivalent = "\u{1b}"
let okButton = NSButton(title: AskpassText.ok, target: actions, action: #selector(Actions.ok(_:)))
okButton.keyEquivalent = "\r"
for b in [cancelButton, okButton] {
    b.bezelStyle = .push
    b.controlSize = .large
    b.refusesFirstResponder = true
}
let buttons = NSStackView(views: [cancelButton, okButton])
buttons.orientation = .horizontal
buttons.distribution = .fillEqually
buttons.spacing = 8
buttons.translatesAutoresizingMaskIntoConstraints = false
buttons.widthAnchor.constraint(equalToConstant: width).isActive = true
rows.append(buttons)

let stack = NSStackView(views: rows)
stack.orientation = .vertical
stack.alignment = .centerX
stack.spacing = 10
stack.setCustomSpacing(12, after: icon)
stack.setCustomSpacing(6, after: titleLabel)
stack.setCustomSpacing(14, after: bodyLabel)
stack.setCustomSpacing(16, after: rows[rows.count - 2])
stack.edgeInsets = NSEdgeInsets(top: inset, left: inset, bottom: inset - 4, right: inset)
stack.detachesHiddenViews = true

let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: panelWidth, height: 200),
                    styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
panel.title = "Tankard"
panel.titleVisibility = .hidden
panel.titlebarAppearsTransparent = true
panel.isMovableByWindowBackground = true
for b in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { panel.standardWindowButton(b)?.isHidden = true }
panel.contentView = stack
panel.defaultButtonCell = okButton.cell as? NSButtonCell
panel.initialFirstResponder = field
panel.level = .modalPanel
panel.hidesOnDeactivate = false

/// Height from the content (the title and body wrap in some languages);
/// the top edge stays where it is.
@MainActor func fitPanel() {
    stack.layoutSubtreeIfNeeded()
    let size = NSSize(width: panelWidth, height: stack.fittingSize.height)
    var frame = panel.frameRect(forContentRect: NSRect(origin: .zero, size: size))
    frame.origin = NSPoint(x: panel.frame.minX, y: panel.frame.maxY - frame.height)
    panel.setFrame(frame, display: true)
}
fitPanel()
panel.center()

// Give up (as Cancel) after the timeout, or as soon as the sudo that asked
// is gone (brew stopped from Tankard, or killed): no orphan dialog.
let deadline = Date().addingTimeInterval(Askpass.timeout)
let watchdog = Timer(timeInterval: 1, repeats: true) { _ in
    MainActor.assumeIsolated {
        if getppid() != ppid {
            guard endDecision.decideCancel() else { return }
            askpassLog.info("parent gone, cancelling")
            NSApplication.shared.abortModal()
        } else if Date() > deadline {
            guard endDecision.decideCancel() else { return }
            askpassLog.info("timeout, cancelling")
            NSApplication.shared.abortModal()
        }
    }
}
RunLoop.main.add(watchdog, forMode: .common)

if let snapshotPath {
    // Debug only: picture of the empty dialog, then exit 1. Never reads
    // the field. TANKARD_ASKPASS_DETAILS=1 opens Details first, through the
    // same toggle a click uses.
    if env[Askpass.detailsKey] == "1", let disclosure = actions.disclosure {
        let open = Timer(timeInterval: 0.3, repeats: false) { _ in
            MainActor.assumeIsolated { disclosure.performClick(nil) }
        }
        RunLoop.main.add(open, forMode: .modalPanel)
    }
    let shot = Timer(timeInterval: 0.6, repeats: false) { _ in
        MainActor.assumeIsolated { snapshot(to: snapshotPath) }
    }
    RunLoop.main.add(shot, forMode: .common)
}

@MainActor func snapshot(to path: String) {
    if let view = panel.contentView,
       let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
    NSApplication.shared.abortModal()
}

// Come to the front. The helper is a background child of sudo (brew's
// child, Tankard's grandchild), and macOS 14+ activation is cooperative:
// a process can't take focus; the active app has to yield it. Tankard does
// that (`NSApp.yieldActivation(to:)`, AskpassFocus in the app) as soon as
// it sees this helper; here the helper asks with the cooperative
// `NSApp.activate()`. Measured on macOS 27 without a yield: the window is
// visible and the secure field editing, but the app is not active and the
// window not key. Fallback when focus never comes: the modal-panel level
// and `orderFrontRegardless()` keep the window in front of other apps'
// normal windows, and a click on it gives it focus.
@MainActor func bringToFront() {
    NSApplication.shared.activate()
    panel.level = .modalPanel
    panel.makeKeyAndOrderFront(nil)
    panel.orderFrontRegardless()
    panel.makeFirstResponder(field)
    askpassLog.info("focus requested: app active \(NSApplication.shared.isActive, privacy: .public), panel key \(panel.isKeyWindow, privacy: .public)")
}
// Once right after runModal shows the window, and again a little later
// (Tankard's yield can arrive after the first request).
for delay in [0.05, 0.6, 1.5] {
    let front = Timer(timeInterval: delay, repeats: false) { _ in
        MainActor.assumeIsolated { bringToFront() }
    }
    RunLoop.main.add(front, forMode: .modalPanel)
}

// 0.9.7 (round 2; gate S3/B5): Stop Now in Tankard asks this dialog to
// cancel (AskpassTicket.requestStop). The request goes through the one
// decision, like a screen lock: if it is first, the dialog ends as Cancel
// does (the mark below, reason stopNow); if the user's OK was first, the
// password is sent and the request withdrawn. No signal is involved.
if snapshotPath == nil, let matchedTicket, let ticketDir {
    let watch = Timer(timeInterval: 0.25, repeats: true) { _ in
        guard let seen = AskpassTicket.watchedCancel(matchedTicket, in: ticketDir) else { return }
        MainActor.assumeIsolated {
            guard endDecision.decideCancel(seen.reason) else { return }
            askpassLog.info("cancelled by \(seen.source, privacy: .public)")
            NSApplication.shared.abortModal()
        }
    }
    RunLoop.main.add(watch, forMode: .modalPanel)
}

// 0.9.7: the screen locks, the display sleeps, the Mac sleeps or the
// session resigns: end the dialog exactly like Cancel (abortModal, then the
// cancelled-ticket path below), and record why. A password dialog left open
// across a lock holds Secure Event Input; the panel is ordered out after the
// modal ends, and the secure field goes with it.
@MainActor func cancelForLock(_ why: String) {
    guard snapshotPath == nil, endDecision.decideCancel(.screenLocked) else { return }
    askpassLog.info("lock-cancel: \(why, privacy: .public), reason screenLocked")
    NSApplication.shared.abortModal()
}
var lockObservers: [NSObjectProtocol] = []
let workspaceCenter = NSWorkspace.shared.notificationCenter
for name in [NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.screensDidSleepNotification, NSWorkspace.willSleepNotification] {
    lockObservers.append(workspaceCenter.addObserver(forName: name, object: nil, queue: .main) { note in
        let why = note.name.rawValue
        MainActor.assumeIsolated { cancelForLock(why) }
    })
}
let lockedName = Notification.Name("com.apple.screenIsLocked")
lockObservers.append(DistributedNotificationCenter.default().addObserver(forName: lockedName, object: nil, queue: .main) { note in
    let why = note.name.rawValue
    MainActor.assumeIsolated { cancelForLock(why) }
})

app.finishLaunching()
app.activate()
askpassLog.info("dialog shown")
let response = app.runModal(for: panel)
watchdog.invalidate()
for o in lockObservers {
    workspaceCenter.removeObserver(o)
    DistributedNotificationCenter.default().removeObserver(o)
}
// Release Secure Event Input: the secure field resigns and the panel goes.
panel.makeFirstResponder(nil)
panel.orderOut(nil)
// 0.8.8: Cancel (or the timeout) is final for the step: mark its ticket.
// 0.9.7 (round 2): the outcome is the decision, not the modal response: an
// OK that a lock observer's abortModal overtook still counts as OK, and a
// cancel is never turned into a send.
if snapshotPath == nil, !endDecision.sendsPassword, let matchedTicket, let ticketDir {
    AskpassTicket.markCancelled(matchedTicket, in: ticketDir, reason: endDecision.cancelReason)
}
if snapshotPath == nil, !endDecision.sendsPassword, let batchID, let batchDir {
    SudoBatch.Client.forget(sessionID: batchID, directory: batchDir)
}
// Gate S3/B5: OK was first, so a Stop Now request lost: withdrawn, no mark,
// and Tankard's stop holds as usual (the app sees no mark once this exits).
if snapshotPath == nil, endDecision.sendsPassword, let matchedTicket, let ticketDir {
    AskpassTicket.withdrawStop(matchedTicket, in: ticketDir)
}
guard snapshotPath == nil, endDecision.sendsPassword else { exit(1) }
var typed = Array(field.stringValue.utf8)
field.stringValue = ""
if let batchID, let batchDir, !typed.isEmpty {
    _ = SudoBatch.Client.store(sessionID: batchID, directory: batchDir, password: typed)
}
let ok = sendPasswordBytes(&typed)
exit(ok ? 0 : 1)
