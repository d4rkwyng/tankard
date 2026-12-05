import Darwin
import Foundation

/// 0.8.8 (security review #3): which brew run may use the password dialog.
///
/// Before, the helper accepted any `sudo -A` that descended from Tankard, so
/// code running under a formula-only step, or under an unattended
/// auto-update (where Tankard sets HOMEBREW_NO_SUDO, which a child can
/// unset), could set SUDO_ASKPASS itself and get Tankard's genuine dialog.
///
/// Now, when Tankard starts a brew step that may need sudo (its environment
/// has SUDO_ASKPASS: `AdminPassword.environment`), it writes a ticket naming
/// that brew process: its pid and its start time (which tells it from a
/// later process given the same pid). The ticket is a 0600 file in a 0700
/// folder of the user's (`directory`), removed when brew exits. The helper
/// allows the dialog only when one of sudo's ancestors is exactly a
/// ticketed process; every earlier check (the parent is /usr/bin/sudo, a
/// Tankard with the helper's Team ID above it) still applies.
///
/// What it does not do: the folder is the user's, so code already running
/// as the user could write a ticket of its own. It closes the window to
/// "while Tankard runs a step that may need a password" and to that step's
/// own brew; a boundary against same-user code would need a channel such
/// code can't write, which Tankard (no XPC, no sockets) doesn't have.
public enum AskpassTicket {
    /// A process's start time (`proc_pidinfo` PROC_PIDTBSDINFO).
    public struct ProcessStart: Equatable, Hashable, Sendable {
        public var sec: UInt64
        public var usec: UInt64
        public init(sec: UInt64, usec: UInt64) {
            self.sec = sec
            self.usec = usec
        }
    }

    public struct Ticket: Equatable, Hashable, Sendable {
        public var pid: Int32
        public var start: ProcessStart
        public init(pid: Int32, start: ProcessStart) {
            self.pid = pid
            self.start = start
        }
    }

    static let magic = "tankard-askpass-ticket 1"
    /// Tickets read at most (one per running step; a few is already odd).
    public static let maxTickets = 32

    /// `~/Library/Application Support/net.mindtricks.tankard/askpass-tickets`.
    public static func directory(home: String) -> String {
        home + "/Library/Application Support/net.mindtricks.tankard/askpass-tickets"
    }

    /// The user's home from the password database, not $HOME (which a
    /// caller of the helper sets).
    public static func liveHome() -> String? {
        guard let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir else { return nil }
        return String(cString: dir)
    }

    public static func encode(_ t: Ticket) -> String {
        "\(magic) \(t.pid) \(t.start.sec) \(t.start.usec)\n"
    }

