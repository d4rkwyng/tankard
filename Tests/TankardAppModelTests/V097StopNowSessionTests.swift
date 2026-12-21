import Foundation
import Testing
@testable import TankardCore
@testable import TankardAppModel

// 0.9.7: the session's side of Stop Now at safe points: the runner's stop
// progress shown ("Finishing xz before stopping…"), and every stopped step
// read again once brew and its group are gone, with the truth per package
// (finished / unchanged / partly installed / unknown / still running).
// The fake runner reports through `StopContext.current`, which the queue
// sets around each step's run, as the real runner does.
@MainActor
struct V097StopNowSessionTests {
    func cask(_ name: String, _ version: String = "1", receipts: [String] = []) -> Package {
        var p = Package.command(name)
        p.id = "cask:\(name)"
        p.kind = .cask
        p.installedVersion = version
        p.installedVersions = [version]
        p.currentVersion = "2"
        p.upgradeAvailable = true
        if !receipts.isEmpty { p.caskOwnership = CaskAppOwnership(receiptIDs: receipts) }
        return p
    }

    func formula(_ name: String, _ version: String = "1.0") -> Package {
        var p = Package.command(name)
        p.id = "formula:\(name)"
        p.installedVersion = version
        p.installedVersions = [version]
        p.currentVersion = "1.1"
        p.upgradeAvailable = true
        p.upgradeHasBottle = true
        return p
    }

    /// What the fake brew does once Stop Now cancels it.
    enum OnStop: Sendable {
        /// Held: brew finishes on its own with this exit code.
        case hold(HoldReason, exit: Int32)
        /// Held past the soft limit, then ends.
        case holdPastLimit(release: Latch)
        /// Held until released.
        case holdUntil(Latch)
        /// Interrupted at a safe point (exits 130).
        case interrupt(StopSafePoint)
    }

