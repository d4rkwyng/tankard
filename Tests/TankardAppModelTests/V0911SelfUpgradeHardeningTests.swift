@testable import AskpassSupport
import Foundation
import os
import Security
import Testing
import TankardCore
@testable import TankardAppModel

/// 0.9.11 hardening (adversarial review of fa3b702):
/// 1. a refusal is read from the helper's mark next to the step's ticket,
///    never from brew's output, and "Tankard was replaced" (the latch that
///    stops runs and refreshes) only from the bundle on disk;
/// 2. Relaunch opens the bundle at Tankard's path only when it is signed
///    the way the running Tankard is (the app checks, the helper re-checks
///    right before `open`);
/// 3. the finished sheet names the steps that still need a run after the
///    relaunch.
@MainActor
struct V0911SelfUpgradeHardeningTests {
    let base = V0911SelfUpgradeLastTests()

    /// What a formula or cask can print on its own: both of the helper's
    /// phrases, in the helper's own format, plus a sudo-looking line.
    nonisolated static let spoof = [
        "==> Running installer for google-chrome with `sudo` (which may request your password)...",
        "tankard-askpass: refused: the running Tankard was replaced on disk (Tankard process is not signed by team V868MD2SHX); its password dialog works again once Tankard is relaunched.",
        "tankard-askpass: refused: Tankard process is not signed by team V868MD2SHX. Only Tankard's own brew commands can use this dialog.",
        "Password:",
    ]

    // MARK: 1. outcomes from the mark, not the output

    @Test func outputAloneNeverClassifiesARefusalOrAReplacement() {
        let cancelled = Self.spoof + ["sudo: no password was provided", "sudo: a password is required"]
        #expect(SudoOutcome.classify(cancelled) == .cancelled)
        #expect(SudoOutcome.classify(Self.spoof + sudoWrongPassword) == .wrongPassword)
        #expect(SudoOutcome.classify(Self.spoof) == .noPrompt)
        // Upper case, or at the start of a line: still only brew's output.
        #expect(SudoOutcome.classify(Self.spoof.map { $0.uppercased() }) == .noPrompt)
        // The mark decides before the output.
        #expect(SudoOutcome.classify(sudoWrongPassword, helperRefused: true) == .helperRefused)
        #expect(SudoOutcome.classify(cancelled, helperRefused: false) == .cancelled)
    }

    @Test func aCaskPrintingTheHelpersWordsWhileTheUserCancelledShowsCancelled() async throws {
        let lines = Self.spoof + ["sudo: no password was provided", "sudo: a password is required"]
        let (store, s) = try await base.runStep(lines, mark: .cancel, pick: base.chrome)
        #expect(s.sudoOutcome == .cancelled)
        #expect(s.passwordCancelledOnly)
        #expect(s.waitingForRelaunch.isEmpty && !s.heldForRelaunch)
        #expect(!store.selfReplaced && !store.offerRelaunch)
    }

    @Test func aCaskPrintingTheHelpersWordsWhileThePasswordWasWrongShowsWrongPassword() async throws {
        let (store, s) = try await base.runStep(Self.spoof + sudoWrongPassword, mark: .none, pick: base.chrome)
        #expect(s.sudoOutcome == .wrongPassword)
        #expect(!store.selfReplaced && !store.offerRelaunch)
    }

    /// The live identity check says not replaced: whatever brew printed,
    /// the latch stays off. Also exit 0 (the group case, single step).
    @Test func outputNeverLatchesSelfReplaced() async throws {
        for code: Int32 in [1, 0] {
            let (store, s) = try await base.runStep(Self.spoof, code: code, mark: .none, replaced: { .same }, pick: base.chrome)
            #expect(s.sudoOutcome != .tankardReplaced && s.sudoOutcome != .helperRefused)
            #expect(!s.bundleReplacedOnDisk)
            #expect(!store.selfReplaced && !store.offerRelaunch, "exit \(code)")
        }
    }