    public static func decode(_ s: String) -> Ticket? {
        let words = s.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: " ")
        guard words.count == 5, words[0...1].joined(separator: " ") == magic,
              let pid = Int32(words[2]), pid > 1, let sec = UInt64(words[3]), let usec = UInt64(words[4]),
              usec < 1_000_000 else { return nil }
        return Ticket(pid: pid, start: ProcessStart(sec: sec, usec: usec))
    }

    /// The gate's question: is one of sudo's ancestors (pid and start
    /// time, as read now) a ticketed brew? A pid whose start time can't be
    /// read never matches.
    public static func matches(tickets: [Ticket], ancestors: [(pid: Int32, start: ProcessStart?)]) -> Bool {
        matching(tickets: tickets, ancestors: ancestors) != nil
    }

    /// The ticket that matched (the nearest ticketed ancestor), or nil.
    public static func matching(tickets: [Ticket], ancestors: [(pid: Int32, start: ProcessStart?)]) -> Ticket? {
        let set = Set(tickets)
        for a in ancestors {
            if let start = a.start, set.contains(Ticket(pid: a.pid, start: start)) { return Ticket(pid: a.pid, start: start) }
        }
        return nil
    }

    // MARK: 0.8.8 (gauntlet 3, B2): the first Cancel is final for the step

    /// brew runs sudo more than once for one step (hiddenbar's launchctl
    /// service: `sudo launchctl list`, then the removal), and each sudo ran
    /// the dialog again, so one Cancel took three. When the user cancels,
    /// the helper leaves a mark next to the step's ticket; while it is
    /// there, the helper refuses at once, without a dialog, for that same
    /// brew process (pid and start time). The app removes the mark with the
    /// ticket when brew exits, and learns from it that the dialog was
    /// cancelled (brew hides the sudo's own messages for some steps).
    static let cancelMagic = "tankard-askpass-cancelled 1"

    public static func cancelPath(_ t: Ticket, in dir: String) -> String { dir + "/\(t.pid).cancelled" }

    /// 0.9.7: why the helper cancelled on its own. The mark itself stays
    /// byte-for-byte what an older reader checks (so it still sees
    /// "cancelled"); the reason is a sidecar file next to it, written
    /// before the mark.
    public enum CancelReason: String, Sendable, Equatable {
        /// The screen locked, the display slept or the session resigned.
        case screenLocked
        /// 0.9.7 (gate S3/B5): Tankard's Stop Now asked for it
        /// (`requestStop`), and that was the dialog's first decision.
        case stopNow
        /// 0.9.11 (hardening): no dialog at all: the helper's gate refused
        /// this sudo (`markRefused`). How the app tells a refusal from a
        /// Cancel: never from brew's output, which a formula or cask can
        /// print anything into, but from this file next to the ticket.
        case helperRefused
    }

    static let reasonMagic = "tankard-askpass-cancel-reason 1"

    public static func reasonPath(_ t: Ticket, in dir: String) -> String { dir + "/\(t.pid).cancelreason" }

    // MARK: 0.9.7 (gate S3/B5): Stop Now's request

    /// Stop Now asks the helper to cancel its dialog with this file, next to
    /// the ticket. It is only a request: the helper takes it through its one
    /// decision (`AskpassDecision`, first wins) as `.stopNow`, exactly as a
    /// screen lock is taken, and only then writes the ordinary cancel mark
    /// (with the reason `stopNow`), which is what refuses the step's later
    /// sudos. When the user's OK came first, the helper sends the password,
    /// removes the request and writes no mark, and Stop Now holds as usual.
    /// So "the dialog was cancelled" is exactly "the mark is there".
    static let stopMagic = "tankard-askpass-stop-request 1"

    public static func stopRequestPath(_ t: Ticket, in dir: String) -> String { dir + "/\(t.pid).stoprequest" }

    /// The app (0600, exclusive, never through a symlink, only in a private
    /// folder). An existing request counts as written.
    @discardableResult
    public static func requestStop(_ t: Ticket, in dir: String) -> Bool {
        guard folderIsPrivate(dir) else { return false }
        let fd = open(stopRequestPath(t, in: dir), O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return errno == EEXIST && stopRequested(t, in: dir) }
        defer { close(fd) }
        let bytes = Array("\(stopMagic) \(t.pid) \(t.start.sec) \(t.start.usec)\n".utf8)
        return bytes.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) } == bytes.count
    }

    /// The helper's watch: a request naming exactly this process, a plain
    /// 0600 file of this user's in a 0700 folder of this user's.
    public static func stopRequested(_ t: Ticket, in dir: String) -> Bool {
        guard folderIsPrivate(dir) else { return false }
        var st = stat()
        let path = stopRequestPath(t, in: dir)
        guard lstat(path, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_uid == getuid(),
              st.st_mode & 0o077 == 0, st.st_size < 256 else { return false }
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return false }
        var buf = [UInt8](repeating: 0, count: 256)
        let n = buf.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
        close(fd)
        guard n > 0, let text = String(bytes: buf[0..<n], encoding: .utf8) else { return false }
        return text.trimmingCharacters(in: .whitespacesAndNewlines) == "\(stopMagic) \(t.pid) \(t.start.sec) \(t.start.usec)"
    }

    /// The request is gone: the user's OK won (the helper), or the app saw
    /// the helper end without a cancel.
    public static func withdrawStop(_ t: Ticket, in dir: String) {
        unlink(stopRequestPath(t, in: dir))
    }

    /// The helper, after Cancel: the mark (0600, created exclusively, never
    /// through a symlink). An existing mark is left as it is. Only in a
    /// folder `read` would accept.
    /// 0.9.11 (hardening): an existing mark keeps its reason, or its lack of
    /// one: a later refusal never relabels a plain Cancel.
    @discardableResult
    public static func markCancelled(_ t: Ticket, in dir: String, reason: CancelReason? = nil) -> Bool {
        var st = stat()
        guard lstat(dir, &st) == 0, st.st_mode & S_IFMT == S_IFDIR, st.st_uid == getuid(), st.st_mode & 0o077 == 0 else { return false }
        if lstat(cancelPath(t, in: dir), &st) == 0 { return true }
        // 0.9.11 (hardening): a new mark carries exactly its own reason. A
        // sidecar already there (planted, or stale) goes first: a plain
        // Cancel must not read back as a refusal or a lock, and writeReason
        // (O_EXCL) wouldn't replace it.
        unlink(reasonPath(t, in: dir))
        if let reason { writeReason(reason, for: t, in: dir) }
        let fd = open(cancelPath(t, in: dir), O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return errno == EEXIST }
        defer { close(fd) }
        let bytes = Array("\(cancelMagic) \(t.pid) \(t.start.sec) \(t.start.usec)\n".utf8)
        return bytes.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) } == bytes.count
    }

    /// 0.9.11 (hardening): the helper's gate refused a sudo of `t`'s step
    /// (no dialog was shown). The step's mark, with the reason
    /// `helperRefused`: the app learns of the refusal from this file when
    /// brew exits (`issue`'s closure), exactly as it learns of a Cancel, so
    /// a line in brew's output can neither fake a refusal nor hide a real
    /// Cancel or wrong password behind one. The step's later sudos are
    /// refused at once, as after a Cancel (the gate would refuse them too).
    /// A step already cancelled keeps its mark and reason.
    @discardableResult
    public static func markRefused(_ t: Ticket, in dir: String) -> Bool {
        markCancelled(t, in: dir, reason: .helperRefused)
    }

    /// The sidecar (0600, exclusive, no symlink). Best effort: without it
    /// the cancel is just a plain Cancel.
    static func writeReason(_ reason: CancelReason, for t: Ticket, in dir: String) {
        let fd = open(reasonPath(t, in: dir), O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return }
        defer { close(fd) }
        let bytes = Array("\(reasonMagic) \(t.pid) \(t.start.sec) \(t.start.usec) \(reason.rawValue)\n".utf8)
        _ = bytes.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
    }

    /// Why `t`'s step was cancelled, when the helper said so: only for a
    /// step that is cancelled, from a plain 0600 file naming exactly this
    /// process. nil: a plain Cancel (or an older helper).
    public static func cancelReason(_ t: Ticket, in dir: String) -> CancelReason? {
        guard isCancelled(t, in: dir) else { return nil }
        let path = reasonPath(t, in: dir)
        var st = stat()
        guard lstat(path, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_uid == getuid(),
              st.st_mode & 0o077 == 0, st.st_size < 256 else { return nil }
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        var buf = [UInt8](repeating: 0, count: 256)
        let n = buf.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
        close(fd)
        guard n > 0, let text = String(bytes: buf[0..<n], encoding: .utf8) else { return nil }
        let prefix = "\(reasonMagic) \(t.pid) \(t.start.sec) \(t.start.usec) "
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix(prefix) else { return nil }
        return CancelReason(rawValue: String(trimmed.dropFirst(prefix.count)))
    }

    /// 0.9.8: what the helper's watch timer saw, and the real source to log.
    /// A Stop Now request is `.stopNow`. A cancel mark with no request was
    /// set by another path: its own sidecar reason when it has one, else an
    /// unnamed cancel (reason nil), never mislabeled as Stop Now.
    /// nil: neither is there.
    public static func watchedCancel(_ t: Ticket, in dir: String) -> (reason: CancelReason?, source: String)? {
        if stopRequested(t, in: dir) { return (.stopNow, "Stop Now") }
        guard isCancelled(t, in: dir) else { return nil }
        switch cancelReason(t, in: dir) {
        case .some(let r): return (r, "cancel mark, reason \(r.rawValue)")
        case .none: return (nil, "cancel mark set by another path")
        }
    }

    /// Whether `t`'s step was cancelled: a mark naming exactly this process,
    /// a plain 0600 file of this user's in a 0700 folder of this user's.
    public static func isCancelled(_ t: Ticket, in dir: String) -> Bool {
        var st = stat()
        guard lstat(dir, &st) == 0, st.st_mode & S_IFMT == S_IFDIR, st.st_uid == getuid(), st.st_mode & 0o077 == 0 else { return false }
        let path = cancelPath(t, in: dir)
        guard lstat(path, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_uid == getuid(),
              st.st_mode & 0o077 == 0, st.st_size < 256 else { return false }
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return false }
        var buf = [UInt8](repeating: 0, count: 256)
        let n = buf.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
        close(fd)
        guard n > 0, let text = String(bytes: buf[0..<n], encoding: .utf8) else { return false }
        return text.trimmingCharacters(in: .whitespacesAndNewlines) == "\(cancelMagic) \(t.pid) \(t.start.sec) \(t.start.usec)"
    }

    public static func processStart(_ pid: Int32) -> ProcessStart? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard pid > 0, proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return ProcessStart(sec: info.pbi_start_tvsec, usec: info.pbi_start_tvusec)
    }

    // MARK: the app's side

    /// 0.9.7 (round 2; gate S3/B5): Stop Now in the password dialog. Asks
    /// the helper of brew process `pid`'s step to cancel (`requestStop`);
    /// the helper watches for it while its dialog is up and, if that is its
    /// first decision, ends as its own Cancel does: it marks the step
    /// cancelled (reason `stopNow`) and exits non-zero, so sudo fails and
    /// brew handles an ordinary error (its `rescue => e` rollback). No
    /// signal. false: no request written. Whether it won is
    /// `dialogStopOutcome`.
    @discardableResult
    public static func cancelDialog(pid: Int32, directory dir: String? = liveHome().map(directory(home:))) -> Bool {
        guard let dir, let start = processStart(pid) else { return false }
        let t = Ticket(pid: pid, start: start)
        stopTicketsLock.lock()
        stopTickets.insert(t)
        stopTicketsLock.unlock()
        return requestStop(t, in: dir)
    }

    /// Re-gate H1/H2 (+ review): the brew processes a Stop Now request was
    /// written for, by pid AND start time (a reused pid is another process
    /// and never matches). brew is a zombie when its exit is noted, and its
    /// start time may no longer be readable then, so the runner passes the
    /// start it read at spawn. Every entry goes when that brew's ticket is
    /// cleaned up (`issue`'s closure, on every exit: stop won, OK won,
    /// timeout, gone) or the request is withdrawn.
    nonisolated(unsafe) private static var stopTickets: Set<Ticket> = []
    private static let stopTicketsLock = NSLock()

    /// Requests still known (tests: empty after a run).
    public static var pendingStopRequests: Int {
        stopTicketsLock.lock()
        defer { stopTicketsLock.unlock() }
        return stopTickets.count
    }

    static func forgetStop(_ t: Ticket) {
        stopTicketsLock.lock()
        stopTickets.remove(t)
        stopTicketsLock.unlock()
    }

    /// The request's ticket for brew `pid` started at `start` (read now when
    /// not given): only one a request was written for.
    static func stopTicket(pid: Int32, start: ProcessStart?) -> Ticket? {
        guard let start = start ?? processStart(pid) else { return nil }
        let t = Ticket(pid: pid, start: start)
        stopTicketsLock.lock()
        defer { stopTicketsLock.unlock() }
        return stopTickets.contains(t) ? t : nil
    }

    /// What became of a Stop Now request.
    public enum DialogStopOutcome: Sendable, Equatable {
        /// The step's dialog was cancelled (the mark is there).
        case cancelled
        /// Not decided yet (the helper is still up), the request was never
        /// seen, or no request was made for this very process.
        case pending
    }

    /// The mark is the proof: the helper writes it, before it exits, only
    /// when its dialog ended cancelled. Only for a process Stop Now asked
    /// about (pid and start time).
    public static func dialogStopOutcome(pid: Int32, start: ProcessStart? = nil,
                                         directory dir: String? = liveHome().map(directory(home:))) -> DialogStopOutcome {
        guard let dir, let t = stopTicket(pid: pid, start: start) else { return .pending }
        return isCancelled(t, in: dir) ? .cancelled : .pending
    }

    /// The app: the helper ended without a cancel (the user's OK came
    /// first): the request goes, so no later dialog of the step is refused.
    public static func withdrawDialogStop(pid: Int32, start: ProcessStart? = nil,
                                          directory dir: String? = liveHome().map(directory(home:))) {
        guard let dir, let t = stopTicket(pid: pid, start: start) else { return }
        withdrawStop(t, in: dir)
        forgetStop(t)
    }

    /// For a step whose environment has SUDO_ASKPASS: writes `pid`'s ticket
    /// and returns what removes it (call it when brew exits). nil otherwise,
    /// or when the ticket couldn't be written (the helper then refuses).
    /// 0.8.8: `cancelled` is called first when the step's dialog was
    /// cancelled (the helper's mark), and the mark goes with the ticket.
    public static func issue(pid: Int32, environment: [String: String],
                             directory dir: String? = liveHome().map(directory(home:)),
                             cancelled: (@Sendable () -> Void)? = nil,
                             cancelledWithReason: (@Sendable (CancelReason?) -> Void)? = nil) -> (@Sendable () -> Void)? {
        guard let dir, let helper = environment[Askpass.askpassKey], !helper.isEmpty,
              let start = processStart(pid) else { return nil }
        let ticket = Ticket(pid: pid, start: start)
        guard let path = write(ticket, in: dir) else { return nil }
        let mark = cancelPath(ticket, in: dir)
        let reasonFile = reasonPath(ticket, in: dir)
        let stopFile = stopRequestPath(ticket, in: dir)
        return {
            if isCancelled(ticket, in: dir) {
                cancelledWithReason?(cancelReason(ticket, in: dir))
                cancelled?()
            }
            unlink(stopFile)
            forgetStop(ticket)
            unlink(reasonFile)
            unlink(mark)
            unlink(path)
        }
    }

    /// Writes the ticket file (0600, created exclusively, never through a
    /// symlink) in `dir` (made 0700 if needed). Stale tickets of processes
    /// that have gone are removed first. Returns the file's path.
    public static func write(_ t: Ticket, in dir: String, isAlive: (Ticket) -> Bool = { processStart($0.pid) == $0.start }) -> String? {
        guard prepareDirectory(dir) else { return nil }
        for (path, old) in readAll(in: dir, deleteStray: true) where !isAlive(old) {
            unlink(cancelPath(old, in: dir))
            unlink(reasonPath(old, in: dir))
            unlink(stopRequestPath(old, in: dir))
            unlink(path)
        }
        let path = dir + "/\(t.pid)"
        unlink(path) // a stale ticket of an earlier process with this pid
        unlink(cancelPath(t, in: dir)) // and its cancel mark
        unlink(reasonPath(t, in: dir)) // and the mark's reason
        unlink(stopRequestPath(t, in: dir)) // and a Stop Now request
        let fd = open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        guard fchmod(fd, 0o600) == 0 else { unlink(path); return nil }
        let bytes = Array(encode(t).utf8)
        let n = bytes.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
        guard n == bytes.count else { unlink(path); return nil }
        return path
    }

    /// Creates the folder (and its parents) and makes sure it is a real
    /// folder of this user's, mode 0700.
    static func prepareDirectory(_ dir: String) -> Bool {
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        var st = stat()
        guard lstat(dir, &st) == 0, st.st_mode & S_IFMT == S_IFDIR, st.st_uid == getuid() else { return false }
        if st.st_mode & 0o077 != 0 { guard chmod(dir, 0o700) == 0 else { return false } }
        return true
    }

    // MARK: the helper's side

    /// The tickets in `dir`, only when the folder is a real folder of this
    /// user's that no one else can write or read (0700), and only from
    /// plain files of this user's with no group or other access.
    public static func read(in dir: String) -> [Ticket] {
        guard folderIsPrivate(dir) else { return [] }
        return readAll(in: dir).map(\.1)
    }

    /// 0.8.9 (security review F5): the helper's lookup. Reads only
    /// `dir/<pid>` for each of sudo's ancestors, so no other file in the
    /// folder (however many, whatever their names) can push the step's own
    /// ticket out of the list. Same folder and file checks as `read(in:)`.
    public static func read(in dir: String, pids: [Int32]) -> [Ticket] {
        guard folderIsPrivate(dir) else { return [] }
        var seen = Set<Int32>()
        return pids.filter { $0 > 1 && seen.insert($0).inserted }.compactMap { readOne(dir + "/\($0)", pid: $0) }
    }

    static func folderIsPrivate(_ dir: String) -> Bool {
        var st = stat()
        return lstat(dir, &st) == 0 && st.st_mode & S_IFMT == S_IFDIR && st.st_uid == getuid() && st.st_mode & 0o077 == 0
    }

    /// The pid a ticket file's name gives: canonical decimal only ("123",
    /// not "0123", "+123" or "123.x").
    static func pid(fromName name: String) -> Int32? {
        guard let pid = Int32(name), pid > 1, String(pid) == name else { return nil }
        return pid
    }

    /// One ticket file: a plain 0600 file of this user's, naming `pid`.
    static func readOne(_ path: String, pid: Int32) -> Ticket? {
        var st = stat()
        guard lstat(path, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_uid == getuid(),
              st.st_mode & 0o077 == 0, st.st_size < 256 else { return nil }
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        var buf = [UInt8](repeating: 0, count: 256)
        let n = buf.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
        close(fd)
        guard n > 0, let text = String(bytes: buf[0..<n], encoding: .utf8), let t = decode(text), t.pid == pid else { return nil }
        return t
    }

    /// Every ticket in `dir` (the app's cleanup of stale ones, and
    /// `read(in:)`). 0.8.9 (F5): a name that isn't a ticket's (`<pid>`) or a
    /// cancel mark's (`<pid>.cancelled`) is never read, and only well-named
    /// files count toward `maxTickets`; with `deleteStray` (the app, when it
    /// writes a ticket) such names are deleted.
    static func readAll(in dir: String, deleteStray: Bool = false) -> [(String, Ticket)] {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir) else { return [] }
        var pids: [Int32] = []
        for name in names {
            if let pid = pid(fromName: name) {
                pids.append(pid)
            } else if deleteStray,
                      !(name.hasSuffix(".cancelled") && pid(fromName: String(name.dropLast(".cancelled".count))) != nil),
                      !(name.hasSuffix(".cancelreason") && pid(fromName: String(name.dropLast(".cancelreason".count))) != nil),
                      !(name.hasSuffix(".stoprequest") && pid(fromName: String(name.dropLast(".stoprequest".count))) != nil) {
                unlink(dir + "/" + name)
            }
        }
        var out: [(String, Ticket)] = []
        for pid in pids.sorted().prefix(maxTickets) {
            let path = dir + "/\(pid)"
            if let t = readOne(path, pid: pid) { out.append((path, t)) }
        }
        return out
    }
}
