import Foundation
import Testing

// 0.9.4 carryovers from 0.9.2:
// - release.sh runs Scripts/launch-check.sh on the app as it ships: after
//   stapling, `stapler validate` and `spctl`, right before Tankard.zip
//   (with --skip-notarize: after signing and verification, before the zip).
// - launch-check.sh puts the app's cache folder back as it found it, so it
//   leaves no status.json for release.yml's later smoke step.
// Nothing here launches Tankard or reads Homebrew: release.sh only runs as
// --dry-run (which prints and runs nothing, and with TANKARD_SIGN_ID set
// does not read the keychain), and launch-check.sh only ever launches a
// stub app under a throwaway HOME.

private let repoRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

private struct Ran {
    var status: Int32
    var stdout: String
    var stderr: String
}

/// Runs `executable` from the repo root with exactly `environment`. Every
/// wait is bounded, so nothing here can hang the test run: after `timeout`
/// seconds it gets SIGTERM, 2s later SIGKILL, and then at most 5s more to
/// be gone. Output is read as it comes; once the process is gone the pipes
/// get 5s to reach end of file (a descendant that kept one open can't hold
/// the test), and whatever arrived by then is returned.
///
/// The waits block, so they run off Swift's cooperative pool (see
/// `offCooperativePool`): a test awaiting this holds no pool thread.
private func runTool(_ executable: String, _ arguments: [String], environment: [String: String],
                     timeout: TimeInterval = 60) async throws -> Ran {
    try await offCooperativePoolThrowing {
        try runToolBlocking(executable, arguments, environment: environment, timeout: timeout)
    }
}

/// `runTool`'s body. Blocks its thread; only `runTool` calls it.
private func runToolBlocking(_ executable: String, _ arguments: [String], environment: [String: String],
                             timeout: TimeInterval) throws -> Ran {
    let out = Pipe(), err = Pipe()
    let p: OwnedChild
    do {
        p = try OwnedChild.spawn(executable, arguments, environment: environment, directory: repoRoot,
                                 stdout: out.fileHandleForWriting.fileDescriptor,
                                 stderr: err.fileHandleForWriting.fileDescriptor)
    } catch {
        try? out.fileHandleForWriting.close()
        try? err.fileHandleForWriting.close()
        throw error
    }
    // Only the child (and anything it leaves holding them) writes to them
    // now, so they reach end of file once it is gone.
    try? out.fileHandleForWriting.close()
    try? err.fileHandleForWriting.close()
    let outBox = DataBox(), errBox = DataBox()
    let drained = DispatchGroup()
    for (pipe, box) in [(out, outBox), (err, errBox)] {
        drained.enter()
        let once = Once()
        pipe.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            if d.isEmpty {
                h.readabilityHandler = nil
                if once.claim() { drained.leave() }
            } else {
                box.append(d)
            }
        }
    }
    if !p.waitGone(within: timeout) {
        stopBlocking(p)
    }
    if drained.wait(timeout: .now() + 5) == .timedOut {
        for pipe in [out, err] { pipe.fileHandleForReading.readabilityHandler = nil }
    }
    guard let status = p.terminationStatus else { throw StillRunning(pid: p.processIdentifier) }
    return Ran(status: status,
               stdout: String(data: outBox.get(), encoding: .utf8) ?? "",
               stderr: String(data: errBox.get(), encoding: .utf8) ?? "")
}

/// A child process this file spawns (posix_spawn) and alone reaps
/// (waitpid on its pid). Foundation's `Process` reaps its child on its own,
/// at any moment after it exits, so `isRunning` and then
/// `kill(processIdentifier)` can signal a pid the kernel has already handed
/// to another process. Here, until the child is reaped its pid stays
/// reserved, even once it has exited (a zombie), so a signal to that pid
/// reaches it and nothing else. Each signal is sent only after a WNOHANG
/// waitpid, under the same lock, found it not yet reaped; once reaped,
/// nothing is sent to it again (as the launch-check helper's `supervise`).
/// Nothing else in this process waits for it (Foundation waits only for
/// its own `Process` children, by pid).
private final class OwnedChild: @unchecked Sendable {
    let processIdentifier: pid_t
    private let lock = NSLock()
    /// The wait status, once reaped (-1: could not be told).
    private var waitStatus: Int32?
    /// How a signal is sent: `kill`, or (in the tests of this type) a
    /// recorder in front of it.
    private let send: @Sendable (pid_t, Int32) -> Void

    private init(pid: pid_t, send: @escaping @Sendable (pid_t, Int32) -> Void) {
        processIdentifier = pid
        self.send = send
    }

    /// Starts `executable` (an absolute path) with `arguments`, in
    /// `directory` (else this process's), with exactly `environment` (else
    /// this process's), stdin from /dev/null, and stdout/stderr to the
    /// given descriptors (else /dev/null). No other descriptor is
    /// inherited; signal dispositions and the mask are the defaults.
    static func spawn(_ executable: String, _ arguments: [String], environment: [String: String]? = nil,
                      directory: URL? = nil, stdout: Int32? = nil, stderr: Int32? = nil,
                      send: @escaping @Sendable (pid_t, Int32) -> Void = { _ = kill($0, $1) }) throws -> OwnedChild {
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        if let stdout { posix_spawn_file_actions_adddup2(&actions, stdout, 1) } else {
            posix_spawn_file_actions_addopen(&actions, 1, "/dev/null", O_WRONLY, 0)
        }
        if let stderr { posix_spawn_file_actions_adddup2(&actions, stderr, 2) } else {
            posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0)
        }
        if let directory { posix_spawn_file_actions_addchdir_np(&actions, directory.path) }
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        var all = sigset_t(), none = sigset_t()
        sigfillset(&all)
        sigemptyset(&none)
        posix_spawnattr_setsigdefault(&attributes, &all)
        posix_spawnattr_setsigmask(&attributes, &none)
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))
        let env = (environment ?? ProcessInfo.processInfo.environment).map { "\($0.key)=\($0.value)" }
        let argv = ([executable] + arguments).map { strdup($0) } + [nil]
        let envp = env.map { strdup($0) } + [nil]
        defer { for p in argv + envp { free(p) } }
        var pid: pid_t = 0
        let rc = posix_spawn(&pid, executable, &actions, &attributes, argv, envp)
        guard rc == 0 else { throw POSIXError(POSIXErrorCode(rawValue: rc) ?? .EINVAL) }
        return OwnedChild(pid: pid, send: send)
    }

    /// Reaps it if it has exited (WNOHANG). Call with `lock` held. True
    /// once it is reaped (its pid is no longer ours).
    private func reapedLocked() -> Bool {
        if waitStatus != nil { return true }
        var st: Int32 = 0
        while true {
            let r = waitpid(processIdentifier, &st, WNOHANG)
            if r == processIdentifier { waitStatus = st; return true }
            if r == 0 { return false }
            if errno == EINTR { continue }
            // Not our child (ECHILD): never signal that pid.
            waitStatus = -1
            return true
        }
    }

    /// Whether it is still running (not yet exited and reaped). Reaps it
    /// if it has exited.
    var isRunning: Bool { lock.withLock { !reapedLocked() } }

    /// Whether it has been reaped (without trying to reap it).
    var isReaped: Bool { lock.withLock { waitStatus != nil } }

    /// Sends `sig`, unless it has been reaped (an exited child not yet
    /// reaped is reaped here instead, and not signalled). Returns whether
    /// it was sent.
    @discardableResult
    func signal(_ sig: Int32) -> Bool {
        lock.withLock {
            if reapedLocked() { return false }
            send(processIdentifier, sig)
            return true
        }
    }

    /// Polls (reaping) for up to `seconds`; true once it is reaped.
    func waitGone(within seconds: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        var pause = 0.001
        while true {
            if !isRunning { return true }
            if Date() >= deadline { return false }
            Thread.sleep(forTimeInterval: pause)
            pause = min(pause * 2, 0.05)
        }
    }

    /// As `Process.terminationStatus`: the exit status, or the signal that
    /// ended it; nil until reaped (or when it could not be told).
    var terminationStatus: Int32? {
        lock.withLock {
            guard let st = waitStatus, st != -1 else { return nil }
            let low = st & 0x7f
            return low == 0 ? (st >> 8) & 0xff : low
        }
    }

    /// Whether a signal ended it (once reaped).
    var wasSignalled: Bool {
        lock.withLock {
            guard let st = waitStatus, st != -1 else { return false }
            let low = st & 0x7f
            return low != 0 && low != 0x7f
        }
    }
}

/// SIGTERM, up to 2s, SIGKILL, up to 5s, awaited off the cooperative pool.
/// Returns whether it is gone (reaped).
@discardableResult
private func stop(_ p: OwnedChild) async -> Bool {
    await offCooperativePool { stopBlocking(p) }
}

/// For a `defer`, which can't await: SIGKILL unless it is already gone
/// (then nothing is sent), and up to 5s for it to be reaped. A test's own
/// `await stop(...)` has normally stopped it already.
private func killNow(_ p: OwnedChild) {
    if p.signal(SIGKILL) { _ = p.waitGone(within: 5) }
}

/// `stop`'s body. Blocks its thread. Every signal goes through
/// `OwnedChild.signal`, so none is sent once it is reaped, and it is
/// reaped (by `waitGone`) only after the last signal it may get.
@discardableResult
private func stopBlocking(_ p: OwnedChild) -> Bool {
    guard p.signal(SIGTERM) else { return true }
    if p.waitGone(within: 2) { return true }
    p.signal(SIGKILL)
    return p.waitGone(within: 5)
}

private struct StillRunning: Error, CustomStringConvertible {
    var pid: Int32
    var description: String { "process \(pid) still running after SIGKILL" }
}

/// Polls `condition` every 50ms until it holds or `seconds` pass, with
/// `Task.sleep` (no pool thread held). Returns whether it held.
private func waitUntilTrue(within seconds: TimeInterval, _ condition: () async -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(50))
    }
    return await condition()
}

/// The tests that take permissions off a folder (chmod) to make a lookup,
/// a rename or a write fail: root is not held to those permissions, so
/// as root the failure they need never happens. They are skipped then,
/// with this reason, rather than run to pass or fail on nothing.
private let runningAsRoot = getuid() == 0
private let rootSkipReason: Comment = "needs a chmod'ed folder to refuse access, which it does not for root (running as root)"

/// One pipe's bytes, handed from the reading queue to the test.
private final class DataBox: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    func append(_ d: Data) { lock.withLock { data.append(d) } }
    func get() -> Data { lock.withLock { data } }
}

/// True for the first caller only.
private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false
    func claim() -> Bool { lock.withLock { defer { claimed = true }; return !claimed } }
}

/// Serialized: each test runs `bash` (release.sh's dry run), and nothing is
/// gained by starting them all at once on a 3-core CI runner.
@Suite(.serialized)
struct V094ReleaseOrderTests {
    /// `release.sh --dry-run` with a placeholder identity and no notary or
    /// version settings from the caller's environment.
    private func dryRun(_ extra: [String], environment more: [String: String] = [:]) async throws -> Ran {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("tankard-v094-dry-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        return try await runTool("/bin/bash", ["Scripts/release.sh", "--dry-run"] + extra, environment: [
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            "HOME": home.path,
            "TANKARD_SIGN_ID": "Developer ID Application: EXAMPLE (TEAMID)",
        ].merging(more) { $1 })
    }

    /// The `+ …` command lines, in order.
    private func commands(_ ran: Ran) -> [String] {
        ran.stdout.split(separator: "\n").map(String.init).filter { $0.hasPrefix("+ ") }
    }

    private func index(_ lines: [String], _ prefix: String) throws -> Int {
        try #require(lines.firstIndex { $0.hasPrefix(prefix) }, "no line starting \(prefix)")
    }

    private let launch = "+ Scripts/launch-check.sh dist/Tankard.app --runs 5 --seconds 10"
    private let finalZip = "+ ditto -c -k --keepParent dist/Tankard.app dist/Tankard.zip"

    @Test func defaultRunLaunchChecksTheStapledAcceptedAppRightBeforeTheZip() async throws {
        let ran = try await dryRun([])
        #expect(ran.status == 0)
        #expect(ran.stdout.contains("Release ready: dist/Tankard.zip"))
        let lines = commands(ran)
        #expect(lines.filter { $0.hasPrefix("+ Scripts/launch-check.sh") }.count == 1)
        let submit = try index(lines, "+ xcrun notarytool submit")
        let staple = try index(lines, "+ xcrun stapler staple dist/Tankard.app")
        let validate = try index(lines, "+ xcrun stapler validate dist/Tankard.app")
        let gatekeeper = try index(lines, "+ spctl -a -vv -t exec dist/Tankard.app")
        let check = try index(lines, launch)
        let dropOld = try index(lines, "+ rm -f dist/Tankard.zip dist/Tankard-notarize.zip")
        let zip = try index(lines, finalZip)
        #expect(submit < staple)
        #expect(staple < validate)
        #expect(validate < gatekeeper)
        // Right after Gatekeeper, and nothing changes the app in between.
        #expect(check == gatekeeper + 1)
        #expect(check < dropOld)
        #expect(dropOld + 1 == zip)
        #expect(zip == lines.count - 1)
        // Not on the pre-notarization app any more.
        let submitZip = try index(lines, "+ ditto -c -k --keepParent dist/Tankard.app dist/Tankard-notarize.zip")
        #expect(submitZip < check)
        #expect(!ran.stderr.contains("--skip-launch-check"))
    }

    @Test func skipNotarizeLaunchChecksTheSignedVerifiedAppBeforeTheZip() async throws {
        let ran = try await dryRun(["--skip-notarize"])
        #expect(ran.status == 0)
        #expect(ran.stdout.contains("Signed but not notarized: dist/Tankard.zip"))
        let lines = commands(ran)
        #expect(!lines.contains { $0.contains("notarytool") || $0.contains("stapler") || $0.contains("spctl") })
        #expect(lines.filter { $0.hasPrefix("+ Scripts/launch-check.sh") }.count == 1)
        let signApp = try index(lines, "+ codesign --force --options runtime --timestamp -s Developer\\ ID\\ Application:\\ EXAMPLE\\ \\(TEAMID\\) dist/Tankard.app")
        let verifyApp = try index(lines, "+ codesign --verify --strict --deep --verbose=2 dist/Tankard.app")
        let verifyHelper = try index(lines, "+ codesign --verify --strict --verbose=2 dist/Tankard.app/Contents/Helpers/TankardPassword.app")
        let check = try index(lines, launch)
        let zip = try index(lines, finalZip)
        #expect(signApp < verifyApp)
        #expect(verifyApp < verifyHelper)
        #expect(check == verifyHelper + 1)
        #expect(zip == check + 1)
        #expect(zip == lines.count - 1)
    }

    @Test func skipLaunchCheckLaunchesNothingAndSaysWhichApp() async throws {
        let stapled = try await dryRun(["--skip-launch-check"])
        #expect(stapled.status == 0)
        #expect(!commands(stapled).contains { $0.contains("launch-check") })
        #expect(stapled.stderr.contains("NOTE: --skip-launch-check: the stapled app was not launched. Run Scripts/launch-check.sh dist/Tankard.app before publishing."))
        #expect(commands(stapled).last == finalZip)

        let signed = try await dryRun(["--skip-notarize", "--skip-launch-check"])
        #expect(signed.status == 0)
        #expect(!commands(signed).contains { $0.contains("launch-check") })
        #expect(signed.stderr.contains("NOTE: --skip-launch-check: the signed app was not launched."))
        #expect(commands(signed).last == finalZip)
    }

    /// The source, so a dry run's order can't drift from the real one: one
    /// helper, called once on each path, each time right before a zip.
    @Test func releaseScriptCallsTheCheckOnlyBeforeEachFinalZip() async throws {
        let text = try String(contentsOf: repoRoot.appendingPathComponent("Scripts/release.sh"), encoding: .utf8)
        #expect(text.components(separatedBy: "run Scripts/launch-check.sh").count == 2)
        #expect(text.components(separatedBy: "launch_check signed").count == 2)
        #expect(text.components(separatedBy: "launch_check stapled").count == 2)
        let helper = try #require(text.range(of: "launch_check() {"))
        let skipBlock = try #require(text.range(of: "if [ $NOTARIZE = 0 ]; then\n    launch_check signed\n    run ditto -c -k --keepParent \"$APP\" \"$ZIP\""))
        let notarize = try #require(text.range(of: "# 5. Notarize, staple, verify with Gatekeeper."))
        let gatekeeper = try #require(text.range(of: "run spctl -a -vv -t exec \"$APP\""))
        let stapled = try #require(text.range(of: "launch_check stapled"))
        let finalZip = try #require(text.range(of: "# 6. The distribution zip (stapled app)."))
        #expect(helper.lowerBound < skipBlock.lowerBound)
        #expect(skipBlock.lowerBound < notarize.lowerBound)
        #expect(gatekeeper.lowerBound < stapled.lowerBound)
        #expect(stapled.lowerBound < finalZip.lowerBound)
        // --help prints the whole header and stops before the code.
        let help = try await runTool("/bin/bash", ["Scripts/release.sh", "--help"], environment: ["PATH": "/usr/bin:/bin"])
        #expect(help.status == 0)
        #expect(help.stdout.hasSuffix("runtime). No App Sandbox, because brew can't run inside one.\n"))
        #expect(!help.stdout.contains("set -euo pipefail"))
    }

    /// 0.9.4 review (round 6): release.sh never opts into launch-check's
    /// test hooks, whatever is in the environment: its launch-check line
    /// is the plain one, and its source has neither the flag nor the hooks.
    @Test func releaseNeverOptsIntoTheTestHooks() async throws {
        let text = try String(contentsOf: repoRoot.appendingPathComponent("Scripts/release.sh"), encoding: .utf8)
        #expect(!text.contains("--test-hooks"))
        #expect(!text.contains("LAUNCH_CHECK_TEST"))
        let leaked = ["LAUNCH_CHECK_TEST_PS": "/nonexistent/ps", "LAUNCH_CHECK_TEST_CLEANUP_HOOK": "/nonexistent/hook",
                      "LAUNCH_CHECK_TEST_HOOKS_ALLOWED": "1"]
        for extra in [[], ["--skip-notarize"]] {
            let ran = try await dryRun(extra, environment: leaked)
            #expect(ran.status == 0)
            let checks = commands(ran).filter { $0.contains("launch-check") }
            #expect(checks == [launch], "\(extra): \(checks)")
        }
    }

    @Test func scriptsPassBashSyntaxCheck() async throws {
        for script in ["Scripts/release.sh", "Scripts/launch-check.sh", "Scripts/smoke-launch.sh"] {
            let ran = try await runTool("/bin/bash", ["-n", script], environment: ["PATH": "/usr/bin:/bin"])
            #expect(ran.status == 0, "\(script): \(ran.stderr)")
        }
    }
}

/// launch-check.sh against a stub `Tankard` (a shell script) under a temp
/// HOME. The stub records what cache it saw and its environment, then
/// rewrites the cache the way a real launch would, and sleeps until told to
/// quit or killed. A stub `osascript` first in PATH stands in for the Quit
/// Apple event (a shell script is no NSRunningApplication): it sends the
/// pid in its script SIGUSR1, which the stub takes as Quit.
///
/// Serialized: one launch-check (and its stub app) at a time, rather than a
/// dozen at once on a 3-core CI runner (PR #12's `macos-15` run).
@Suite(.serialized)
struct V094LaunchCheckCacheTests {
    private struct Fixture {
        var directory: URL
        var home: URL
        var app: URL
        var mark: URL
        var bin: URL
        var mode: String
        var cache: URL { home.appendingPathComponent("Library/Caches/net.mindtricks.tankard") }
        /// Where `retarget` points the cache link.
        var other: URL { directory.appendingPathComponent("other/net.mindtricks.tankard") }
        var reports: URL { home.appendingPathComponent("Library/Logs/DiagnosticReports") }
        /// Another build's executable (a test puts it there), which
        /// `start-other` starts.
        var otherTankard: URL { directory.appendingPathComponent("Other.app/Contents/MacOS/Tankard") }
        var environment: [String: String] {
            ["HOME": home.path, "PATH": bin.path + ":/usr/bin:/bin:/usr/sbin:/sbin", "TMPDIR": directory.path + "/",
             "STUB_MARK": mark.path, "STUB_MODE": mode, "STUB_OTHER": other.path, "TANKARD_DEMO": "1",
             "STUB_OTHER_TANKARD": otherTankard.path]
        }
        /// launch-check's work folders left in TMPDIR.
        func workFolders() throws -> [String] {
            try FileManager.default.contentsOfDirectory(atPath: directory.path)
                .filter { $0.hasPrefix("tankard-launch-check.") }
        }
    }