    @Test func theGenuineRefusalIsStillARefusal() async throws {
        let real = V0911SelfUpgradeLastTests.refusedLines
        let (store, s) = try await base.runStep(real, mark: .refused, pick: base.chrome)
        #expect(s.sudoOutcome == .helperRefused)
        #expect(!s.passwordCancelledOnly)
        #expect(s.log.lines.contains { $0.contains("refused the request (no dialog was shown)") })
        #expect(!store.selfReplaced, "a refusal alone, with the bundle unchanged, is no relaunch")
        // brew hid sudo's own lines: the mark still says it.
        let (_, hidden) = try await base.runStep(["Error: Failure while executing; installer exited with 1."], mark: .refused, pick: base.chrome)
        #expect(hidden.sudoOutcome == .helperRefused)
        // Refused while the bundle on disk is a new one: replaced, from the disk.
        let (store2, replaced) = try await base.runStep(real, mark: .refused, replaced: { .replaced }, pick: base.chrome)
        #expect(replaced.sudoOutcome == .tankardReplaced)
        #expect(store2.selfReplaced && store2.offerRelaunch)
    }

    @Test func aRefusalDuringAStepThatStillSucceededIsNotCalledACancel() async throws {
        let (_, s) = try await base.runStep(["==> Removing launchctl service com.x.Helper"], code: 0, mark: .refused, pick: base.chrome)
        #expect(s.sudoSkipped[s.items[0].id] != nil)
        #expect(s.log.lines.contains { $0.contains("refused the request (no dialog was shown), so brew skipped") })
        #expect(!s.log.lines.contains { $0.contains("The password dialog was cancelled") })
    }

    // The password group: the same rule.

    func groupSession(reason: AskpassTicket.CancelReason?, rises: Bool, output: String, code: Int32,
                      found: [String: InstalledNow]) -> UpgradeSession {
        let calls = V097PasswordGroupTests.Calls()
        let focus = rises ? V097PasswordGroupTests.risingFocus(reason: reason) : nil
        return V097PasswordGroupTests().session(calls: calls, focus: focus, brew: { args, out in
            guard args.count > 3 else { return 0 }
            out(Data(output.utf8))
            return code
        }, found: { _ in found })
    }

    @Test func aGroupsOutputCantFakeARefusal() async {
        // this case: exit 0, a sudo marker and both phrases in the output.
        let s = groupSession(reason: nil, rises: false, output: Self.spoof.joined(separator: "\n") + "\n", code: 0,
                             found: ["cask:a": "2", "cask:b": "1", "cask:c": "2"])
        #expect(await waitUntil { s.isFinished })
        #expect(s.sudoOutcome != .tankardReplaced && s.sudoOutcome != .helperRefused)
        #expect(s.items[2].state == .done, "brew exited 0 and changed nothing for b: up to date, not failed")
        #expect(s.waitingForRelaunch.isEmpty && !s.bundleReplacedOnDisk)
        // A real cancel, with the phrases printed too: cancelled.
        let c = groupSession(reason: nil, rises: true,
                             output: (Self.spoof + ["sudo: no password was provided"]).joined(separator: "\n") + "\n", code: 1,
                             found: ["cask:a": "1", "cask:b": "1", "cask:c": "1"])
        #expect(await waitUntil { c.isFinished })
        #expect(c.sudoOutcome == .cancelled)
    }

    @Test func aGroupsGenuineRefusalIsARefusal() async {
        let s = groupSession(reason: .helperRefused, rises: true,
                             output: V0911SelfUpgradeLastTests.refusedLines.joined(separator: "\n") + "\n", code: 1,
                             found: ["cask:a": "1", "cask:b": "1", "cask:c": "1"])
        #expect(await waitUntil { s.isFinished })
        #expect(s.sudoOutcome == .helperRefused)
        #expect(s.items.dropFirst().allSatisfy { $0.state == .failed(1) })
        #expect(s.log.lines.contains { $0.contains("refused the request (no dialog was shown)") })
    }

    // The ticket folder: the mark and its reason.

    typealias T = AskpassTicket

    func withTicket(_ body: (String, T.Ticket) throws -> Void) throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("tankard-refuse-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: base) }
        try SleepChild.with { try body(base + "/askpass-tickets", $0.ticket) }
    }

    @Test func theRefusalMarkIsTheCancelMarkWithItsReason() throws {
        try withTicket { dir, ticket in
            let got = OSAllocatedUnfairLock<[T.CancelReason?]>(initialState: [])
            let issued = T.issue(pid: ticket.pid, environment: [Askpass.askpassKey: "/x/h"], directory: dir,
                                 cancelledWithReason: { r in got.withLock { $0.append(r) } })
            let revoke = try #require(issued)
            #expect(T.markRefused(ticket, in: dir))
            #expect(T.isCancelled(ticket, in: dir), "the step's later sudos are refused at once")
            #expect(T.cancelReason(ticket, in: dir) == .helperRefused)
            revoke()
            #expect(got.withLock { $0 } == [.helperRefused])
            #expect(!FileManager.default.fileExists(atPath: T.cancelPath(ticket, in: dir)))
            #expect(!FileManager.default.fileExists(atPath: T.reasonPath(ticket, in: dir)))
        }
    }