    func session(_ packages: [Package], action: SessionAction = .upgrade, onStop: OnStop,
                 check: @escaping @Sendable ([Package]) async -> [String: InstalledNow]?,
                 receipts: (@Sendable ([String]) async -> [String: ReceiptState])? = nil,
                 asked: Box<[String]>? = nil) -> UpgradeSession {
        let runner = FakeStreamRunner(log: CallLog()) { args, out in
            // As the real runner: brew was spawned (round 2b).
            StopContext.current?.report(.spawned(pid: 4242, start: nil))
            out(Data("==> Upgrading \(args.last ?? "")\n".utf8))
            while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(10)) }
            let report = StopContext.current?.report ?? { _ in }
            switch onStop {
            case .hold(let reason, let exit):
                report(.holding(reason))
                try? await Task.sleep(for: .milliseconds(150))
                report(.ended(exitCode: exit, signalled: false))
            case .holdPastLimit(let release):
                report(.holding(.rootWorker))
                report(.stillRunning)
                await release.wait()
                report(.ended(exitCode: 0, signalled: false))
            case .holdUntil(let release):
                report(.holding(.installing))
                await release.wait()
                report(.ended(exitCode: 0, signalled: false))
            case .interrupt(let point):
                report(.interrupted(point))
                report(.ended(exitCode: 130, signalled: true))
            }
            throw ProcessRunnerError.cancelled
        }
        return UpgradeSession(packages: packages, intelbrewMode: false, action: action, queue: CommandQueue(runner: runner),
                              makeCommand: { p in QueuedCommand(executable: "/x/brew", arguments: ["upgrade", p.name], environment: [:],
                                                                display: "brew upgrade \(p.name)") },
                              logURL: nil, upgradeCheck: { packages in
                                  let names = packages.map(\.name)
                                  await MainActor.run { asked?.value = names }
                                  return await check(packages)
                              }, receiptCheck: receipts, onFinish: { _ in })
    }

    func stopWhenRunning(_ s: UpgradeSession) async {
        #expect(await waitUntil { s.current != nil })
        s.stopNow()
    }

    @Test func heldUntilTheInstallerFinishedThenReadAsFinished() async {
        let p = cask("s0-c2", receipts: ["com.s0.c2"])
        let release = Latch()
        let s = session([p], onStop: .holdUntil(release), check: { _ in ["cask:s0-c2": "2"] },
                        receipts: { _ in ["com.s0.c2": .present(installTime: Date())] })
        await stopWhenRunning(s)
        #expect(await waitUntil { s.finishingBeforeStop })
        #expect(s.statusLine == "Finishing s0-c2 before stopping…")
        #expect(!s.isFinished)
        release.release()
        #expect(await waitUntil { s.isFinished })
        #expect(s.items[0].state == .done, "brew finished it: a done step, not a stop")
        #expect(s.stopOutcomes[s.items[0].id] == .finished(version: "2"))
        #expect(s.stopOutcomeLines == ["s0-c2 is now 2: it was already being changed, so Tankard let it finish."])
        #expect(!s.hasProblems)
        #expect(s.title == "Upgrade complete")
        #expect(s.log.lines.contains { $0.contains("Nothing was sent to brew") })
    }

    @Test func receiptMissingIsPartlyInstalled() async {
        let p = cask("s0-c3", receipts: ["com.s0.c3"])
        let s = session([p], onStop: .hold(.rootWorker, exit: 1), check: { _ in ["cask:s0-c3": "1"] },
                        receipts: { _ in ["com.s0.c3": .absent] })
        await stopWhenRunning(s)
        #expect(await waitUntil { s.isFinished })
        #expect(s.items[0].state == .cancelled)
        #expect(s.stopOutcomes[s.items[0].id] == .partlyInstalled(version: "1", receipt: .missing))
        #expect(s.stopOutcomeLines == ["s0-c3 is partly installed: Homebrew lists 1, but the macOS installer's record is missing. Run it again to finish it."])
        #expect(s.hasProblems)
    }

    @Test func aPasswordStopLeavesItUnchanged() async {
        let p = cask("s0-c1", receipts: ["com.s0.c1"])
        let s = session([p], onStop: .interrupt(.passwordDialog), check: { _ in ["cask:s0-c1": "1"] },
                        receipts: { _ in ["com.s0.c1": .present(installTime: Date(timeIntervalSince1970: 1_700_000_000))] })
        await stopWhenRunning(s)
        #expect(await waitUntil { s.isFinished })
        #expect(s.items[0].state == .cancelled)
        #expect(s.stopOutcomeLines == ["Stopped before anything changed. s0-c1 is still 1."])
        #expect(s.title == "Upgrade stopped")
        #expect(!s.hasProblems)
    }

    @Test func aCaskWithoutReceiptsAtItsOldVersionIsUnknown() async {
        let s = session([cask("rectangle")], onStop: .hold(.installing, exit: 1), check: { _ in ["cask:rectangle": "1"] })
        await stopWhenRunning(s)
        #expect(await waitUntil { s.isFinished })
        #expect(s.stopOutcomes[s.items[0].id] == .unknown(version: "1"))
        #expect(s.stopOutcomeLines == ["rectangle: Homebrew lists 1. Tankard can't confirm the installer finished; run it again if the app misbehaves."])
        #expect(s.hasProblems)
    }

    /// 0.9.7 (batching review round 2): only the step whose brew ran is
    /// read; one that never started is "not run", even when something else
    /// changed its version meanwhile (was: every stopped step was read).
    @Test func onlyTheStepThatRanIsReadNeverOneThatDidnt() async {
        let asked = Box<[String]>([])
        let s = session([formula("xz"), formula("lz4")], onStop: .hold(.installing, exit: 0),
                        check: { _ in ["formula:xz": "1.1", "formula:lz4": "1.1"] }, asked: asked)
        await stopWhenRunning(s)
        #expect(await waitUntil { s.isFinished })
        #expect(asked.value == ["xz"], "only the step that ran")
        #expect(s.items[0].state == .done)
        #expect(s.items[1].state == .cancelled, "lz4 changed elsewhere, but this run didn't do it")
        #expect(s.stopOutcomes[s.items[1].id] == nil)
        #expect(s.stopOutcomeLines == ["xz is now 1.1: it was already being changed, so Tankard let it finish."])
        #expect(s.statusLine == "1 upgraded, 1 stopped")
    }

    /// Round 2b: Stop Now between `.started` and the spawn: the runner
    /// spawns nothing and sends no `.spawned`; the step is "not run": no
    /// read, no outcome, no "Stopped." as if brew had run.
    @Test func aCancelBetweenStartedAndTheSpawnIsNotRun() async {
        let asked = Box<[String]>([])
        let runner = FakeStreamRunner(log: CallLog()) { _, _ in
            while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(10)) }
            throw ProcessRunnerError.cancelled
        }
        let s = UpgradeSession(packages: [formula("xz")], intelbrewMode: false, action: .upgrade, queue: CommandQueue(runner: runner),
                               makeCommand: { p in QueuedCommand(executable: "/x/brew", arguments: ["upgrade", p.name], environment: [:], display: "") },
                               logURL: nil, upgradeCheck: { packages in
                                   let names = packages.map(\.name)
                                   await MainActor.run { asked.value += names }
                                   return ["formula:xz": "1.1"]
                               }, onFinish: { _ in })
        await stopWhenRunning(s)
        #expect(await waitUntil { s.isFinished })
        #expect(s.items[0].state == .cancelled)
        #expect(asked.value.isEmpty, "no read for a brew that was never spawned")
        #expect(s.stoppedWhileRunning.isEmpty && s.spawnedItems.isEmpty)
        #expect(s.stopOutcomeLines.isEmpty)
    }

    @Test func notFinishedUntilTheReadAnswers() async {
        let gate = Latch()
        let s = session([formula("xz")], onStop: .interrupt(.sourceBuild), check: { _ in
            await gate.wait()
            return ["formula:xz": "1.0"]
        })
        await stopWhenRunning(s)
        #expect(await waitUntil { s.checkingStopped })
        #expect(!s.isFinished)
        #expect(s.statusLine == "Checking what the stop left…")
        gate.release()
        #expect(await waitUntil { s.isFinished })
        #expect(s.stopOutcomeLines == ["Stopped before anything changed. xz is still 1.0."])
    }

    @Test func stillRunningPastTheSoftLimitThenTheTruth() async {
        let release = Latch()
        let s = session([cask("office", receipts: ["com.microsoft.office"])], onStop: .holdPastLimit(release: release),
                        check: { _ in ["cask:office": "2"] },
                        receipts: { _ in ["com.microsoft.office": .present(installTime: Date())] })
        await stopWhenRunning(s)
        #expect(await waitUntil { s.stillRunningAfterStop })
        #expect(s.statusLine == "office is still running after 10 minutes. Tankard did not interrupt it and reports what it left when it ends.")
        #expect(s.stopOutcomeLines == [s.statusLine])
        #expect(!s.isFinished)
        release.release()
        #expect(await waitUntil { s.isFinished })
        #expect(s.stopOutcomes[s.items[0].id] == .finished(version: "2"))
    }

    @Test func theElapsedTimeShowsAfterThirtySeconds() async {
        let start = Date(timeIntervalSince1970: 1_790_000_000)
        let release = Latch()
        let s = session([formula("llvm")], onStop: .holdUntil(release), check: { _ in nil })
        s.now = { Date(timeIntervalSince1970: 1_790_000_000) }
        await stopWhenRunning(s)
        #expect(await waitUntil { s.finishingBeforeStop })
        #expect(s.statusLine(behindBrewUpdate: false, at: start.addingTimeInterval(10)) == "Finishing llvm before stopping…")
        #expect(s.statusLine(behindBrewUpdate: false, at: start.addingTimeInterval(80)) == "Finishing llvm before stopping (1:20)")
        release.release()
        #expect(await waitUntil { s.isFinished })
        #expect(s.log.lines.contains("tankard: Couldn't read the installed versions again after the stop."))
    }

    @Test func finishingLineWithTime() {
        #expect(UpgradeSession.clock(45) == "0:45")
        #expect(UpgradeSession.clock(80) == "1:20")
        #expect(UpgradeSession.clock(725) == "12:05")
    }

    @Test func theQueueSaysItHoldsWhileItHolds() async {
        let gate = Latch()
        let runner = FakeStreamRunner(log: CallLog()) { _, _ in
            while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(10)) }
            StopContext.current?.report(.holding(.rootWorker))
            await gate.wait()
            StopContext.current?.report(.ended(exitCode: 0, signalled: false))
            throw ProcessRunnerError.cancelled
        }
        let queue = CommandQueue(runner: runner)
        let events = Box<[CommandEvent]>([])
        let id = queue.enqueue(QueuedCommand(executable: "/x/brew", arguments: ["upgrade", "x"], environment: [:], display: "x")) { e in
            Task { @MainActor in events.value.append(e) }
        }
        #expect(await waitUntil { queue.runningID == id })
        queue.cancel(id)
        #expect(await waitUntil { queue.isHoldingStop })
        gate.release()
        #expect(await waitUntil { events.value.last == .cancelled })
        #expect(!queue.isHoldingStop)
        #expect(events.value.contains(.stopProgress(.holding(.rootWorker))))
        #expect(events.value.contains(.stopProgress(.ended(exitCode: 0, signalled: false))))
    }

    /// The plan's source builds reach the runner (a formula only).
    @Test func theSessionTellsTheRunnerWhichStepsBuildFromSource() async {
        let seen = Box<[String: Bool]>([:])
        let gate = Latch()
        let runner = FakeStreamRunner(log: CallLog()) { args, _ in
            await gate.wait()
            let build = StopContext.current?.formulaBuild() ?? false
            let name = args.last ?? ""
            await MainActor.run { seen.value[name] = build }
            return 0
        }
        let s = UpgradeSession(packages: [formula("llvm"), formula("xz"), cask("rectangle")], intelbrewMode: false, action: .upgrade,
                               queue: CommandQueue(runner: runner),
                               makeCommand: { p in QueuedCommand(executable: "/x/brew", arguments: ["upgrade", p.name], environment: [:], display: "") },
                               logURL: nil, onFinish: { _ in })
        s.setBuildProgress(compiling: [s.items[0].id, s.items[2].id], estimates: [:])
        gate.release()
        #expect(await waitUntil { s.isFinished })
        #expect(seen.value == ["llvm": true, "xz": false, "rectangle": false], "a cask is never a build to interrupt")
    }
}

