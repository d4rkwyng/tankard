import Foundation
import Testing
import TankardCore
@testable import TankardAppModel

// 0.9.4 (QA hold A1): Clean Up passes HOMEBREW_NO_AUTOREMOVE=1, but bin/brew
// `export`s every brew.env line over the environment it was given
// (bin/brew:128-181), so a brew.env can turn `brew cleanup`'s autoremove
// back on and Clean Up would uninstall formulae its preview never listed.
// Clean Up therefore runs only when Tankard can prove autoremove stays off:
// its own variable is in the environment, and no brew.env bin/brew reads
// (the /etc file, the prefix's, and the user's, whose folder an earlier file
// can move with HOMEBREW_XDG_CONFIG_HOME) has a HOMEBREW_NO_AUTOREMOVE line
// that is anything but plainly on. Any doubt (a file that cannot be read, a
// redirect that cannot be followed) refuses, on every path: the sheet (its
// button is off and it says why), startCleanup, startSession (a direct
// start, a Retry), and the queue right before the step.

/// The brew.env files "on disk", by path; settable while a store runs.
final class V094BrewEnvDisk: @unchecked Sendable {
    private let lock = NSLock()
    private var files: [String: BrewEnvFileRead]
    private var _reads: [String] = []
    init(_ files: [String: BrewEnvFileRead] = [:]) { self.files = files }
    func read(_ path: String) -> BrewEnvFileRead {
        lock.withLock {
            _reads.append(path)
            return files[path] ?? .missing
        }
    }
    func set(_ path: String, _ value: BrewEnvFileRead?) { lock.withLock { files[path] = value } }
    var reads: Set<String> { lock.withLock { Set(_reads) } }
}

struct V094AutoremoveScenario: Sendable, CustomTestStringConvertible {
    var name: String
    var files: [String: BrewEnvFileRead] = [:]
    /// Added to the environment Tankard itself runs in.
    var process: [String: String] = [:]
    var variant: Demo.Variant = .intelbrew
    /// The file the sheet names (nil: not checked).
    var blames: String?
    /// 0.9.4 (round 2): how the brew executable's folder resolves (nil: as given).
    var resolve: (@Sendable (String) -> String?)?
    var testDescription: String { name }
}

@MainActor
struct V094CleanupAutoremoveProofTests {
    typealias Scenario = V094AutoremoveScenario
    nonisolated static let key = "HOMEBREW_NO_AUTOREMOVE"
    nonisolated static let redirect = "HOMEBREW_XDG_CONFIG_HOME"
    // The demo's Intel brew: prefix /usr/local, HOME /Users/demo.
    nonisolated static let system = "/etc/homebrew/brew.env"
    nonisolated static let prefixFile = "/usr/local/etc/homebrew/brew.env"
    nonisolated static let user = "/Users/demo/.homebrew/brew.env"
    nonisolated static let three = [("system", system), ("prefix", prefixFile), ("user", user)]
    nonisolated static let others = "HOMEBREW_NO_ANALYTICS=1\nHOMEBREW_CASK_OPTS=--require-sha\n# a comment\n\n"
    nonisolated static let cleanupRow = [Package.command("brew cleanup")]

    nonisolated static func text(_ lines: String...) -> BrewEnvFileRead { .text(lines.map { $0 + "\n" }.joined()) }

    func rig(_ s: Scenario) async -> (AppStore, CallLog, V094BrewEnvDisk) {
        var deps = Demo.dependencies(s.variant, pace: 0)
        let log = CallLog()
        deps.streamRunner = FakeStreamRunner(log: log) { _, _ in 0 }
        let disk = V094BrewEnvDisk(s.files)
        deps.readBrewEnvFile = { disk.read($0) }
        if let resolve = s.resolve { deps.resolveBrewDirectory = resolve }
        if !s.process.isEmpty {
            let make = deps.makeClient
            let extra = s.process
            deps.makeClient = {
                var c = try make()
                c.sources.process.merge(extra) { $1 }
                return c
            }
        }
        let store = AppStore(deps: deps, settings: testSettings())
        await store.start()
        return (store, log, disk)
    }