    /// `mode`: "" (exits 0 when told to quit), `crash-on-quit` (writes a
    /// crash report for its own pid when told to quit, then exits 0),
    /// `abnormal-quit` (exits 6 when told to quit, with no report),
    /// `ignore-quit` (the stub osascript sends nothing, so only SIGTERM
    /// stops it), `replace` (puts another folder where the cache folder
    /// was) or `retarget` (points the cache link, or the folder's place,
    /// at `Fixture.other`), `stall-quit` (the stub osascript takes no
    /// notice of its alarm or SIGTERM and sleeps 60s), `exit-unasked`
    /// (the stub osascript has the app exit 0 on its own, records the
    /// app's process state a moment later, then returns after 1s), or
    /// `start-other` (once it has written the cache, the app starts
    /// `Fixture.otherTankard`, another Tankard that outlives it), or
    /// `remove` (once it has written the cache, it removes the folder).
    ///
    /// The stub installs its traps first, so a Quit can't arrive before it
    /// can take it, and holds a Quit that comes before it has written its
    /// marks (and the cache) until it has. It sleeps in 1s pieces it waits on, so a trap runs at
    /// once, and a SIGKILL (which it can't trap) leaves at most a 1s sleep.
    /// On SIGTERM it records `term` in the mark folder and dies of it.
    private func makeFixture(mode: String = "") throws -> Fixture {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("tankard-v094-lc-\(UUID().uuidString)")
        let home = directory.appendingPathComponent("home")
        let mark = directory.appendingPathComponent("mark")
        let bin = directory.appendingPathComponent("bin")
        let macOS = directory.appendingPathComponent("Stub.app/Contents/MacOS")
        for d in [home, mark, bin, macOS] {
            try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        }
        let stub = """
            #!/bin/sh
            s=
            r="$HOME/Library/Logs/DiagnosticReports"
            quit() {
                [ -n "$s" ] && kill "$s" 2>/dev/null
                echo quit >> "$STUB_MARK/signals"
                case "$STUB_MODE" in
                    crash-on-quit)
                        mkdir -p "$r"
                        echo '{"pid" : '$$', "procName" : "Tankard"}' > "$r/Tankard-2026-11-25-120000.ips"
                        exit 0 ;;
                    abnormal-quit) exit 6 ;;
                esac
                exit 0
            }
            term() {
                [ -n "$s" ] && kill "$s" 2>/dev/null
                echo term >> "$STUB_MARK/signals"
                trap - TERM
                kill -TERM $$
            }
            ready=0 pending=0
            asked() { if [ $ready = 1 ]; then quit; else pending=1; fi; }
            trap asked USR1
            trap 'echo self > "$STUB_MARK/exited"; exit 0' USR2
            trap term TERM
            c="$HOME/Library/Caches/net.mindtricks.tankard"
            if [ -f "$c/status.json" ]; then cat "$c/status.json" > "$STUB_MARK/seen.tmp"; else echo none > "$STUB_MARK/seen.tmp"; fi
            /usr/bin/env > "$STUB_MARK/env"
            echo $$ > "$STUB_MARK/pid"
            mkdir -p "$c"
            echo '{"written":"by the launch"}' > "$c/status.json"
            echo '{}' > "$c/insights.json"
            case "$STUB_MODE" in
                replace) mv "$c" "$c.moved" && mkdir "$c" && echo replacement > "$c/mine.txt" ;;
                retarget) { if [ -L "$c" ]; then rm "$c"; else mv "$c" "$c.moved"; fi; } && ln -s "$STUB_OTHER" "$c" ;;
                start-other) "$STUB_OTHER_TANKARD" 60 </dev/null >/dev/null 2>&1 & echo $! > "$STUB_MARK/otherpid" ;;
                remove) rm -rf "$c" ;;
            esac
            mv "$STUB_MARK/seen.tmp" "$STUB_MARK/seen"
            ready=1
            [ $pending = 1 ] && quit
            while :; do /bin/sleep 1 & s=$!; wait "$s"; done
            """
        let app = macOS.appendingPathComponent("Tankard")
        try stub.write(to: app, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: app.path)
        // launch-check's Quit: `osascript -l JavaScript -e "…ProcessIdentifier(<pid>)…"`.
        let osascript = """
            #!/bin/sh
            printf '%s\\n' "$*" >> "$STUB_MARK/osascript"
            [ "$STUB_MODE" = ignore-quit ] && exit 0
            if [ "$STUB_MODE" = stall-quit ]; then
                echo $$ > "$STUB_MARK/osapid"
                trap '' ALRM TERM
                exec /bin/sleep 60
            fi
            pid=$(printf '%s\\n' "$*" | sed -n 's/.*runningApplicationWithProcessIdentifier(\\([0-9][0-9]*\\)).*/\\1/p')
            if [ "$STUB_MODE" = exit-unasked ]; then
                [ -n "$pid" ] && kill -USR2 "$pid"
                /bin/sleep 0.5
                ps -o stat= -p "$pid" > "$STUB_MARK/state"
                /bin/sleep 0.5
                exit 0
            fi
            [ -n "$pid" ] && kill -USR1 "$pid"
            exit 0
            """
        let fake = bin.appendingPathComponent("osascript")
        try osascript.write(to: fake, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
        return Fixture(directory: directory, home: home, app: directory.appendingPathComponent("Stub.app"),
                       mark: mark, bin: bin, mode: mode)
    }

    /// launch-check.sh on the fixture's stub app: `runs` 1s runs (one).
    /// `extra`: more environment (a test hook, say) on top of the fixture's.
    /// `testHooks`: pass `--test-hooks`, without which the test hooks
    /// (`LAUNCH_CHECK_TEST_PS`, `LAUNCH_CHECK_TEST_LSOF`,
    /// `LAUNCH_CHECK_TEST_CLEANUP_HOOK`) are inert.
    private func launchCheck(_ f: Fixture, timeout: TimeInterval = 90, testHooks: Bool = false, runs: Int = 1,
                             extra: [String: String] = [:]) async throws -> Ran {
        try await runTool("/bin/bash", ["Scripts/launch-check.sh", "--app", f.app.path, "--runs", String(runs), "--seconds", "1"]
                            + (testHooks ? ["--test-hooks"] : []),
                          environment: f.environment.merging(extra) { $1 }, timeout: timeout)
    }

    /// An executable shell script at `url`.
    private func writeScript(_ text: String, to url: URL) throws {
        try text.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }

    /// The cleanup hook (`LAUNCH_CHECK_TEST_CLEANUP_HOOK`): launch-check
    /// runs it with `after-exit` right after each launched app is gone
    /// (and the folder's contents recorded), with `after-scan` right after
    /// its last look for another Tankard, with `before-delete` right before
    /// it empties the folder, and (its helper, inside the set-aside folder)
    /// with `after-empty` right after; with `after-fill` right before a
    /// gone folder made again is renamed into place. This one runs `body`
    /// at `phase` only, and records each call in the mark folder's `hook`.
    private func cleanupHook(_ f: Fixture, at phase: String, _ body: String) throws -> [String: String] {
        let hook = f.directory.appendingPathComponent("cleanup-hook")
        try writeScript("""
            #!/bin/sh
            echo "$1" >> "$STUB_MARK/hook"
            [ "$1" = \(phase) ] || exit 0
            c="$HOME/Library/Caches/net.mindtricks.tankard"
            \(body)
            """, to: hook)
        return ["LAUNCH_CHECK_TEST_CLEANUP_HOOK": hook.path]
    }

    /// What the stub was sent, one line each: `quit`, `term`.
    private func signals(_ f: Fixture) -> [String] {
        (read(f.mark.appendingPathComponent("signals")) ?? "").split(separator: "\n").map(String.init)
    }

    /// A process whose executable path is `path`, sleeping `seconds`.
    /// `home`: its HOME (otherwise this test process's). `target`: a
    /// user-built sleeper is copied to `path` so `ps` reports that Tankard
    /// path, not the file's original name; a platform binary (`/bin/sleep`)
    /// is linked, because a copy of it would not run, and `ps` may then
    /// show `sleep` instead of `path`.
    /// `home` / `target`: see `buildSleeper` for a binary whose environment
    /// `ps -E` will show.
    private func startSleeper(at path: URL, seconds: Int = 60, home: URL? = nil,
                              target: URL = URL(fileURLWithPath: "/bin/sleep")) async throws -> OwnedChild {
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        if target.path == "/bin/sleep" {
            try FileManager.default.createSymbolicLink(at: path, withDestinationURL: target)
        } else {
            if FileManager.default.fileExists(atPath: path.path) {
                try FileManager.default.removeItem(at: path)
            }
            try FileManager.default.copyItem(at: target, to: path)
        }
        var environment = ProcessInfo.processInfo.environment
        if let home { environment["HOME"] = home.path }
        let p = try OwnedChild.spawn(path.path, [String(seconds)], environment: environment)
        let pid = p.processIdentifier
        // Require a table hit: discarding a missed wait let
        // anotherTankardBuildRunningStopsTheCheck pass the check (status 0)
        // after ~5s when `ps` had not yet shown the path. The row of this
        // pid, exactly, and for a copy (what the checker must recognise)
        // with exactly this path on that same row.
        let copied = target.path != "/bin/sleep"
        let seen = await waitUntilTrue(within: 5) {
            guard let comm = await processRow(pid) else { return false }
            return copied ? comm == path.path : (comm == path.path || comm.hasSuffix("sleep"))
        }
        if !seen { await stop(p) }
        try #require(seen, "sleeper pid \(pid) at \(path.path) did not appear in the process table")
        return p
    }

    /// The executable path `ps` shows on the row of exactly `pid`, or nil
    /// when there is no such row.
    private func processRow(_ pid: Int32) async -> String? {
        for line in await processTable().split(separator: "\n") {
            let row = line.drop { $0 == " " }
            guard let space = row.firstIndex(of: " "), Int32(row[..<space]) == pid else { continue }
            return String(row[row.index(after: space)...])
        }
        return nil
    }

    /// A program of our own, built into `directory`, that opens `file`
    /// for appending (argv[1]), records `opened` in `mark` (argv[2]),
    /// waits (up to 120s) for `mark/go`, writes "late" through that handle,
    /// records `written`, then sleeps 60s. The test starts it as its own
    /// child (an `OwnedChild`), so it alone signals and reaps it.
    private func buildHolder(in directory: URL) async throws -> URL {
        let source = directory.appendingPathComponent("holder.c")
        let binary = directory.appendingPathComponent("holder-\(UUID().uuidString)")
        try """
            #include <fcntl.h>
            #include <stdio.h>
            #include <unistd.h>
            static void mark(const char *dir, const char *name) {
                char p[4096]; snprintf(p, sizeof p, "%s/%s", dir, name);
                int fd = open(p, O_WRONLY | O_CREAT, 0644); if (fd >= 0) close(fd);
            }
            int main(int c, char **v) {
                if (c < 3) return 2;
                int fd = open(v[1], O_WRONLY | O_APPEND); if (fd < 0) return 3;
                mark(v[2], "opened");
                char go[4096]; snprintf(go, sizeof go, "%s/go", v[2]);
                for (int i = 0; i < 1200 && access(go, F_OK) != 0; i++) usleep(100000);
                if (write(fd, "late\\n", 5) != 5) return 4;
                mark(v[2], "written");
                sleep(60);
                return 0;
            }
            """.write(to: source, atomically: true, encoding: .utf8)
        var environment = ["PATH": "/usr/bin:/bin"]
        environment["DEVELOPER_DIR"] = ProcessInfo.processInfo.environment["DEVELOPER_DIR"]
        let ran = try await runTool("/usr/bin/cc", ["-o", binary.path, source.path], environment: environment, timeout: 120)
        try #require(ran.status == 0, "cc: \(ran.stderr)")
        return binary
    }

    /// A sleep(1) of our own, built into `directory`: not a platform
    /// binary, so `ps -E` shows its environment (HOME), as for Tankard.
    private func buildSleeper(in directory: URL) async throws -> URL {
        let source = directory.appendingPathComponent("sleeper.c")
        let binary = directory.appendingPathComponent("sleeper")
        try "#include <stdlib.h>\n#include <unistd.h>\nint main(int c, char **v) { sleep(c > 1 ? atoi(v[1]) : 60); return 0; }\n"
            .write(to: source, atomically: true, encoding: .utf8)
        var environment = ["PATH": "/usr/bin:/bin"]
        environment["DEVELOPER_DIR"] = ProcessInfo.processInfo.environment["DEVELOPER_DIR"]
        let ran = try await runTool("/usr/bin/cc", ["-o", binary.path, source.path], environment: environment, timeout: 120)
        try #require(ran.status == 0, "cc: \(ran.stderr)")
        return binary
    }

    private func processTable() async -> String {
        (try? await runTool("/bin/ps", ["-axww", "-o", "pid=", "-o", "comm="], environment: ["PATH": "/usr/bin:/bin"]))?.stdout ?? ""
    }

    /// The path launch-check said it kept its copy in.
    private func keptCopy(_ stderr: String) -> URL? {
        guard let r = stderr.range(of: "The copy from before the check is in ") else { return nil }
        let path = stderr[r.upperBound...].prefix { $0 != "\n" }
        return URL(fileURLWithPath: String(path))
    }

    private func read(_ url: URL) -> String? { try? String(contentsOf: url, encoding: .utf8) }

    /// Folders the check set aside next to the cache folder (while it put
    /// it back) and left there.
    private func heldFolders(_ f: Fixture) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: f.cache.deletingLastPathComponent().path)
            .filter { $0.hasPrefix(".tankard-launch-check.held.") }
    }

    private func alive(_ pid: Int32) -> Bool { kill(pid, 0) == 0 }

    /// A sleeper of our own, built into `directory`, for another Tankard
    /// that a shell (the stub app, a hook) starts and the test never
    /// signals (round 9: `ps` and then SIGKILL could reach a reused pid).
    /// It sleeps up to argv[1] seconds in 0.1s pieces and exits by itself,
    /// 0, as soon as `$STUB_MARK/stop-other` exists or the mark folder is
    /// gone (the test's folder removed). `stopOthers` makes that file.
    private func buildStoppableSleeper(in directory: URL) async throws -> URL {
        let source = directory.appendingPathComponent("stoppable.c")
        let binary = directory.appendingPathComponent("stoppable-\(UUID().uuidString)")
        try """
            #include <stdio.h>
            #include <stdlib.h>
            #include <unistd.h>
            int main(int c, char **v) {
                const char *mark = getenv("STUB_MARK");
                if (!mark) return 2;
                char stop[4096]; snprintf(stop, sizeof stop, "%s/stop-other", mark);
                int tenths = (c > 1 ? atoi(v[1]) : 60) * 10;
                for (int i = 0; i < tenths; i++) {
                    if (access(stop, F_OK) == 0 || access(mark, F_OK) != 0) return 0;
                    usleep(100000);
                }
                return 0;
            }
            """.write(to: source, atomically: true, encoding: .utf8)
        var environment = ["PATH": "/usr/bin:/bin"]
        environment["DEVELOPER_DIR"] = ProcessInfo.processInfo.environment["DEVELOPER_DIR"]
        let ran = try await runTool("/usr/bin/cc", ["-o", binary.path, source.path], environment: environment, timeout: 120)
        try #require(ran.status == 0, "cc: \(ran.stderr)")
        return binary
    }

    /// Tells every stoppable sleeper of this fixture to exit (no signal),
    /// and returns only once the one it started (its pid in the mark
    /// folder's `otherpid`) is gone, so it can't overlap the next test.
    /// (Round 4's local pass: it was still exiting when the next test's
    /// check listed it, its HOME could no longer be read, and the check,
    /// failing closed as it should, took it for a Tankard sharing that
    /// test's cache.) Gone: kill(pid, 0) says no such process (ESRCH), or
    /// one that is not ours (EPERM: the pid was reused by another user).
    /// Nothing is ever sent to it. Not gone within 10s fails the test.
    private func stopOthers(_ f: Fixture) {
        try? Data().write(to: f.mark.appendingPathComponent("stop-other"))
        guard let text = read(f.mark.appendingPathComponent("otherpid")),
              let pid = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)), pid > 0 else { return }
        let gone = { kill(pid, 0) != 0 && (errno == ESRCH || errno == EPERM) }
        let until = Date().addingTimeInterval(10)
        while !gone() && Date() < until { usleep(20_000) }
        if !gone() {
            Issue.record("the other Tankard's sleeper (pid \(pid)) was still running 10s after it was told to stop")
        }
    }

    /// The device:inode of the folder at `url` (not following a link), as
    /// launch-check passes it to the helper's holders.
    private func folderID(_ url: URL) throws -> String {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { throw CocoaError(.fileReadNoSuchFile) }
        return "\(UInt32(bitPattern: st.st_dev)):\(st.st_ino)"
    }

    @Test func anExistingCacheIsPutBackAsItWas() async throws {
        let f = try makeFixture()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        try FileManager.default.createDirectory(at: f.cache, withIntermediateDirectories: true)
        let original = #"{"written":"before the check"}"#
        try original.write(to: f.cache.appendingPathComponent("status.json"), atomically: true, encoding: .utf8)
        try "keep".write(to: f.cache.appendingPathComponent("build-times.json"), atomically: true, encoding: .utf8)

        let ran = try await launchCheck(f)
        #expect(ran.status == 0, "\(ran.stdout)\n\(ran.stderr)")
        #expect(ran.stdout.contains("launch-check: run 1/1 OK"))
        // The launch read the real cache, as a user's does...
        #expect(read(f.mark.appendingPathComponent("seen"))?.trimmingCharacters(in: .whitespacesAndNewlines) == original)
        // ...and what it wrote is gone again.
        #expect(read(f.cache.appendingPathComponent("status.json")) == original)
        #expect(read(f.cache.appendingPathComponent("build-times.json")) == "keep")
        #expect(!FileManager.default.fileExists(atPath: f.cache.appendingPathComponent("insights.json").path))
        // Same switches as before: no TANKARD_*, no background brew update.
        let env = read(f.mark.appendingPathComponent("env")) ?? ""
        #expect(env.contains("HOMEBREW_NO_AUTO_UPDATE=1"))
        #expect(!env.contains("TANKARD_"))
        let pid = try #require(Int32(read(f.mark.appendingPathComponent("pid"))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""))
        #expect(!alive(pid))
        // Quit, asked of this pid, ended it; nothing was signalled after.
        #expect(read(f.mark.appendingPathComponent("osascript"))?.contains("runningApplicationWithProcessIdentifier(\(pid))") == true)
        #expect(signals(f) == ["quit"])
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: f.directory.path)
            .filter { $0.hasPrefix("tankard-launch-check.") }
        #expect(leftovers.isEmpty)
    }

    @Test func noCacheBeforeMeansNoCacheAfter() async throws {
        let f = try makeFixture()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        let ran = try await launchCheck(f)
        #expect(ran.status == 0, "\(ran.stdout)\n\(ran.stderr)")
        #expect(read(f.mark.appendingPathComponent("seen"))?.trimmingCharacters(in: .whitespacesAndNewlines) == "none")
        #expect(!FileManager.default.fileExists(atPath: f.cache.path))
        #expect(try f.workFolders().isEmpty)
    }

    /// 0.9.4 review (round 2): with no cache folder before, the check makes
    /// the folder the app then writes into, and removes only that one. A
    /// folder put in its place during the check (another Tankard's, say)
    /// keeps everything, and the check fails saying so.
    @Test func aReplacedCacheFolderIsLeftAloneWhenThereWasNoneBefore() async throws {
        let f = try makeFixture(mode: "replace")
        defer { try? FileManager.default.removeItem(at: f.directory) }
        let ran = try await launchCheck(f)
        #expect(ran.status == 1, "\(ran.stdout)\n\(ran.stderr)")
        #expect(ran.stdout.contains("launch-check: run 1/1 OK"))
        #expect(ran.stderr.contains("did not remove \(f.cache.path): there was none before the check"))
        #expect(ran.stderr.contains("nothing in it was deleted"))
        #expect(read(f.mark.appendingPathComponent("seen"))?.trimmingCharacters(in: .whitespacesAndNewlines) == "none")
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.cache.path) == ["mine.txt"])
        #expect(read(f.cache.appendingPathComponent("mine.txt")) == "replacement\n")
        // The folder the check made (moved aside by the stub) is not
        // followed either: what the launch wrote in it is still there.
        let moved = URL(fileURLWithPath: f.cache.path + ".moved")
        #expect(read(moved.appendingPathComponent("status.json"))?.contains("by the launch") == true)
        #expect(try f.workFolders().isEmpty)
    }

    /// The same with a link put where the made folder was: the link and
    /// the folder it points at are left as they are.
    @Test func aLinkInPlaceOfTheMadeCacheFolderIsLeftAlone() async throws {
        let f = try makeFixture(mode: "retarget")
        defer { try? FileManager.default.removeItem(at: f.directory) }
        try FileManager.default.createDirectory(at: f.other, withIntermediateDirectories: true)
        try "theirs".write(to: f.other.appendingPathComponent("status.json"), atomically: true, encoding: .utf8)
        let ran = try await launchCheck(f)
        #expect(ran.status == 1, "\(ran.stdout)\n\(ran.stderr)")
        #expect(ran.stderr.contains("did not remove \(f.cache.path)"))
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: f.cache.path) == f.other.path)
        #expect(read(f.other.appendingPathComponent("status.json")) == "theirs")
    }

    /// 0.9.4 review (round 2): a relative TMPDIR. The copy's path is made
    /// absolute before the restore works from inside the cache folder;
    /// before, `$WORK/cache` was then looked up there, the restore failed,
    /// and the cache was left empty.
    @Test func aRelativeTmpdirStillPutsTheCacheBack() async throws {
        let f = try makeFixture()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        try FileManager.default.createDirectory(at: f.cache, withIntermediateDirectories: true)
        let original = #"{"written":"before the check"}"#
        try original.write(to: f.cache.appendingPathComponent("status.json"), atomically: true, encoding: .utf8)
        // f.directory, relative to the repo root (where launch-check runs).
        let root = repoRoot.resolvingSymlinksInPath().pathComponents.dropFirst()
        let relative = String(repeating: "../", count: root.count) + String(f.directory.path.dropFirst()) + "/"
        #expect(!relative.hasPrefix("/"))
        var environment = f.environment
        environment["TMPDIR"] = relative
        let ran = try await runTool("/bin/bash", ["Scripts/launch-check.sh", "--app", f.app.path, "--runs", "1", "--seconds", "1"],
                                    environment: environment, timeout: 90)
        #expect(ran.status == 0, "\(ran.stdout)\n\(ran.stderr)")
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.cache.path) == ["status.json"])
        #expect(read(f.cache.appendingPathComponent("status.json")) == original)
        #expect(try f.workFolders().isEmpty)
    }

    /// 0.9.4 review (round 2): an app that exits abnormally when told to
    /// quit fails the run, even with no crash report.
    @Test func anAbnormalExitWhenToldToQuitFailsTheCheck() async throws {
        let f = try makeFixture(mode: "abnormal-quit")
        defer { try? FileManager.default.removeItem(at: f.directory) }
        let ran = try await launchCheck(f)
        #expect(ran.status == 1, "\(ran.stdout)\n\(ran.stderr)")
        #expect(!ran.stdout.contains("OK"))
        #expect(ran.stderr.contains("launch-check: run 1/1 FAILED (running, then exited 6 when told to quit)"))
        #expect(!FileManager.default.fileExists(atPath: f.reports.path))
        #expect(signals(f) == ["quit"])
        #expect(!FileManager.default.fileExists(atPath: f.cache.path))
        #expect(try f.workFolders().isEmpty)
    }

    /// An app that does not take the Quit is stopped by the fallback
    /// SIGTERM, and that counts as a normal stop (the script's own signal).
    @Test func anAppThatIgnoresQuitIsStoppedBySIGTERMAndPasses() async throws {
        let f = try makeFixture(mode: "ignore-quit")
        defer { try? FileManager.default.removeItem(at: f.directory) }
        let ran = try await launchCheck(f)
        #expect(ran.status == 0, "\(ran.stdout)\n\(ran.stderr)")
        #expect(ran.stdout.contains("launch-check: run 1/1 OK"))
        let pid = try #require(read(f.mark.appendingPathComponent("pid"))?.trimmingCharacters(in: .whitespacesAndNewlines))
        #expect(read(f.mark.appendingPathComponent("osascript"))?.contains("runningApplicationWithProcessIdentifier(\(pid))") == true)
        #expect(signals(f) == ["term"])
        #expect(ran.stderr.contains("was still up 5s after the Quit; sent it SIGTERM"))
        #expect(!ran.stderr.contains("SIGKILL"))
        #expect(!FileManager.default.fileExists(atPath: f.cache.path))
    }

    /// 0.9.4 review (round 3): an osascript that stalls (and takes no
    /// notice of its alarm or of SIGTERM) can't hold the check. It is
    /// stopped after 12s at most, and the fallback SIGTERM then stops the
    /// app. Before, the Quit ran unbounded, ahead of the fallback, and the
    /// check waited out the whole 60s stall.
    @Test func aStalledQuitDoesNotHangTheCheckAndTheFallbackRuns() async throws {
        let f = try makeFixture(mode: "stall-quit")
        defer { try? FileManager.default.removeItem(at: f.directory) }
        let start = Date()
        let ran = try await launchCheck(f)
        let elapsed = Date().timeIntervalSince(start)
        #expect(ran.status == 0, "\(ran.stdout)\n\(ran.stderr)")
        #expect(ran.stdout.contains("launch-check: run 1/1 OK"))
        // 1s up, 12s for the osascript, 5s for the app, SIGTERM, 3s for a
        // crash report: well under the stall's 60s.
        #expect(elapsed < 40, "took \(elapsed)s")
        #expect(ran.stderr.contains("the Quit's osascript did not finish within 10s; it was stopped"))
        #expect(ran.stderr.contains("was still up 5s after the Quit; sent it SIGTERM"))
        #expect(signals(f) == ["term"])
        let osa = try #require(Int32(read(f.mark.appendingPathComponent("osapid"))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""))
        #expect(!alive(osa))
        #expect(!FileManager.default.fileExists(atPath: f.cache.path))
        #expect(try f.workFolders().isEmpty)
    }

    /// 0.9.4 review (round 3): the app exits on its own while the Quit's
    /// osascript is still running (the instant the old `jobs -rp` check
    /// could miss). Its pid stays reserved, a zombie not yet reaped, until
    /// the check has decided to send it nothing more; it is then reaped
    /// with no SIGTERM or SIGKILL, and the run counts as a normal quit.
    @Test func anAppThatExitsDuringTheQuitIsReapedAndNeverSignalled() async throws {
        let f = try makeFixture(mode: "exit-unasked")
        defer { try? FileManager.default.removeItem(at: f.directory) }
        let ran = try await launchCheck(f)
        #expect(ran.status == 0, "\(ran.stdout)\n\(ran.stderr)")
        #expect(ran.stdout.contains("launch-check: run 1/1 OK"))
        #expect(read(f.mark.appendingPathComponent("exited")) == "self\n")
        // Half a second after it exited, its pid was still its own: a
        // zombie, not reaped while the Quit was under way.
        let state = read(f.mark.appendingPathComponent("state"))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        #expect(state.hasPrefix("Z"), "process state: '\(state)'")
        #expect(!ran.stderr.contains("SIGTERM"))
        #expect(!ran.stderr.contains("SIGKILL"))
        #expect(signals(f).isEmpty)
        let pid = try #require(Int32(read(f.mark.appendingPathComponent("pid"))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""))
        #expect(!alive(pid))
        #expect(!FileManager.default.fileExists(atPath: f.cache.path))
    }

    /// 0.9.4 review (round 3): only the helper signals the app, and only
    /// while it has not reaped it. The script itself has no `kill` and
    /// no `jobs`, and runs no osascript.
    @Test func theScriptLeavesEverySignalToTheSupervisor() throws {
        let text = try String(contentsOf: repoRoot.appendingPathComponent("Scripts/launch-check.sh"), encoding: .utf8)
        let code = text.split(separator: "\n").map(String.init).filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("#") }
        #expect(code.filter { $0.range(of: #"(^|[\s;&|(])(kill|jobs|osascript)(\s|$)"#, options: .regularExpression) != nil }.isEmpty)
        #expect(text.contains(#"/usr/bin/perl "$HELPER" supervise "$WORK/result" "$WORK/stop""#))
    }

    /// The helper's scripts pass perl's own syntax check.
    @Test func helperPassesPerlSyntaxCheck() async throws {
        let ran = try await runTool("/usr/bin/perl", ["-c", "Scripts/launch-check-helper.pl"], environment: ["PATH": "/usr/bin:/bin"])
        #expect(ran.status == 0, "\(ran.stderr)")
    }

    /// 0.9.4 review (round 3): every build of Tankard shares the cache
    /// folder, so another build running (not only this app) stops the
    /// check before the cache is copied or anything is launched, and that
    /// process is left alone.
    @Test func anotherTankardBuildRunningStopsTheCheck() async throws {
        let f = try makeFixture()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        try FileManager.default.createDirectory(at: f.cache, withIntermediateDirectories: true)
        let original = #"{"written":"before the check"}"#
        try original.write(to: f.cache.appendingPathComponent("status.json"), atomically: true, encoding: .utf8)
        let other = try await startSleeper(at: f.otherTankard, home: f.home, target: try await buildSleeper(in: f.directory))
        defer { killNow(other) }
        #expect(other.isRunning)

        let ran = try await launchCheck(f, timeout: 30)
        #expect(ran.status == 1, "\(ran.stdout)\n\(ran.stderr)")
        #expect(ran.stderr.contains("launch-check.sh: another Tankard is running (pid \(other.processIdentifier) \(f.otherTankard.path))"))
        #expect(!FileManager.default.fileExists(atPath: f.mark.appendingPathComponent("pid").path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.cache.path) == ["status.json"])
        #expect(read(f.cache.appendingPathComponent("status.json")) == original)
        #expect(try f.workFolders().isEmpty)
        #expect(other.isRunning)
        await stop(other)
    }

    /// The same for a `swift run TankardApp` build (`.build/…/TankardApp`,
    /// not in a bundle): same bundle id, same cache folder.
    @Test func aSwiftRunBuildRunningStopsTheCheck() async throws {
        let f = try makeFixture()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        let path = f.directory.appendingPathComponent("pkg/.build/debug/TankardApp")
        let other = try await startSleeper(at: path, home: f.home, target: try await buildSleeper(in: f.directory))
        defer { killNow(other) }

        let ran = try await launchCheck(f, timeout: 30)
        #expect(ran.status == 1, "\(ran.stdout)\n\(ran.stderr)")
        #expect(ran.stderr.contains("launch-check.sh: another Tankard is running (pid \(other.processIdentifier) \(path.path))"))
        #expect(!FileManager.default.fileExists(atPath: f.mark.appendingPathComponent("pid").path))
        #expect(!FileManager.default.fileExists(atPath: f.cache.path))
        #expect(try f.workFolders().isEmpty)
        #expect(other.isRunning)
        await stop(other)
    }

    /// A Tankard of another HOME (the Mac's own, while a test runs under a
    /// throwaway one) has its own cache folder: it does not stop the check,
    /// and is left alone.
    @Test func aTankardOfAnotherHomeDoesNotStopTheCheck() async throws {
        let f = try makeFixture()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        let elsewhere = f.directory.appendingPathComponent("elsewhere-home")
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        let other = try await startSleeper(at: f.otherTankard, home: elsewhere, target: try await buildSleeper(in: f.directory))
        defer { killNow(other) }

        let ran = try await launchCheck(f)
        #expect(ran.status == 0, "\(ran.stdout)\n\(ran.stderr)")
        #expect(ran.stdout.contains("launch-check: run 1/1 OK"))
        #expect(other.isRunning)
        await stop(other)
    }

    /// One whose environment can't be read may share the cache, so it
    /// counts. Injected, so it does not depend on what this Mac's `ps`
    /// shows for a platform binary (on PR #12's CI a link to /bin/sleep was
    /// never seen as a Tankard, and the check passed): a wrapped `ps`
    /// (`LAUNCH_CHECK_TEST_PS`) lists a sleeper of our own, whose HOME is
    /// another one, as another build's Tankard, and gives no environment
    /// for it. Its HOME, if read, would have left it out.
    @Test func aTankardWhoseHomeCantBeReadStopsTheCheck() async throws {
        let f = try makeFixture()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        let elsewhere = f.directory.appendingPathComponent("elsewhere-home")
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        var environment = ProcessInfo.processInfo.environment
        environment["HOME"] = elsewhere.path
        let other = try OwnedChild.spawn(try await buildSleeper(in: f.directory).path, ["60"], environment: environment)
        defer { killNow(other) }
        let ps = f.directory.appendingPathComponent("ps")
        try writeScript("""
            #!/bin/sh
            # The environment read (`-E … -p PID …`): the sleeper's
            # command line, without any HOME=.
            case " $* " in
                *" -E "*" -p $STUB_FAKE_PID "*) echo "$STUB_FAKE_COMM 60"; exit 0 ;;
            esac
            out=$(/bin/ps "$@") || exit $?
            printf '%s\\n' "$out" | awk -v p="$STUB_FAKE_PID" -v c="$STUB_FAKE_COMM" '$1 == p { print $1, $2, c; next } { print }'
            """, to: ps)
        let extra = ["LAUNCH_CHECK_TEST_PS": ps.path, "STUB_FAKE_PID": String(other.processIdentifier),
                     "STUB_FAKE_COMM": f.otherTankard.path]

        let ran = try await launchCheck(f, timeout: 30, testHooks: true, extra: extra)
        #expect(ran.status == 1, "\(ran.stdout)\n\(ran.stderr)")
        #expect(ran.stderr.contains("launch-check.sh: another Tankard is running (pid \(other.processIdentifier) \(f.otherTankard.path))"))
        #expect(!FileManager.default.fileExists(atPath: f.mark.appendingPathComponent("pid").path))
        #expect(other.isRunning)
        await stop(other)
    }

    /// The same sleeper, listed the same way, but with its HOME readable
    /// and another one: left out, so the check runs. (The wrapped `ps` is
    /// what the test above relies on; this shows it changes only the
    /// environment read.)
    @Test func theWrappedProcessListingStillReadsAHome() async throws {
        let f = try makeFixture()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        let elsewhere = f.directory.appendingPathComponent("elsewhere-home")
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        let ps = f.directory.appendingPathComponent("ps")
        try writeScript("""
            #!/bin/sh
            case " $* " in
                *" -E "*" -p $STUB_FAKE_PID "*) echo "$STUB_FAKE_COMM 60 HOME=$STUB_FAKE_HOME PATH=/bin"; exit 0 ;;
            esac
            out=$(/bin/ps "$@") || exit $?
            printf '%s\\n' "$out" | awk -v p="$STUB_FAKE_PID" -v c="$STUB_FAKE_COMM" '$1 == p { print $1, $2, c; next } { print }'
            """, to: ps)
        let other = try OwnedChild.spawn(try await buildSleeper(in: f.directory).path, ["60"])
        defer { killNow(other) }
        let extra = ["LAUNCH_CHECK_TEST_PS": ps.path, "STUB_FAKE_PID": String(other.processIdentifier),
                     "STUB_FAKE_COMM": f.otherTankard.path, "STUB_FAKE_HOME": elsewhere.path]

        let ran = try await launchCheck(f, testHooks: true, extra: extra)
        #expect(ran.status == 0, "\(ran.stdout)\n\(ran.stderr)")
        #expect(ran.stdout.contains("launch-check: run 1/1 OK"))
        #expect(other.isRunning)
        await stop(other)
    }

    /// 0.9.4 review (round 3): another Tankard that starts during the check
    /// writes into the same folder, so nothing in it is deleted at the end:
    /// the check fails, saying so, and keeps the copy.
    @Test func aTankardStartedDuringTheCheckKeepsTheCacheAndTheCopy() async throws {
        let f = try makeFixture(mode: "start-other")
        defer { try? FileManager.default.removeItem(at: f.directory) }
        try FileManager.default.createDirectory(at: f.otherTankard.deletingLastPathComponent(), withIntermediateDirectories: true)
        // A copy of a sleeper that exits on its own once told (stopOthers),
        // so the test never signals a pid it does not own.
        try FileManager.default.copyItem(at: try await buildStoppableSleeper(in: f.directory), to: f.otherTankard)
        defer { stopOthers(f) }
        try FileManager.default.createDirectory(at: f.cache, withIntermediateDirectories: true)
        let original = #"{"written":"before the check"}"#
        try original.write(to: f.cache.appendingPathComponent("status.json"), atomically: true, encoding: .utf8)

        let ran = try await launchCheck(f)
        let otherPid = Int32(read(f.mark.appendingPathComponent("otherpid"))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
        #expect(ran.status == 1, "\(ran.stdout)\n\(ran.stderr)")
        #expect(ran.stdout.contains("launch-check: run 1/1 OK"))
        #expect(ran.stderr.contains("did not put back \(f.cache.path): another Tankard is running"))
        #expect(ran.stderr.contains("nothing in it was deleted"))
        let otherRunning = try #require(otherPid)
        #expect(alive(otherRunning))
        // What the launch wrote is still there; the copy has what was before.
        #expect(read(f.cache.appendingPathComponent("status.json"))?.contains("by the launch") == true)
        let copy = try #require(keptCopy(ran.stderr))
        #expect(read(copy.appendingPathComponent("status.json")) == original)
    }

    /// 0.9.4 review (round 4): a Tankard that starts after the last look
    /// for one writes into the same folder; nothing it wrote is deleted.
    /// The hook starts it (another build, a sleeper of our own) right after
    /// that look, and it writes first. The check fails, saying nothing was
    /// deleted, keeps the copy, and leaves the folder with what the launch
    /// and the other Tankard wrote.
    @Test func aTankardStartedAfterTheLastLookKeepsItsWritesAndTheCopy() async throws {
        let f = try makeFixture()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        let sleeper = try await buildStoppableSleeper(in: f.directory)
        try FileManager.default.createDirectory(at: f.otherTankard.deletingLastPathComponent(), withIntermediateDirectories: true)
        // A copy, not a link, so `ps` shows the Tankard path; it exits on
        // its own once told (stopOthers), so the test signals no pid.
        try FileManager.default.copyItem(at: sleeper, to: f.otherTankard)
        defer { stopOthers(f) }
        try FileManager.default.createDirectory(at: f.cache, withIntermediateDirectories: true)
        let original = #"{"written":"before the check"}"#
        try original.write(to: f.cache.appendingPathComponent("status.json"), atomically: true, encoding: .utf8)
        // Not done until `ps` shows that pid with that path (bounded), so
        // the next listing must see it.
        let hook = try cleanupHook(f, at: "after-scan", """
            echo 'written by the other Tankard' > "$c/other-writer.json"
            "$STUB_OTHER_TANKARD" 30 </dev/null >/dev/null 2>&1 &
            o=$!
            echo $o > "$STUB_MARK/otherpid"
            i=0; while [ "$(/bin/ps -p $o -o comm= 2>/dev/null)" != "$STUB_OTHER_TANKARD" ] && [ $i -lt 50 ]; do /bin/sleep 0.1; i=$((i+1)); done
            """)

        let ran = try await launchCheck(f, testHooks: true, extra: hook)
        let otherPid = Int32(read(f.mark.appendingPathComponent("otherpid"))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
        #expect(read(f.mark.appendingPathComponent("hook"))?.hasPrefix("after-exit\nafter-scan\n") == true)
        #expect(otherPid != nil)
        #expect(ran.status == 1, "\(ran.stdout)\n\(ran.stderr)")
        #expect(ran.stdout.contains("launch-check: run 1/1 OK"))
        // Seen running (that pid, that path), not only through the change
        // it made to the folder.
        #expect(ran.stderr.contains("did not put back \(f.cache.path): another Tankard is running (pid \(otherPid ?? -1) \(f.otherTankard.path))"))
        #expect(ran.stderr.contains("nothing in it was deleted"))
        #expect(read(f.cache.appendingPathComponent("other-writer.json")) == "written by the other Tankard\n")
        #expect(read(f.cache.appendingPathComponent("status.json"))?.contains("by the launch") == true)
        #expect(FileManager.default.fileExists(atPath: f.cache.appendingPathComponent("insights.json").path))
        let copy = try #require(keptCopy(ran.stderr))
        #expect(read(copy.appendingPathComponent("status.json")) == original)
        #expect(try heldFolders(f).isEmpty)
    }

    /// 0.9.4 review (round 4): a Tankard that writes and exits after the
    /// last look (none is running by the cleanup) still leaves what it
    /// wrote: the folder changed after the launched app was gone, so
    /// nothing in it is deleted, the check fails, and the copy is kept.
    @Test func aTankardThatWroteAndExitedAfterTheLastLookKeepsItsWrites() async throws {
        let f = try makeFixture()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        try FileManager.default.createDirectory(at: f.cache, withIntermediateDirectories: true)
        let original = #"{"written":"before the check"}"#
        try original.write(to: f.cache.appendingPathComponent("status.json"), atomically: true, encoding: .utf8)
        let hook = try cleanupHook(f, at: "after-scan", """
            echo 'written by the other Tankard' > "$c/other-writer.json"
            """)

        let ran = try await launchCheck(f, testHooks: true, extra: hook)
        #expect(read(f.mark.appendingPathComponent("hook"))?.hasPrefix("after-exit\nafter-scan\n") == true)
        #expect(ran.status == 1, "\(ran.stdout)\n\(ran.stderr)")
        #expect(ran.stdout.contains("launch-check: run 1/1 OK"))
        #expect(ran.stderr.contains("did not put back \(f.cache.path): another Tankard"))
        #expect(ran.stderr.contains("nothing in it was deleted"))
        #expect(read(f.cache.appendingPathComponent("other-writer.json")) == "written by the other Tankard\n")
        #expect(read(f.cache.appendingPathComponent("status.json"))?.contains("by the launch") == true)
        let copy = try #require(keptCopy(ran.stderr))
        #expect(read(copy.appendingPathComponent("status.json")) == original)
        #expect(try heldFolders(f).isEmpty)
    }

    /// The same with no cache folder before the check: the folder the
    /// check made is not removed once another Tankard wrote into it.
    @Test func aTankardThatWroteAndExitedKeepsTheMadeFolder() async throws {
        let f = try makeFixture()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        let hook = try cleanupHook(f, at: "after-scan", """
            echo 'written by the other Tankard' > "$c/other-writer.json"
            """)

        let ran = try await launchCheck(f, testHooks: true, extra: hook)
        #expect(read(f.mark.appendingPathComponent("hook"))?.hasPrefix("after-exit\nafter-scan\n") == true)
        #expect(ran.status == 1, "\(ran.stdout)\n\(ran.stderr)")
        #expect(ran.stderr.contains("did not remove \(f.cache.path): another Tankard"))
        #expect(ran.stderr.contains("nothing in it was deleted"))
        #expect(read(f.cache.appendingPathComponent("other-writer.json")) == "written by the other Tankard\n")
        #expect(read(f.cache.appendingPathComponent("status.json"))?.contains("by the launch") == true)
        #expect(try heldFolders(f).isEmpty)
    }

    /// 0.9.4 review (round 4): right before the folder is emptied, it has
    /// already been moved aside, so a Tankard starting then makes a new
    /// folder at the cache path instead of writing into the one being put
    /// back. That new folder is left as it is (nothing in it deleted), the
    /// check fails and says where the checked folder is, and the copy is
    /// kept.
    @Test func aFolderMadeAtTheCachePathDuringTheCleanupIsLeftAlone() async throws {
        let f = try makeFixture()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        try FileManager.default.createDirectory(at: f.cache, withIntermediateDirectories: true)
        let original = #"{"written":"before the check"}"#
        try original.write(to: f.cache.appendingPathComponent("status.json"), atomically: true, encoding: .utf8)
        let hook = try cleanupHook(f, at: "before-delete", """
            mkdir -p "$c" && echo 'written by the other Tankard' > "$c/other-writer.json"
            """)

        let ran = try await launchCheck(f, testHooks: true, extra: hook)
        #expect(read(f.mark.appendingPathComponent("hook")) == "after-exit\nafter-scan\nbefore-delete\nafter-empty\n")
        #expect(ran.status == 1, "\(ran.stdout)\n\(ran.stderr)")
        #expect(ran.stderr.contains("did not put back \(f.cache.path): another folder"))
        // 0.9.7 (Sol r11 MUST 2): the hook makes the folder after the
        // emptying started, so the message says what was done instead of
        // "nothing in it was deleted" (which was untrue here).
        #expect(ran.stderr.contains("the checked folder was emptied and refilled from the copy before the collision was found"))
        #expect(!ran.stderr.contains("nothing in it was deleted"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.cache.path) == ["other-writer.json"])
        #expect(read(f.cache.appendingPathComponent("other-writer.json")) == "written by the other Tankard\n")
        // The checked folder, put back as it was, is next to it.
        let held = try heldFolders(f)
        #expect(held.count == 1)
        if let name = held.first {
            let folder = f.cache.deletingLastPathComponent().appendingPathComponent(name)
            // (Its physical path: /private/var/… for /var/….)
            #expect(ran.stderr.contains("The checked folder is in /") && ran.stderr.contains("/\(name). "))
            #expect(read(folder.appendingPathComponent("status.json")) == original)
        }
        let copy = try #require(keptCopy(ran.stderr))
        #expect(read(copy.appendingPathComponent("status.json")) == original)
    }

    /// With no other Tankard, the hook runs at both points and the cache is
    /// put back as it was, with nothing set aside left behind.
    @Test func theCleanupHookRunsAtBothPointsAndChangesNothing() async throws {
        let f = try makeFixture()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        try FileManager.default.createDirectory(at: f.cache, withIntermediateDirectories: true)
        let original = #"{"written":"before the check"}"#
        try original.write(to: f.cache.appendingPathComponent("status.json"), atomically: true, encoding: .utf8)
        let hook = try cleanupHook(f, at: "none", ":")

        let ran = try await launchCheck(f, testHooks: true, extra: hook)
        #expect(ran.status == 0, "\(ran.stdout)\n\(ran.stderr)")
        #expect(read(f.mark.appendingPathComponent("hook")) == "after-exit\nafter-scan\nbefore-delete\nafter-empty\n")
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.cache.path) == ["status.json"])
        #expect(read(f.cache.appendingPathComponent("status.json")) == original)
        #expect(try heldFolders(f).isEmpty)
        #expect(try f.workFolders().isEmpty)
    }

    /// 0.9.4 review (round 6): the test hooks do nothing unless the check
    /// is run with `--test-hooks` (release.sh never passes it). Here both
    /// are in the environment, with the helper's own allow variable too,
    /// as if leaked into a release run: the wrapped `ps` would list a
    /// sleeper of another HOME as a Tankard whose HOME can't be read (which
    /// stops the check), and the hook would write into the folder after
    /// the last look (which keeps the folder and fails the check). Without
    /// the flag neither runs: the real `ps` is used, the sleeper is left
    /// out, the cache is put back as it was, and the check passes, as with
    /// none of them set. The launched app never sees them either.
    @Test func theTestHooksAreInertWithoutTheFlag() async throws {
        let f = try makeFixture()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        let elsewhere = f.directory.appendingPathComponent("elsewhere-home")
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        let other = try await startSleeper(at: f.otherTankard, home: elsewhere, target: try await buildSleeper(in: f.directory))
        defer { killNow(other) }
        try FileManager.default.createDirectory(at: f.cache, withIntermediateDirectories: true)
        let original = #"{"written":"before the check"}"#
        try original.write(to: f.cache.appendingPathComponent("status.json"), atomically: true, encoding: .utf8)
        let ps = f.directory.appendingPathComponent("ps")
        try writeScript("""
            #!/bin/sh
            echo "$*" >> "$STUB_MARK/ps"
            case " $* " in
                *" -E "*" -p $STUB_FAKE_PID "*) echo "$STUB_FAKE_COMM 60"; exit 0 ;;
            esac
            exec /bin/ps "$@"
            """, to: ps)
        var extra = try cleanupHook(f, at: "after-scan", """
            echo 'written by the hook' > "$c/other-writer.json"
            """)
        extra["LAUNCH_CHECK_TEST_PS"] = ps.path
        extra["LAUNCH_CHECK_TEST_HOOKS_ALLOWED"] = "1"
        // Round 9: the helper's own hook too (it would empty the folder).
        extra.merge(try helperHook(f, """
            *) rm -rf "$2"/* ;;
            """)) { $1 }
        extra["STUB_FAKE_PID"] = String(other.processIdentifier)
        extra["STUB_FAKE_COMM"] = f.otherTankard.path

        let ran = try await launchCheck(f, extra: extra)
        #expect(ran.status == 0, "\(ran.stdout)\n\(ran.stderr)")
        #expect(ran.stdout.contains("launch-check: run 1/1 OK"))
        #expect(!FileManager.default.fileExists(atPath: f.mark.appendingPathComponent("ps").path))
        #expect(!FileManager.default.fileExists(atPath: f.mark.appendingPathComponent("hook").path))
        #expect(helperHookCalls(f) == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.cache.path) == ["status.json"])
        #expect(read(f.cache.appendingPathComponent("status.json")) == original)
        #expect(try heldFolders(f).isEmpty)
        #expect(try f.workFolders().isEmpty)
        #expect(read(f.mark.appendingPathComponent("env"))?.contains("LAUNCH_CHECK_TEST") == false)
        #expect(other.isRunning)
        await stop(other)
    }

    /// The same with no cache folder before the check and only the hook
    /// set: the folder made for the check is removed, the hook never runs.
    @Test func theCleanupHookAloneIsInertWithoutTheFlag() async throws {
        let f = try makeFixture()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        let hook = try cleanupHook(f, at: "after-scan", """
            echo 'written by the hook' > "$c/other-writer.json"
            """)

        let ran = try await launchCheck(f, extra: hook)
        #expect(ran.status == 0, "\(ran.stdout)\n\(ran.stderr)")
        #expect(!FileManager.default.fileExists(atPath: f.mark.appendingPathComponent("hook").path))
        #expect(!FileManager.default.fileExists(atPath: f.cache.path))
        #expect(try heldFolders(f).isEmpty)
        #expect(try f.workFolders().isEmpty)
    }

    /// The helper, run on its own, takes `LAUNCH_CHECK_TEST_PS` only when
    /// launch-check (with `--test-hooks`) has allowed it; the hook variable
    /// alone does nothing.
    @Test func theHelperUsesTheWrappedListingOnlyWhenAllowed() async throws {
        let f = try makeFixture()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        let ps = f.directory.appendingPathComponent("ps")
        try writeScript("""
            #!/bin/sh
            echo called >> "$STUB_MARK/ps"
            exec /bin/ps "$@"
            """, to: ps)
        let helper = repoRoot.appendingPathComponent("Scripts/launch-check-helper.pl").path
        let args = [helper, "running", "/nonexistent/Tankard.app/Contents/MacOS/Tankard", "/nonexistent/Tankard"]
        let base = ["PATH": "/usr/bin:/bin", "HOME": f.home.path, "STUB_MARK": f.mark.path, "LAUNCH_CHECK_TEST_PS": ps.path]
        let marked = f.mark.appendingPathComponent("ps")

        for allow in ["", "0", "yes"] {
            var env = base
            if !allow.isEmpty { env["LAUNCH_CHECK_TEST_HOOKS_ALLOWED"] = allow }
            let ran = try await runTool("/usr/bin/perl", args, environment: env)
            #expect(ran.status == 0, "allow '\(allow)': \(ran.stderr)")
            #expect(!FileManager.default.fileExists(atPath: marked.path), "allow '\(allow)'")
        }
        let allowed = try await runTool("/usr/bin/perl", args, environment: base.merging(["LAUNCH_CHECK_TEST_HOOKS_ALLOWED": "1"]) { $1 })
        #expect(allowed.status == 0, "\(allowed.stderr)")
        #expect(read(marked)?.hasPrefix("called\n") == true)
    }

    /// 0.9.4 review (round 6): a process that opened a file inside the
    /// folder before it was set aside can still write through that handle
    /// afterwards (a rename doesn't close it), even after the second
    /// manifest. So once the folder is aside, any process with a handle
    /// in it (lsof) is another writer: nothing is deleted, the folder goes
    /// back, the check fails and keeps the copy. The holder is a program
    /// of our own at a path of its own, started by the test as its child
    /// (round 7: so only the test stops it, and never a reused pid): it
    /// opens `late.log` (already there, so opening it changes nothing)
    /// before the check, and writes through that handle only when told.
    /// Without the handle check, the hook's `before-delete` tells it to
    /// write and waits for it, and that write is then deleted.
    @Test func aProcessHoldingAFileInTheFolderKeepsItsLateWrites() async throws {
        let f = try makeFixture()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        try FileManager.default.createDirectory(at: f.cache, withIntermediateDirectories: true)
        let original = #"{"written":"before the check"}"#
        try original.write(to: f.cache.appendingPathComponent("status.json"), atomically: true, encoding: .utf8)
        try "early\n".write(to: f.cache.appendingPathComponent("late.log"), atomically: true, encoding: .utf8)
        let holder = try OwnedChild.spawn(try await buildHolder(in: f.directory).path,
                                          [f.cache.appendingPathComponent("late.log").path, f.mark.path])
        defer { killNow(holder) }
        let opened = await waitUntilTrue(within: 10) { FileManager.default.fileExists(atPath: f.mark.appendingPathComponent("opened").path) }
        if !opened { await stop(holder) }
        try #require(opened, "the holder did not open late.log")
        let hook = try cleanupHook(f, at: "before-delete", """
            : > "$STUB_MARK/go"
            i=0; while [ ! -e "$STUB_MARK/written" ] && [ $i -lt 50 ]; do /bin/sleep 0.1; i=$((i+1)); done
            """)

        let ran = try await launchCheck(f, testHooks: true, extra: hook)
        #expect(read(f.mark.appendingPathComponent("hook")) == "after-exit\nafter-scan\n")
        #expect(ran.status == 1, "\(ran.stdout)\n\(ran.stderr)")
        #expect(ran.stdout.contains("launch-check: run 1/1 OK"))
        #expect(ran.stderr.contains("did not put back \(f.cache.path): a process (pid \(holder.processIdentifier)) has a file open in it"))
        #expect(ran.stderr.contains("nothing in it was deleted"))
        #expect(read(f.cache.appendingPathComponent("status.json"))?.contains("by the launch") == true)
        let copy = try #require(keptCopy(ran.stderr))
        #expect(read(copy.appendingPathComponent("status.json")) == original)
        #expect(try heldFolders(f).isEmpty)
        // Its late write lands in the folder, which is back in its place.
        #expect(holder.isRunning)
        try Data().write(to: f.mark.appendingPathComponent("go"))
        #expect(await waitUntilTrue(within: 10) { FileManager.default.fileExists(atPath: f.mark.appendingPathComponent("written").path) })
        #expect(read(f.cache.appendingPathComponent("late.log")) == "early\nlate\n")
        await stop(holder)
    }

    /// 0.9.4 review (round 7): the folder's contents are recorded the
    /// moment the launched app is gone, before the wait for its crash
    /// report. A Tankard that starts, writes and exits in that wait (here
    /// the hook, right after the record) is no part of the launch: what it
    /// wrote is kept, the check fails, and nothing is deleted. (Recorded
    /// only at the cleanup, its write was in both records and was deleted.)
    @Test func aTankardThatWroteAndExitedRightAfterTheLaunchKeepsItsWrites() async throws {
        let f = try makeFixture()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        try FileManager.default.createDirectory(at: f.cache, withIntermediateDirectories: true)
        let original = #"{"written":"before the check"}"#
        try original.write(to: f.cache.appendingPathComponent("status.json"), atomically: true, encoding: .utf8)
        let hook = try cleanupHook(f, at: "after-exit", """
            echo 'written by the other Tankard' > "$c/other-writer.json"
            """)

        let ran = try await launchCheck(f, testHooks: true, extra: hook)
        #expect(read(f.mark.appendingPathComponent("hook"))?.hasPrefix("after-exit\nafter-scan\n") == true)
        #expect(ran.status == 1, "\(ran.stdout)\n\(ran.stderr)")
        #expect(ran.stdout.contains("launch-check: run 1/1 OK"))
        #expect(ran.stderr.contains("did not put back \(f.cache.path): another Tankard wrote to it after the launched app had quit"))
        #expect(ran.stderr.contains("nothing in it was deleted"))
        #expect(read(f.cache.appendingPathComponent("other-writer.json")) == "written by the other Tankard\n")
        #expect(read(f.cache.appendingPathComponent("status.json"))?.contains("by the launch") == true)
        #expect(FileManager.default.fileExists(atPath: f.cache.appendingPathComponent("insights.json").path))
        let copy = try #require(keptCopy(ran.stderr))
        #expect(read(copy.appendingPathComponent("status.json")) == original)
        #expect(try heldFolders(f).isEmpty)
    }

    /// The same with no cache folder before the check: the folder made for
    /// it is not removed.
    @Test func aTankardThatWroteAndExitedRightAfterTheLaunchKeepsTheMadeFolder() async throws {
        let f = try makeFixture()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        let hook = try cleanupHook(f, at: "after-exit", """
            echo 'written by the other Tankard' > "$c/other-writer.json"
            """)

        let ran = try await launchCheck(f, testHooks: true, extra: hook)
        #expect(read(f.mark.appendingPathComponent("hook"))?.hasPrefix("after-exit\nafter-scan\n") == true)
        #expect(ran.status == 1, "\(ran.stdout)\n\(ran.stderr)")
        #expect(ran.stderr.contains("did not remove \(f.cache.path): another Tankard wrote to it after the launched app had quit"))
        #expect(ran.stderr.contains("nothing in it was deleted"))
        #expect(read(f.cache.appendingPathComponent("other-writer.json")) == "written by the other Tankard\n")
        #expect(read(f.cache.appendingPathComponent("status.json"))?.contains("by the launch") == true)
        #expect(try heldFolders(f).isEmpty)
    }

    /// Between runs too: a write after run 1's app is gone stops the check
    /// before run 2 (whose launch would otherwise have its writes taken
    /// for its own), and what was written is kept.
    @Test func aWriteBetweenRunsStopsTheNextRunAndIsKept() async throws {
        let f = try makeFixture()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        try FileManager.default.createDirectory(at: f.cache, withIntermediateDirectories: true)
        let original = #"{"written":"before the check"}"#
        try original.write(to: f.cache.appendingPathComponent("status.json"), atomically: true, encoding: .utf8)
        let hook = try cleanupHook(f, at: "after-exit", """
            [ -e "$STUB_MARK/wrote" ] && exit 0
            : > "$STUB_MARK/wrote"
            echo 'written by the other Tankard' > "$c/other-writer.json"
            """)

        let ran = try await launchCheck(f, testHooks: true, runs: 2, extra: hook)
        #expect(read(f.mark.appendingPathComponent("hook")) == "after-exit\nafter-scan\n")
        #expect(ran.status == 1, "\(ran.stdout)\n\(ran.stderr)")
        #expect(ran.stdout.contains("launch-check: run 1/2 OK"))
        #expect(!ran.stdout.contains("run 2/2"))
        #expect(ran.stderr.contains("launch-check.sh: \(f.cache.path) changed while no launched app was up (another Tankard wrote to it); run 2/2 was not launched"))
        #expect(ran.stderr.contains("did not put back \(f.cache.path): another Tankard wrote to it"))
        #expect(ran.stderr.contains("nothing in it was deleted"))
        #expect(read(f.cache.appendingPathComponent("other-writer.json")) == "written by the other Tankard\n")
        let copy = try #require(keptCopy(ran.stderr))
        #expect(read(copy.appendingPathComponent("status.json")) == original)
        #expect(try heldFolders(f).isEmpty)
    }

    /// 0.9.4 review (round 7): lsof exits 1 both when nothing is open and
    /// when it failed. A listing that fails with no output (the injected
    /// `LAUNCH_CHECK_TEST_LSOF`) is not "no holders": the folder goes back
    /// as it is, nothing is deleted, the check fails and keeps the copy.
    @Test func aFailedOpenFileListingDeletesNothing() async throws {
        let f = try makeFixture()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        try FileManager.default.createDirectory(at: f.cache, withIntermediateDirectories: true)
        let original = #"{"written":"before the check"}"#
        try original.write(to: f.cache.appendingPathComponent("status.json"), atomically: true, encoding: .utf8)
        let lsof = f.directory.appendingPathComponent("lsof")
        try writeScript("""
            #!/bin/sh
            echo "$*" >> "$STUB_MARK/lsof"
            exit 1
            """, to: lsof)

        let ran = try await launchCheck(f, testHooks: true, extra: ["LAUNCH_CHECK_TEST_LSOF": lsof.path])
        #expect(read(f.mark.appendingPathComponent("lsof"))?.contains("-F pfDin") == true)
        #expect(ran.status == 1, "\(ran.stdout)\n\(ran.stderr)")
        #expect(ran.stdout.contains("launch-check: run 1/1 OK"))
        #expect(ran.stderr.contains("did not put back \(f.cache.path): the files open in it could not be listed"))
        #expect(ran.stderr.contains("nothing in it was deleted"))
        #expect(read(f.cache.appendingPathComponent("status.json"))?.contains("by the launch") == true)
        #expect(FileManager.default.fileExists(atPath: f.cache.appendingPathComponent("insights.json").path))
        let copy = try #require(keptCopy(ran.stderr))
        #expect(read(copy.appendingPathComponent("status.json")) == original)
        #expect(try heldFolders(f).isEmpty)
    }

    /// The helper's holders on its own: a real listing of a folder nobody
    /// holds is 0; one where this test holds a file lists this process
    /// (2); a listing that fails without output (an injected lsof, allowed)
    /// is 1, and the injected lsof is used only when allowed.
    @Test func theHoldersListingMustShowItsOwnHandle() async throws {
        let f = try makeFixture()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        let dir = f.directory.appendingPathComponent("held")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try "x".write(to: dir.appendingPathComponent("file"), atomically: true, encoding: .utf8)
        let lsof = f.directory.appendingPathComponent("lsof")
        try writeScript("""
            #!/bin/sh
            echo called >> "$STUB_MARK/lsof"
            exit 1
            """, to: lsof)
        let helper = repoRoot.appendingPathComponent("Scripts/launch-check-helper.pl").path
        let base = ["PATH": "/usr/bin:/bin:/usr/sbin", "HOME": f.home.path, "STUB_MARK": f.mark.path, "LAUNCH_CHECK_TEST_LSOF": lsof.path]

        let free = try await runTool("/usr/bin/perl", [helper, "holders", dir.path, try folderID(dir)], environment: base)
        #expect(free.status == 0, "\(free.stdout)\n\(free.stderr)")
        #expect(free.stdout.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: f.mark.appendingPathComponent("lsof").path))

        let failed = try await runTool("/usr/bin/perl", [helper, "holders", dir.path, try folderID(dir)],
                                       environment: base.merging(["LAUNCH_CHECK_TEST_HOOKS_ALLOWED": "1"]) { $1 })
        #expect(failed.status == 1, "\(failed.stdout)\n\(failed.stderr)")
        #expect(failed.stdout.isEmpty)
        #expect(failed.stderr.contains("not complete"))
        #expect(read(f.mark.appendingPathComponent("lsof")) == "called\n")

        let handle = try FileHandle(forReadingFrom: dir.appendingPathComponent("file"))
        defer { try? handle.close() }
        let held = try await runTool("/usr/bin/perl", [helper, "holders", dir.path, try folderID(dir)], environment: base)
        #expect(held.status == 2, "\(held.stdout)\n\(held.stderr)")
        #expect(held.stdout.split(separator: "\n").contains { $0.hasPrefix("\(getpid()) ") && $0.hasSuffix("/file") })
    }

    /// 0.9.4 review (round 8): lsof can list the canary and still fail
    /// (status 1 is also its error status). An lsof that runs the real one,
    /// passes its listing through (so the canary is in it) and then exits 1
    /// is not a complete listing: holders is 1, not 0.
    @Test func aListingThatShowsTheCanaryButFailsIsNotComplete() async throws {
        let f = try makeFixture()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        let dir = f.directory.appendingPathComponent("held")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try "x".write(to: dir.appendingPathComponent("file"), atomically: true, encoding: .utf8)
        let lsof = try canaryThenFailLsof(f)
        let helper = repoRoot.appendingPathComponent("Scripts/launch-check-helper.pl").path
        let env = ["PATH": "/usr/bin:/bin:/usr/sbin", "HOME": f.home.path, "STUB_MARK": f.mark.path,
                   "LAUNCH_CHECK_TEST_LSOF": lsof.path, "LAUNCH_CHECK_TEST_HOOKS_ALLOWED": "1"]

        let ran = try await runTool("/usr/bin/perl", [helper, "holders", dir.path, try folderID(dir)], environment: env)
        #expect(listedTheCanary(f, of: "held"), "\(read(f.mark.appendingPathComponent("lsof-out")) ?? "(no listing)")")
        #expect(ran.status == 1, "\(ran.stdout)\n\(ran.stderr)")
        #expect(ran.stdout.isEmpty)
        #expect(ran.stderr.contains("not complete"))
        #expect(read(dir.appendingPathComponent("file")) == "x")
    }

    /// The same lsof in a whole check: the folder goes back as it is,
    /// nothing in it is deleted, the check fails and keeps the copy.
    @Test func aListingThatShowsTheCanaryButFailsDeletesNothing() async throws {
        let f = try makeFixture()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        try FileManager.default.createDirectory(at: f.cache, withIntermediateDirectories: true)
        let original = #"{"written":"before the check"}"#
        try original.write(to: f.cache.appendingPathComponent("status.json"), atomically: true, encoding: .utf8)
        let lsof = try canaryThenFailLsof(f)

        let ran = try await launchCheck(f, testHooks: true, extra: ["LAUNCH_CHECK_TEST_LSOF": lsof.path])
        #expect(listedTheCanary(f, of: ".tankard-launch-check.held."),
                "\(read(f.mark.appendingPathComponent("lsof-out")) ?? "(no listing)")")
        #expect(ran.status == 1, "\(ran.stdout)\n\(ran.stderr)")
        #expect(ran.stdout.contains("launch-check: run 1/1 OK"))
        #expect(ran.stderr.contains("did not put back \(f.cache.path): the files open in it could not be listed"))
        #expect(ran.stderr.contains("nothing in it was deleted"))
        #expect(read(f.cache.appendingPathComponent("status.json"))?.contains("by the launch") == true)
        #expect(FileManager.default.fileExists(atPath: f.cache.appendingPathComponent("insights.json").path))
        let copy = try #require(keptCopy(ran.stderr))
        #expect(read(copy.appendingPathComponent("status.json")) == original)
        #expect(try heldFolders(f).isEmpty)
    }

    /// An lsof that runs the real one with the same arguments, records and
    /// passes through what it printed, and exits 1.
    private func canaryThenFailLsof(_ f: Fixture) throws -> URL {
        let lsof = f.directory.appendingPathComponent("lsof-canary-then-fail")
        try writeScript("""
            #!/bin/sh
            /usr/sbin/lsof "$@" > "$STUB_MARK/lsof-out"
            cat "$STUB_MARK/lsof-out"
            exit 1
            """, to: lsof)
        return lsof
    }

    /// Whether the recorded listing has a name record for the folder
    /// listed itself (whose last component starts with `name`): the
    /// helper's canary handle.
    private func listedTheCanary(_ f: Fixture, of name: String) -> Bool {
        let lines = (read(f.mark.appendingPathComponent("lsof-out")) ?? "").split(separator: "\n")
        return lines.contains { $0.hasPrefix("n") && ($0.split(separator: "/").last ?? "").hasPrefix(name) }
    }

    /// 0.9.4 review (round 8): putting the folder back early (here after a
    /// failing open-file listing) stays on the folder that was checked, not
    /// its name. The lsof moves the set-aside folder away, puts a decoy
    /// (with a file of its own) at its hidden name, and fails. The decoy is
    /// not moved into the cache's place; the checked folder is left, with
    /// what is in it, where it was moved; the check fails, nothing deleted.
    @Test func aSetAsideFolderReplacedDuringAFailedListingIsNotPutBack() async throws {
        let f = try makeFixture()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        try FileManager.default.createDirectory(at: f.cache, withIntermediateDirectories: true)
        let original = #"{"written":"before the check"}"#
        try original.write(to: f.cache.appendingPathComponent("status.json"), atomically: true, encoding: .utf8)
        let moved = f.directory.appendingPathComponent("moved-held")
        let lsof = f.directory.appendingPathComponent("lsof-swap")
        try writeScript("""
            #!/bin/sh
            h=$(ls -d "$HOME/Library/Caches"/.tankard-launch-check.held.* | head -1)
            [ -n "$h" ] || exit 2
            echo "$h" > "$STUB_MARK/decoy"
            mv "$h" "\(moved.path)" && mkdir "$h" && echo decoy > "$h/status.json"
            exit 1
            """, to: lsof)

        let ran = try await launchCheck(f, testHooks: true, extra: ["LAUNCH_CHECK_TEST_LSOF": lsof.path])
        #expect(ran.status == 1, "\(ran.stdout)\n\(ran.stderr)")
        #expect(ran.stdout.contains("launch-check: run 1/1 OK"))
        #expect(ran.stderr.contains("did not put back \(f.cache.path)"))
        #expect(ran.stderr.contains("was moved or replaced"))
        #expect(ran.stderr.contains("nothing in it was deleted"))
        let decoy = URL(fileURLWithPath: try #require(read(f.mark.appendingPathComponent("decoy")))
            .trimmingCharacters(in: .whitespacesAndNewlines))
        #expect(decoy.lastPathComponent.hasPrefix(".tankard-launch-check.held."))
        // The decoy stays at the hidden name, untouched.
        #expect((try? FileManager.default.contentsOfDirectory(atPath: decoy.path)) == ["status.json"])
        #expect(read(decoy.appendingPathComponent("status.json")) == "decoy\n")
        // The public place is not the decoy (nothing was put there).
        #expect(read(f.cache.appendingPathComponent("status.json")) != "decoy\n")
        #expect(!FileManager.default.fileExists(atPath: f.cache.path))
        // The checked folder is where it was moved, with what is in it.
        #expect(read(moved.appendingPathComponent("status.json"))?.contains("by the launch") == true)
        #expect(FileManager.default.fileExists(atPath: moved.appendingPathComponent("insights.json").path))
        let copy = try #require(keptCopy(ran.stderr))
        #expect(read(copy.appendingPathComponent("status.json")) == original)
    }

    // MARK: 0.9.4 review (round 9): the windows inside the helper

    /// The helper's own hook (`LAUNCH_CHECK_TEST_HELPER_HOOK`, honoured
    /// only when allowed, as the others): the helper runs it with a phase
    /// and paths at fixed points: `holders-before-canary DIR` (before DIR
    /// is first read), `holders-after-canary DIR` (the canary
    /// open and checked, before the walk), `holders-before-descend PATH`
    /// (a folder in DIR read with lstat, before it is opened),
    /// `holders-after-walk DIR`, and `putback-before-rename HELD DIR` /
    /// `putback-after-rename HELD DIR` (and `restore-…` the same) right
    /// before and after the rename into DIR's place. Each call is recorded
    /// in the mark folder's `helper-hook`; `cases` are shell `case` arms
    /// on `$1`.
    private func helperHook(_ f: Fixture, _ cases: String) throws -> [String: String] {
        let hook = f.directory.appendingPathComponent("helper-hook")
        try writeScript("""
            #!/bin/sh
            echo "$1" >> "$STUB_MARK/helper-hook"
            case "$1" in
            \(cases)
            esac
            exit 0
            """, to: hook)
        return ["LAUNCH_CHECK_TEST_HELPER_HOOK": hook.path]
    }

    private func helperHookCalls(_ f: Fixture) -> String? { read(f.mark.appendingPathComponent("helper-hook")) }

    /// An lsof that prints nothing and fails: holders is 1, so the folder
    /// goes back early (putback).
    private func failingLsof(_ f: Fixture) throws -> URL {
        let lsof = f.directory.appendingPathComponent("lsof-fail")
        try writeScript("#!/bin/sh\nexit 1\n", to: lsof)
        return lsof
    }

    private func names(_ url: URL) -> [String]? { try? FileManager.default.contentsOfDirectory(atPath: url.path).sorted() }

    /// Hidden folders the helper moved a decoy to, off the cache path.
    private func decoyFolders(_ f: Fixture) -> [URL] {
        let caches = f.cache.deletingLastPathComponent()
        return (names(caches) ?? []).filter { $0.hasPrefix(".tankard-launch-check.decoy.") }.map { caches.appendingPathComponent($0) }
    }

    /// Exactly between putback's identity check and its rename, the hook
    /// moves the set-aside folder away and puts a decoy (with a file of
    /// its own) at its hidden name, so the rename takes the decoy. The
    /// decoy must not stay at the cache path: it goes back to the hidden
    /// name. The checked folder survives where it was moved, with what is
    /// in it, and the message says where each one is. Nothing is deleted,
    /// and the check fails.
    @Test func aDecoySwappedInRightBeforeThePutbackRenameIsTakenOffTheCachePath() async throws {
        let f = try makeFixture()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        try FileManager.default.createDirectory(at: f.cache, withIntermediateDirectories: true)
        let original = #"{"written":"before the check"}"#
        try original.write(to: f.cache.appendingPathComponent("status.json"), atomically: true, encoding: .utf8)
        let moved = f.directory.appendingPathComponent("moved-held")
        var extra = try helperHook(f, """
            putback-before-rename) echo "$2" > "$STUB_MARK/decoy"; mv "$2" "\(moved.path)" && mkdir "$2" && echo decoy > "$2/status.json" ;;
            """)
        extra["LAUNCH_CHECK_TEST_LSOF"] = try failingLsof(f).path

        let ran = try await launchCheck(f, testHooks: true, extra: extra)
        #expect(helperHookCalls(f) == "holders-before-canary\nholders-after-canary\nholders-after-walk\nputback-before-rename\nputback-after-rename\n")
        #expect(ran.status == 1, "\(ran.stdout)\n\(ran.stderr)")
        #expect(ran.stdout.contains("launch-check: run 1/1 OK"))
        #expect(ran.stderr.contains("did not put back \(f.cache.path): the files open in it could not be listed"))
        #expect(ran.stderr.contains("was moved or replaced"))
        #expect(ran.stderr.contains("nothing in it was deleted"))
        let decoy = URL(fileURLWithPath: try #require(read(f.mark.appendingPathComponent("decoy")))
            .trimmingCharacters(in: .whitespacesAndNewlines))
        // Nothing is left at the cache path; the decoy is back at the
        // hidden name, untouched.
        #expect(!FileManager.default.fileExists(atPath: f.cache.path))
        #expect(names(decoy) == ["status.json"])
        #expect(read(decoy.appendingPathComponent("status.json")) == "decoy\n")
        // The checked folder, with what the launch wrote, where it was moved.
        #expect(read(moved.appendingPathComponent("status.json"))?.contains("by the launch") == true)
        #expect(FileManager.default.fileExists(atPath: moved.appendingPathComponent("insights.json").path))
        // The message says where each one is now.
        #expect(ran.stderr.contains("the checked folder is at ") && ran.stderr.contains("/moved-held"), "\(ran.stderr)")
        #expect(ran.stderr.contains("not the checked one) is at \(decoy.path)"), "\(ran.stderr)")
        let copy = try #require(keptCopy(ran.stderr))
        #expect(read(copy.appendingPathComponent("status.json")) == original)
    }

    /// The same, and right after the rename the hidden name is taken again
    /// (a blocker), so the decoy can't go back there. It is still taken
    /// off the cache path (to a new hidden name), nothing is deleted (the
    /// blocker, the decoy, the checked folder), and the message says where
    /// each one is.
    @Test func aDecoyWhoseHiddenNameIsRetakenIsStillTakenOffTheCachePath() async throws {
        let f = try makeFixture()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        try FileManager.default.createDirectory(at: f.cache, withIntermediateDirectories: true)
        let original = #"{"written":"before the check"}"#
        try original.write(to: f.cache.appendingPathComponent("status.json"), atomically: true, encoding: .utf8)
        let moved = f.directory.appendingPathComponent("moved-held")
        var extra = try helperHook(f, """
            putback-before-rename) echo "$2" > "$STUB_MARK/decoy"; mv "$2" "\(moved.path)" && mkdir "$2" && echo decoy > "$2/status.json" ;;
            putback-after-rename) mkdir "$2" && echo blocker > "$2/blocker" ;;
            """)
        extra["LAUNCH_CHECK_TEST_LSOF"] = try failingLsof(f).path

        let ran = try await launchCheck(f, testHooks: true, extra: extra)
        #expect(helperHookCalls(f) == "holders-before-canary\nholders-after-canary\nholders-after-walk\nputback-before-rename\nputback-after-rename\n")
        #expect(ran.status == 1, "\(ran.stdout)\n\(ran.stderr)")
        #expect(ran.stderr.contains("did not put back \(f.cache.path)"))
        #expect(ran.stderr.contains("nothing in it was deleted"))
        #expect(!FileManager.default.fileExists(atPath: f.cache.path))
        let held = URL(fileURLWithPath: try #require(read(f.mark.appendingPathComponent("decoy")))
            .trimmingCharacters(in: .whitespacesAndNewlines))
        #expect(names(held) == ["blocker"])
        let decoys = decoyFolders(f)
        #expect(decoys.count == 1, "\(names(f.cache.deletingLastPathComponent()) ?? [])")
        if let decoy = decoys.first {
            #expect(names(decoy) == ["status.json"])
            #expect(read(decoy.appendingPathComponent("status.json")) == "decoy\n")
            // (The helper names it by the physical path, /private/var/….)
            #expect(ran.stderr.contains("not the checked one) is at ") && ran.stderr.contains("/\(decoy.lastPathComponent)"), "\(ran.stderr)")
        }
        #expect(read(moved.appendingPathComponent("status.json"))?.contains("by the launch") == true)
        #expect(ran.stderr.contains("the checked folder is at ") && ran.stderr.contains("/moved-held"), "\(ran.stderr)")
        let copy = try #require(keptCopy(ran.stderr))
        #expect(read(copy.appendingPathComponent("status.json")) == original)
    }

    /// And when nothing can be renamed any more (the hook makes the folder
    /// they are in read-only right after the rename), the decoy can't be
    /// taken off the cache path: a code of its own, and the message says
    /// so (what is at the cache path is not the checked folder) and where
    /// the checked folder is. Nothing is deleted.
    @Test(.disabled(if: runningAsRoot, rootSkipReason)) func aDecoyThatCannotBeTakenOffTheCachePathIsReportedAsSuch() async throws {
        let f = try makeFixture()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        let caches = f.cache.deletingLastPathComponent()
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: caches.path) }
        try FileManager.default.createDirectory(at: f.cache, withIntermediateDirectories: true)
        let original = #"{"written":"before the check"}"#
        try original.write(to: f.cache.appendingPathComponent("status.json"), atomically: true, encoding: .utf8)
        let moved = f.directory.appendingPathComponent("moved-held")
        var extra = try helperHook(f, """
            putback-before-rename) echo "$2" > "$STUB_MARK/decoy"; mv "$2" "\(moved.path)" && mkdir "$2" && echo decoy > "$2/status.json" ;;
            putback-after-rename) chmod 555 "$(dirname "$2")" ;;
            """)
        extra["LAUNCH_CHECK_TEST_LSOF"] = try failingLsof(f).path

        let ran = try await launchCheck(f, testHooks: true, extra: extra)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: caches.path)
        #expect(helperHookCalls(f) == "holders-before-canary\nholders-after-canary\nholders-after-walk\nputback-before-rename\nputback-after-rename\n")
        #expect(ran.status == 1, "\(ran.stdout)\n\(ran.stderr)")
        #expect(ran.stderr.contains("did not put back \(f.cache.path)"))
        #expect(ran.stderr.contains("what is at \(f.cache.path) now is not the checked folder"), "\(ran.stderr)")
        #expect(ran.stderr.contains("the checked folder is at ") && ran.stderr.contains("/moved-held"), "\(ran.stderr)")
        #expect(ran.stderr.contains("nothing in it was deleted"))
        // As said: the decoy is at the cache path, the checked folder intact.
        #expect(read(f.cache.appendingPathComponent("status.json")) == "decoy\n")
        #expect(read(moved.appendingPathComponent("status.json"))?.contains("by the launch") == true)
        #expect(FileManager.default.fileExists(atPath: moved.appendingPathComponent("insights.json").path))
        let copy = try #require(keptCopy(ran.stderr))
        #expect(read(copy.appendingPathComponent("status.json")) == original)
    }

    /// restore's own rename back into place, the same window: the hook
    /// swaps a decoy in right before it, and takes the hidden name again
    /// right after. The decoy is taken off the cache path, the refilled
    /// checked folder survives where it was moved, and the check fails.
    @Test func aDecoySwappedInRightBeforeTheRestoreRenameIsTakenOffTheCachePath() async throws {
        let f = try makeFixture()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        try FileManager.default.createDirectory(at: f.cache, withIntermediateDirectories: true)
        let original = #"{"written":"before the check"}"#
        try original.write(to: f.cache.appendingPathComponent("status.json"), atomically: true, encoding: .utf8)
        let moved = f.directory.appendingPathComponent("moved-held")
        let extra = try helperHook(f, """
            restore-before-rename) echo "$2" > "$STUB_MARK/decoy"; mv "$2" "\(moved.path)" && mkdir "$2" && echo decoy > "$2/status.json" ;;
            restore-after-rename) mkdir "$2" && echo blocker > "$2/blocker" ;;
            """)

        let ran = try await launchCheck(f, testHooks: true, extra: extra)
        #expect(helperHookCalls(f) == "holders-before-canary\nholders-after-canary\nholders-after-walk\nrestore-before-rename\nrestore-after-rename\n")
        #expect(ran.status == 1, "\(ran.stdout)\n\(ran.stderr)")
        #expect(ran.stderr.contains("did not put back \(f.cache.path): once set aside as"))
        #expect(!FileManager.default.fileExists(atPath: f.cache.path))
        let decoys = decoyFolders(f)
        #expect(decoys.count == 1)
        if let decoy = decoys.first { #expect(read(decoy.appendingPathComponent("status.json")) == "decoy\n") }
        #expect(read(moved.appendingPathComponent("status.json")) == original)
        #expect(ran.stderr.contains("the checked folder is at ") && ran.stderr.contains("/moved-held"), "\(ran.stderr)")
        let copy = try #require(keptCopy(ran.stderr))
        #expect(read(copy.appendingPathComponent("status.json")) == original)
    }

    /// holders inventories the folder its canary has open, not whatever is
    /// at the name. Between the canary and the walk the hook moves the
    /// folder away and puts a decoy at its name; after the walk it puts the
    /// original back. This test process holds a file deep in the original:
    /// it is found (2), not missed.
    @Test func theHoldersWalkStaysOnTheCanaryFolder() async throws {
        let f = try makeFixture()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        let dir = f.directory.appendingPathComponent("held")
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("sub"), withIntermediateDirectories: true)
        try "x".write(to: dir.appendingPathComponent("sub/file"), atomically: true, encoding: .utf8)
        let hook = try helperHook(f, """
            holders-after-canary) mv "$2" "$2.orig" && mkdir -p "$2/sub" && echo decoy > "$2/sub/other" ;;
            holders-after-walk) mv "$2" "$2.decoy" && mv "$2.orig" "$2" ;;
            """)
        let helper = repoRoot.appendingPathComponent("Scripts/launch-check-helper.pl").path
        let env = ["PATH": "/usr/bin:/bin:/usr/sbin", "HOME": f.home.path, "STUB_MARK": f.mark.path,
                   "LAUNCH_CHECK_TEST_HOOKS_ALLOWED": "1"].merging(hook) { $1 }
        let handle = try FileHandle(forReadingFrom: dir.appendingPathComponent("sub/file"))
        defer { try? handle.close() }

        let ran = try await runTool("/usr/bin/perl", [helper, "holders", dir.path, try folderID(dir)], environment: env)
        #expect(helperHookCalls(f)?.hasPrefix("holders-before-canary\nholders-after-canary\n") == true)
        #expect(helperHookCalls(f)?.hasSuffix("holders-after-walk\n") == true)
        #expect(ran.status == 2, "\(ran.stdout)\n\(ran.stderr)")
        #expect(ran.stdout.split(separator: "\n").contains { $0.hasPrefix("\(getpid()) ") && $0.hasSuffix("/sub/file") }, "\(ran.stdout)")
        #expect(read(dir.appendingPathComponent("sub/file")) == "x")
    }

    /// The decoy left at the name after the walk: the listing is not of
    /// the folder at DIR, so holders is 1.
    @Test func aFolderSwappedDuringTheHoldersWalkIsNotComplete() async throws {
        let f = try makeFixture()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        let dir = f.directory.appendingPathComponent("held")
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("sub"), withIntermediateDirectories: true)
        try "x".write(to: dir.appendingPathComponent("sub/file"), atomically: true, encoding: .utf8)
        let hook = try helperHook(f, """
            holders-after-canary) mv "$2" "$2.orig" && mkdir -p "$2/sub" && echo decoy > "$2/sub/other" ;;
            """)
        let helper = repoRoot.appendingPathComponent("Scripts/launch-check-helper.pl").path
        let env = ["PATH": "/usr/bin:/bin:/usr/sbin", "HOME": f.home.path, "STUB_MARK": f.mark.path,
                   "LAUNCH_CHECK_TEST_HOOKS_ALLOWED": "1"].merging(hook) { $1 }

        let ran = try await runTool("/usr/bin/perl", [helper, "holders", dir.path, try folderID(dir)], environment: env)
        #expect(helperHookCalls(f)?.hasPrefix("holders-before-canary\nholders-after-canary\n") == true)
        #expect(ran.status == 1, "\(ran.stdout)\n\(ran.stderr)")
        #expect(ran.stdout.isEmpty)
        #expect(ran.stderr.contains("changed while it was read"), "\(ran.stderr)")
        #expect(read(f.directory.appendingPathComponent("held.orig/sub/file")) == "x")
    }

    /// Between directories: a folder inside is read (lstat), then, before
    /// the walk opens it, the hook swaps a decoy in at its name. The open
    /// folder is checked against what was read: holders is 1, and the file
    /// this test holds in the original is not taken for unheld.
    @Test func aFolderInsideSwappedBeforeItIsOpenedIsNotComplete() async throws {
        let f = try makeFixture()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        let dir = f.directory.appendingPathComponent("held")
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("sub"), withIntermediateDirectories: true)
        try "x".write(to: dir.appendingPathComponent("sub/file"), atomically: true, encoding: .utf8)
        let hook = try helperHook(f, """
            holders-before-descend) case "$2" in */sub) mv "$2" "$2.orig" && mkdir "$2" && echo decoy > "$2/other" ;; esac ;;
            """)
        let helper = repoRoot.appendingPathComponent("Scripts/launch-check-helper.pl").path
        let env = ["PATH": "/usr/bin:/bin:/usr/sbin", "HOME": f.home.path, "STUB_MARK": f.mark.path,
                   "LAUNCH_CHECK_TEST_HOOKS_ALLOWED": "1"].merging(hook) { $1 }
        let handle = try FileHandle(forReadingFrom: dir.appendingPathComponent("sub/file"))
        defer { try? handle.close() }

        let ran = try await runTool("/usr/bin/perl", [helper, "holders", dir.path, try folderID(dir)], environment: env)
        #expect(helperHookCalls(f)?.contains("holders-before-descend\n") == true)
        #expect(ran.status == 1, "\(ran.stdout)\n\(ran.stderr)")
        #expect(ran.stderr.contains("changed while it was read"), "\(ran.stderr)")
        #expect(read(dir.appendingPathComponent("sub.orig/file")) == "x")
    }

    /// End to end (Astra's case): a process of our own holds a file in a
    /// folder inside the cache. During the walk the set-aside folder is
    /// swapped for a decoy, and put back after it, so the name and the
    /// contents match the record again. The holder is still found: nothing
    /// is deleted, its file is still there, the check fails.
    @Test func aHolderInAFolderSwappedDuringTheWalkKeepsItsFile() async throws {
        let f = try makeFixture()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        let sub = f.cache.appendingPathComponent("logs")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        let original = #"{"written":"before the check"}"#
        try original.write(to: f.cache.appendingPathComponent("status.json"), atomically: true, encoding: .utf8)
        try "early\n".write(to: sub.appendingPathComponent("late.log"), atomically: true, encoding: .utf8)
        let inode = try FileManager.default.attributesOfItem(atPath: sub.appendingPathComponent("late.log").path)[.systemFileNumber] as? NSNumber
        let holder = try OwnedChild.spawn(try await buildHolder(in: f.directory).path,
                                          [sub.appendingPathComponent("late.log").path, f.mark.path])
        defer { killNow(holder) }
        let opened = await waitUntilTrue(within: 10) { FileManager.default.fileExists(atPath: f.mark.appendingPathComponent("opened").path) }
        if !opened { await stop(holder) }
        try #require(opened, "the holder did not open late.log")
        let hook = try helperHook(f, """
            holders-after-canary) mv "$2" "$2.orig" && mkdir -p "$2/logs" ;;
            holders-after-walk) rmdir "$2/logs" && rmdir "$2" && mv "$2.orig" "$2" ;;
            """)

        let ran = try await launchCheck(f, testHooks: true, extra: hook)
        #expect(helperHookCalls(f)?.hasPrefix("holders-before-canary\nholders-after-canary\n") == true)
        #expect(helperHookCalls(f)?.contains("holders-after-walk\n") == true)
        #expect(ran.status == 1, "\(ran.stdout)\n\(ran.stderr)")
        #expect(ran.stdout.contains("launch-check: run 1/1 OK"))
        #expect(ran.stderr.contains("did not put back \(f.cache.path): a process (pid \(holder.processIdentifier)) has a file open in it"), "\(ran.stderr)")
        #expect(ran.stderr.contains("nothing in it was deleted"))
        // The very file it holds (not a copy of it), and its late write lands.
        #expect(try FileManager.default.attributesOfItem(atPath: sub.appendingPathComponent("late.log").path)[.systemFileNumber] as? NSNumber == inode)
        #expect(read(f.cache.appendingPathComponent("status.json"))?.contains("by the launch") == true)
        let copy = try #require(keptCopy(ran.stderr))
        #expect(read(copy.appendingPathComponent("status.json")) == original)
        #expect(try heldFolders(f).isEmpty)
        #expect(holder.isRunning)
        try Data().write(to: f.mark.appendingPathComponent("go"))
        #expect(await waitUntilTrue(within: 10) { FileManager.default.fileExists(atPath: f.mark.appendingPathComponent("written").path) })
        #expect(read(sub.appendingPathComponent("late.log")) == "early\nlate\n")
        await stop(holder)
    }

    /// A read error part-way through a folder's listing (injected, under
    /// the hook guard: `LAUNCH_CHECK_TEST_READDIR_FAIL` names an entry
    /// after which reading fails with EIO) is not the end of it: holders
    /// and manifest are both 1. Not allowed, the variable does nothing.
    @Test func aReadErrorPartWayThroughAListingIsNotComplete() async throws {
        let f = try makeFixture()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        let dir = f.directory.appendingPathComponent("held")
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("sub"), withIntermediateDirectories: true)
        for name in ["a", "fail-here", "z"] {
            try "x".write(to: dir.appendingPathComponent("sub/\(name)"), atomically: true, encoding: .utf8)
        }
        let helper = repoRoot.appendingPathComponent("Scripts/launch-check-helper.pl").path
        let base = ["PATH": "/usr/bin:/bin:/usr/sbin", "HOME": f.home.path, "LAUNCH_CHECK_TEST_READDIR_FAIL": "fail-here"]
        let allowed = base.merging(["LAUNCH_CHECK_TEST_HOOKS_ALLOWED": "1"]) { $1 }

        let id = try folderID(dir)
        for command in ["holders", "manifest"] {
            let args = [helper, command, dir.path] + (command == "holders" ? [id] : [])
            let failed = try await runTool("/usr/bin/perl", args, environment: allowed)
            #expect(failed.status == 1, "\(command): \(failed.stdout)\n\(failed.stderr)")
            #expect(failed.stdout.isEmpty, "\(command)")
            #expect(failed.stderr.contains("could not list \(dir.path)/sub"), "\(command): \(failed.stderr)")
            let inert = try await runTool("/usr/bin/perl", args, environment: base)
            #expect(inert.status == 0, "\(command): \(inert.stdout)\n\(inert.stderr)")
        }
        #expect(names(dir.appendingPathComponent("sub")) == ["a", "fail-here", "z"])
    }

    /// 0.9.4 review (round 9, Sol): Perl's st_dev is signed (a device with
    /// the high bit set is negative), lsof's D is unsigned hex. The
    /// helper's test-only `listing-match` (honoured only when allowed)
    /// matches an lsof -F listing on stdin against device:inode ids as the
    /// holders walk keys them: the signed and the unsigned spelling of the
    /// same device both match `D0xbb2100e2`, the canary on it is seen, and
    /// a holder on it is found; another device with the same inode is not.
    @Test func aHighBitDeviceMatchesItsLsofRecord() async throws {
        let f = try makeFixture()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        let helper = repoRoot.appendingPathComponent("Scripts/launch-check-helper.pl").path
        let listing = f.directory.appendingPathComponent("listing")
        try """
            p999
            f7
            D0xbb2100e2
            i333
            n/dev/canary
            p1234
            f3
            D0xbb2100e2
            i334
            n/dev/held
            f4
            D0x3b2100e2
            i334
            n/other/device
            """.appending("\n").write(to: listing, atomically: true, encoding: .utf8)
        let env = ["PATH": "/usr/bin:/bin", "LAUNCH_CHECK_TEST_HOOKS_ALLOWED": "1"]
        for (canary, held) in [("-1155464990:333", "-1155464990:334"), ("3139502306:333", "3139502306:334")] {
            let ran = try await runTool("/bin/sh", ["-c", "exec /usr/bin/perl \"$0\" listing-match 999 7 \(canary) \(held) < \"$1\"",
                                                    helper, listing.path], environment: env)
            #expect(ran.status == 0, "\(canary): \(ran.stderr)")
            #expect(ran.stdout == "1234 3 /dev/held\ncanary seen\n", "\(canary): \(ran.stdout)")
        }
        let refused = try await runTool("/bin/sh", ["-c", "exec /usr/bin/perl \"$0\" listing-match 999 7 1:1 < \"$1\"", helper, listing.path],
                                        environment: ["PATH": "/usr/bin:/bin"])
        #expect(refused.status != 0)
        #expect(refused.stdout.isEmpty)
    }

    /// And for real, where this Mac has such a device (devfs: Perl's
    /// st_dev of /dev/null negative): a child of ours holds /dev/null (its
    /// stdin); the real lsof's record of it matches the id the helper
    /// reads for /dev/null itself (`@PATH`: lstat, keyed as the walk keys).
    /// (holders on /dev itself can't be the test: /dev/fd lists this
    /// process's own descriptors, so /dev is never read all the way down.)
    @Test func aHolderOnAHighBitDeviceIsFound() async throws {
        let ranStat = try await runTool("/usr/bin/perl", ["-e", "my @s = lstat('/dev/null'); print $s[0]"], environment: ["PATH": "/usr/bin:/bin"])
        guard ranStat.stdout.hasPrefix("-") else {
            print("no high-bit device for /dev/null here (st_dev \(ranStat.stdout)); only the listing-match check applies")
            return
        }
        let sleeper = try OwnedChild.spawn("/bin/sleep", ["30"])
        defer { killNow(sleeper) }
        let helper = repoRoot.appendingPathComponent("Scripts/launch-check-helper.pl").path
        let ran = try await runTool("/bin/sh", ["-c", "/usr/sbin/lsof -nP -w -F pfDin -p \(sleeper.processIdentifier) | /usr/bin/perl \"$0\" listing-match 0 none @/dev/null",
                                                helper], environment: ["PATH": "/usr/bin:/bin:/usr/sbin", "LAUNCH_CHECK_TEST_HOOKS_ALLOWED": "1"])
        #expect(ran.status == 0, "\(ran.stderr)")
        #expect(ran.stdout.split(separator: "\n").contains("\(sleeper.processIdentifier) 0 /dev/null"), "\(ran.stdout)")
        await stop(sleeper)
    }

    /// Should-fix (round 9): a failed listing (status 1) that did list a
    /// holder is still not complete: 1, not 2, with the holder printed.
    @Test func aFailedListingWithAHolderIsStillNotComplete() async throws {
        let f = try makeFixture()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        let dir = f.directory.appendingPathComponent("held")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try "x".write(to: dir.appendingPathComponent("file"), atomically: true, encoding: .utf8)
        let lsof = try canaryThenFailLsof(f)
        let helper = repoRoot.appendingPathComponent("Scripts/launch-check-helper.pl").path
        let env = ["PATH": "/usr/bin:/bin:/usr/sbin", "HOME": f.home.path, "STUB_MARK": f.mark.path,
                   "LAUNCH_CHECK_TEST_LSOF": lsof.path, "LAUNCH_CHECK_TEST_HOOKS_ALLOWED": "1"]
        let handle = try FileHandle(forReadingFrom: dir.appendingPathComponent("file"))
        defer { try? handle.close() }

        let ran = try await runTool("/usr/bin/perl", [helper, "holders", dir.path, try folderID(dir)], environment: env)
        #expect(ran.status == 1, "\(ran.stdout)\n\(ran.stderr)")
        #expect(ran.stdout.split(separator: "\n").contains { $0.hasPrefix("\(getpid()) ") && $0.hasSuffix("/file") }, "\(ran.stdout)")
        #expect(ran.stderr.contains("not complete"))
    }

    // MARK: 0.9.4 review (round 10): holders checks the folder's ID; truthful recovery lines

    /// Astra (round 10): a decoy is put at the set-aside folder's hidden
    /// name before holders opens its canary (the original moved aside, a
    /// file in it still held open by a process of ours), and the original
    /// is put back at that name while lsof runs. holders must refuse: the
    /// canary is not the folder the check set aside (CACHE_ID). Nothing is
    /// deleted, the held file is the very same file, and its late write
    /// lands.
    @Test func aDecoyAtTheHeldNameBeforeTheCanaryIsNotInventoried() async throws {
        let f = try makeFixture()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        let sub = f.cache.appendingPathComponent("logs")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        let original = #"{"written":"before the check"}"#
        try original.write(to: f.cache.appendingPathComponent("status.json"), atomically: true, encoding: .utf8)
        try "early\n".write(to: sub.appendingPathComponent("late.log"), atomically: true, encoding: .utf8)
        let inode = try FileManager.default.attributesOfItem(atPath: sub.appendingPathComponent("late.log").path)[.systemFileNumber] as? NSNumber
        let holder = try OwnedChild.spawn(try await buildHolder(in: f.directory).path,
                                          [sub.appendingPathComponent("late.log").path, f.mark.path])
        defer { killNow(holder) }
        let opened = await waitUntilTrue(within: 10) { FileManager.default.fileExists(atPath: f.mark.appendingPathComponent("opened").path) }
        if !opened { await stop(holder) }
        try #require(opened, "the holder did not open late.log")
        var extra = try helperHook(f, """
            holders-before-canary) echo "$2" > "$STUB_MARK/held"; mv "$2" "$2.orig" && mkdir -p "$2/logs" ;;
            """)
        // The original goes back to the hidden name while lsof runs (if
        // lsof is run at all), so the name and the contents match again.
        let lsof = f.directory.appendingPathComponent("lsof-swap-back")
        try writeScript("""
            #!/bin/sh
            echo called >> "$STUB_MARK/lsof"
            h=$(cat "$STUB_MARK/held" 2>/dev/null)
            if [ -n "$h" ] && [ -d "$h.orig" ]; then mv "$h" "$h.decoy" && mv "$h.orig" "$h"; fi
            exec /usr/sbin/lsof "$@"
            """, to: lsof)
        extra["LAUNCH_CHECK_TEST_LSOF"] = lsof.path

        let ran = try await launchCheck(f, testHooks: true, extra: extra)
        let held = try #require(read(f.mark.appendingPathComponent("held"))?.trimmingCharacters(in: .whitespacesAndNewlines))
        #expect(helperHookCalls(f)?.hasPrefix("holders-before-canary\n") == true, "\(helperHookCalls(f) ?? "")")
        // Refused before the walk and before lsof.
        #expect(helperHookCalls(f)?.contains("holders-after-canary") == false, "\(helperHookCalls(f) ?? "")")
        #expect(!FileManager.default.fileExists(atPath: f.mark.appendingPathComponent("lsof").path))
        #expect(ran.status == 1, "\(ran.stdout)\n\(ran.stderr)")
        #expect(ran.stdout.contains("launch-check: run 1/1 OK"))
        #expect(ran.stderr.contains("is not the folder"), "\(ran.stderr)")
        #expect(ran.stderr.contains("did not put back \(f.cache.path): the files open in it could not be listed"), "\(ran.stderr)")
        #expect(ran.stderr.contains("nothing in it was deleted"))
        // The very file it holds, wherever the original is now (its hidden
        // name moved to .orig by the hook), with what the launch wrote.
        let candidates = [URL(fileURLWithPath: held + ".orig"), URL(fileURLWithPath: held), f.cache]
        let home = candidates.first { dir in
            (try? FileManager.default.attributesOfItem(atPath: dir.appendingPathComponent("logs/late.log").path)[.systemFileNumber] as? NSNumber) == inode
        }
        let kept = try #require(home, "late.log (inode \(inode ?? -1)) is gone from \(candidates.map(\.path))")
        #expect(read(kept.appendingPathComponent("status.json"))?.contains("by the launch") == true)
        let copy = try #require(keptCopy(ran.stderr))
        #expect(read(copy.appendingPathComponent("status.json")) == original)
        #expect(holder.isRunning)
        try Data().write(to: f.mark.appendingPathComponent("go"))
        #expect(await waitUntilTrue(within: 10) { FileManager.default.fileExists(atPath: f.mark.appendingPathComponent("written").path) })
        #expect(read(kept.appendingPathComponent("logs/late.log")) == "early\nlate\n")
        await stop(holder)
    }

    /// holders itself: a folder that is not the given ID, or no ID at all,
    /// is 1, and lsof is never run (nothing is listed for the wrong
    /// folder); with a decoy put at the name before the canary opens, the
    /// original's ID is refused the same way. With the right ID it is 0.
    @Test func holdersRefusesAFolderThatIsNotTheGivenID() async throws {
        let f = try makeFixture()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        let dir = f.directory.appendingPathComponent("held")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try "x".write(to: dir.appendingPathComponent("file"), atomically: true, encoding: .utf8)
        let lsof = f.directory.appendingPathComponent("lsof-record")
        try writeScript("#!/bin/sh\necho called >> \"$STUB_MARK/lsof\"\nexec /usr/sbin/lsof \"$@\"\n", to: lsof)
        let helper = repoRoot.appendingPathComponent("Scripts/launch-check-helper.pl").path
        let env = ["PATH": "/usr/bin:/bin:/usr/sbin", "HOME": f.home.path, "STUB_MARK": f.mark.path,
                   "LAUNCH_CHECK_TEST_LSOF": lsof.path, "LAUNCH_CHECK_TEST_HOOKS_ALLOWED": "1"]
        let id = try folderID(dir)
        let other = try folderID(f.directory)
        let lsofCalls = f.mark.appendingPathComponent("lsof")

        let wrong = try await runTool("/usr/bin/perl", [helper, "holders", dir.path, other], environment: env)
        #expect(wrong.status == 1, "\(wrong.stdout)\n\(wrong.stderr)")
        #expect(wrong.stderr.contains("is not the folder \(other)"), "\(wrong.stderr)")
        let none = try await runTool("/usr/bin/perl", [helper, "holders", dir.path], environment: env)
        #expect(none.status == 1, "\(none.stdout)\n\(none.stderr)")
        #expect(none.stderr.contains("no device:inode given"), "\(none.stderr)")
        #expect(!FileManager.default.fileExists(atPath: lsofCalls.path))

        let hook = try helperHook(f, """
            holders-before-canary) mv "$2" "$2.orig" && mkdir "$2" ;;
            """)
        let swapped = try await runTool("/usr/bin/perl", [helper, "holders", dir.path, id], environment: env.merging(hook) { $1 })
        #expect(swapped.status == 1, "\(swapped.stdout)\n\(swapped.stderr)")
        #expect(swapped.stderr.contains("is not the folder \(id)"), "\(swapped.stderr)")
        #expect(!FileManager.default.fileExists(atPath: lsofCalls.path))
        #expect(read(f.directory.appendingPathComponent("held.orig/file")) == "x")

        let right = try await runTool("/usr/bin/perl", [helper, "holders", f.directory.appendingPathComponent("held.orig").path,
                                                        id], environment: env)
        #expect(right.status == 0, "\(right.stdout)\n\(right.stderr)")
        #expect(read(lsofCalls) == "called\n")
    }

    /// Sol (round 10): holders on a relative path (from a working folder
    /// where it is) with the right ID is not refused for "changed while it
    /// was read" after its chdir('/'): 0, and 2 with a file held open.
    @Test func holdersOnARelativePathIsNotFalselyRefused() async throws {
        let f = try makeFixture()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        let dir = f.directory.appendingPathComponent("held")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try "x".write(to: dir.appendingPathComponent("file"), atomically: true, encoding: .utf8)
        let helper = repoRoot.appendingPathComponent("Scripts/launch-check-helper.pl").path
        let env = ["PATH": "/usr/bin:/bin:/usr/sbin", "HOME": f.home.path]
        let id = try folderID(dir)
        let script = "cd \"$1\" && exec /usr/bin/perl \"$0\" holders held \"$2\""

        let free = try await runTool("/bin/sh", ["-c", script, helper, f.directory.path, id], environment: env)
        #expect(free.status == 0, "\(free.stdout)\n\(free.stderr)")
        #expect(!free.stderr.contains("changed while it was read"), "\(free.stderr)")
        let handle = try FileHandle(forReadingFrom: dir.appendingPathComponent("file"))
        defer { try? handle.close() }
        let held = try await runTool("/bin/sh", ["-c", script, helper, f.directory.path, id], environment: env)
        #expect(held.status == 2, "\(held.stdout)\n\(held.stderr)")
        #expect(held.stdout.split(separator: "\n").contains { $0.hasPrefix("\(getpid()) ") && $0.hasSuffix("/file") }, "\(held.stdout)")
    }

    /// Sol (round 10): a listing that exits 0 and shows a holder but not
    /// the canary is not complete: 1 (canary missing), not 2.
    @Test func aListingWithAHolderButNoCanaryIsNotComplete() async throws {
        let f = try makeFixture()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        let dir = f.directory.appendingPathComponent("held")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("file")
        try "x".write(to: file, atomically: true, encoding: .utf8)
        var st = stat()
        try #require(lstat(file.path, &st) == 0)
        let lsof = f.directory.appendingPathComponent("lsof-holder-only")
        try writeScript("""
            #!/bin/sh
            printf 'p%s\\nf9\\nD0x%x\\ni%s\\nn%s\\n' \(getpid()) \(UInt32(bitPattern: st.st_dev)) \(st.st_ino) '\(file.path)'
            exit 0
            """, to: lsof)
        let helper = repoRoot.appendingPathComponent("Scripts/launch-check-helper.pl").path
        let env = ["PATH": "/usr/bin:/bin:/usr/sbin", "HOME": f.home.path,
                   "LAUNCH_CHECK_TEST_LSOF": lsof.path, "LAUNCH_CHECK_TEST_HOOKS_ALLOWED": "1"]

        let ran = try await runTool("/usr/bin/perl", [helper, "holders", dir.path, try folderID(dir)], environment: env)
        #expect(ran.status == 1, "\(ran.stdout)\n\(ran.stderr)")
        #expect(ran.stdout.contains("\(getpid()) 9 \(file.path)"), "\(ran.stdout)")
        #expect(ran.stderr.contains("did not list this process's own handle"), "\(ran.stderr)")
    }

    /// Sol (round 10, a): the first putback rename fails (EACCES: the hook
    /// moves the checked folder away, puts a decoy at its hidden name and
    /// makes the folder they are in read-only). The message must not say
    /// the checked folder is still at the hidden name; it names the failed
    /// rename and where the checked folder is. Nothing is deleted.
    @Test(.disabled(if: runningAsRoot, rootSkipReason)) func aFailedPutbackRenameSaysWhereTheCheckedFolderIs() async throws {
        let f = try makeFixture()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        let caches = f.cache.deletingLastPathComponent()
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: caches.path) }
        try FileManager.default.createDirectory(at: f.cache, withIntermediateDirectories: true)
        let original = #"{"written":"before the check"}"#
        try original.write(to: f.cache.appendingPathComponent("status.json"), atomically: true, encoding: .utf8)
        let moved = f.directory.appendingPathComponent("moved-held")
        var extra = try helperHook(f, """
            putback-before-rename) echo "$2" > "$STUB_MARK/decoy"; mv "$2" "\(moved.path)" && mkdir "$2" && echo decoy > "$2/status.json" && chmod 555 "$(dirname "$2")" ;;
            """)
        extra["LAUNCH_CHECK_TEST_LSOF"] = try failingLsof(f).path

        let ran = try await launchCheck(f, testHooks: true, extra: extra)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: caches.path)
        #expect(helperHookCalls(f)?.hasSuffix("putback-before-rename\n") == true, "\(helperHookCalls(f) ?? "")")
        #expect(ran.status == 1, "\(ran.stdout)\n\(ran.stderr)")
        #expect(ran.stderr.contains("did not put back \(f.cache.path): the files open in it could not be listed"), "\(ran.stderr)")
        #expect(!ran.stderr.contains("where it still is"), "\(ran.stderr)")
        #expect(ran.stderr.contains("the checked folder is at ") && ran.stderr.contains("/moved-held"), "\(ran.stderr)")
        #expect(ran.stderr.contains("Permission denied"), "\(ran.stderr)")
        #expect(ran.stderr.contains("nothing in it was deleted"))
        // As said: the checked folder intact where it was moved, the decoy
        // at the hidden name, nothing at the cache path.
        #expect(read(moved.appendingPathComponent("status.json"))?.contains("by the launch") == true)
        #expect(FileManager.default.fileExists(atPath: moved.appendingPathComponent("insights.json").path))
        let decoy = URL(fileURLWithPath: try #require(read(f.mark.appendingPathComponent("decoy")))
            .trimmingCharacters(in: .whitespacesAndNewlines))
        #expect(read(decoy.appendingPathComponent("status.json")) == "decoy\n")
        #expect(!FileManager.default.fileExists(atPath: f.cache.path))
        let copy = try #require(keptCopy(ran.stderr))
        #expect(read(copy.appendingPathComponent("status.json")) == original)
    }

    /// Sol (round 10, b): the decoy the rename moved to the cache path is
    /// taken from there by something else (the hook) before it can be
    /// moved off. The message must not say it is at the cache path: there
    /// is nothing there (checked), and where it went is not known.
    @Test func aDecoyGoneFromTheCachePathBeforeItIsMovedOffIsNotSaidToBeThere() async throws {
        let f = try makeFixture()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        try FileManager.default.createDirectory(at: f.cache, withIntermediateDirectories: true)
        let original = #"{"written":"before the check"}"#
        try original.write(to: f.cache.appendingPathComponent("status.json"), atomically: true, encoding: .utf8)
        let moved = f.directory.appendingPathComponent("moved-held")
        let taken = f.directory.appendingPathComponent("decoy-taken")
        var extra = try helperHook(f, """
            putback-before-rename) mv "$2" "\(moved.path)" && mkdir "$2" && echo decoy > "$2/status.json" ;;
            putback-after-rename) mv "$3" "\(taken.path)" ;;
            """)
        extra["LAUNCH_CHECK_TEST_LSOF"] = try failingLsof(f).path

        let ran = try await launchCheck(f, testHooks: true, extra: extra)
        #expect(helperHookCalls(f)?.hasSuffix("putback-before-rename\nputback-after-rename\n") == true, "\(helperHookCalls(f) ?? "")")
        #expect(ran.status == 1, "\(ran.stdout)\n\(ran.stderr)")
        #expect(ran.stderr.contains("did not put back \(f.cache.path)"), "\(ran.stderr)")
        #expect(!ran.stderr.contains("now is not the checked folder"), "\(ran.stderr)")
        #expect(!ran.stderr.contains("could not be moved off it ("), "\(ran.stderr)")
        #expect(ran.stderr.contains("nothing is at "), "\(ran.stderr)")
        #expect(ran.stderr.contains("where it is now is not known"), "\(ran.stderr)")
        #expect(ran.stderr.contains("the checked folder is at ") && ran.stderr.contains("/moved-held"), "\(ran.stderr)")
        #expect(ran.stderr.contains("nothing in it was deleted"))
        #expect(!FileManager.default.fileExists(atPath: f.cache.path))
        #expect(read(taken.appendingPathComponent("status.json")) == "decoy\n")
        #expect(read(moved.appendingPathComponent("status.json"))?.contains("by the launch") == true)
        let copy = try #require(keptCopy(ran.stderr))
        #expect(read(copy.appendingPathComponent("status.json")) == original)
    }

    /// Sol (round 10, c): restore's rename back takes a decoy, which can't
    /// be moved off the cache path (the folder they are in made read-only
    /// right after): exit 8 on the restore path. The checked folder was
    /// already emptied and refilled from the copy, so the message must not
    /// say nothing in it was deleted; it says so, and names the copy.
    @Test(.disabled(if: runningAsRoot, rootSkipReason)) func aRestoreThatLeavesADecoyAtTheCachePathSaysTheFolderWasRefilled() async throws {
        let f = try makeFixture()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        let caches = f.cache.deletingLastPathComponent()
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: caches.path) }
        try FileManager.default.createDirectory(at: f.cache, withIntermediateDirectories: true)
        let original = #"{"written":"before the check"}"#
        try original.write(to: f.cache.appendingPathComponent("status.json"), atomically: true, encoding: .utf8)
        let moved = f.directory.appendingPathComponent("moved-held")
        let extra = try helperHook(f, """
            restore-before-rename) mv "$2" "\(moved.path)" && mkdir "$2" && echo decoy > "$2/status.json" ;;
            restore-after-rename) chmod 555 "$(dirname "$2")" ;;
            """)

        let ran = try await launchCheck(f, testHooks: true, extra: extra)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: caches.path)
        #expect(helperHookCalls(f)?.hasSuffix("restore-before-rename\nrestore-after-rename\n") == true, "\(helperHookCalls(f) ?? "")")
        #expect(ran.status == 1, "\(ran.stdout)\n\(ran.stderr)")
        #expect(ran.stderr.contains("did not put back \(f.cache.path): once set aside as"), "\(ran.stderr)")
        #expect(ran.stderr.contains("what is at \(f.cache.path) now is not the checked folder"), "\(ran.stderr)")
        #expect(!ran.stderr.contains("nothing in it was deleted"), "\(ran.stderr)")
        let copy = try #require(keptCopy(ran.stderr))
        #expect(ran.stderr.contains("the checked folder was emptied and refilled from the copy in \(copy.path)"), "\(ran.stderr)")
        #expect(ran.stderr.contains("the checked folder is at ") && ran.stderr.contains("/moved-held"), "\(ran.stderr)")
        // As said: the decoy at the cache path, untouched; the checked
        // folder refilled with the copy where it was moved; the copy kept.
        #expect(read(f.cache.appendingPathComponent("status.json")) == "decoy\n")
        #expect(read(moved.appendingPathComponent("status.json")) == original)
        #expect(read(copy.appendingPathComponent("status.json")) == original)
    }

    /// Round 4's flake: stopOthers returns only once the other Tankard's
    /// sleeper is gone (started the way the stub and the hooks start it:
    /// in the background of a shell that exits), and it sends no signal.
    @Test func anOtherTankardIsGoneOnceStopOthersReturns() async throws {
        let f = try makeFixture()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        let sleeper = try await buildStoppableSleeper(in: f.directory)
        try FileManager.default.createDirectory(at: f.otherTankard.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: sleeper, to: f.otherTankard)
        defer { stopOthers(f) }
        _ = try await runTool("/bin/sh", ["-c", "\"$0\" 30 </dev/null >/dev/null 2>&1 & echo $! > \"$STUB_MARK/otherpid\"", f.otherTankard.path],
                              environment: f.environment)
        let pid = try #require(Int32(read(f.mark.appendingPathComponent("otherpid"))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""))
        #expect(await waitUntilTrue(within: 5) { await processRow(pid) == f.otherTankard.path })

        stopOthers(f)
        let gone = kill(pid, 0) != 0 && (errno == ESRCH || errno == EPERM)
        #expect(gone, "pid \(pid) still running right after stopOthers returned")
    }

    // MARK: 0.9.4 review (round 11): a message says only what a lookup found

    /// The lookups a cleanup message prints (`[facts: …]`, the helper's
    /// `What a message may say`): the checked folder's device:inode, and
    /// for each path looked up (by that path: `lstat PATH = …` or `stat
    /// PATH = …`) every result printed for it (`device:inode`, `absent`,
    /// `unknown (ERRNO, text)`). What was seen through a handle (`lstat
    /// NAME (in the folder that was …) = …`) names no path and is left out.
    private struct MessageFacts {
        var checked: Set<String> = []
        var lookups: [String: [(how: String, result: String)]] = [:]
        func results(_ path: String) -> [String] { (lookups[path] ?? []).map(\.result) }
    }

    private func messageFacts(_ text: String) -> MessageFacts {
        var facts = MessageFacts()
        for group in text.matches(of: /\[facts: ([^\]]*)\]/) {
            for entry in group.1.components(separatedBy: "; ") {
                if let m = entry.wholeMatch(of: /the checked folder = (\d+:\d+)/) {
                    facts.checked.insert(String(m.1))
                } else if let m = entry.wholeMatch(of: /(lstat|stat) (\/\S*) = (.+)/) {
                    facts.lookups[String(m.2), default: []].append((String(m.1), String(m.3)))
                }
            }
        }
        return facts
    }

    /// A path as a message's sentence gives it, without the punctuation
    /// that follows it there.
    private func claimedPath(_ raw: Substring) -> String {
        var path = String(raw)
        while let last = path.last, ".,;:".contains(last) { path.removeLast() }
        return path
    }

    /// The diagnostics in `text`, each with its own facts: a line is cut
    /// after each `[facts: …]`, so each piece is the text a group of facts
    /// was printed for (the helper's line, then launch-check.sh's own
    /// lookups after it), plus whatever follows the last group. Claims
    /// are checked only against the facts of their own piece.
    private func diagnostics(_ text: String) -> [String] {
        var pieces: [String] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            var rest = Substring(line)
            while let m = rest.firstMatch(of: /\[facts: [^\]]*\]/) {
                pieces.append(String(rest[..<m.range.upperBound]))
                rest = rest[m.range.upperBound...]
            }
            if !rest.isEmpty { pieces.append(String(rest)) }
        }
        return pieces
    }

    /// Every claim `text` makes about where something is, checked against
    /// the lookups printed for it (its own diagnostic's `[facts: …]`, never
    /// another one's): a path is given as where the checked folder (or
    /// what took its place, by device:inode) is only if a lookup of that
    /// very path found that device:inode; "nothing is at PATH" only if a
    /// lookup of it said absent; "could not be told" only with a lookup of
    /// it that failed; "(something, another folder) appeared at PATH" only
    /// with a lookup of that path (and "another folder" only when it found
    /// one that is not the checked folder). Returns (the claims found,
    /// what is wrong).
    private func locationClaims(_ text: String) -> (claims: [String], problems: [String]) {
        var claims: [String] = [], problems: [String] = []
        for piece in diagnostics(text) {
            let found = pieceClaims(piece)
            claims += found.claims
            problems += found.problems
        }
        return (claims, problems)
    }

    private func pieceClaims(_ text: String) -> (claims: [String], problems: [String]) {
        let facts = messageFacts(text)
        var claims: [String] = [], problems: [String] = []
        func check(_ claim: String, _ path: String, _ ok: ([String]) -> Bool) {
            claims.append(claim)
            if !ok(facts.results(path)) { problems.append("not backed: \"\(claim)\" (lookups of \(path) in its diagnostic: \(facts.results(path)))") }
        }
        let isChecked: ([String]) -> Bool = { results in results.contains { facts.checked.contains($0) } }
        let isOther: ([String]) -> Bool = { results in results.contains { $0.wholeMatch(of: /\d+:\d+/) != nil && !facts.checked.contains($0) } }
        for m in text.matches(of: /the checked folder is at (\/\S+)/) {
            check(String(m.0), claimedPath(m.1), isChecked)
        }
        for m in text.matches(of: /The checked folder is in (\/\S+)/) {
            check(String(m.0), claimedPath(m.1), isChecked)
        }
        for m in text.matches(of: /nothing is at (\/\S+)/) {
            check(String(m.0), claimedPath(m.1)) { $0.contains("absent") }
        }
        for m in text.matches(of: /what is at (\/\S+) \((\d+:\d+)\) is not the checked folder/) {
            let id = String(m.2)
            check(String(m.0), claimedPath(m.1)) { $0.contains(id) && !facts.checked.contains(id) }
        }
        for m in text.matches(of: /what is at (\/\S+) now is not the checked folder \(it is (\d+:\d+)/) {
            let id = String(m.2)
            check(String(m.0), claimedPath(m.1)) { $0.contains(id) && !facts.checked.contains(id) }
        }
        for m in text.matches(of: /\((\d+:\d+), not the checked (?:one|folder)\) is at (\/\S+)/) {
            let id = String(m.1)
            check(String(m.0), claimedPath(m.2)) { $0.contains(id) && !facts.checked.contains(id) }
        }
        for m in text.matches(of: /what is at (\/\S+?)(?: now)?, if anything, could not be told/) {
            check(String(m.0), claimedPath(m.1)) { results in results.contains { $0.hasPrefix("unknown (") } }
        }
        // The collision (code 5): where it was, with what a lookup of that
        // very path finds now.
        // 0.9.7 (Sol r11 SHOULD): the lookup of that very path must have
        // found something (a device:inode); an absent or failed lookup is
        // not evidence of the collision.
        for m in text.matches(of: /something appeared at (\/\S+)/) {
            check(String(m.0), claimedPath(m.1)) { results in results.contains { $0.wholeMatch(of: /\d+:\d+/) != nil } }
        }
        for m in text.matches(of: /another folder appeared at (\/\S+)/) {
            check(String(m.0), claimedPath(m.1), isOther)
        }
        for m in text.matches(of: /did not (?:put back|remove) (\/\S+): another folder appeared there/) {
            check(String(m.0), claimedPath(m.1), isOther)
        }
        if facts.checked.count > 1 { problems.append("more than one checked folder: \(facts.checked)") }
        if !claims.isEmpty && facts.checked.isEmpty { problems.append("claims, but no [facts: …] of their own: \(claims)") }
        return (claims, problems)
    }

    /// The lookups `text` prints, against what is there now (the test has
    /// left everything as the check left it, permissions apart): each
    /// device:inode and each `absent` must still be so. A lookup that
    /// failed (`unknown`) says nothing to check. Returns what is wrong.
    private func staleFacts(_ text: String) -> [String] {
        var wrong: [String] = []
        for (path, seen) in messageFacts(text).lookups {
            for (how, result) in seen where !result.hasPrefix("unknown (") {
                var st = stat()
                let found = (how == "stat" ? stat(path, &st) : lstat(path, &st)) == 0
                let now = found ? "\(UInt32(bitPattern: st.st_dev)):\(st.st_ino)" : (errno == ENOENT || errno == ENOTDIR ? "absent" : "errno \(errno)")
                if now != result { wrong.append("\(how) \(path): the message says \(result), it is \(now)") }
            }
        }
        return wrong
    }

    /// The message family's rule in one place: at least `atLeast` claims
    /// about where something is, each backed by a lookup the message
    /// prints, and each of those lookups true of the disk.
    private func expectOnlyBackedClaims(_ stderr: String, atLeast: Int = 1, _ comment: String = "") {
        let found = locationClaims(stderr)
        #expect(found.problems.isEmpty, "\(comment) \(found.problems)\n\(stderr)")
        #expect(found.claims.count >= atLeast, "\(comment) claims: \(found.claims)\n\(stderr)")
        let stale = staleFacts(stderr)
        #expect(stale.isEmpty, "\(comment) \(stale)\n\(stderr)")
    }

    /// The path with every link in it resolved (/private/var/… for
    /// /var/…), as the helper is given it and as F_GETPATH says it.
    private func physical(_ url: URL) throws -> String {
        guard let p = realpath(url.path, nil) else { throw CocoaError(.fileReadNoSuchFile) }
        defer { free(p) }
        return String(cString: p)
    }

    /// An existing cache folder with one file, as most of these start.
    private func fixtureWithCache(mode: String = "") throws -> (Fixture, String) {
        let f = try makeFixture(mode: mode)
        try FileManager.default.createDirectory(at: f.cache, withIntermediateDirectories: true)
        let original = #"{"written":"before the check"}"#
        try original.write(to: f.cache.appendingPathComponent("status.json"), atomically: true, encoding: .utf8)
        return (f, original)
    }

    /// Round 11 (a), both reviewers: a lookup that fails is not an empty
    /// path. Right before putback's rename the hook takes search
    /// permission off the folder they are in: the rename fails (EACCES),
    /// and so does every lookup of the cache path and the hidden name.
    /// The message must say they could not be looked up, with the error,
    /// never that nothing is at the cache path (the checked folder is
    /// right there, next to it, untouched).
    @Test(.disabled(if: runningAsRoot, rootSkipReason)) func aLookupThatFailsIsNotReportedAsNothingThere() async throws {
        let (f, original) = try fixtureWithCache()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        let caches = f.cache.deletingLastPathComponent()
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: caches.path) }
        let place = try physical(f.cache)
        var extra = try helperHook(f, """
            putback-before-rename) echo "$2" > "$STUB_MARK/held"; chmod 000 "$(dirname "$2")" ;;
            """)
        extra["LAUNCH_CHECK_TEST_LSOF"] = try failingLsof(f).path

        let ran = try await launchCheck(f, testHooks: true, extra: extra)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: caches.path)
        #expect(helperHookCalls(f)?.hasSuffix("putback-before-rename\n") == true, "\(helperHookCalls(f) ?? "")")
        #expect(ran.status == 1, "\(ran.stdout)\n\(ran.stderr)")
        #expect(ran.stderr.contains("did not put back \(f.cache.path): the files open in it could not be listed"), "\(ran.stderr)")
        // Never "nothing is there" for a path that could not be looked up.
        #expect(!ran.stderr.contains("nothing is at "), "\(ran.stderr)")
        let facts = messageFacts(ran.stderr)
        let denied = "unknown (EACCES, Permission denied)"
        for path in [place, f.cache.path] {
            #expect(!facts.results(path).isEmpty && facts.results(path).allSatisfy { $0 == denied }, "\(path): \(ran.stderr)")
        }
        #expect(ran.stderr.contains("what is at \(place), if anything, could not be told (the lookup failed: EACCES, Permission denied)"), "\(ran.stderr)")
        #expect(ran.stderr.contains("what is at \(f.cache.path) now, if anything, could not be told (the lookup failed: EACCES, Permission denied)"), "\(ran.stderr)")
        #expect(ran.stderr.contains("where the checked folder is now could not be told"), "\(ran.stderr)")
        #expect(ran.stderr.contains("look at each of these before deleting anything"), "\(ran.stderr)")
        #expect(ran.stderr.contains("nothing in it was deleted"))
        expectOnlyBackedClaims(ran.stderr, atLeast: 2)
        // As it is: the checked folder at its hidden name, untouched.
        let held = URL(fileURLWithPath: try #require(read(f.mark.appendingPathComponent("held")))
            .trimmingCharacters(in: .whitespacesAndNewlines))
        #expect(!facts.results(held.path).isEmpty && facts.results(held.path).allSatisfy { $0 == denied }, "\(ran.stderr)")
        #expect(read(held.appendingPathComponent("status.json"))?.contains("by the launch") == true)
        #expect(!FileManager.default.fileExists(atPath: f.cache.path))
        let copy = try #require(keptCopy(ran.stderr))
        #expect(read(copy.appendingPathComponent("status.json")) == original)
    }

    /// The same at the helper itself: with the folder they are in not
    /// searchable, putback and restore stop with 1 (nothing is known),
    /// not 7 (seen to be moved or replaced), and `look` says unknown with
    /// the error, absent only for a path a lookup found empty.
    @Test(.disabled(if: runningAsRoot, rootSkipReason)) func theHelperTellsAFailedLookupFromAnEmptyPath() async throws {
        let f = try makeFixture()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        let parent = URL(fileURLWithPath: try physical(f.directory)).appendingPathComponent("p")
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: parent.path) }
        let held = parent.appendingPathComponent(".tankard-launch-check.held.1.000001")
        let dir = parent.appendingPathComponent("cache")
        try FileManager.default.createDirectory(at: held, withIntermediateDirectories: true)
        try "kept".write(to: held.appendingPathComponent("status.json"), atomically: true, encoding: .utf8)
        let id = try folderID(held)
        let environment = ["PATH": "/usr/bin:/bin"]
        func helper(_ arguments: [String]) async throws -> Ran {
            try await runTool("/usr/bin/perl", ["Scripts/launch-check-helper.pl"] + arguments, environment: environment)
        }

        let there = try await helper(["look", id, held.path])
        #expect(there.stdout == "checked\t\(id)\tlstat \(held.path) = \(id)\n", "\(there.stdout)\(there.stderr)")
        let empty = try await helper(["look", id, dir.path])
        #expect(empty.stdout == "absent\t-\tlstat \(dir.path) = absent\n", "\(empty.stdout)\(empty.stderr)")
        // Under a file: ENOTDIR, which is nothing there too.
        let under = try await helper(["look", id, held.appendingPathComponent("status.json/x").path])
        #expect(under.stdout.hasPrefix("absent\t-\t"), "\(under.stdout)\(under.stderr)")

        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: parent.path)
        let denied = "unknown (EACCES, Permission denied)"
        let hidden = try await helper(["look", id, dir.path])
        #expect(hidden.stdout == "unknown\tEACCES, Permission denied\tlstat \(dir.path) = \(denied)\n", "\(hidden.stdout)\(hidden.stderr)")
        for command in [["putback", held.path, dir.path, id], ["restore", held.path, dir.path, id, f.mark.path]] {
            let ran = try await helper(command)
            #expect(ran.status == 1, "\(command[0]): \(ran.status) \(ran.stdout)\(ran.stderr)")
            #expect(!ran.stdout.contains("nothing is at "), "\(command[0]): \(ran.stdout)")
            #expect(ran.stdout.contains("what is at \(dir.path), if anything, could not be told (the lookup failed: EACCES, Permission denied)"), "\(command[0]): \(ran.stdout)")
            #expect(ran.stdout.contains("where the checked folder is now could not be told"), "\(command[0]): \(ran.stdout)")
            #expect(ran.stdout.contains("look at each of these before deleting anything"), "\(command[0]): \(ran.stdout)")
            let facts = messageFacts(ran.stdout)
            #expect(facts.checked == [id], "\(command[0]): \(ran.stdout)")
            #expect(facts.results(dir.path) == [denied] && facts.results(held.path) == [denied], "\(command[0]): \(ran.stdout)")
            #expect(locationClaims(ran.stdout).problems.isEmpty, "\(command[0]): \(ran.stdout)")
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: parent.path)
        // Nothing was touched.
        #expect(read(held.appendingPathComponent("status.json")) == "kept")
        #expect(!FileManager.default.fileExists(atPath: dir.path))
    }

    /// Round 11 (b), both reviewers: what was seen only through the open
    /// handle of the folder they are in is not said to be at a path. Right
    /// before the rename a decoy takes the hidden name; right after it the
    /// hook moves the folder they are in away and makes it read-only, so
    /// the decoy can't be moved off. It is under the cache folder's name
    /// in the moved folder, not at the cache path, where there is nothing:
    /// the message must say just that (and name where a lookup finds it).
    @Test(.disabled(if: runningAsRoot, rootSkipReason)) func aDecoyLeftInAMovedParentIsNotSaidToBeAtTheCachePath() async throws {
        let (f, original) = try fixtureWithCache()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        let place = try physical(f.cache)
        let moved = f.directory.appendingPathComponent("moved-held")
        let oldParent = f.directory.appendingPathComponent("old-caches")
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: oldParent.path) }
        var extra = try helperHook(f, """
            putback-before-rename) mv "$2" "\(moved.path)" && mkdir "$2" && echo decoy > "$2/status.json" ;;
            putback-after-rename) mv "$(dirname "$2")" "\(oldParent.path)" && chmod 555 "\(oldParent.path)" ;;
            """)
        extra["LAUNCH_CHECK_TEST_LSOF"] = try failingLsof(f).path

        let ran = try await launchCheck(f, testHooks: true, extra: extra)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: oldParent.path)
        #expect(helperHookCalls(f)?.hasSuffix("putback-before-rename\nputback-after-rename\n") == true, "\(helperHookCalls(f) ?? "")")
        #expect(ran.status == 1, "\(ran.stdout)\n\(ran.stderr)")
        #expect(ran.stderr.contains("did not put back \(f.cache.path): the files open in it could not be listed"), "\(ran.stderr)")
        // Nothing is at the cache path, and nothing is said to be.
        #expect(!FileManager.default.fileExists(atPath: f.cache.path))
        #expect(!ran.stderr.contains("what is at \(f.cache.path) now is not the checked folder"), "\(ran.stderr)")
        #expect(!ran.stderr.contains("is at \(place):"), "\(ran.stderr)")
        #expect(!ran.stderr.contains("is at \(f.cache.path):"), "\(ran.stderr)")
        #expect(ran.stderr.contains("nothing is at \(f.cache.path) now"), "\(ran.stderr)")
        #expect(ran.stderr.contains("nothing is at \(place)"), "\(ran.stderr)")
        // The decoy: where a lookup finds it, in the moved folder.
        let decoy = URL(fileURLWithPath: try physical(oldParent)).appendingPathComponent(f.cache.lastPathComponent)
        #expect(read(decoy.appendingPathComponent("status.json")) == "decoy\n")
        let decoyID = try folderID(decoy)
        #expect(ran.stderr.contains("what took its place (\(decoyID), not the checked one) is at \(decoy.path), which is \(f.cache.lastPathComponent) in the folder that was "), "\(ran.stderr)")
        #expect(ran.stderr.contains("found by a lookup made after the rename of that name off it failed: EACCES, Permission denied"), "\(ran.stderr)")
        #expect(ran.stderr.contains("look at each of these before deleting anything"), "\(ran.stderr)")
        let facts = messageFacts(ran.stderr)
        #expect(facts.results(decoy.path).contains(decoyID), "\(ran.stderr)")
        #expect(facts.results(place).allSatisfy { $0 == "absent" } && !facts.results(place).isEmpty, "\(ran.stderr)")
        #expect(ran.stderr.contains("the checked folder is at ") && ran.stderr.contains("/moved-held"), "\(ran.stderr)")
        #expect(ran.stderr.contains("nothing in it was deleted"))
        expectOnlyBackedClaims(ran.stderr, atLeast: 4)
        #expect(read(moved.appendingPathComponent("status.json"))?.contains("by the launch") == true)
        let copy = try #require(keptCopy(ran.stderr))
        #expect(read(copy.appendingPathComponent("status.json")) == original)
    }

    /// And when it could be moved off (Astra): it went back to the hidden
    /// name in the moved folder, so it is not at the hidden name's old
    /// path either. The message names where a lookup finds it.
    @Test func aDecoyMovedOffInAMovedParentIsNamedWhereALookupFindsIt() async throws {
        let (f, original) = try fixtureWithCache()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        let place = try physical(f.cache)
        let moved = f.directory.appendingPathComponent("moved-held")
        let oldParent = f.directory.appendingPathComponent("old-caches")
        var extra = try helperHook(f, """
            putback-before-rename) echo "$2" > "$STUB_MARK/decoy"; mv "$2" "\(moved.path)" && mkdir "$2" && echo decoy > "$2/status.json" ;;
            putback-after-rename) mv "$(dirname "$2")" "\(oldParent.path)" ;;
            """)
        extra["LAUNCH_CHECK_TEST_LSOF"] = try failingLsof(f).path

        let ran = try await launchCheck(f, testHooks: true, extra: extra)
        #expect(helperHookCalls(f)?.hasSuffix("putback-before-rename\nputback-after-rename\n") == true, "\(helperHookCalls(f) ?? "")")
        #expect(ran.status == 1, "\(ran.stdout)\n\(ran.stderr)")
        #expect(ran.stderr.contains("did not put back \(f.cache.path): the files open in it could not be listed"), "\(ran.stderr)")
        // Where the hidden name was: nothing is there now (the folder it
        // was in is gone from that path), and nothing is said to be.
        let was = try #require(read(f.mark.appendingPathComponent("decoy"))).trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(!FileManager.default.fileExists(atPath: was))
        #expect(!ran.stderr.contains("is at \(was)"), "\(ran.stderr)")
        let decoy = URL(fileURLWithPath: try physical(oldParent)).appendingPathComponent(URL(fileURLWithPath: was).lastPathComponent)
        #expect(read(decoy.appendingPathComponent("status.json")) == "decoy\n")
        #expect(ran.stderr.contains("what took its place (\(try folderID(decoy)), not the checked one) is at \(decoy.path)"), "\(ran.stderr)")
        #expect(ran.stderr.contains("nothing is at \(place)") && ran.stderr.contains("nothing is at \(f.cache.path) now"), "\(ran.stderr)")
        #expect(ran.stderr.contains("the checked folder is at ") && ran.stderr.contains("/moved-held"), "\(ran.stderr)")
        expectOnlyBackedClaims(ran.stderr, atLeast: 4)
        #expect(read(moved.appendingPathComponent("status.json"))?.contains("by the launch") == true)
        let copy = try #require(keptCopy(ran.stderr))
        #expect(read(copy.appendingPathComponent("status.json")) == original)
    }

    // Round 11 (c): one test per message family (launch-check.sh's
    // cleanup messages by restore_cache's code, and the helper's line in
    // them): every claim about where something is is backed by a lookup
    // the message prints, and those lookups are true of the disk.

    /// 3: the folder at the cache path is not the one that was copied.
    @Test func theReplacedFolderMessageSaysOnlyWhatALookupFound() async throws {
        let (f, _) = try fixtureWithCache(mode: "replace")
        defer { try? FileManager.default.removeItem(at: f.directory) }
        let ran = try await launchCheck(f)
        #expect(ran.status == 1, "\(ran.stdout)\n\(ran.stderr)")
        #expect(ran.stderr.contains("did not put back \(f.cache.path): what the cleanup found there was not the folder that was copied"), "\(ran.stderr)")
        #expect(ran.stderr.contains("what is at \(f.cache.path) now is not the checked folder (it is \(try folderID(f.cache)))"), "\(ran.stderr)")
        #expect(messageFacts(ran.stderr).results(f.cache.path) == [try folderID(f.cache)], "\(ran.stderr)")
        expectOnlyBackedClaims(ran.stderr)
    }

    /// 3, for a folder the check made.
    @Test func theReplacedMadeFolderMessageSaysOnlyWhatALookupFound() async throws {
        let f = try makeFixture(mode: "replace")
        defer { try? FileManager.default.removeItem(at: f.directory) }
        let ran = try await launchCheck(f)
        #expect(ran.status == 1, "\(ran.stdout)\n\(ran.stderr)")
        #expect(ran.stderr.contains("did not remove \(f.cache.path): there was none before the check"), "\(ran.stderr)")
        #expect(ran.stderr.contains("what is at \(f.cache.path) now is not the checked folder (it is \(try folderID(f.cache)))"), "\(ran.stderr)")
        expectOnlyBackedClaims(ran.stderr)
    }

    /// 4: another writer, and the folder went back untouched: it is said
    /// to be at the cache path because a lookup found it there.
    @Test func theOtherWriterMessageSaysOnlyWhatALookupFound() async throws {
        let (f, _) = try fixtureWithCache()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        let id = try folderID(f.cache)
        let hook = try cleanupHook(f, at: "after-exit", """
            echo 'written by the other Tankard' > "$c/other-writer.json"
            """)
        let ran = try await launchCheck(f, testHooks: true, extra: hook)
        #expect(ran.status == 1, "\(ran.stdout)\n\(ran.stderr)")
        #expect(ran.stderr.contains("did not put back \(f.cache.path): another Tankard wrote to it after the launched app had quit"), "\(ran.stderr)")
        #expect(ran.stderr.contains("the checked folder is at \(f.cache.path) [facts: the checked folder = \(id); lstat \(f.cache.path) = \(id)]"), "\(ran.stderr)")
        #expect(!ran.stderr.contains("before deleting anything"), "\(ran.stderr)")
        expectOnlyBackedClaims(ran.stderr)
    }

    /// 5: another folder at the cache path, the checked one at its hidden
    /// name: both looked up, both said.
    @Test func theOtherFolderMessageSaysOnlyWhatALookupFound() async throws {
        let (f, _) = try fixtureWithCache()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        let id = try folderID(f.cache)
        let hook = try cleanupHook(f, at: "before-delete", """
            mkdir -p "$c" && echo 'written by the other Tankard' > "$c/other-writer.json"
            """)
        let ran = try await launchCheck(f, testHooks: true, extra: hook)
        #expect(ran.status == 1, "\(ran.stdout)\n\(ran.stderr)")
        #expect(ran.stderr.contains("did not put back \(f.cache.path): another folder appeared there during the cleanup"), "\(ran.stderr)")
        let name = try #require(try heldFolders(f).first)
        let held = try physical(f.cache.deletingLastPathComponent().appendingPathComponent(name))
        #expect(try folderID(URL(fileURLWithPath: held)) == id)
        #expect(ran.stderr.contains("The checked folder is in \(held). "), "\(ran.stderr)")
        #expect(ran.stderr.contains("what is at \(f.cache.path) now is not the checked folder (it is \(try folderID(f.cache)))"), "\(ran.stderr)")
        let facts = messageFacts(ran.stderr)
        #expect(facts.checked == [id] && facts.results(held) == [id], "\(ran.stderr)")
        expectOnlyBackedClaims(ran.stderr, atLeast: 2)
    }

    /// 6: the cache path can't be looked up at the cleanup (the folder it
    /// is in lost search permission after the launch). That is not "it is
    /// gone": nothing is made again or removed, and the message says the
    /// lookup failed.
    @Test(.disabled(if: runningAsRoot, rootSkipReason)) func aCachePathThatCannotBeLookedUpIsNotTakenForGone() async throws {
        let (f, original) = try fixtureWithCache()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        let caches = f.cache.deletingLastPathComponent()
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: caches.path) }
        let hook = try cleanupHook(f, at: "after-exit", """
            chmod 000 "$(dirname "$c")"
            """)
        let ran = try await launchCheck(f, testHooks: true, extra: hook)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: caches.path)
        #expect(read(f.mark.appendingPathComponent("hook")) == "after-exit\n")
        #expect(ran.status == 1, "\(ran.stdout)\n\(ran.stderr)")
        #expect(ran.stderr.contains("did not put back \(f.cache.path): it could not be read or set aside; nothing in it was deleted"), "\(ran.stderr)")
        #expect(ran.stderr.contains("what is at \(f.cache.path) now, if anything, could not be told (the lookup failed: EACCES, Permission denied)"), "\(ran.stderr)")
        #expect(ran.stderr.contains("look at each of these before deleting anything"), "\(ran.stderr)")
        #expect(!ran.stderr.contains("once set aside as"), "\(ran.stderr)")
        #expect(!ran.stderr.contains("nothing is at "), "\(ran.stderr)")
        #expect(messageFacts(ran.stderr).results(f.cache.path) == ["unknown (EACCES, Permission denied)"], "\(ran.stderr)")
        expectOnlyBackedClaims(ran.stderr)
        // Untouched: what the launch wrote, and nothing made next to it.
        #expect(read(f.cache.appendingPathComponent("status.json"))?.contains("by the launch") == true)
        #expect(names(caches) == [f.cache.lastPathComponent])
        let copy = try #require(keptCopy(ran.stderr))
        #expect(read(copy.appendingPathComponent("status.json")) == original)
    }

    /// 7 (putting back untouched): the decoy went back to the hidden name.
    @Test func theMovedOrReplacedMessageSaysOnlyWhatALookupFound() async throws {
        let (f, _) = try fixtureWithCache()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        let moved = f.directory.appendingPathComponent("moved-held")
        var extra = try helperHook(f, """
            putback-before-rename) echo "$2" > "$STUB_MARK/decoy"; mv "$2" "\(moved.path)" && mkdir "$2" && echo decoy > "$2/status.json" ;;
            """)
        extra["LAUNCH_CHECK_TEST_LSOF"] = try failingLsof(f).path
        let ran = try await launchCheck(f, testHooks: true, extra: extra)
        #expect(ran.status == 1, "\(ran.stdout)\n\(ran.stderr)")
        #expect(ran.stderr.contains("was moved or replaced"), "\(ran.stderr)")
        let decoy = URL(fileURLWithPath: try #require(read(f.mark.appendingPathComponent("decoy")))
            .trimmingCharacters(in: .whitespacesAndNewlines))
        #expect(ran.stderr.contains("what took its place (\(try folderID(decoy)), not the checked one) is at \(decoy.path)"), "\(ran.stderr)")
        #expect(ran.stderr.contains("the checked folder is at \(try physical(moved));"), "\(ran.stderr)")
        #expect(ran.stderr.contains("nothing is at \(try physical(f.cache.deletingLastPathComponent()))/\(f.cache.lastPathComponent);"), "\(ran.stderr)")
        #expect(ran.stderr.contains("nothing is at \(f.cache.path) now"), "\(ran.stderr)")
        #expect(!ran.stderr.contains("before deleting anything"), "\(ran.stderr)")
        expectOnlyBackedClaims(ran.stderr, atLeast: 4)
    }

    /// 7 (restore): the set-aside folder was moved after it was emptied.
    @Test func theMovedWhileRestoringMessageSaysOnlyWhatALookupFound() async throws {
        let (f, _) = try fixtureWithCache()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        let moved = f.directory.appendingPathComponent("moved-held")
        let hook = try cleanupHook(f, at: "after-empty", """
            h=$(ls -d "$(dirname "$c")"/.tankard-launch-check.held.* | head -1)
            mv "$h" "\(moved.path)" && mkdir "$h" && echo decoy > "$h/status.json"
            """)
        let ran = try await launchCheck(f, testHooks: true, extra: hook)
        #expect(ran.status == 1, "\(ran.stdout)\n\(ran.stderr)")
        #expect(ran.stderr.contains("did not put back \(f.cache.path): once set aside as"), "\(ran.stderr)")
        let copy = try #require(keptCopy(ran.stderr))
        #expect(ran.stderr.contains("the checked folder was emptied and refilled from the copy in \(copy.path); nothing was moved to "), "\(ran.stderr)")
        #expect(ran.stderr.contains("the checked folder is at \(try physical(moved));"), "\(ran.stderr)")
        expectOnlyBackedClaims(ran.stderr, atLeast: 3)
    }

    /// 7, for a folder the check made.
    @Test func theMovedMadeFolderMessageSaysOnlyWhatALookupFound() async throws {
        let f = try makeFixture()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        let moved = f.directory.appendingPathComponent("moved-held")
        let hook = try cleanupHook(f, at: "after-empty", """
            h=$(ls -d "$(dirname "$c")"/.tankard-launch-check.held.* | head -1)
            mv "$h" "\(moved.path)" && mkdir "$h"
            """)
        let ran = try await launchCheck(f, testHooks: true, extra: hook)
        #expect(ran.status == 1, "\(ran.stdout)\n\(ran.stderr)")
        #expect(ran.stderr.contains("did not remove the folder made for the check: once set aside as"), "\(ran.stderr)")
        #expect(ran.stderr.contains("the checked folder was emptied; nothing was moved to "), "\(ran.stderr)")
        #expect(ran.stderr.contains("the checked folder is at \(try physical(moved));"), "\(ran.stderr)")
        expectOnlyBackedClaims(ran.stderr, atLeast: 3)
    }

    /// 8 (putting back untouched, and restore): the decoy is at the cache
    /// path, said so because lookups of that path found it.
    @Test(.disabled(if: runningAsRoot, rootSkipReason)) func theDecoyLeftAtTheCachePathMessageSaysOnlyWhatALookupFound() async throws {
        for what in ["putback", "restore"] {
            let (f, _) = try fixtureWithCache()
            defer { try? FileManager.default.removeItem(at: f.directory) }
            let caches = f.cache.deletingLastPathComponent()
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: caches.path) }
            let place = try physical(f.cache)
            let moved = f.directory.appendingPathComponent("moved-held")
            var extra = try helperHook(f, """
                \(what)-before-rename) mv "$2" "\(moved.path)" && mkdir "$2" && echo decoy > "$2/status.json" ;;
                \(what)-after-rename) chmod 555 "$(dirname "$2")" ;;
                """)
            if what == "putback" { extra["LAUNCH_CHECK_TEST_LSOF"] = try failingLsof(f).path }
            let ran = try await launchCheck(f, testHooks: true, extra: extra)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: caches.path)
            #expect(ran.status == 1, "\(what): \(ran.stdout)\n\(ran.stderr)")
            let decoyID = try folderID(f.cache)
            #expect(read(f.cache.appendingPathComponent("status.json")) == "decoy\n")
            #expect(ran.stderr.contains("what took its place (\(decoyID), not the checked one) is at \(place) (found by a lookup made after the rename of that name off it failed: EACCES, Permission denied)"), "\(what): \(ran.stderr)")
            #expect(ran.stderr.contains("what is at \(place) (\(decoyID)) is not the checked folder"), "\(what): \(ran.stderr)")
            #expect(ran.stderr.contains("what is at \(f.cache.path) now is not the checked folder (it is \(decoyID))"), "\(what): \(ran.stderr)")
            #expect(ran.stderr.contains("the checked folder is at \(try physical(moved));"), "\(what): \(ran.stderr)")
            #expect(!ran.stderr.contains("before deleting anything"), "\(what): \(ran.stderr)")
            expectOnlyBackedClaims(ran.stderr, atLeast: 4, what)
        }
    }

    /// 9: the rename back failed (the folder they are in is read-only),
    /// with lookups still possible: the checked folder and the decoy are
    /// where lookups find them, and nothing is at the cache path.
    @Test(.disabled(if: runningAsRoot, rootSkipReason)) func theFailedRenameMessageSaysOnlyWhatALookupFound() async throws {
        let (f, _) = try fixtureWithCache()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        let caches = f.cache.deletingLastPathComponent()
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: caches.path) }
        let place = try physical(f.cache)
        let moved = f.directory.appendingPathComponent("moved-held")
        var extra = try helperHook(f, """
            putback-before-rename) mv "$2" "\(moved.path)" && mkdir "$2" && chmod 555 "$(dirname "$2")" ;;
            """)
        extra["LAUNCH_CHECK_TEST_LSOF"] = try failingLsof(f).path
        let ran = try await launchCheck(f, testHooks: true, extra: extra)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: caches.path)
        #expect(ran.status == 1, "\(ran.stdout)\n\(ran.stderr)")
        #expect(ran.stderr.contains("and putting it back from "), "\(ran.stderr)")
        #expect(ran.stderr.contains("did not finish (the helper's message is above); nothing in it was deleted: the checked folder is at \(try physical(moved)); nothing is at \(place); nothing was moved (the rename of "), "\(ran.stderr)")
        #expect(ran.stderr.contains("failed: EACCES, Permission denied)"), "\(ran.stderr)")
        #expect(ran.stderr.contains("nothing is at \(f.cache.path) now"), "\(ran.stderr)")
        expectOnlyBackedClaims(ran.stderr, atLeast: 3)
    }

    /// 10: the folder was gone at the end and could not be made again
    /// (the folder it is in made read-only right before the rename into
    /// place). The message is about that, not about a set-aside folder
    /// (there was none), and says what a lookup of the cache path found.
    @Test(.disabled(if: runningAsRoot, rootSkipReason)) func theNotMadeAgainMessageSaysOnlyWhatALookupFound() async throws {
        let (f, original) = try fixtureWithCache(mode: "remove")
        defer { try? FileManager.default.removeItem(at: f.directory) }
        let caches = f.cache.deletingLastPathComponent()
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: caches.path) }
        let hook = try cleanupHook(f, at: "after-fill", """
            chmod 555 "$(dirname "$c")"
            """)
        let ran = try await launchCheck(f, testHooks: true, extra: hook)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: caches.path)
        #expect(ran.status == 1, "\(ran.stdout)\n\(ran.stderr)")
        #expect(ran.stderr.contains("did not make \(f.cache.path) again: it was gone at the end of the check"), "\(ran.stderr)")
        #expect(ran.stderr.contains("nothing is at \(f.cache.path) now [facts: "), "\(ran.stderr)")
        #expect(ran.stderr.contains("could not be removed again"), "\(ran.stderr)")
        #expect(!ran.stderr.contains("once set aside as"), "\(ran.stderr)")
        #expect(!FileManager.default.fileExists(atPath: f.cache.path))
        expectOnlyBackedClaims(ran.stderr)
        let copy = try #require(keptCopy(ran.stderr))
        #expect(read(copy.appendingPathComponent("status.json")) == original)
    }

    /// Any other failure: the refill did not finish (the set-aside folder
    /// made read-only right after it was emptied). The message says how
    /// far it got and where the checked folder is by lookup.
    @Test(.disabled(if: runningAsRoot, rootSkipReason)) func theUnfinishedRefillMessageSaysOnlyWhatALookupFound() async throws {
        let (f, original) = try fixtureWithCache()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        let hook = try cleanupHook(f, at: "after-empty", """
            chmod 555 .
            """)
        let ran = try await launchCheck(f, testHooks: true, extra: hook)
        let name = try #require(try heldFolders(f).first)
        let held = f.cache.deletingLastPathComponent().appendingPathComponent(name)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: held.path)
        #expect(ran.status == 1, "\(ran.stdout)\n\(ran.stderr)")
        #expect(ran.stderr.contains("could not put back \(f.cache.path) (the helper's message is above; it may be empty or partly restored): the checked folder was emptied, and refilling it from the copy in "), "\(ran.stderr)")
        #expect(ran.stderr.contains("did not finish (it may be partly refilled); nothing was moved to "), "\(ran.stderr)")
        #expect(ran.stderr.contains("the checked folder is at \(try physical(held));"), "\(ran.stderr)")
        #expect(ran.stderr.contains("nothing is at \(f.cache.path) now"), "\(ran.stderr)")
        expectOnlyBackedClaims(ran.stderr, atLeast: 3)
        let copy = try #require(keptCopy(ran.stderr))
        #expect(read(copy.appendingPathComponent("status.json")) == original)
    }

    /// Round 12 (Sol r10, SHOULD): each diagnostic is checked against its
    /// own facts. A claim backed only by another diagnostic's lookups on
    /// the same line is not backed, and the code-5 collision sentence is a
    /// claim like any other (it needs a lookup of the path it names).
    @Test func aClaimIsCheckedOnlyAgainstItsOwnDiagnosticsFacts() {
        let borrowed = "x: the checked folder is at /a [facts: the checked folder = 1:2; lstat /b = 1:2]; nothing is at /b2 [facts: the checked folder = 1:2; lstat /a = 1:2; lstat /b2 = absent]"
        let found = locationClaims(borrowed)
        #expect(found.claims.count == 2, "\(found.claims)")
        #expect(found.problems.count == 1 && found.problems.first?.contains("the checked folder is at /a") == true, "\(found.problems)")
        let collision = "did not put back /c: something appeared at /p during the cleanup (…); nothing in it was deleted. Now: nothing is at /c now [facts: the checked folder = 1:2; lstat /c = absent]"
        let unbacked = locationClaims(collision)
        #expect(unbacked.claims.contains("something appeared at /p"), "\(unbacked.claims)")
        #expect(unbacked.problems.contains { $0.contains("something appeared at /p") }, "\(unbacked.problems)")
        let backed = collision.replacingOccurrences(of: "lstat /c = absent]", with: "lstat /c = absent; lstat /p = 3:4]")
        #expect(locationClaims(backed).problems.isEmpty, "\(locationClaims(backed).problems)")
        let another = "did not put back /c: another folder appeared there during the cleanup. Now: x [facts: the checked folder = 1:2; lstat /c = 1:2]"
        #expect(locationClaims(another).problems.contains { $0.contains("another folder appeared there") }, "\(locationClaims(another).problems)")
    }

    /// 0.9.7 (Sol r11 SHOULD): a lookup of the collision's path that found
    /// nothing, or failed, does not back "something appeared at PATH".
    @Test func aCollisionClaimNeedsALookupThatFoundSomething() {
        let line = "did not put back /c: something appeared at /p during the cleanup (…); nothing in it was deleted. Now: nothing is at /c now [facts: the checked folder = 1:2; lstat /c = absent; lstat /p = %@]"
        for result in ["absent", "unknown (EACCES, Permission denied)"] {
            let text = line.replacingOccurrences(of: "%@", with: result)
            #expect(locationClaims(text).problems.contains { $0.contains("something appeared at /p") }, "\(result): \(locationClaims(text).problems)")
        }
        #expect(locationClaims(line.replacingOccurrences(of: "%@", with: "3:4")).problems.isEmpty)
    }

    /// 0.9.7 (Sol r11 MUST 2): restore's rename back found a folder at the
    /// cache path after the checked folder was emptied and refilled from the
    /// copy. The message says that was done, not "nothing in it was
    /// deleted", and still says the collision itself was not touched.
    @Test func aCollisionAfterTheRefillSaysTheFolderWasEmptiedAndRefilled() async throws {
        let (f, original) = try fixtureWithCache()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        let hook = try cleanupHook(f, at: "before-delete", """
            mkdir -p "$c" && echo 'written by the other Tankard' > "$c/other-writer.json"
            """)
        let ran = try await launchCheck(f, testHooks: true, extra: hook)
        #expect(ran.status == 1, "\(ran.stdout)\n\(ran.stderr)")
        #expect(ran.stderr.contains("did not put back \(f.cache.path): another folder appeared there during the cleanup"), "\(ran.stderr)")
        #expect(ran.stderr.contains("the checked folder was emptied and refilled from the copy before the collision was found (the collision itself was not touched)"), "\(ran.stderr)")
        #expect(!ran.stderr.contains("nothing in it was deleted"), "\(ran.stderr)")
        #expect(read(f.cache.appendingPathComponent("other-writer.json")) == "written by the other Tankard\n")
        let name = try #require(try heldFolders(f).first)
        let held = f.cache.deletingLastPathComponent().appendingPathComponent(name)
        #expect(read(held.appendingPathComponent("status.json")) == original)
    }

    /// 0.9.7 (Sol r11 MUST 2, other half): a collision found before anything
    /// was emptied (putback's rename, early putback) still says nothing in
    /// the checked folder was deleted.
    @Test func aCollisionBeforeTheEmptyingStillSaysNothingWasDeleted() async throws {
        let (f, _) = try fixtureWithCache()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        var extra = try helperHook(f, """
            putback-before-rename) mkdir "$3" && echo other > "$3/other.json" ;;
            """)
        extra["LAUNCH_CHECK_TEST_LSOF"] = try failingLsof(f).path
        let ran = try await launchCheck(f, testHooks: true, extra: extra)
        #expect(ran.status == 1, "\(ran.stdout)\n\(ran.stderr)")
        #expect(ran.stderr.contains("did not put back \(f.cache.path): another folder appeared there during the cleanup"), "\(ran.stderr)")
        #expect(ran.stderr.contains("nothing in it was deleted"), "\(ran.stderr)")
        #expect(!ran.stderr.contains("emptied and refilled"), "\(ran.stderr)")
    }

    /// 0.9.7 (Sol r11 MUST 3): a `stat` that fails (here the shim in front of
    /// the real one) is a lookup that told nothing: code 6, "could not be
    /// read or set aside", never "found another folder".
    @Test func aFailedStatOfTheCacheFolderIsNotAKnownMismatch() async throws {
        let (f, original) = try fixtureWithCache()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        // Fails only once the stub has been sent the Quit, so the lookups made
        // before the launch are the real ones and only the cleanup's fails.
        try writeScript("#!/bin/sh\n[ -e \"$STUB_MARK/signals\" ] || exec /usr/bin/stat \"$@\"\nexit 1\n", to: f.directory.appendingPathComponent("bin/stat"))
        let ran = try await launchCheck(f, testHooks: true)
        #expect(ran.status == 1, "\(ran.stdout)\n\(ran.stderr)")
        #expect(ran.stderr.contains("did not put back \(f.cache.path): it could not be read or set aside; nothing in it was deleted"), "\(ran.stderr)")
        #expect(!ran.stderr.contains("found another folder"), "\(ran.stderr)")
        #expect(!ran.stderr.contains("not the folder that was copied"), "\(ran.stderr)")
        // Nothing was deleted: the folder still holds what the launch wrote,
        // and the copy from before the check is kept.
        #expect(read(f.cache.appendingPathComponent("status.json"))?.contains("by the launch") == true)
        let copy = try #require(keptCopy(ran.stderr))
        #expect(read(copy.appendingPathComponent("status.json")) == original)
    }

    /// 0.9.7 (Sol r11 MUST 3, the readlink half): a cache link whose text
    /// can't be read at the end (a shim `readlink` that fails) is the same
    /// failed lookup, not a link that changed.
    @Test func aFailedReadlinkOfTheCacheLinkIsNotAKnownChange() async throws {
        let f = try makeFixture()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        let target = f.directory.appendingPathComponent("elsewhere/net.mindtricks.tankard")
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        try #"{"written":"before the check"}"#.write(to: target.appendingPathComponent("status.json"), atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(at: f.cache.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: f.cache, withDestinationURL: target)
        // Only the call made at the end of the check fails: the first one
        // (before the launch) is the real one.
        try writeScript("#!/bin/sh\nn=$(cat \"$STUB_MARK/readlinks\" 2>/dev/null || echo 0)\necho $((n+1)) > \"$STUB_MARK/readlinks\"\n[ \"$n\" = 0 ] && exec /usr/bin/readlink \"$@\"\nexit 1\n", to: f.directory.appendingPathComponent("bin/readlink"))
        let ran = try await launchCheck(f, testHooks: true)
        #expect(ran.status == 1, "\(ran.stdout)\n\(ran.stderr)")
        #expect(ran.stderr.contains("did not put back \(f.cache.path): it could not be read or set aside; nothing in it was deleted"), "\(ran.stderr)")
        #expect(!ran.stderr.contains("could not be read\""), "\(ran.stderr)")
        #expect(!ran.stderr.contains("what it reads now could not be read"), "\(ran.stderr)")
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: f.cache.path) == target.path)
    }

    /// 0.9.7 (Sol r11 MUST 1): the folder the exclusive rename goes through is
    /// moved aside right before it, and a folder made under the destination
    /// name inside it: the rename gets EEXIST through the handle, but no
    /// lookup of the cache path finds anything there. The message does not
    /// say something appeared at that path.
    @Test func aCollisionSeenOnlyThroughTheHandleIsNotSaidToBeAtThePath() async throws {
        let (f, _) = try fixtureWithCache()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        let parent = f.cache.deletingLastPathComponent()
        let aside = f.directory.appendingPathComponent("parent-aside")
        let extra = try helperHook(f, """
            restore-before-rename) mv "\(parent.path)" "\(aside.path)" && mkdir "\(aside.path)/$(basename "$3")" ;;
            """)
        let ran = try await launchCheck(f, testHooks: true, extra: extra)
        try? FileManager.default.removeItem(at: aside)
        #expect(ran.status == 1, "\(ran.stdout)\n\(ran.stderr)")
        #expect(ran.stderr.contains("the exclusive rename back to the cache folder's name was refused because something was already under that name in the folder it was renamed in"), "\(ran.stderr)")
        #expect(!ran.stderr.contains("something appeared at"), "\(ran.stderr)")
        #expect(!ran.stderr.contains("another folder appeared"), "\(ran.stderr)")
        #expect(ran.stderr.contains("nothing is at \(f.cache.path) now"), "\(ran.stderr)")
        #expect(ran.stderr.contains("the checked folder was emptied and refilled from the copy before the collision was found"), "\(ran.stderr)")
        expectOnlyBackedClaims(ran.stderr, atLeast: 0)
    }

    /// 0.9.7 (Sol r11 SHOULD 2): "partly emptied" comes from the helper's
    /// explicit status line, not from words in its line: a parent folder
    /// whose name says "did not finish" does not make a clean stop partial.
    @Test func thePartialWarningIsNotReadFromWordsInAPath() async throws {
        let f = try makeFixture()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        let ran = try await launchCheck(f, testHooks: true)
        #expect(ran.status == 0, "\(ran.stdout)\n\(ran.stderr)")
        let script = try String(contentsOf: URL(fileURLWithPath: "Scripts/launch-check.sh"), encoding: .utf8)
        #expect(!script.contains(#"*"did not finish"*"#), "the partial warning must not search the helper's words")
        #expect(script.contains("[unfinished]"))
    }

    /// Round 12 (Sol r10, MUST 1): a parent that can't be opened because
    /// it is a link loop (replaced after the folder was set aside) is not
    /// known to be moved or replaced: opening it says ELOOP, as a lookup of
    /// the cache path does, and that is `unknown`, not a change that was
    /// seen. putback and restore stop with 1, and no message says the
    /// folder or the folder it is in was moved or replaced. (Right after
    /// holders' walk for putback, right before the emptying for restore,
    /// the hook moves the folder they are in aside and puts a link to its
    /// own path there.)
    @Test func aParentReplacedByALinkLoopIsNotSaidToBeMovedOrReplaced() async throws {
        for what in ["putback", "restore"] {
            let (f, original) = try fixtureWithCache()
            defer { try? FileManager.default.removeItem(at: f.directory) }
            let parent = try physical(f.cache.deletingLastPathComponent())
            let aside = URL(fileURLWithPath: try physical(f.directory)).appendingPathComponent("caches-aside")
            let swap = "mv \"\(parent)\" \"\(aside.path)\" && ln -s \"\(parent)\" \"\(parent)\""
            var extra: [String: String]
            if what == "putback" {
                extra = try helperHook(f, "holders-after-walk) \(swap) ;;")
                extra["LAUNCH_CHECK_TEST_LSOF"] = try failingLsof(f).path
            } else {
                extra = try cleanupHook(f, at: "before-delete", swap)
            }
            let ran = try await launchCheck(f, testHooks: true, extra: extra)
            #expect(ran.status == 1, "\(what): \(ran.stdout)\n\(ran.stderr)")
            var st = stat()
            #expect(lstat(parent, &st) == 0 && (st.st_mode & S_IFMT) == S_IFLNK, "\(what): the hook did not run")
            #expect(!ran.stderr.contains("moved or replaced"), "\(what): \(ran.stderr)")
            #expect(!ran.stderr.contains("is not the folder that was opened there"), "\(what): \(ran.stderr)")
            #expect(ran.stderr.contains("could not open \(parent): ELOOP"), "\(what): \(ran.stderr)")
            #expect(ran.stderr.contains("what is at \(f.cache.path) now, if anything, could not be told (the lookup failed: ELOOP"), "\(what): \(ran.stderr)")
            #expect(ran.stderr.contains("could not be told (the lookup failed: ELOOP, Too many levels of symbolic links)"), "\(what): \(ran.stderr)")
            #expect(ran.stderr.contains("look at each of these before deleting anything"), "\(what): \(ran.stderr)")
            #expect(ran.stderr.contains("nothing in the checked folder was emptied") || what == "putback", "\(what): \(ran.stderr)")
            #expect(ran.stderr.contains("nothing was moved"), "\(what): \(ran.stderr)")
            // No handle on it could be opened, and no lookup by path finds it.
            #expect(ran.stderr.contains("where the checked folder is now could not be told"), "\(what): \(ran.stderr)")
            expectOnlyBackedClaims(ran.stderr, atLeast: 2, what)
            let name = try #require(names(aside)?.first { $0.hasPrefix(".tankard-launch-check.held.") }, "\(what)")
            let held = aside.appendingPathComponent(name)
            // Untouched: what the launch wrote, and the copy.
            #expect(read(held.appendingPathComponent("status.json"))?.contains("by the launch") == true, "\(what)")
            let copy = try #require(keptCopy(ran.stderr), "\(what)")
            #expect(read(copy.appendingPathComponent("status.json")) == original, "\(what)")
        }
    }

    /// Round 12 (Sol r10, MUST 2): what was under the cache folder's name
    /// right after the rename back is not known to be what the rename
    /// moved. Right after it, the hook moves the folder (put back as it
    /// should be) away, makes a fresh folder at the cache path and makes
    /// the folder they are in read-only, so the fresh one can't be moved
    /// off. The messages say what the lookup after the rename found and
    /// that moving it off failed, never that something took the hidden
    /// name before the rename (it did not).
    @Test(.disabled(if: runningAsRoot, rootSkipReason))
    func whatIsFoundAfterTheRenameIsNotSaidToBeWhatItMoved() async throws {
        for what in ["putback", "restore"] {
            let (f, original) = try fixtureWithCache()
            defer { try? FileManager.default.removeItem(at: f.directory) }
            let caches = f.cache.deletingLastPathComponent()
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: caches.path) }
            let place = try physical(f.cache)
            let moved = f.directory.appendingPathComponent("moved-back")
            var extra = try helperHook(f, """
                \(what)-after-rename) echo "$2" > "$STUB_MARK/held"; mv "$3" "\(moved.path)" && mkdir "$3" && echo fresh > "$3/status.json" && chmod 555 "$(dirname "$3")" ;;
                """)
            if what == "putback" { extra["LAUNCH_CHECK_TEST_LSOF"] = try failingLsof(f).path }
            let ran = try await launchCheck(f, testHooks: true, extra: extra)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: caches.path)
            #expect(helperHookCalls(f)?.hasSuffix("\(what)-before-rename\n\(what)-after-rename\n") == true, "\(what): \(helperHookCalls(f) ?? "")")
            #expect(ran.status == 1, "\(what): \(ran.stdout)\n\(ran.stderr)")
            #expect(read(f.cache.appendingPathComponent("status.json")) == "fresh\n", "\(what)")
            let freshID = try folderID(f.cache)
            // Nothing is said about what happened before the rename.
            for claim in ["replaced right before it was put back", "the rename back moved what took its place",
                          "was not the checked folder when it was renamed", "took its name between"] {
                #expect(!ran.stderr.contains(claim), "\(what): \(claim): \(ran.stderr)")
            }
            // What was found after it, and what moving it off did.
            let parentName = "in the folder that was \(try physical(caches))"
            let heldName = URL(fileURLWithPath: try #require(read(f.mark.appendingPathComponent("held")), "\(what)")
                .trimmingCharacters(in: .whitespacesAndNewlines)).lastPathComponent
            #expect(ran.stderr.contains("right after the rename of \(heldName) to \(f.cache.lastPathComponent) \(parentName), a lookup of that name found \(freshID), not the checked folder (what the rename moved, and when what is there now came there, is not known)"), "\(what): \(ran.stderr)")
            #expect(ran.stderr.contains("found by a lookup made after the rename of that name off it failed: EACCES, Permission denied"), "\(what): \(ran.stderr)")
            #expect(ran.stderr.contains("right after that rename a lookup found something that is not the checked folder under the cache folder's name, and it could not be moved off that name again"), "\(what): \(ran.stderr)")
            #expect(ran.stderr.contains("what is at \(f.cache.path) now is not the checked folder (it is \(freshID))"), "\(what): \(ran.stderr)")
            #expect(ran.stderr.contains("what is at \(place) (\(freshID)) is not the checked folder"), "\(what): \(ran.stderr)")
            #expect(ran.stderr.contains("the checked folder is at \(try physical(moved));"), "\(what): \(ran.stderr)")
            #expect(ran.stderr.contains(what == "putback" ? "nothing in it was deleted, nor in what is under that name" : "nothing in what is under that name was deleted"), "\(what): \(ran.stderr)")
            expectOnlyBackedClaims(ran.stderr, atLeast: 4, what)
            // The checked folder: untouched (putback), or refilled (restore).
            let kept = read(moved.appendingPathComponent("status.json"))
            #expect(what == "putback" ? kept?.contains("by the launch") == true : kept == original, "\(what): \(kept ?? "nil")")
        }
    }

    /// Round 12 (Sol r10, MUST 3): with a linked cache folder, what is set
    /// aside and put back is the folder the link leads to, so the
    /// collision is there, not at the link's own name. Right before the
    /// emptying the hook removes the link and makes a folder where it led:
    /// the rename back finds it. The message names where the collision
    /// was and what lookups of both paths find now; it never says
    /// something appeared at the cache path's name (where nothing is).
    @Test func aCollisionWhereALinkLedIsNotSaidToBeAtTheLinksName() async throws {
        let f = try makeFixture()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        let target = f.directory.appendingPathComponent("elsewhere/net.mindtricks.tankard")
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        let original = #"{"written":"before the check"}"#
        try original.write(to: target.appendingPathComponent("status.json"), atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(at: f.cache.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: f.cache, withDestinationURL: target)
        let id = try folderID(URL(fileURLWithPath: try physical(target)))
        let place = try physical(target)
        let hook = try cleanupHook(f, at: "before-delete", """
            rm "$c" && mkdir "\(target.path)" && echo other > "\(target.path)/other.json"
            """)
        let ran = try await launchCheck(f, testHooks: true, extra: hook)
        #expect(ran.status == 1, "\(ran.stdout)\n\(ran.stderr)")
        #expect(!FileManager.default.fileExists(atPath: f.cache.path))
        #expect(read(target.appendingPathComponent("other.json")) == "other\n")
        let otherID = try folderID(target)
        #expect(!ran.stderr.contains("at its name"), "\(ran.stderr)")
        #expect(!ran.stderr.contains("appeared at \(f.cache.path)"), "\(ran.stderr)")
        #expect(!ran.stderr.contains("appeared there"), "\(ran.stderr)")
        #expect(ran.stderr.contains("did not put back \(f.cache.path): another folder appeared at \(place) (where its link led when the cleanup began) during the cleanup"), "\(ran.stderr)")
        #expect(ran.stderr.contains("nothing is at \(f.cache.path) now"), "\(ran.stderr)")
        #expect(ran.stderr.contains("what is at \(place) now is not the checked folder (it is \(otherID))"), "\(ran.stderr)")
        let held = try #require(names(URL(fileURLWithPath: place).deletingLastPathComponent())?.first { $0.hasPrefix(".tankard-launch-check.held.") })
        let heldPath = URL(fileURLWithPath: place).deletingLastPathComponent().appendingPathComponent(held).path
        #expect(ran.stderr.contains("The checked folder is in \(heldPath)."), "\(ran.stderr)")
        let facts = messageFacts(ran.stderr)
        #expect(facts.checked == [id] && facts.results(place) == [otherID] && facts.results(f.cache.path) == ["absent"], "\(ran.stderr)")
        expectOnlyBackedClaims(ran.stderr, atLeast: 4)
        // Left at the hidden name, refilled from the copy (restore's 4).
        #expect(read(URL(fileURLWithPath: heldPath).appendingPathComponent("status.json")) == original)
        let copy = try #require(keptCopy(ran.stderr))
        #expect(read(copy.appendingPathComponent("status.json")) == original)
    }

    /// Round 12 (the same class, for a linked cache folder): 4 (put back
    /// untouched), 7 (a decoy at the hidden name right before the rename
    /// back) and 9 (the folder the link leads into made read-only right
    /// before it). Everything set aside and put back is where the link
    /// leads; every claim is backed by a lookup in its own diagnostic, and
    /// the link itself is left as it was. (10 can't happen with a link: a
    /// link that is gone is 3.)
    @Test(.disabled(if: runningAsRoot, rootSkipReason))
    func aLinkedCacheFolderMessagesSayOnlyWhatALookupFound() async throws {
        for code in ["4", "7", "9"] {
            let f = try makeFixture()
            defer { try? FileManager.default.removeItem(at: f.directory) }
            let target = f.directory.appendingPathComponent("elsewhere/net.mindtricks.tankard")
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: target.deletingLastPathComponent().path) }
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
            try #"{"written":"before the check"}"#.write(to: target.appendingPathComponent("status.json"), atomically: true, encoding: .utf8)
            try FileManager.default.createDirectory(at: f.cache.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(at: f.cache, withDestinationURL: target)
            let place = try physical(target)
            let moved = f.directory.appendingPathComponent("moved-held")
            var extra: [String: String]
            switch code {
            case "4":
                extra = try cleanupHook(f, at: "after-exit", "echo 'written by the other Tankard' > \"$c/other-writer.json\"")
            case "7":
                extra = try helperHook(f, "putback-before-rename) mv \"$2\" \"\(moved.path)\" && mkdir \"$2\" && echo decoy > \"$2/status.json\" ;;")
                extra["LAUNCH_CHECK_TEST_LSOF"] = try failingLsof(f).path
            default:
                extra = try helperHook(f, "putback-before-rename) chmod 555 \"$(dirname \"$2\")\" ;;")
                extra["LAUNCH_CHECK_TEST_LSOF"] = try failingLsof(f).path
            }
            let ran = try await launchCheck(f, testHooks: true, extra: extra)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: target.deletingLastPathComponent().path)
            #expect(ran.status == 1, "\(code): \(ran.stdout)\n\(ran.stderr)")
            #expect(try FileManager.default.destinationOfSymbolicLink(atPath: f.cache.path) == target.path, "\(code)")
            #expect(!ran.stderr.contains("at its name"), "\(code): \(ran.stderr)")
            switch code {
            case "4":
                #expect(ran.stderr.contains("another Tankard wrote to it after the launched app had quit"), "\(code): \(ran.stderr)")
                #expect(ran.stderr.contains("the checked folder is at \(f.cache.path) [facts: "), "\(code): \(ran.stderr)")
                #expect(read(target.appendingPathComponent("other-writer.json")) != nil, "\(code)")
            case "7":
                #expect(ran.stderr.contains("was moved or replaced"), "\(code): \(ran.stderr)")
                #expect(ran.stderr.contains("the checked folder is at \(try physical(moved));"), "\(code): \(ran.stderr)")
                #expect(ran.stderr.contains("nothing is at \(place);"), "\(code): \(ran.stderr)")
            default:
                #expect(ran.stderr.contains("and putting it back from "), "\(code): \(ran.stderr)")
                #expect(ran.stderr.contains("nothing is at \(place);"), "\(code): \(ran.stderr)")
                #expect(ran.stderr.contains("failed: EACCES, Permission denied)"), "\(code): \(ran.stderr)")
            }
            expectOnlyBackedClaims(ran.stderr, atLeast: code == "4" ? 1 : 3, code)
        }
    }

    /// 0.9.4 review (round 7): restoring stays on the folder that was
    /// checked, not its name. Here, right after the set-aside folder is
    /// emptied, the hook moves it away and puts another folder (a decoy,
    /// with a file of its own) at its hidden name. The decoy is never
    /// written into or moved into the cache's place; the checked folder is
    /// refilled where it is now; the check fails and keeps the copy.
    @Test func aSetAsideFolderReplacedBeforeItIsRefilledIsNotFollowed() async throws {
        let f = try makeFixture()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        try FileManager.default.createDirectory(at: f.cache, withIntermediateDirectories: true)
        let original = #"{"written":"before the check"}"#
        try original.write(to: f.cache.appendingPathComponent("status.json"), atomically: true, encoding: .utf8)
        let moved = f.directory.appendingPathComponent("moved-held")
        let hook = try cleanupHook(f, at: "after-empty", """
            h=$(ls -d "$(dirname "$c")"/.tankard-launch-check.held.* | head -1)
            echo "$h" > "$STUB_MARK/decoy"
            mv "$h" "\(moved.path)" && mkdir "$h" && echo decoy > "$h/status.json"
            """)

        let ran = try await launchCheck(f, testHooks: true, extra: hook)
        #expect(read(f.mark.appendingPathComponent("hook")) == "after-exit\nafter-scan\nbefore-delete\nafter-empty\n")
        #expect(ran.status == 1, "\(ran.stdout)\n\(ran.stderr)")
        #expect(ran.stderr.contains("did not put back \(f.cache.path): once set aside as"))
        #expect(ran.stderr.contains("was moved or replaced"))
        let decoy = URL(fileURLWithPath: try #require(read(f.mark.appendingPathComponent("decoy")))
            .trimmingCharacters(in: .whitespacesAndNewlines))
        #expect(try FileManager.default.contentsOfDirectory(atPath: decoy.path) == ["status.json"])
        #expect(read(decoy.appendingPathComponent("status.json")) == "decoy\n")
        #expect(!FileManager.default.fileExists(atPath: f.cache.path))
        #expect(read(moved.appendingPathComponent("status.json")) == original)
        let copy = try #require(keptCopy(ran.stderr))
        #expect(read(copy.appendingPathComponent("status.json")) == original)
    }

    /// The same for a folder made for the check: the empty decoy at the
    /// hidden name is not removed in its place.
    @Test func aSetAsideMadeFolderReplacedBeforeItIsRemovedIsNotFollowed() async throws {
        let f = try makeFixture()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        let moved = f.directory.appendingPathComponent("moved-held")
        let hook = try cleanupHook(f, at: "after-empty", """
            h=$(ls -d "$(dirname "$c")"/.tankard-launch-check.held.* | head -1)
            echo "$h" > "$STUB_MARK/decoy"
            mv "$h" "\(moved.path)" && mkdir "$h"
            """)

        let ran = try await launchCheck(f, testHooks: true, extra: hook)
        #expect(read(f.mark.appendingPathComponent("hook")) == "after-exit\nafter-scan\nbefore-delete\nafter-empty\n")
        #expect(ran.status == 1, "\(ran.stdout)\n\(ran.stderr)")
        #expect(ran.stderr.contains("did not remove the folder made for the check: once set aside as"))
        let decoy = try #require(read(f.mark.appendingPathComponent("decoy"))).trimmingCharacters(in: .whitespacesAndNewlines)
        var isDir: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: decoy, isDirectory: &isDir) && isDir.boolValue)
        #expect(!FileManager.default.fileExists(atPath: f.cache.path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: moved.path).isEmpty)
    }

    /// And for the folder the cache folder is in: replaced (with a decoy
    /// at the same hidden name inside) right after the emptying, so the
    /// paths now name other folders. None of them is written into, and
    /// nothing is put at the cache path.
    @Test func aReplacedParentFolderIsNotFollowedWhileRestoring() async throws {
        let f = try makeFixture()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        try FileManager.default.createDirectory(at: f.cache, withIntermediateDirectories: true)
        let original = #"{"written":"before the check"}"#
        try original.write(to: f.cache.appendingPathComponent("status.json"), atomically: true, encoding: .utf8)
        let oldParent = f.directory.appendingPathComponent("old-caches")
        let hook = try cleanupHook(f, at: "after-empty", """
            p=$(dirname "$c")
            h=$(ls -d "$p"/.tankard-launch-check.held.* | head -1)
            echo "$h" > "$STUB_MARK/decoy"
            mv "$p" "\(oldParent.path)" && mkdir "$p" && mkdir "$h" && echo decoy > "$h/status.json"
            """)

        let ran = try await launchCheck(f, testHooks: true, extra: hook)
        #expect(ran.status == 1, "\(ran.stdout)\n\(ran.stderr)")
        #expect(ran.stderr.contains("did not put back \(f.cache.path): once set aside as"))
        let decoy = URL(fileURLWithPath: try #require(read(f.mark.appendingPathComponent("decoy")))
            .trimmingCharacters(in: .whitespacesAndNewlines))
        #expect(try FileManager.default.contentsOfDirectory(atPath: decoy.path) == ["status.json"])
        #expect(read(decoy.appendingPathComponent("status.json")) == "decoy\n")
        #expect(!FileManager.default.fileExists(atPath: f.cache.path))
        let copy = try #require(keptCopy(ran.stderr))
        #expect(read(copy.appendingPathComponent("status.json")) == original)
    }

    /// A copied folder that is gone by the end is made again with the copy,
    /// and nothing made on the way is left next to it.
    @Test func aGoneCacheFolderIsMadeAgainFromTheCopy() async throws {
        let f = try makeFixture(mode: "remove")
        defer { try? FileManager.default.removeItem(at: f.directory) }
        try FileManager.default.createDirectory(at: f.cache, withIntermediateDirectories: true)
        let original = #"{"written":"before the check"}"#
        try original.write(to: f.cache.appendingPathComponent("status.json"), atomically: true, encoding: .utf8)

        let ran = try await launchCheck(f)
        #expect(ran.status == 0, "\(ran.stdout)\n\(ran.stderr)")
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.cache.path) == ["status.json"])
        #expect(read(f.cache.appendingPathComponent("status.json")) == original)
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.cache.deletingLastPathComponent().path)
            .filter { $0.hasPrefix(".tankard-launch-check.") }.isEmpty)
        #expect(try f.workFolders().isEmpty)
    }

    /// 0.9.4 review (round 7): making a gone folder again never writes into
    /// what is at that path by then: a folder that appears there just
    /// before the copy is renamed into place is left as it is, the private
    /// one is removed, and the check fails and keeps the copy.
    @Test func aFolderAppearingWhileTheGoneOneIsMadeAgainIsLeftAlone() async throws {
        let f = try makeFixture(mode: "remove")
        defer { try? FileManager.default.removeItem(at: f.directory) }
        try FileManager.default.createDirectory(at: f.cache, withIntermediateDirectories: true)
        let original = #"{"written":"before the check"}"#
        try original.write(to: f.cache.appendingPathComponent("status.json"), atomically: true, encoding: .utf8)
        let hook = try cleanupHook(f, at: "after-fill", """
            mkdir "$c" && echo mine > "$c/mine.txt"
            """)

        let ran = try await launchCheck(f, testHooks: true, extra: hook)
        #expect(read(f.mark.appendingPathComponent("hook")) == "after-exit\nafter-fill\n")
        #expect(ran.status == 1, "\(ran.stdout)\n\(ran.stderr)")
        #expect(ran.stderr.contains("did not put back \(f.cache.path): another folder appeared there during the cleanup"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.cache.path) == ["mine.txt"])
        #expect(read(f.cache.appendingPathComponent("mine.txt")) == "mine\n")
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.cache.deletingLastPathComponent().path)
            .filter { $0.hasPrefix(".tankard-launch-check.") }.isEmpty)
        let copy = try #require(keptCopy(ran.stderr))
        #expect(read(copy.appendingPathComponent("status.json")) == original)
    }

    /// 0.9.4 review (round 3): the helper makes the cache folder as one
    /// step. Something already there (a folder, a link) is never taken for
    /// the folder it made, and is left as it is; the id it prints is the
    /// folder at that path, empty, with the usual mode.
    @Test func theCacheFolderIsMadeInOneStep() async throws {
        let f = try makeFixture()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        let parent = f.directory.appendingPathComponent("caches")
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        func mkcache(_ url: URL) async throws -> Ran {
            try await runTool("/bin/sh", ["-c", "umask 022; exec /usr/bin/perl Scripts/launch-check-helper.pl mkcache \"$1\"", "sh", url.path],
                              environment: ["PATH": "/usr/bin:/bin"], timeout: 30)
        }
        let made = parent.appendingPathComponent("made")
        let ran = try await mkcache(made)
        #expect(ran.status == 0, "\(ran.stderr)")
        let attrs = try FileManager.default.attributesOfItem(atPath: made.path)
        #expect(attrs[.type] as? FileAttributeType == .typeDirectory)
        #expect((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o755)
        let dev = (attrs[.systemNumber] as? NSNumber)?.intValue ?? -1
        let ino = (attrs[.systemFileNumber] as? NSNumber)?.intValue ?? -1
        #expect(ran.stdout == "\(dev):\(ino)\n")
        #expect(try FileManager.default.contentsOfDirectory(atPath: made.path).isEmpty)

        let existing = parent.appendingPathComponent("existing")
        try FileManager.default.createDirectory(at: existing, withIntermediateDirectories: true)
        try "theirs".write(to: existing.appendingPathComponent("keep.txt"), atomically: true, encoding: .utf8)
        let emptyExisting = parent.appendingPathComponent("empty-existing")
        try FileManager.default.createDirectory(at: emptyExisting, withIntermediateDirectories: true)
        let link = parent.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: existing)
        for url in [existing, emptyExisting, link] {
            let r = try await mkcache(url)
            #expect(r.status == 1, "\(url.lastPathComponent): \(r.stdout)")
            #expect(r.stdout.isEmpty)
            #expect(r.stderr.contains("it appeared meanwhile"), "\(url.lastPathComponent): \(r.stderr)")
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: existing.path) == ["keep.txt"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: emptyExisting.path).isEmpty)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == existing.path)
        // No private folder left behind next to them.
        #expect(try FileManager.default.contentsOfDirectory(atPath: parent.path).sorted() == ["empty-existing", "existing", "link", "made"])
    }

    /// The cache folder can be a symlink (this build Mac keeps it on another
    /// volume). The link stays a link to the same place, and what it points
    /// at gets its old contents back.
    @Test func aSymlinkedCacheFolderStaysALink() async throws {
        let f = try makeFixture()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        let target = f.directory.appendingPathComponent("elsewhere/net.mindtricks.tankard")
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        let original = #"{"written":"before the check"}"#
        try original.write(to: target.appendingPathComponent("status.json"), atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(at: f.cache.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: f.cache, withDestinationURL: target)

        let ran = try await launchCheck(f)
        #expect(ran.status == 0, "\(ran.stdout)\n\(ran.stderr)")
        #expect(read(f.mark.appendingPathComponent("seen"))?.trimmingCharacters(in: .whitespacesAndNewlines) == original)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: f.cache.path) == target.path)
        #expect(read(target.appendingPathComponent("status.json")) == original)
        #expect(!FileManager.default.fileExists(atPath: target.appendingPathComponent("insights.json").path))
    }

    /// A link to nowhere (the volume is not mounted): nothing is launched,
    /// and the link is left alone.
    @Test func aBrokenCacheLinkStopsTheCheckBeforeAnyLaunch() async throws {
        let f = try makeFixture()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        let missing = f.directory.appendingPathComponent("unmounted/net.mindtricks.tankard")
        try FileManager.default.createDirectory(at: f.cache.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: f.cache, withDestinationURL: missing)

        let ran = try await launchCheck(f)
        #expect(ran.status == 1)
        #expect(ran.stderr.contains("is not a folder (or its link is broken); nothing was launched"))
        #expect(!FileManager.default.fileExists(atPath: f.mark.appendingPathComponent("pid").path))
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: f.cache.path) == missing.path)
        #expect(!FileManager.default.fileExists(atPath: missing.path))
    }

    /// Stopped mid-run (a cancelled CI job, Ctrl-C): the app is killed first,
    /// then the cache goes back, so the app can't write after the restore.
    @Test func anInterruptedCheckStillPutsTheCacheBack() async throws {
        let f = try makeFixture()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        try FileManager.default.createDirectory(at: f.cache, withIntermediateDirectories: true)
        let original = #"{"written":"before the check"}"#
        try original.write(to: f.cache.appendingPathComponent("status.json"), atomically: true, encoding: .utf8)

        let p = try OwnedChild.spawn("/bin/bash", ["Scripts/launch-check.sh", "--app", f.app.path, "--runs", "1", "--seconds", "60"],
                                     environment: f.environment, directory: repoRoot)
        defer { killNow(p) }

        // Wait for the stub to have rewritten the cache (its last step).
        let seen = f.mark.appendingPathComponent("seen")
        _ = await waitUntilTrue(within: 30) { FileManager.default.fileExists(atPath: seen.path) }
        try #require(FileManager.default.fileExists(atPath: seen.path))
        #expect(read(f.cache.appendingPathComponent("status.json"))?.contains("by the launch") == true)
        let pid = try #require(Int32(read(f.mark.appendingPathComponent("pid"))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""))

        p.signal(SIGTERM)
        _ = await waitUntilTrue(within: 30) { !p.isRunning }
        try #require(!p.isRunning)
        #expect(p.terminationStatus == 143)
        #expect(!alive(pid))
        #expect(read(f.cache.appendingPathComponent("status.json")) == original)
        #expect(!FileManager.default.fileExists(atPath: f.cache.appendingPathComponent("insights.json").path))
    }

    /// 0.9.4 review: a crash while quitting (a report for the launched pid
    /// written as it handles Quit) fails the run. Before, the pid was
    /// cleared before the reports were matched, so this printed OK.
    @Test func aCrashWhileQuittingFailsTheCheck() async throws {
        let f = try makeFixture(mode: "crash-on-quit")
        defer { try? FileManager.default.removeItem(at: f.directory) }
        let ran = try await launchCheck(f)
        let report = f.reports.appendingPathComponent("Tankard-2026-11-25-120000.ips")
        let pid = try #require(read(f.mark.appendingPathComponent("pid"))?.trimmingCharacters(in: .whitespacesAndNewlines))
        #expect(read(report)?.contains(#""pid" : \#(pid),"#) == true)
        #expect(ran.status == 1, "\(ran.stdout)\n\(ran.stderr)")
        #expect(!ran.stdout.contains("OK"))
        #expect(ran.stderr.contains("launch-check: run 1/1 FAILED (running, new report: \(report.path)"))
        #expect(signals(f) == ["quit"])
        #expect(!FileManager.default.fileExists(atPath: f.cache.path))
        #expect(try f.workFolders().isEmpty)
    }

    /// 0.9.4 review: the cache folder replaced by another one during the
    /// check. Nothing in the new folder is deleted; the copy is kept, and
    /// the check fails saying where it is.
    @Test func aReplacedCacheFolderIsLeftAloneAndTheCopyKept() async throws {
        let f = try makeFixture(mode: "replace")
        defer { try? FileManager.default.removeItem(at: f.directory) }
        try FileManager.default.createDirectory(at: f.cache, withIntermediateDirectories: true)
        let original = #"{"written":"before the check"}"#
        try original.write(to: f.cache.appendingPathComponent("status.json"), atomically: true, encoding: .utf8)

        let ran = try await launchCheck(f)
        #expect(ran.status == 1, "\(ran.stdout)\n\(ran.stderr)")
        #expect(ran.stdout.contains("launch-check: run 1/1 OK"))
        #expect(ran.stderr.contains("did not put back \(f.cache.path)"))
        #expect(ran.stderr.contains("nothing in it was deleted"))
        // The replacement is as the launch left it.
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.cache.path) == ["mine.txt"])
        #expect(read(f.cache.appendingPathComponent("mine.txt")) == "replacement\n")
        let moved = URL(fileURLWithPath: f.cache.path + ".moved")
        #expect(read(moved.appendingPathComponent("status.json"))?.contains("by the launch") == true)
        // The copy is where it says, with the contents from before.
        let copy = try #require(keptCopy(ran.stderr))
        #expect(copy.path.hasPrefix(f.directory.path))
        #expect(read(copy.appendingPathComponent("status.json")) == original)
    }

    /// 0.9.4 review: the cache link pointed somewhere else during the
    /// check. The other folder keeps what it had, the link stays as it now
    /// is, and the copy is kept.
    @Test func aRetargetedCacheLinkIsLeftAloneAndTheCopyKept() async throws {
        let f = try makeFixture(mode: "retarget")
        defer { try? FileManager.default.removeItem(at: f.directory) }
        let target = f.directory.appendingPathComponent("elsewhere/net.mindtricks.tankard")
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        let original = #"{"written":"before the check"}"#
        try original.write(to: target.appendingPathComponent("status.json"), atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(at: f.other, withIntermediateDirectories: true)
        try "theirs".write(to: f.other.appendingPathComponent("status.json"), atomically: true, encoding: .utf8)
        try "theirs too".write(to: f.other.appendingPathComponent("keep.txt"), atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(at: f.cache.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: f.cache, withDestinationURL: target)

        let ran = try await launchCheck(f)
        #expect(ran.status == 1, "\(ran.stdout)\n\(ran.stderr)")
        #expect(ran.stderr.contains("did not put back \(f.cache.path)"))
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: f.cache.path) == f.other.path)
        #expect(read(f.other.appendingPathComponent("status.json")) == "theirs")
        #expect(read(f.other.appendingPathComponent("keep.txt")) == "theirs too")
        let copy = try #require(keptCopy(ran.stderr))
        #expect(read(copy.appendingPathComponent("status.json")) == original)
    }

    /// 0.9.4 review: `--runs` and `--seconds` take whole numbers from 1 up,
    /// and a bad one stops the check before the cache is copied or
    /// anything is launched. Before, `--runs 0` ran nothing and exited 0.
    @Test func badRunsOrSecondsStopTheCheckBeforeAnything() async throws {
        let f = try makeFixture()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        try FileManager.default.createDirectory(at: f.cache, withIntermediateDirectories: true)
        let original = #"{"written":"before the check"}"#
        try original.write(to: f.cache.appendingPathComponent("status.json"), atomically: true, encoding: .utf8)
        let cases: [(String, String)] = [("--runs", "0"), ("--runs", "abc"), ("--runs", "1.5"), ("--runs", "-1"),
                                         ("--runs", ""), ("--seconds", "0"), ("--seconds", "abc"), ("--seconds", "007")]
        for (option, value) in cases {
            var args = ["Scripts/launch-check.sh", "--app", f.app.path, "--runs", "1", "--seconds", "2"]
            args += [option, value]
            let ran = try await runTool("/bin/bash", args, environment: f.environment, timeout: 30)
            #expect(ran.status == 2, "\(option) '\(value)': \(ran.stdout)\n\(ran.stderr)")
            #expect(ran.stderr.contains("launch-check.sh: \(option) needs a whole number of at least 1, not '\(value)'"))
            #expect(!ran.stdout.contains("launch-check: run"))
        }
        #expect(!FileManager.default.fileExists(atPath: f.mark.appendingPathComponent("pid").path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.cache.path) == ["status.json"])
        #expect(read(f.cache.appendingPathComponent("status.json")) == original)
        #expect(try f.workFolders().isEmpty)
    }

    /// 0.9.4 review: another program whose path only starts like this
    /// app's (`Stub1app/…/Tankard-helper` against `Stub.app/…/Tankard`, a
    /// match for the old `^path` pattern) neither stops the check nor gets
    /// killed by it.
    @Test func aLookalikePathIsNotThisAppAndIsNotKilled() async throws {
        let f = try makeFixture()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        let lookalike = f.directory.appendingPathComponent("Stub1app/Contents/MacOS/Tankard-helper")
        let other = try await startSleeper(at: lookalike)
        defer { killNow(other) }
        #expect(other.isRunning)

        let ran = try await launchCheck(f)
        #expect(ran.status == 0, "\(ran.stdout)\n\(ran.stderr)")
        #expect(ran.stdout.contains("launch-check: run 1/1 OK"))
        #expect(other.isRunning)
        await stop(other)
    }

    /// The same app already running stops the check before anything, and
    /// that process is left alone.
    @Test func theSameAppAlreadyRunningStopsTheCheck() async throws {
        let f = try makeFixture()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        let app = f.directory.appendingPathComponent("Running.app")
        let running = try await startSleeper(at: app.appendingPathComponent("Contents/MacOS/Tankard"))
        defer { killNow(running) }
        #expect(running.isRunning)

        let ran = try await runTool("/bin/bash", ["Scripts/launch-check.sh", "--app", app.path, "--runs", "1", "--seconds", "2"],
                                    environment: f.environment, timeout: 30)
        #expect(ran.status == 1, "\(ran.stdout)\n\(ran.stderr)")
        #expect(ran.stderr.contains("is already running; quit it first"))
        #expect(running.isRunning)
        #expect(try f.workFolders().isEmpty)
        await stop(running)
    }

    @Test func launchCheckHelpDescribesTheCacheAndTheOrder() async throws {
        let ran = try await runTool("/bin/bash", ["Scripts/launch-check.sh", "--help"], environment: ["PATH": "/usr/bin:/bin"])
        #expect(ran.status == 0)
        #expect(ran.stdout.contains("back as it found it (0.9.4)"))
        #expect(ran.stdout.hasSuffix("# for a later launch.\n"))
        let text = try String(contentsOf: repoRoot.appendingPathComponent("Scripts/launch-check.sh"), encoding: .utf8)
        #expect(text.contains("release.sh runs it on the notarized, stapled app (0.9.4"))
        #expect(!text.contains("release.sh runs it on the signed app before notarizing"))
        // The real launch is unchanged: no demo, no snapshot, real brew.
        #expect(text.contains(#"for v in $(env | sed -n 's/^\(TANKARD_[A-Z_]*\)=.*/\1/p'); do ENV_CLEAN+=(-u "$v"); done"#))
        #expect(!text.contains("sandbox-exec"))
    }
}

