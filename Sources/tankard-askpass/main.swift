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
// - 0.9.5: with `--agent` (Tankard only) it is the session's password
//   cache instead (AskpassAgent); as SUDO_ASKPASS it asks that agent first.
import AppKit
import AskpassSupport
import Darwin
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
func runningTeamID(_ pid: pid_t) -> String? {
    OffMain.assertOffMain("runningTeamID")
    var code: SecCode?
    let attributes = [kSecGuestAttributePid: NSNumber(value: pid)] as CFDictionary
    guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &code) == errSecSuccess, let code,
          SecCodeCheckValidity(code, [], nil) == errSecSuccess else { return nil }
    var staticCode: SecStaticCode?
    guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
    return teamID(staticCode)
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data(("tankard-askpass: " + message + "\n").utf8))
    exit(1)
}

/// Writes the password and a newline to stdout. The caller wipes its bytes.
/// (The NSSecureTextField's own string can't be wiped; this process exits
/// right after.)
func sendPassword(_ bytes: UnsafeRawBufferPointer) -> Bool {
    func writeAll(_ buf: UnsafeRawBufferPointer) -> Bool {
        var written = 0
        while written < buf.count {
            let n = write(STDOUT_FILENO, buf.baseAddress! + written, buf.count - written)
            if n > 0 { written += n } else if n < 0 && errno == EINTR { continue } else { return false }
        }
        return true
    }
    var newline: UInt8 = 0x0A
    return writeAll(bytes) && withUnsafeBytes(of: &newline) { writeAll($0) }
}

// MARK: 0.9.5: agent mode (AskpassAgent), the session password cache

/// The self-pipe a signal writes to, so the agent wipes and exits.
enum AgentSignal {
    nonisolated(unsafe) static var fd: Int32 = -1
}

/// The agent's check of a connecting peer: the kernel's facts about it for
/// AskpassAgentGate (this bundle's tankard-askpass, run by /usr/bin/sudo,
/// with the agent's Tankard and a ticketed, not cancelled brew above that
/// sudo, and with a Team ID signed by it). The server asks this only of a
/// peer that has already proved it holds the session capability; this check
/// can refuse such a peer, never admit another.
func agentAllows(_ peer: AskpassAgentServer.Peer, ownPath: String, tankardPID: pid_t,
                 ownTeam: String?, ticketDir: String?) -> Bool {
    OffMain.assertOffMain("agentAllows")
    let sudoPID = peer.parent.pid
    let above = ancestors(above: sudoPID, limit: AskpassGate.maxAncestors)
    let tickets = ticketDir.map { AskpassTicket.read(in: $0, pids: above.map(\.pid)) } ?? []
    let matched = AskpassTicket.matching(tickets: tickets,
                                         ancestors: above.map { (pid: $0.pid, start: AskpassTicket.processStart($0.pid)) })
    let facts = AskpassAgentGate.PeerFacts(
        peerPath: peer.path, parentPath: executablePath(sudoPID), ancestors: above,
        peerTeam: ownTeam == nil ? nil : runningTeamID(peer.pid),
        tankardTeam: ownTeam == nil ? nil : runningTeamID(tankardPID),
        ticketMatched: matched != nil,
        ticketCancelled: matched.map { t in ticketDir.map { AskpassTicket.isCancelled(t, in: $0) } ?? false } ?? false)
    let decision = AskpassAgentGate.decide(facts, agentPath: ownPath, tankardPID: tankardPID, agentTeam: ownTeam)
    // The server rechecks the connection's process and sudo generations.
    return decision == .allow
}

/// `tankard-askpass --agent`: started only by Tankard (its parent must be
/// this bundle's Tankard executable), never as SUDO_ASKPASS. Reads the
/// socket path and capability from stdin, serves until stdin ends (Tankard
/// stopped the session, or died) or a signal comes, then wipes and exits.
func runAgent() -> Never {
    let tankardPID = getppid()
    let ownPath = executablePath(getpid()) ?? ""
    guard let expected = AskpassGate.expectedTankard(helperPath: ownPath), executablePath(tankardPID) == expected else {
        fail("agent: refused: not started by this bundle's Tankard.")
    }
    guard isatty(STDIN_FILENO) == 0, let config = AskpassSession.readLaunchConfig(STDIN_FILENO) else {
        fail("agent: refused: no session from Tankard.")
    }
    let (ownTeam, tankardOK): (String?, Bool) = OffMain.run {
        let team = ownTeamID()
        return (team, team == nil || runningTeamID(tankardPID) == team)
    }
    guard tankardOK else { fail("agent: refused: Tankard is not signed by this helper's team.") }
    var signalPipe: [Int32] = [-1, -1]
    guard pipe(&signalPipe) == 0 else { fail("agent: no pipe.") }
    guard fcntl(signalPipe[1], F_SETFL, O_NONBLOCK) == 0 else { fail("agent: no signal pipe.") }
    AgentSignal.fd = signalPipe[1]
    for sig in [SIGTERM, SIGINT, SIGHUP, SIGQUIT] {
        signal(sig) { _ in
            var b: UInt8 = 1
            _ = write(AgentSignal.fd, &b, 1)
        }
    }
    signal(SIGPIPE, SIG_IGN)
    let ticketDir = AskpassTicket.liveHome().map { AskpassTicket.directory(home: $0) }
    guard let server = AskpassAgentServer(socketPath: config.socketPath, capability: config.capability, authorize: { peer in
        agentAllows(peer, ownPath: ownPath, tankardPID: tankardPID, ownTeam: ownTeam, ticketDir: ticketDir)
    }) else { fail("agent: couldn't listen.") }
    var ready = AskpassAgent.readyByte
    guard write(STDOUT_FILENO, &ready, 1) == 1 else {
        server.shutdown()
        fail("agent: couldn't acknowledge readiness.")
    }
    // Release the readiness pipe but keep fd 1 occupied, so a later accepted
    // client can never become stdout.
    let devNull = open("/dev/null", O_WRONLY)
    if devNull >= 0 {
        if devNull != STDOUT_FILENO { dup2(devNull, STDOUT_FILENO); close(devNull) }
    } else {
        close(STDOUT_FILENO)
    }
    // Off the main thread: the peer checks read signatures (OffMain).
    let stopFDs = [STDIN_FILENO, signalPipe[0]]
    _ = OffMain.run {
        server.serve(stopFDs: stopFDs)
        return true
    }
    exit(0)
}