// The texts (0.9.7): no "Homebrew undoes the unfinished step" anywhere.
@MainActor
struct V097StopTextTests {
    @Test func fourWarnings() {
        let texts = [UpgradeSession.StopKind.hold, .cancelPassword, .interruptBuild, .waitForBuild]
            .map { UpgradeSession.stopNowWarning(name: "s0-c2", kind: $0) }
        #expect(texts == [
            "s0-c2 is being changed now and can't be interrupted safely. If you stop, it finishes first, then nothing after it starts. Tankard then checks what is installed.",
            // Gate S3/B5: the dialog closes also after a package started, so no "Nothing has been changed yet".
            "Stopping now closes the password dialog, so Homebrew stops s0-c2 with its own rollback, and nothing after it starts. Tankard then checks what is installed.",
            "s0-c2 is building from source. Stopping now interrupts the build, Homebrew removes the unfinished build, and nothing after it starts.",
            "Stop will wait for this build of s0-c2 to finish, then nothing after it starts. Tankard then checks what is installed.",
        ])
        for t in texts {
            #expect(!t.contains("undoes"))
            #expect(!t.contains("stays as it was"))
            #expect(!t.contains("download"), "a download inside an install step no longer stops at once")
        }
    }

    @Test func whichWarning() {
        let f = UpgradeSession.stopKind
        #expect(f(.idle, true, false, true) == .cancelPassword)
        #expect(f(.fetching, true, false, true) == .cancelPassword)
        // Gate S3/B5 (option b): the dialog is a safe point also after a package line.
        #expect(f(.installing, true, false, true) == .cancelPassword, "after a package line the dialog is still cancelled")
        #expect(f(.fetching, false, false, true) == .hold, "a download inside an install step holds")
        #expect(f(.installing, false, true, true) == .interruptBuild)
        #expect(f(.installing, false, true, false) == .waitForBuild, "the switch off: the build is waited for")
    }

    @Test func quitTexts() {
        let prompts = [QuitPrompt(name: "xz", index: 1, total: 1, isUpgrade: true),
                       QuitPrompt(name: "xz", index: 1, total: 3, isUpgrade: true),
                       QuitPrompt(name: "xz", index: 1, total: 3, isUpgrade: false),
                       QuitPrompt(name: "xz", index: 1, total: 3, isUpgrade: true, isAutomatic: true)]
        for p in prompts {
            #expect(!p.detail.contains("undoes"), "\(p.detail)")
            #expect(p.detail.contains("a package being installed finishes first"))
        }
    }

    @Test func outcomeLines() {
        #expect(UpgradeSession.stopOutcomeLine(name: "x", outcome: .partlyInstalled(version: "1", receipt: .newer))
                == "x is partly installed: Homebrew lists 1, but the macOS installer's record is newer. Run it again to finish it.")
        #expect(UpgradeSession.stopOutcomeLine(name: "x", outcome: .partlyInstalled(version: "", receipt: .newer))
                == "x is partly installed: the macOS installer ran, but Homebrew doesn't list it. Run it again to finish it.")
        #expect(UpgradeSession.stopOutcomeLine(name: "x", outcome: .unchanged(version: ""))
                == "Stopped before anything changed. x isn't installed.")
        #expect(UpgradeSession.stopOutcomeLine(name: "x", outcome: .unknown(version: ""))
                == "Tankard couldn't check x after the stop. Run it again if it misbehaves.")
    }

    @Test func installerFailedHasANextStep() {
        #expect(UpgradeSession.nextStep(.installerFailed)?.contains("partly installed") == true)
    }

    /// The catalog: the old claim is gone from every key, and the new keys
    /// are there in every language Tankard ships.
    @Test func catalog() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/Localizable.xcstrings")
        let json = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let strings = try #require(json["strings"] as? [String: [String: Any]])
        let live = strings.filter { ($0.value["extractionState"] as? String) != "stale" }
        #expect(!live.keys.contains { $0.contains("undoes the unfinished step") })
        #expect(!live.keys.contains { $0.contains("stays as it was") })
        let newKeys = [
            "%@ is being changed now and can't be interrupted safely. If you stop, it finishes first, then nothing after it starts. Tankard then checks what is installed.",
            "Stopping now closes the password dialog, so Homebrew stops %@ with its own rollback, and nothing after it starts. Tankard then checks what is installed.",
            "%@ is building from source. Stopping now interrupts the build, Homebrew removes the unfinished build, and nothing after it starts.",
            "Stop will wait for this build of %@ to finish, then nothing after it starts. Tankard then checks what is installed.",
            "Quit Anyway",
            "The install keeps running, and Tankard checks it next launch.",
            "An install from your last session is still running",
            "Tankard starts nothing until it ends (%@).",
            "Finishing %@ before stopping…",
            "Finishing %@ before stopping (%@)",
            "Checking what the stop left…",
            "The macOS installer failed",
            "Quitting now cancels a download at once; a package being installed finishes first.",
            "Stop at the next safe point: a download or brew update stops at once, an open password dialog closes, and a package being installed or uninstalled finishes first",
        ]
        for k in newKeys {
            let entry = try #require(live[k], "missing key: \(k)")
            let locs = entry["localizations"] as? [String: Any] ?? [:]
            for lang in ["de", "fr", "es", "ja", "zh-Hans", "pt-BR", "it", "ko"] {
                #expect(locs[lang] != nil, "\(lang) missing for \(k)")
            }
        }
    }
}