/// 0.9.4 review (round 8): the tests' own children (sleepers, holders,
/// launch-check runs) are spawned and reaped here only (`OwnedChild`), and
/// a signal is sent only after a WNOHANG waitpid found the child not yet
/// reaped, so its pid is still reserved: no signal from teardown can reach
/// a reused pid. Each signal goes through a recorder (which forwards to
/// `kill`), so what was sent is known exactly.
@Suite(.serialized)
struct V094OwnedChildTests {
    private final class Sent: @unchecked Sendable {
        private let lock = NSLock()
        private var signals: [Int32] = []
        func record(_ pid: pid_t, _ sig: Int32) { lock.withLock { signals.append(sig) }; _ = kill(pid, sig) }
        var all: [Int32] { lock.withLock { signals } }
    }

    /// Blocks until `pid` has exited, without reaping it (WNOWAIT): it is
    /// then a zombie, its pid still ours.
    private func waitExitedNotReaped(_ pid: pid_t) -> Bool {
        var info = siginfo_t()
        while true {
            if waitid(P_PID, id_t(pid), &info, WEXITED | WNOWAIT) == 0 { return true }
            if errno != EINTR { return false }
        }
    }

    @Test func aChildThatHasAlreadyExitedIsReapedAndNeverSignalled() throws {
        let sent = Sent()
        let p = try OwnedChild.spawn("/bin/sh", ["-c", "exit 3"], send: sent.record)
        try #require(waitExitedNotReaped(p.processIdentifier))
        #expect(!p.isReaped)
        killNow(p)
        #expect(sent.all.isEmpty)
        #expect(p.isReaped)
        #expect(p.terminationStatus == 3)
        #expect(stopBlocking(p))
        #expect(!p.signal(SIGKILL))
        #expect(sent.all.isEmpty)
    }