if CommandLine.arguments.count == 2, CommandLine.arguments[1] == AskpassAgent.agentFlag {
    runAgent()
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
let (helperTeam, tankardTeam): (String?, String?) = OffMain.run { [helperPath, above] in
    let helperTeam = ownTeamID()
    let tankardTeam: String? = helperTeam == nil ? nil : AskpassGate.expectedTankard(helperPath: helperPath)
        .flatMap { expected in above.first { $0.path == expected } }
        .flatMap { runningTeamID($0.pid) }
    return (helperTeam, tankardTeam)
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
    if case .deny(let why) = decision { fail("refused: \(why). Only Tankard's own brew commands can use this dialog.") }
    fail("refused: the calling sudo went away.")
}

// 0.8.8 (gauntlet 3, B2): the user already cancelled this step's dialog:
// no dialog again for its next sudo (brew runs several for one step).
if let matchedTicket, let ticketDir, AskpassTicket.isCancelled(matchedTicket, in: ticketDir) {
    fail("the password dialog was already cancelled for this step.")
}

// 0.9.5: the session's password cache (AskpassAgent), when Tankard set one up.
let agent = AskpassAgentClient(environment: env)
var request = Askpass.request(arguments: CommandLine.arguments, environment: env,
                              parentAge: agent == nil ? parentAge(ppid) : nil, agentConfigured: agent != nil)

if env[Askpass.describeKey] == "1" {
    // Text only, to stderr: nothing on stdout, so sudo could never take it
    // for a password. Never asks the agent (no password is read here); the
    // reuse line shows when a session is configured.
    request.reuse = agent != nil
    FileHandle.standardError.write(Data(AskpassText.describe(request).utf8))
    exit(1)
}
let snapshotPath = env[Askpass.snapshotKey].flatMap { $0.isEmpty ? nil : $0 }
if snapshotPath == nil && isatty(STDOUT_FILENO) == 1 {
    fail("this is sudo's password helper (SUDO_ASKPASS); its output is a password, so it won't write to a terminal.")
}

// 0.9.5: a retry invalidates the cache first (never the same wrong password
// again); otherwise a cached password goes to sudo with no window. With no
// agent to reach, the dialog asks as before and doesn't promise reuse.
if snapshotPath == nil {
    switch AskpassCachePlan.begin(isRetry: request.isRetry, client: agent) {
    case .send(let secret):
        let ok = secret.withBytes { sendPassword($0) }
        secret.wipe()
        exit(ok ? 0 : 1)
    case .prompt(let reuse):
        request.reuse = reuse
    case .retryPrompt:
        request.isRetry = true
        request.reuse = true
    case .blocked:
        fail("the session password could not be cleared after a rejected attempt.")
    }
} else {
    request.reuse = agent != nil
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
    @objc func ok(_ sender: Any?) { NSApplication.shared.stopModal(withCode: .OK) }
    @objc func cancel(_ sender: Any?) { NSApplication.shared.stopModal(withCode: .cancel) }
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
        if getppid() != ppid || Date() > deadline { NSApplication.shared.abortModal() }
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
}
// Once right after runModal shows the window, and again a little later
// (Tankard's yield can arrive after the first request).
for delay in [0.05, 0.6, 1.5] {
    let front = Timer(timeInterval: delay, repeats: false) { _ in
        MainActor.assumeIsolated { bringToFront() }
    }
    RunLoop.main.add(front, forMode: .modalPanel)
}

app.finishLaunching()
app.activate()
let response = app.runModal(for: panel)
watchdog.invalidate()
// 0.8.8: Cancel (or the timeout) is final for the step: mark its ticket.
if snapshotPath == nil, response != .OK, let matchedTicket, let ticketDir {
    AskpassTicket.markCancelled(matchedTicket, in: ticketDir)
}
guard snapshotPath == nil, response == .OK else { exit(1) }
var password = Array(field.stringValue.utf8)
field.stringValue = ""
// 0.9.5: cached for the rest of the run only when the dialog said so (and
// never after Cancel, which exited above). A failed PUT changes nothing.
_ = password.withUnsafeBytes { AskpassCachePlan.remember($0, reuse: request.reuse, client: agent) }
let ok = password.withUnsafeBytes { sendPassword($0) }
_ = password.withUnsafeMutableBytes { memset_s($0.baseAddress, $0.count, 0, $0.count) }
exit(ok ? 0 : 1)