    func expectNothingStarted(_ store: AppStore, _ log: CallLog, _ what: Comment) {
        #expect(store.upgrade == nil, what)
        #expect(log.count("cleanup") == 0, what)
        #expect(!store.showUpgradeSheet, what)
    }

    func expectNoStartWorks(_ store: AppStore, _ log: CallLog, _ name: String) async {
        await store.startCleanup()
        expectNothingStarted(store, log, "\(name): startCleanup")
        await store.startSession(.cleanup, packages: Self.cleanupRow)
        expectNothingStarted(store, log, "\(name): startSession")
        await store.startSession(.cleanup, packages: Self.cleanupRow, isRetry: true, skipGate: true, fromActivity: true)
        expectNothingStarted(store, log, "\(name): startSession as a Retry")
    }

    /// Refused with no sheet, and from the sheet, which says why.
    func expectRefusedEverywhere(_ s: Scenario) async throws {
        let (store, log, _) = await rig(s)
        try #require(store.cleanup == nil)
        await expectNoStartWorks(store, log, s.name + ", no sheet")

        store.openCleanup()
        let c = try #require(store.cleanup)
        #expect(await waitUntil { c.phase == .ready && !c.measuringCache })
        try #require(c.dryRun?.items.isEmpty == false, "the preview has something to clean up, so only the refusal stops it")
        let message = try #require(c.autoremoveRefusal, "\(s.name): the sheet says why Clean Up is off")
        #expect(message.hasPrefix("Clean Up is off."), "\(s.name): \(message)")
        if let file = s.blames { #expect(message.contains(file), "\(s.name): \(message)") }
        await expectNoStartWorks(store, log, s.name + ", from the sheet")
        #expect(store.showCleanupSheet, "\(s.name): the sheet stays, with its message")
        #expect(store.cleanup?.autoremoveRefusal != nil, "\(s.name)")
    }

    /// Runs as before: the sheet has no refusal and Clean Up queues brew cleanup.
    @discardableResult
    func expectRuns(_ s: Scenario) async throws -> QueuedCommand {
        let (store, log, _) = await rig(s)
        store.openCleanup()
        let c = try #require(store.cleanup)
        #expect(await waitUntil { c.phase == .ready && !c.measuringCache })
        #expect(c.autoremoveRefusal == nil, "\(s.name)")
        await store.startCleanup()
        let session = try #require(store.upgrade, "\(s.name): Clean Up runs")
        #expect(!store.showCleanupSheet)
        let cmd = try #require(session.items.first?.command)
        #expect(cmd.arguments == ["cleanup"])
        #expect(cmd.environment[Self.key] == "1", "\(s.name)")
        #expect(await waitUntil { session.isFinished })
        #expect(log.count("cleanup") == 1, "\(s.name)")
        #expect(session.failedItems.count == 0, "\(s.name)")
        return cmd
    }

    // MARK: a brew.env line that is not plainly on, in each file

    nonisolated static let offValues: [Scenario] = three.flatMap { label, path in
        ["0", "", "false", "no", "off", "nil", "FALSE", "Off"].map { v in
            Scenario(name: "\(label) file: \(key)=\(v)", files: [path: text("HOMEBREW_NO_ANALYTICS=1", "\(key)=\(v)")], blames: path)
        }
    }

    @Test(arguments: offValues)
    func anOffLineInAnyFileRefuses(_ s: Scenario) async throws {
        try await expectRefusedEverywhere(s)
    }

    /// Lines Tankard will not vouch for: anything but exactly NAME=1 (or
    /// true, yes, on).
    nonisolated static let notPlainlyOn: [Scenario] = three.flatMap { label, path in
        [
            ("no equals sign", BrewEnvFileRead.text("\(key)\n")),
            ("indented, off", .text(" \t\(key)=0 \n")),
            ("a quoted value", .text("\(key)=\"1\"\n")),
            ("a value with a comment", .text("\(key)=1 # keep\n")),
            ("another truthy value", .text("\(key)=2\n")),
            ("a carriage return", .text("\(key)=1\r\n")),
            ("appended", .text("\(key)+=0\n")),
            ("a longer name", .text("\(key)_TOO=0\n")),
            ("on, then off", text("\(key)=1", "\(key)=0")),
            ("off, then on", text("\(key)=0", "\(key)=1")),
            ("off on a last line with no newline", .text("HOMEBREW_NO_ANALYTICS=1\n\(key)=0")),
            ("a NUL byte in the file", .text("HOMEBREW_NO_AUTO\u{0}REMOVE=0\n")),
        ].map { Scenario(name: "\(label) file: \($0.0)", files: [path: $0.1], blames: path) }
    }

    @Test(arguments: notPlainlyOn)
    func aLineThatIsNotPlainlyOnRefuses(_ s: Scenario) async throws {
        try await expectRefusedEverywhere(s)
    }

    // MARK: a file that cannot be read

    nonisolated static let unreadable: [Scenario] = three.map { label, path in
        Scenario(name: "\(label) file unreadable", files: [path: .unreadable], blames: path)
    } + [
        Scenario(name: "the redirected user file unreadable",
                 files: [prefixFile: text("\(redirect)=/alt"), "/alt/homebrew/brew.env": .unreadable],
                 blames: "/alt/homebrew/brew.env"),
    ]

    @Test(arguments: unreadable)
    func anUnreadableFileRefuses(_ s: Scenario) async throws {
        try await expectRefusedEverywhere(s)
    }

    // MARK: the user file somewhere else (bin/brew:164-175)

    nonisolated static let redirected: [Scenario] = [
        Scenario(name: "the prefix file moves the user file, off there",
                 files: [prefixFile: text("\(redirect)=/alt"), "/alt/homebrew/brew.env": text("\(key)=0"),
                         user: text("\(key)=1")],
                 blames: "/alt/homebrew/brew.env"),
        Scenario(name: "the system file moves the user file, off there",
                 files: [system: text("\(redirect)=/alt"), "/alt/homebrew/brew.env": text("\(key)="),
                         user: text("\(key)=1")],
                 blames: "/alt/homebrew/brew.env"),
        Scenario(name: "both move it: the prefix file is read later and wins",
                 files: [system: text("\(redirect)=/a"), prefixFile: text("\(redirect)=/b"),
                         "/a/homebrew/brew.env": text("\(key)=1"), "/b/homebrew/brew.env": text("\(key)=false")],
                 blames: "/b/homebrew/brew.env"),
        Scenario(name: "a folder with a space, off there",
                 files: [prefixFile: text("\(redirect)=/Volumes/My Disk/cfg"),
                         "/Volumes/My Disk/cfg/homebrew/brew.env": text("\(key)=0")],
                 blames: "/Volumes/My Disk/cfg/homebrew/brew.env"),
        Scenario(name: "Tankard's own HOMEBREW_XDG_CONFIG_HOME, off there",
                 files: ["/p/homebrew/brew.env": text("\(key)=0"), user: text("\(key)=1")],
                 process: [redirect: "/p"], blames: "/p/homebrew/brew.env"),
        Scenario(name: "a file's line beats Tankard's own HOMEBREW_XDG_CONFIG_HOME",
                 files: [prefixFile: text("\(redirect)=/alt"), "/alt/homebrew/brew.env": text("\(key)=0"),
                         "/p/homebrew/brew.env": text("\(key)=1")],
                 process: [redirect: "/p"], blames: "/alt/homebrew/brew.env"),
        Scenario(name: "XDG_CONFIG_HOME, off there",
                 files: ["/x/homebrew/brew.env": text("\(key)=0"), user: text("\(key)=1")],
                 process: ["XDG_CONFIG_HOME": "/x"], blames: "/x/homebrew/brew.env"),
        Scenario(name: "XDG_CONFIG_HOME beats a file's HOMEBREW_XDG_CONFIG_HOME line",
                 files: [prefixFile: text("\(redirect)=/alt"), "/x/homebrew/brew.env": text("\(key)=0"),
                         "/alt/homebrew/brew.env": text("\(key)=1")],
                 process: ["XDG_CONFIG_HOME": "/x"], blames: "/x/homebrew/brew.env"),
    ]

    @Test(arguments: redirected)
    func anOffLineInTheMovedUserFileRefuses(_ s: Scenario) async throws {
        try await expectRefusedEverywhere(s)
    }

    /// Where the user file is cannot be worked out: nothing else is off.
    nonisolated static let unresolvable: [Scenario] = [(system, "system"), (prefixFile, "prefix")].flatMap { path, label in
        [
            ("a relative folder", BrewEnvFileRead.text("\(redirect)=config/dir\n")),
            ("a tilde", .text("\(redirect)=~/.config\n")),
            ("a shell variable", .text("\(redirect)=$HOME/.config\n")),
            ("quoted", .text("\(redirect)=\"/alt\"\n")),
            ("empty", .text("\(redirect)=\n")),
            ("no equals sign", .text("\(redirect)\n")),
            ("a last line with no newline", .text("HOMEBREW_NO_ANALYTICS=1\n\(redirect)=/alt")),
            ("a carriage return", .text("\(redirect)=/alt\r\n")),
        ].map { Scenario(name: "\(label) file redirect: \($0.0)", files: [path: $0.1], blames: path) }
    } + [
        Scenario(name: "Tankard's own XDG_CONFIG_HOME is relative", process: ["XDG_CONFIG_HOME": "config"]),
        Scenario(name: "Tankard's own HOMEBREW_XDG_CONFIG_HOME is relative", process: [redirect: "config"]),
    ]

    @Test(arguments: unresolvable)
    func aRedirectThatCannotBeFollowedRefuses(_ s: Scenario) async throws {
        try await expectRefusedEverywhere(s)
    }

    // MARK: HOMEBREW_SYSTEM_ENV_TAKES_PRIORITY (bin/brew:155-159, 177-181)

    nonisolated static let priority: [Scenario] = [
        Scenario(name: "the system file is read again last and turns it off after the user file turned it on",
                 files: [system: text("HOMEBREW_SYSTEM_ENV_TAKES_PRIORITY=1", "\(key)=0"),
                         prefixFile: text("\(key)=1"), user: text("\(key)=1")],
                 blames: system),
        Scenario(name: "no priority, and a later file turns it on again: an off line still refuses",
                 files: [system: text("\(key)=0"), user: text("\(key)=1")], blames: system),
        Scenario(name: "priority, the user file is the one that is off",
                 files: [system: text("HOMEBREW_SYSTEM_ENV_TAKES_PRIORITY=1", "\(key)=1"), user: text("\(key)=0")],
                 blames: user),
    ]

    @Test(arguments: priority)
    func theSystemFilesPriorityDoesNotHideAnOffLine(_ s: Scenario) async throws {
        try await expectRefusedEverywhere(s)
    }

    // MARK: the other prefix (bin/brew:98-106 can make /usr/local the prefix)

    nonisolated static let otherPrefix: [Scenario] = [
        Scenario(name: "Apple silicon brew, /usr/local's file is off",
                 files: ["/usr/local/etc/homebrew/brew.env": text("\(key)=0")], variant: .arm64,
                 blames: "/usr/local/etc/homebrew/brew.env"),
        Scenario(name: "Apple silicon brew, /usr/local's file moves the user file",
                 files: ["/usr/local/etc/homebrew/brew.env": text("\(redirect)=/alt")], variant: .arm64,
                 blames: "/usr/local/etc/homebrew/brew.env"),
        Scenario(name: "Apple silicon brew, its own prefix file is off",
                 files: ["/opt/homebrew/etc/homebrew/brew.env": text("\(key)=0")], variant: .arm64,
                 blames: "/opt/homebrew/etc/homebrew/brew.env"),
    ]

    @Test(arguments: otherPrefix)
    func theOtherPrefixsFileCounts(_ s: Scenario) async throws {
        try await expectRefusedEverywhere(s)
    }

    // MARK: brew.env edited while the sheet is open

    @Test(arguments: three.map(\.1))
    func anEditBetweenPreviewAndRunRefuses(_ path: String) async throws {
        let (store, log, disk) = await rig(Scenario(name: "edit", files: [path: Self.text("\(Self.key)=1")]))
        store.openCleanup()
        let c = try #require(store.cleanup)
        #expect(await waitUntil { c.phase == .ready && !c.measuringCache })
        #expect(c.autoremoveRefusal == nil, "the preview was fine")
        try #require(c.dryRun?.items.isEmpty == false)

        disk.set(path, Self.text("\(Self.key)=0"))
        await store.startCleanup()
        expectNothingStarted(store, log, "the click on Clean Up, after the edit")
        #expect(store.showCleanupSheet, "the sheet stays")
        let message = try #require(store.cleanup?.autoremoveRefusal, "and now says why")
        #expect(message.contains(path))
        await expectNoStartWorks(store, log, "after the edit")
    }

    /// The other way: the file is put right, and the next preview runs.
    @Test func puttingTheFileRightLetsCleanUpRunAgain() async throws {
        let (store, log, disk) = await rig(Scenario(name: "fixed", files: [Self.user: Self.text("\(Self.key)=0")]))
        store.openCleanup()
        let first = try #require(store.cleanup)
        #expect(await waitUntil { first.phase == .ready && !first.measuringCache })
        #expect(first.autoremoveRefusal != nil)
        disk.set(Self.user, Self.text("\(Self.key)=1"))
        // Any new read of the list makes the preview again (report.didSet).
        #expect(store.rebuildCleanupIfInventoryChanged(), "the preview is made again once the file changed")
        let second = try #require(store.cleanup)
        #expect(second !== first)
        #expect(second.autoremoveRefusal == nil)
        #expect(await waitUntil { second.phase == .ready && !second.measuringCache })
        await store.startCleanup()
        let session = try #require(store.upgrade)
        #expect(await waitUntil { session.isFinished })
        #expect(log.count("cleanup") == 1)
    }

    /// The last look: brew.env is edited after Clean Up was queued, while
    /// another command still runs ahead of it. The queue asks again right
    /// before the step, and brew cleanup is never started.
    @Test func anEditWhileTheStepWaitsInTheQueueRefuses() async throws {
        var deps = Demo.dependencies(.intelbrew, pace: 0)
        let log = CallLog()
        let gate = Latch()
        deps.streamRunner = FakeStreamRunner(log: log) { args, _ in
            if args == ["blocker"] { await gate.wait() }
            return 0
        }
        let disk = V094BrewEnvDisk()
        deps.readBrewEnvFile = { disk.read($0) }
        let store = AppStore(deps: deps, settings: testSettings())
        await store.start()
        store.queue.enqueue(QueuedCommand(executable: "/usr/bin/true", arguments: ["blocker"], environment: [:],
                                          display: "blocker")) { _ in }
        #expect(await waitUntil { log.count("blocker") == 1 })

        await store.startCleanup()
        let session = try #require(store.upgrade, "nothing is wrong yet: Clean Up is queued")
        #expect(log.count("cleanup") == 0)
        disk.set(Self.user, Self.text("\(Self.key)=0"))
        gate.release()

        #expect(await waitUntil { session.isFinished })
        #expect(log.count("cleanup") == 0, "brew cleanup must not start under a brew.env that turns autoremove on")
        #expect(session.failedItems.count == 1)
        #expect(session.log.lines.contains { $0.contains("Clean Up is off.") && $0.contains(Self.user) })
    }

    // MARK: controls: Clean Up runs as before

    nonisolated static let fine: [Scenario] = [
        Scenario(name: "no brew.env at all"),
        Scenario(name: "brew.env files with other variables",
                 files: [system: .text(others), prefixFile: .text(others), user: .text(others)]),
        Scenario(name: "empty files", files: [system: .text(""), prefixFile: .text("\n\n"), user: .text("")]),
        Scenario(name: "a commented-out off line (bin/brew skips lines that do not start with HOMEBREW_)",
                 files: [user: text("# \(key)=0", "#\(key)=0")]),
        Scenario(name: "an export line (bin/brew skips it too)", files: [user: text("export \(key)=0")]),
        Scenario(name: "the name in another variable's value", files: [user: text("HOMEBREW_CASK_OPTS=\(key)=0")]),
        Scenario(name: "a byte order mark before the name (bin/brew skips that line)",
                 files: [user: .text("\u{FEFF}\(key)=0\n")]),
        Scenario(name: "HOMEBREW_SYSTEM_ENV_TAKES_PRIORITY with nothing off",
                 files: [system: text("HOMEBREW_SYSTEM_ENV_TAKES_PRIORITY=1", "\(key)=1"), user: text("\(key)=yes")]),
        Scenario(name: "the user file moved, on there; the file left behind is not read by brew",
                 files: [prefixFile: text("\(redirect)=/alt"), "/alt/homebrew/brew.env": text("\(key)=1"),
                         user: text("\(key)=0")]),
        Scenario(name: "both files move it; the system file's folder is not the one brew reads",
                 files: [system: text("\(redirect)=/a"), prefixFile: text("\(redirect)=/b"),
                         "/a/homebrew/brew.env": text("\(key)=0"), "/b/homebrew/brew.env": .text(others)]),
        Scenario(name: "XDG_CONFIG_HOME set: the default user file is not read by brew",
                 files: ["/x/homebrew/brew.env": text("\(key)=1"), user: text("\(key)=0")],
                 process: ["XDG_CONFIG_HOME": "/x"]),
        Scenario(name: "a redirect line in the user file itself changes nothing (the file is already chosen)",
                 files: [user: text("\(redirect)=relative", "\(key)=1")]),
        Scenario(name: "Apple silicon brew, /usr/local's file has other variables",
                 files: ["/usr/local/etc/homebrew/brew.env": .text(others)], variant: .arm64),
    ] + three.flatMap { label, path in
        ["1", "true", "yes", "on", "TRUE", "On"].map { v in
            Scenario(name: "\(label) file: \(key)=\(v)", files: [path: text("HOMEBREW_NO_ANALYTICS=1", " \(key)=\(v) ")])
        }
    }

    @Test(arguments: fine)
    func cleanUpRunsWhenNothingTurnsAutoremoveOn(_ s: Scenario) async throws {
        try await expectRuns(s)
    }

    /// Every file bin/brew would read was looked at, the moved user file
    /// among them, and the run's environment is the one that was checked.
    @Test func everyFileBrewReadsIsLookedAt() async throws {
        let s = Scenario(name: "reads", files: [Self.prefixFile: Self.text("\(Self.redirect)=/alt")])
        let (store, _, disk) = await rig(s)
        await store.startCleanup()
        let session = try #require(store.upgrade)
        #expect(disk.reads.isSuperset(of: [Self.system, Self.prefixFile, "/alt/homebrew/brew.env"]))
        #expect(!disk.reads.contains(Self.user), "brew reads the moved file, not this one")
        #expect(await waitUntil { session.isFinished })

        let x = Scenario(name: "xdg", process: ["XDG_CONFIG_HOME": "/x"])
        let (store2, _, disk2) = await rig(x)
        await store2.startCleanup()
        let session2 = try #require(store2.upgrade)
        #expect(session2.items.first?.command.environment["XDG_CONFIG_HOME"] == "/x", "brew gets the same folder")
        #expect(session2.items.first?.command.environment["HOME"] == "/Users/demo")
        #expect(disk2.reads.isSuperset(of: [Self.system, Self.prefixFile, "/x/homebrew/brew.env"]))
        #expect(await waitUntil { session2.isFinished })
    }

    // MARK: controls: Uninstall and Remove Unused are unchanged

    nonisolated static let off: [String: BrewEnvFileRead] = [system: text("\(key)=0"), prefixFile: .unreadable, user: text("\(key)=")]

    // 0.9.15: Uninstall used to run under an off brew.env too (Self.off); it now
    // refuses there, like Clean Up (UninstallBrewEnvAutoremoveTests). This control is the
    // case it must keep: a brew.env that leaves autoremove off.
    @Test func uninstallStillRunsWhenBrewEnvKeepsAutoremoveOff() async throws {
        let (store, log, _) = await rig(Scenario(name: "uninstall", files: [Self.user: Self.text("\(Self.key)=1")]))
        let p = try #require(store.packages.first { $0.kind == .formula && !$0.pinned })
        await store.startSession(.uninstall, packages: [p], skipGate: true)
        #expect(await waitUntil { store.upgrade != nil })
        let session = try #require(store.upgrade)
        let cmd = try #require(session.items.first?.command)
        #expect(cmd.environment[Self.key] == "1")
        #expect(cmd.display == "HOMEBREW_NO_AUTOREMOVE=1 " + BrewCommands.display(BrewCommands.arguments(.uninstall, for: p)))
        #expect(await waitUntil { session.isFinished })
        #expect(log.count("uninstall") == 1)
        #expect(session.failedItems.count == 0)
    }

    @Test func removeUnusedStillRunsUnderAnOffBrewEnv() async throws {
        var deps = Demo.dependencies(.intelbrew, pace: 0)
        let disk = V094BrewEnvDisk(Self.off)
        deps.readBrewEnvFile = { disk.read($0) }
        let store = AppStore(deps: deps, settings: testSettings())
        await store.start()
        store.openAutoremove()
        let a = try #require(store.autoremove)
        #expect(await waitUntil { a.phase == .ready })
        await store.startAutoremove()
        let session = try #require(store.upgrade)
        #expect(session.action == .autoremove)
        for item in session.items {
            #expect(item.command.environment[Self.key] == nil)
            #expect(!item.command.display.contains(Self.key))
        }
        #expect(await waitUntil { session.isFinished })
        #expect(session.failedItems.count == 0)
    }

    // MARK: the sheet

    /// Both forms of the Clean Up button are off while there is a refusal
    /// (a disabled default button does nothing on Return), and the sheet
    /// shows the reason in full.
    @Test func theSheetTurnsCleanUpOffAndSaysWhy() throws {
        let activity = try v094Source("TankardApp/ActivitySheets.swift")
        let start = try #require(activity.range(of: "struct CleanupSheet: View {"))
        let end = try #require(activity.range(of: "// MARK: install that compiles", range: start.upperBound..<activity.endIndex))
        let sheet = String(activity[start.lowerBound..<end.lowerBound])
        #expect(sheet.components(separatedBy: ".disabled(").count - 1 == 2, "the two Clean Up buttons")
        #expect(sheet.components(separatedBy: "store.statusStale || cleanup.autoremoveRefusal != nil ||").count - 1 == 2)
        #expect(sheet.contains("if let refusal = cleanup.autoremoveRefusal {"))
        #expect(sheet.contains("Text(verbatim: refusal)"))
    }

    /// The message is in every localization the app ships.
    @Test func theMessageIsInEveryLocalization() throws {
        let english = "Clean Up is off. Tankard can't confirm that Homebrew's autoremove stays off"
        for lang in ["en", "de", "fr", "es", "ja", "zh-Hans", "pt-BR", "it", "ko"] {
            let strings = try v094Source("TankardApp/Resources/Localizations/\(lang).lproj/Localizable.strings")
            let line = try #require(strings.split(separator: "\n").first { $0.hasPrefix("\"" + english) },
                                    "\(lang) has no line for the message")
            #expect(line.contains("%@"), "\(lang): the file's path is in it")
            #expect(line.contains("HOMEBREW_NO_AUTOREMOVE=1"), "\(lang)")
            if lang != "en" {
                let value = line.components(separatedBy: "\" = \"").last ?? ""
                #expect(!value.hasPrefix("Clean Up is off."), "\(lang) is translated")
            }
        }
    }
}