    @Test func aRefusalNeverRelabelsACancelOrALock() throws {
        for first: T.CancelReason? in [nil, .screenLocked] {
            try withTicket { dir, ticket in
                let issued = T.issue(pid: ticket.pid, environment: [Askpass.askpassKey: "/x/h"], directory: dir)
                _ = try #require(issued)
                #expect(T.markCancelled(ticket, in: dir, reason: first))
                #expect(T.markRefused(ticket, in: dir), "an existing mark counts as written")
                #expect(T.cancelReason(ticket, in: dir) == first)
            }
        }
    }

    // MARK: 2. Relaunch opens only a bundle signed like this Tankard

    @Test func thePolicyFollowsThisBuildsSignature() {
        #expect(RelaunchTrust.policy(.team("V868MD2SHX")) == .team("V868MD2SHX"))
        #expect(RelaunchTrust.policy(.adhoc) == .devBuild)
        #expect(RelaunchTrust.policy(.unsigned) == .devBuild)
        #expect(RelaunchTrust.policy(.unknown) == .unverifiable)
        // Never spliced into a requirement.
        #expect(RelaunchTrust.policy(.team("V868MD2SHX\" or true")) == .unverifiable)
        #expect(RelaunchTrust.policy(.team("v868md2shx")) == .unverifiable)
        #expect(RelaunchTrust.requirement(team: "ABC") == nil)
        #expect(RelaunchTrust.requirement(team: "V868MD2SHX")
                == "anchor apple generic and identifier \"net.mindtricks.tankard\" and certificate leaf[subject.OU] = \"V868MD2SHX\"")
        #expect(RelaunchTrust.identifier == "net.mindtricks.tankard")
        #expect(RelaunchTrust.helperRequirement(.devBuild) == nil && RelaunchTrust.helperRequirement(.unverifiable) == nil)
        #expect(RelaunchTrust.helperRequirement(.team("V868MD2SHX")) == RelaunchTrust.requirement(team: "V868MD2SHX"))
    }

    @Test func theVerdictThroughTheEvaluationSeam() {
        let asked = OSAllocatedUnfairLock<[String]>(initialState: [])
        func eval(_ status: OSStatus) -> RelaunchTrust.Evaluate {
            { path, req in asked.withLock { $0.append(path + " | " + req) }; return status }
        }
        let team = RelaunchTrust.Policy.team("V868MD2SHX")
        // A matching signature opens; the check asked for this team and identifier.
        #expect(RelaunchTrust.verdict(bundlePath: "/Applications/Tankard.app", policy: team, evaluate: eval(errSecSuccess)) == .open)
        #expect(asked.withLock { $0 } == ["/Applications/Tankard.app | " + RelaunchTrust.requirement(team: "V868MD2SHX")!])
        // Another team (or ad-hoc), unsigned, anything else: not opened.
        for status in [errSecCSReqFailed, errSecCSUnsigned, errSecCSSignatureFailed, errSecCSStaticCodeNotFound] {
            guard case .refuse(let why) = RelaunchTrust.verdict(bundlePath: "/Applications/Tankard.app", policy: team, evaluate: eval(status)) else {
                Issue.record("opened with status \(status)"); continue
            }
            #expect(why.contains("/Applications/Tankard.app"))
        }
        // A dev build has no team to require; an unreadable own signature refuses. Neither evaluates.
        asked.withLock { $0 = [] }
        #expect(RelaunchTrust.verdict(bundlePath: "/x.app", policy: .devBuild, evaluate: eval(errSecCSUnsigned)) == .open)
        #expect(RelaunchTrust.verdict(bundlePath: "/x.app", policy: .unverifiable, evaluate: eval(errSecSuccess)) != .open)
        #expect(asked.withLock { $0 }.isEmpty)
    }

    /// Small app bundles: `true` as the executable, Tankard's identifier.
    struct Fixtures {
        let root: URL
        let adhoc: String, unsigned: String, otherID: String, tampered: String

        init() throws {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("relaunch-trust-\(UUID().uuidString)")
            self.root = root
            func make(_ name: String, id: String) throws -> String {
                let app = root.appendingPathComponent("\(name)/Tankard.app")
                let macos = app.appendingPathComponent("Contents/MacOS")
                try FileManager.default.createDirectory(at: macos, withIntermediateDirectories: true)
                try FileManager.default.copyItem(atPath: "/usr/bin/true", toPath: macos.appendingPathComponent("Tankard").path)
                let plist: [String: Any] = ["CFBundleExecutable": "Tankard", "CFBundleIdentifier": id, "CFBundlePackageType": "APPL"]
                try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
                    .write(to: app.appendingPathComponent("Contents/Info.plist"))
                return app.path
            }
            let adhoc = try make("adhoc", id: RelaunchTrust.identifier)
            let unsigned = try make("unsigned", id: RelaunchTrust.identifier)
            let otherID = try make("other", id: "com.example.other")
            let tampered = try make("tampered", id: RelaunchTrust.identifier)
            (self.adhoc, self.unsigned, self.otherID, self.tampered) = (adhoc, unsigned, otherID, tampered)
            for path in [adhoc, otherID, tampered] {
                #expect(Self.codesign(["--force", "--sign", "-", path]) == 0)
            }
            // The copied `true` keeps Apple's signature; the unsigned bundle
            // must have none at all.
            #expect(Self.codesign(["--remove-signature", unsigned + "/Contents/MacOS/Tankard"]) == 0)
            // Signed, then changed: the seal no longer matches.
            try Data("<!-- changed -->".utf8).write(to: URL(fileURLWithPath: tampered + "/Contents/Resources-x"))
            let info = tampered + "/Contents/Info.plist"
            var text = try String(contentsOfFile: info, encoding: .utf8)
            text = text.replacingOccurrences(of: "APPL", with: "APPX")
            try text.write(toFile: info, atomically: true, encoding: .utf8)
        }

        func remove() { try? FileManager.default.removeItem(at: root) }

        static func codesign(_ args: [String]) -> Int32 {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
            p.arguments = args
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            do { try p.run() } catch { return -1 }
            p.waitUntilExit()
            return p.terminationStatus
        }
    }

    /// The real Security check (SecStaticCodeCheckValidity, strict) on
    /// fixture bundles. No Developer ID signing here, so "matching" is shown
    /// with an identifier-only requirement the ad-hoc bundle satisfies.
    @Test func theRealCheckOnFixtureBundles() throws {
        let f = try Fixtures()
        defer { f.remove() }
        let byID = "identifier \"\(RelaunchTrust.identifier)\""
        let byTeam = try #require(RelaunchTrust.requirement(team: "V868MD2SHX"))
        #expect(RelaunchTrust.staticCheck(bundlePath: f.adhoc, requirement: byID) == errSecSuccess)
        #expect(RelaunchTrust.staticCheck(bundlePath: f.otherID, requirement: byID) == errSecCSReqFailed)
        #expect(RelaunchTrust.staticCheck(bundlePath: f.adhoc, requirement: byTeam) == errSecCSReqFailed, "ad-hoc never satisfies a team")
        #expect(RelaunchTrust.staticCheck(bundlePath: f.unsigned, requirement: byTeam) == errSecCSUnsigned)
        #expect(RelaunchTrust.staticCheck(bundlePath: f.tampered, requirement: byID) != errSecSuccess, "a broken seal fails the strict check")
        #expect(RelaunchTrust.staticCheck(bundlePath: f.root.path + "/missing/Tankard.app", requirement: byID) != errSecSuccess)
        // The live verdict of a Developer ID build: ad-hoc and unsigned fall back.
        let team = RelaunchTrust.Policy.team("V868MD2SHX")
        #expect(RelaunchTrust.liveVerdict(bundlePath: f.adhoc, policy: team) != .open)
        #expect(RelaunchTrust.liveVerdict(bundlePath: f.unsigned, policy: team) != .open)
    }

    /// The helper re-checks right before `open` (the script as is, with
    /// `open` swapped for printf and the logger for `true`).
    @Test func theHelperReChecksBeforeOpen() throws {
        let f = try Fixtures()
        defer { f.remove() }
        func run(_ requirement: String?) throws -> (Int32, String, String) {
            let c = AppManagement.relaunchCommand(bundlePath: f.adhoc, pid: 999_999, requirement: requirement)
            let script = c.arguments[1].replacingOccurrences(of: "exec /usr/bin/open -n", with: "printf %s")
                .replacingOccurrences(of: "/usr/bin/logger -t Tankard", with: "true")
            let p = Process()
            p.executableURL = URL(fileURLWithPath: c.executable)
            p.arguments = ["-c", script] + c.arguments.dropFirst(2)
            let out = Pipe(), err = Pipe()
            p.standardOutput = out
            p.standardError = err
            try p.run()
            p.waitUntilExit()
            return (p.terminationStatus, String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self),
                    String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self))
        }
        let c = AppManagement.relaunchCommand(bundlePath: "/Applications/Tankard.app", pid: 4242, requirement: "identifier \"x\"")
        #expect(c.arguments.count == 5 && c.arguments[4] == "identifier \"x\"", "$2: never spliced into the script")
        let script = c.arguments[1]
        let check = try #require(script.range(of: AppManagement.relaunchVerify))
        let open = try #require(script.range(of: "exec /usr/bin/open -n \"$0\""))
        #expect(check.upperBound <= open.lowerBound, "checked right before open")
        #expect(AppManagement.relaunchCommand(bundlePath: "/a.app", pid: 1).arguments.count == 4, "no requirement: as before")

        let (okStatus, okOut, _) = try run("identifier \"\(RelaunchTrust.identifier)\"")
        #expect(okStatus == 0 && okOut == f.adhoc, "satisfied: opened")
        let (badStatus, badOut, badErr) = try run(RelaunchTrust.requirement(team: "V868MD2SHX"))
        #expect(badStatus == 2 && badOut.isEmpty, "ad-hoc bundle, team required: nothing opened")
        #expect(badErr.contains("signature check failed"))
        let (devStatus, devOut, _) = try run(nil)
        #expect(devStatus == 0 && devOut == f.adhoc, "a dev build: no check")
    }

    @Test func aRefusedRelaunchSaysReopenItYourselfAndOpensNothing() async throws {
        let relaunches = CallLog()
        let verdict = OSAllocatedUnfairLock<RelaunchTrust.Verdict>(initialState: .refuse("another team"))
        let store = try await base.store(replaced: { .replaced }, relaunch: { relaunches.add(["relaunch"]); return true },
                                         relaunchVerdict: { verdict.withLock { $0 } })
        store.relaunchAfterSelfUpgrade()
        #expect(relaunches.calls.isEmpty)
        #expect(store.error?.title == AppStore.reopenYourselfTitle)
        #expect(store.error?.detail == AppStore.reopenYourself)
        // The App Management relaunch and the welcome sheet's too.
        store.error = nil
        store.onboardingRelaunch()
        #expect(relaunches.calls.isEmpty && store.error?.title == AppStore.reopenYourselfTitle)
        // Signed like this copy: relaunched.
        store.error = nil
        verdict.withLock { $0 = .open }
        store.relaunchAfterSelfUpgrade()
        #expect(relaunches.calls.count == 1 && store.error == nil)
    }

    // MARK: 3. the sheet names the steps a relaunch must be followed by

    @Test func heldStepsAreNamedForAfterTheRelaunch() async throws {
        let calls = CallLog()
        let store = try await base.store(runner: FakeStreamRunner(log: calls) { _, _ in 0 }, replaced: { .replaced })
        let chrome = try #require(base.chrome(store))
        let formulaFound = store.upgradable.first { $0.kind == .formula }
        let formula = try #require(formulaFound)
        await store.startSession(.upgrade, packages: [chrome, formula])
        let s = try #require(store.upgrade)
        await #expect(waitUntil { s.isFinished })
        #expect(s.waitingForRelaunchPackages.map(\.name) == ["google-chrome"])
        let line = try #require(AppStore.selfReplacedHeldLine(s.waitingForRelaunchPackages))
        #expect(line.contains("google-chrome") && line.contains("upgrade them again"))
        #expect(!line.contains(formula.name), "a step that ran isn't named")
        #expect(store.selfReplaced)
        #expect(AppStore.selfReplacedHeldLine([]) == nil)
        let two = try #require(AppStore.selfReplacedHeldLine([base.cask("zoom"), base.cask("word")]))
        #expect(two.contains("zoom") && two.contains("word"))
    }

    @Test func nothingHeldNamesNothing() async throws {
        let store = try await base.store(runner: FakeStreamRunner(log: CallLog()) { _, _ in 0 }, replaced: { .same })
        let chrome = try #require(base.chrome(store))
        await store.startSession(.upgrade, packages: [chrome])
        let s = try #require(store.upgrade)
        await #expect(waitUntil { s.isFinished })
        #expect(s.waitingForRelaunch.isEmpty)
        #expect(AppStore.selfReplacedHeldLine(s.waitingForRelaunchPackages) == nil)
    }

    // MARK: 4. the latch only on positive evidence (review of 404dc6a)

    /// Two casks that need the password (google-chrome and one more), in
    /// run order, through a store whose bundle check is `check`.
    func twoPasswordSteps(_ check: @escaping @Sendable () -> SelfBundleIdentity.State) async throws
        -> (AppStore, UpgradeSession, CallLog, [Package]) {
        let calls = CallLog()
        let store = try await base.store(runner: FakeStreamRunner(log: calls) { _, _ in 0 }, replaced: check)
        let otherFound = store.packages.first { $0.kind == .cask && $0.upgradeAvailable && $0.name != "google-chrome" && $0.name != "tankard" }
        let other = try #require(otherFound)
        store.demoRequirePassword(other.name)
        let chromeFound = base.chrome(store)
        let chrome = try #require(chromeFound)
        let second = try #require(store.packages.first { $0.id == other.id })
        #expect(AdminPassword.required(chrome) && AdminPassword.required(second))
        await store.startSession(.upgrade, packages: [chrome, second])
        let s = try #require(store.upgrade)
        await #expect(waitUntil { s.isFinished })
        return (store, s, calls, s.items.map(\.package))
    }

    func ran(_ calls: CallLog, _ p: Package) -> Bool {
        calls.calls.contains { $0.first == "upgrade" && $0.contains { $0.hasSuffix(p.name) } }
    }

    @Test func oneUnreadableReadHoldsOnlyThatStepAndLatchesNothing() async throws {
        // The first read fails (one bad stat or plist read), every later one is good.
        let reads = OSAllocatedUnfairLock(initialState: 0)
        let (store, s, calls, order) = try await twoPasswordSteps {
            reads.withLock { $0 += 1; return $0 } == 1 ? .unreadable : .same
        }
        #expect(s.items[0].state == .failed(-1), "the step that read unreadable is held")
        #expect(s.sudoOutcome == .selfCheckUnreadable && !s.heldForRelaunch, "its own outcome, not replaced")
        #expect(s.waitingForRelaunch.isEmpty, "a relaunch isn't the fix: not in that list")
        #expect(!ran(calls, order[0]))
        #expect(s.items[1].state == .done, "the next step read again, got a good read, and ran")
        #expect(ran(calls, order[1]))
        #expect(!s.bundleReplacedOnDisk)
        #expect(!store.selfReplaced && !store.offerRelaunch)
    }

    @Test func repeatedUnreadableReadsHoldEachStepWithoutLatching() async throws {
        let (store, s, calls, order) = try await twoPasswordSteps { .unreadable }
        #expect(s.items.allSatisfy { $0.state == .failed(-1) })
        #expect(order.allSatisfy { !ran(calls, $0) })
        #expect(s.sudoOutcome == .selfCheckUnreadable)
        #expect(s.waitingForRelaunch.isEmpty && !s.heldForRelaunch)
        #expect(!s.bundleReplacedOnDisk)
        #expect(!store.selfReplaced && !store.offerRelaunch)
    }

    /// An unreadable hold says so, in its own words; the replaced hold is unchanged.
    @Test func anUnreadableHoldHasItsOwnOutcomeAndWords() async throws {
        let (store, s, _, _) = try await twoPasswordSteps { .unreadable }
        #expect(s.sudoOutcome == .selfCheckUnreadable && s.sudoOutcome != .tankardReplaced)
        let shown = try #require(s.sudoOutcome).message
        #expect(shown == AdminPassword.selfCheckUnreadableMessage)
        #expect(shown == "Tankard couldn't check its own app on disk, so this step didn't run. Try the upgrade again, or run this in Terminal:")
        #expect(!shown.lowercased().contains("relaunch"))
        #expect(s.sudoCommand == s.items.last?.command.display)
        #expect(AppStore.selfReplacedHeldLine(s.waitingForRelaunchPackages) == nil, "no relaunch line")
        #expect(s.log.lines.contains { $0.contains("couldn't read its own app on disk") })
        #expect(!s.log.lines.contains { $0.contains("replaced on disk") })
        #expect(!store.selfReplaced && !store.offerRelaunch)
        // The pure hold: one read each.
        #expect(AdminPassword.selfReplacedHold(holds: true, foreign: nil, replaced: { .unreadable }) == AdminPassword.selfCheckUnreadableMessage)
        #expect(AdminPassword.selfReplacedHold(holds: true, foreign: nil, replaced: { .replaced }) == AdminPassword.selfReplacedMessage)
        #expect(AdminPassword.selfReplacedHold(holds: true, foreign: nil, replaced: { .same }) == nil)
        #expect(AdminPassword.selfReplacedHold(holds: false, foreign: nil, replaced: { .unreadable }) == nil)
    }

    @Test func theReplacedHoldIsStillReplacedWithTheRelaunchLine() async throws {
        let (store, s, _, order) = try await twoPasswordSteps { .replaced }
        #expect(s.sudoOutcome == .tankardReplaced && s.heldForRelaunch)
        #expect(s.sudoOutcome?.message == AdminPassword.selfReplacedMessage)
        #expect(s.waitingForRelaunchPackages.map(\.id) == order.map(\.id))
        let line = try #require(AppStore.selfReplacedHeldLine(s.waitingForRelaunchPackages))
        #expect(line.contains("Relaunch Tankard"))
        #expect(store.selfReplaced && store.offerRelaunch)
    }

    /// A real bundle on disk, read the way the live check reads it.
    func bundle(version: String, at app: URL) throws {
        let macos = app.appendingPathComponent("Contents/MacOS")
        try FileManager.default.createDirectory(at: macos, withIntermediateDirectories: true)
        let exe = macos.appendingPathComponent("Tankard")
        if !FileManager.default.fileExists(atPath: exe.path) { try Data("exe".utf8).write(to: exe) }
        let plist: [String: Any] = ["CFBundleExecutable": "Tankard", "CFBundleVersion": version, "CFBundleShortVersionString": version]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: app.appendingPathComponent("Contents/Info.plist"))
    }

    func latchesAfter(_ change: (URL, URL) throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("latch-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let app = root.appendingPathComponent("Tankard.app")
        try bundle(version: "0.9.11", at: app)
        let launchRead = SelfBundleIdentity.read(bundleURL: app, executableName: "Tankard")
        let launch = try #require(launchRead)
        let check = SelfBundleIdentity.check(launch: launch, read: { SelfBundleIdentity.read(bundleURL: app, executableName: "Tankard") })
        #expect(check() == .same)
        try change(root, app)
        #expect(check() == .replaced)
        let (store, s, calls, order) = try await twoPasswordSteps(check)
        #expect(order.allSatisfy { !ran(calls, $0) }, "held: the helper would refuse")
        #expect(s.bundleReplacedOnDisk)
        #expect(store.selfReplaced && store.offerRelaunch)
        // Gone mid-swap afterwards: still replaced (positive evidence was seen).
        try FileManager.default.removeItem(at: app)
        #expect(check() == .replaced)
    }

    @Test func aRealDeviceOrInodeChangeLatches() async throws {
        try await latchesAfter { root, app in
            // brew's move-in: a new bundle (same version) at the same path.
            let staged = root.appendingPathComponent("staged.app")
            try bundle(version: "0.9.11", at: staged)
            try FileManager.default.removeItem(at: app)
            try FileManager.default.moveItem(at: staged, to: app)
        }
    }

    @Test func aVersionChangeLatches() async throws {
        try await latchesAfter { _, app in
            // The same executable file, a new version in Info.plist.
            try bundle(version: "0.9.12", at: app)
        }
    }

    /// The end-of-run read alone, unreadable, with nothing
    /// held, latched. Now only `.replaced` does.
    @Test func anUnreadableReadAtTheEndOfARunLatchesNothing() async throws {
        let store = try await base.store(runner: FakeStreamRunner(log: CallLog()) { _, _ in 0 }, replaced: { .unreadable })
        let formulaFound = store.upgradable.first { $0.kind == .formula }
        let formula = try #require(formulaFound)
        await store.startSession(.upgrade, packages: [formula])
        let s = try #require(store.upgrade)
        await #expect(waitUntil { s.isFinished })
        #expect(s.items[0].state == .done && !s.heldForRelaunch)
        #expect(!s.bundleReplacedOnDisk)
        #expect(!store.selfReplaced && !store.offerRelaunch)
    }

    /// Low 1: a stale or planted reason sidecar doesn't relabel a plain Cancel.
    @Test func aPlantedRefusalSidecarDoesNotRelabelAPlainCancel() async throws {
        try withTicket { dir, ticket in
            let got = OSAllocatedUnfairLock<[T.CancelReason?]>(initialState: [])
            let issued = T.issue(pid: ticket.pid, environment: [Askpass.askpassKey: "/x/h"], directory: dir,
                                 cancelledWithReason: { r in got.withLock { $0.append(r) } })
            let revoke = try #require(issued)
            T.writeReason(.helperRefused, for: ticket, in: dir) // planted before any mark
            #expect(T.markCancelled(ticket, in: dir)) // the user's plain Cancel
            #expect(T.cancelReason(ticket, in: dir) == nil)
            revoke()
            #expect(got.withLock { $0 } == [nil])
            // A reason of its own replaces a stale one too.
            _ = try #require(T.issue(pid: ticket.pid, environment: [Askpass.askpassKey: "/x/h"], directory: dir))
            T.writeReason(.helperRefused, for: ticket, in: dir)
            #expect(T.markCancelled(ticket, in: dir, reason: .screenLocked))
            #expect(T.cancelReason(ticket, in: dir) == .screenLocked)
        }
        // In a run: the plain cancel the app records (reason nil) is a cancel.
        let (_, s) = try await base.runStep(["sudo: no password was provided", "sudo: a password is required"], mark: .cancel, pick: base.chrome)
        #expect(s.sudoOutcome == .cancelled)
    }

    /// Low 2: refused because Tankard was replaced, though brew still exited 0.
    /// A cask not known to need the password that starts while the bundle is
    /// still the one on disk (0.9.12: every cask step is held once it was
    /// replaced) and sees it replaced while it runs: its sudo is refused.
    func unannounced(_ store: AppStore) -> Package? {
        store.packages.first { $0.kind == .cask && $0.upgradeAvailable && !AdminPassword.required($0) && $0.name != "tankard" }
    }

    @Test func anExitZeroAfterARefusalIsNamedWithTheHeldSteps() async throws {
        let lines = ["==> Removing launchctl service com.x.Helper"]
        // The precondition's look (the first) sees it unchanged; every later one, replaced.
        let looks = OSAllocatedUnfairLock(initialState: 0)
        let replacedWhileRunning: @Sendable () -> SelfBundleIdentity.State = {
            looks.withLock { $0 += 1; return $0 } == 1 ? .same : .replaced
        }
        let (store, s) = try await base.runStep(lines, code: 0, mark: .refused, replaced: replacedWhileRunning, pick: unannounced)
        let name = s.items[0].package.name
        #expect(s.items[0].state == .done)
        #expect(s.waitingForRelaunchPackages.map(\.name) == [name])
        #expect(store.selfReplaced)
        #expect(AppStore.selfReplacedHeldLine(s.waitingForRelaunchPackages)?.contains(name) == true)
        // Not replaced: a refusal, but no relaunch would help; not named.
        let (_, plain) = try await base.runStep(lines, code: 0, mark: .refused, replaced: { .same }, pick: unannounced)
        #expect(plain.items[0].state == .done)
        #expect(plain.waitingForRelaunch.isEmpty)
    }

    @Test func anUnreadableLiveReadIsNotReplaced() {
        let launch = SelfBundleIdentity(device: 1, inode: 2, bundleVersion: "1", shortVersion: "1")
        let next = OSAllocatedUnfairLock<SelfBundleIdentity?>(initialState: nil)
        let check = SelfBundleIdentity.check(launch: launch, read: { next.withLock { $0 } })
        #expect(check() == .unreadable)
        next.withLock { $0 = launch }
        #expect(check() == .same, "the next read decides again")
        next.withLock { $0 = SelfBundleIdentity(device: 1, inode: 3, bundleVersion: "1", shortVersion: "1") }
        #expect(check() == .replaced)
        next.withLock { $0 = nil }
        #expect(check() == .replaced, "once seen, it stays")
    }
}