    @Test func aStoppedChildThatHasAlreadyExitedIsNeverSignalled() throws {
        let sent = Sent()
        let p = try OwnedChild.spawn("/bin/sh", ["-c", "exit 0"], send: sent.record)
        try #require(waitExitedNotReaped(p.processIdentifier))
        #expect(stopBlocking(p))
        #expect(sent.all.isEmpty)
        #expect(p.isReaped)
        #expect(p.terminationStatus == 0)
    }

    @Test func aLiveChildIsSignalledAndThenReaped() throws {
        let sent = Sent()
        let p = try OwnedChild.spawn("/bin/sleep", ["60"], send: sent.record)
        #expect(p.isRunning)
        #expect(stopBlocking(p))
        #expect(sent.all == [SIGTERM])
        #expect(p.isReaped)
        #expect(p.wasSignalled)
        #expect(p.terminationStatus == SIGTERM)
        // Reaped: nothing more is sent.
        killNow(p)
        #expect(!p.signal(SIGKILL))
        #expect(sent.all == [SIGTERM])
    }

    @Test func aLiveChildForADeferIsKilledAndThenReaped() throws {
        let sent = Sent()
        let p = try OwnedChild.spawn("/bin/sleep", ["60"], send: sent.record)
        killNow(p)
        #expect(sent.all == [SIGKILL])
        #expect(p.isReaped)
        #expect(p.terminationStatus == SIGKILL)
        killNow(p)
        #expect(sent.all == [SIGKILL])
    }

    /// One that ignores SIGTERM (set before it says it is ready) gets
    /// SIGKILL after 2s, and is reaped only after that last signal.
    @Test func aChildIgnoringTermGetsKillThenIsReaped() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let ready = dir.appendingPathComponent("ready")
        let sent = Sent()
        let p = try OwnedChild.spawn("/bin/sh", ["-c", "trap '' TERM; : > \"$1\"; exec /bin/sleep 60", "sh", ready.path],
                                     send: sent.record)
        let deadline = Date().addingTimeInterval(10)
        while !FileManager.default.fileExists(atPath: ready.path), Date() < deadline { Thread.sleep(forTimeInterval: 0.02) }
        try #require(FileManager.default.fileExists(atPath: ready.path))
        #expect(stopBlocking(p))
        #expect(sent.all == [SIGTERM, SIGKILL])
        #expect(p.isReaped)
        #expect(p.terminationStatus == SIGKILL)
    }
}
