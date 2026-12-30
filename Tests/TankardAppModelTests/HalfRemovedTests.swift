import Foundation
import os
import Testing
import TankardCore
@testable import TankardAppModel

/// An uninstall that stopped with the app out of Applications. The brew here
/// does on a temporary disk what brew 7.0.22 was seen to do in the test VMs:
/// the app is moved to the Caskroom first, the password comes later.
@MainActor
struct HalfRemovedTests {
    final class Disk: @unchecked Sendable {
        enum Password { case cancelled, right }
        let base: URL, caskroom: String, app: String, link: String
        let settings: String
        let password = OSAllocatedUnfairLock(initialState: Password.cancelled)
        let runs = OSAllocatedUnfairLock(initialState: [[String]]())
        /// The brew process dies here (a crash, a power cut).
        let beforeExit = OSAllocatedUnfairLock<(@Sendable () -> Void)?>(initialState: nil)
        let afterLook = OSAllocatedUnfairLock<(@Sendable () -> Void)?>(initialState: nil)
        private let faults = OSAllocatedUnfairLock(initialState: (move: [Int: Int32](), moves: 0, link: false, folder: false,
                                                                  signature: AppReplaceSafety.CodeSignature.valid))
        let token = "google-chrome", version = "152.0.7444.60"
        var fm: FileManager { .default }

        init() throws {
            base = FileManager.default.temporaryDirectory.appendingPathComponent("tankard-half-\(UUID().uuidString)")
            caskroom = base.path + "/Caskroom"
            app = base.path + "/Applications/Google Chrome.app"
            link = caskroom + "/google-chrome/152.0.7444.60/Google Chrome.app"
            settings = base.path + "/settings"
            let record = caskroom + "/google-chrome/.metadata"
            try fm.createDirectory(atPath: record + "/152.0.7444.60/20261226084625.861/Casks", withIntermediateDirectories: true)
            try fm.createDirectory(atPath: (link as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            let artifacts: [[String: Any]] = [["uninstall": [["delete": "/Library/x"]]], ["app": ["Google Chrome.app"]]]
            try JSONSerialization.data(withJSONObject: ["uninstall_artifacts": artifacts])
                .write(to: URL(fileURLWithPath: record + "/INSTALL_RECEIPT.json"))
            try putApp(app, "152")
            try fm.createSymbolicLink(atPath: link, withDestinationPath: app)
            try Data().write(to: URL(fileURLWithPath: settings))
        }
        deinit { try? FileManager.default.removeItem(at: base) }

        func putApp(_ path: String, _ version: String) throws {
            try fm.createDirectory(atPath: path + "/Contents/MacOS", withIntermediateDirectories: true)
            try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "com.google.Chrome", "CFBundleShortVersionString": version, "CFBundleExecutable": "Chrome"], format: .xml, options: 0)
                .write(to: URL(fileURLWithPath: path + "/Contents/Info.plist"))
            try Data(version.utf8).write(to: URL(fileURLWithPath: path + "/Contents/MacOS/Chrome"))
        }
        func versionAt(_ path: String) -> String? { AppReplaceSafety.info(at: path)?.shortVersion }
        func isLink(_ path: String) -> Bool { (try? fm.destinationOfSymbolicLink(atPath: path)) != nil }
        var aside: String { (link as NSString).deletingLastPathComponent + "/.tankard-kept/Google Chrome.app" }
        /// Every app there is, wherever it is.
        var copies: [String] { [app, link, aside].filter { versionAt($0) != nil && !isLink($0) } }

        func failMove(_ number: Int, _ code: Int32) { faults.withLock { $0.move[number] = code; $0.moves = 0 } }
        func failLink() { faults.withLock { $0.link = true } }
        func failFolder() { faults.withLock { $0.folder = true } }
        func sign(_ s: AppReplaceSafety.CodeSignature) { faults.withLock { $0.signature = s } }
        func heal() { faults.withLock { $0 = ([:], 0, false, false, .valid) } }

        func find(_ paths: [String]? = nil) -> HalfRemovedCask? {
            HalfRemovedCask.find(caskroom: caskroom, token: token, appPaths: paths ?? [app])
        }
        var reader: HalfRemovedApps {
            let live = HalfRemovedFiles.live
            return HalfRemovedApps(files: HalfRemovedFiles(
                move: { a, b in
                    let code = self.faults.withLock { s -> Int32? in s.moves += 1; return s.move[s.moves] }
                    if let code { throw NSError(domain: NSPOSIXErrorDomain, code: Int(code)) }
                    try live.move(a, b)
                },
                link: { if self.faults.withLock({ $0.link }) { throw NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES)) }; try live.link($0, $1) },
                makeFolder: { if self.faults.withLock({ $0.folder }) { throw NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES)) }; try live.makeFolder($0) },
                signature: { _ in self.faults.withLock { $0.signature } }),
                find: { token, _, _ in
                    guard token == self.token else { return nil }
                    let seen = self.find()
                    self.afterLook.withLock { $0 }?()
                    return seen
                })
        }

        /// moved.rb's move_back, then the part that needs the password.
        func brew(_ args: [String], _ out: @Sendable (Data) -> Void) -> Int32 {
            guard ["uninstall", "reinstall"].contains(args.first), !args.contains("--dry-run") else { return 0 }
            runs.withLock { $0.append(args) }
            // Its uninstall is forced; here the install after it fails.
            if args.first == "reinstall" { try? fm.removeItem(atPath: caskroom + "/" + token); return 1 }
            func say(_ s: String) { out(Data((s + "\n").utf8)) }
            if !isLink(link), fm.fileExists(atPath: link) {
                guard args.contains("--force") else { say("Error: It seems there is already an App at '\(link)'."); return 1 }
                try? fm.removeItem(atPath: link)
            }
            if fm.fileExists(atPath: app) {
                try? fm.removeItem(atPath: link)
                try? fm.moveItem(atPath: app, toPath: link)
            }
            beforeExit.withLock { $0 }?()
            guard password.withLock({ $0 }) == .right else { say("sudo: no password was provided\nError: Failure while executing; `/usr/bin/sudo -A` exited with 1."); return 1 }
            if args.contains("--zap") { try? fm.removeItem(atPath: settings) }
            try? fm.removeItem(atPath: caskroom + "/" + token)
            return 0
        }
        /// As a cancelled `--zap` leaves it.
        func half() { _ = brew(["uninstall", "--cask", "--zap", token]) { _ in }; runs.withLock { $0 = [] } }
    }
    struct Runner: StreamingCommandRunning {
        let inner: any StreamingCommandRunning, disk: Disk
        func stream(_ executable: String, _ arguments: [String], environment: [String: String],
                    output: @escaping @Sendable (Data) -> Void) async throws -> Int32 {
            if ["uninstall", "reinstall"].contains(arguments.first) { return disk.brew(arguments, output) }
            return try await inner.stream(executable, arguments, environment: environment, output: output)
        }
    }
    @MainActor struct Rig { let store: AppStore, disk: Disk, cask: Package }

    func rig(_ disk: Disk? = nil, busy: OSAllocatedUnfairLock<Bool> = .init(initialState: false)) async throws -> Rig {
        let disk = try disk ?? Disk()
        var deps = Demo.dependencies(.arm64, pace: 0)
        deps.appManagementGate = false
        deps.halfRemoved = disk.reader
        deps.homebrewBusy = nil
        deps.brewLockHeld = { _ in busy.withLock { $0 } }
        let settings = disk.settings
        deps.leftovers = LeftoverReader(
            definition: { _, _ in CaskRemoval(rules: [.init(.forGood, settings)], hasZap: true, needsPassword: true) },
            scan: { r, _ in ZapPlan(removal: r, items: FileManager.default.fileExists(atPath: settings) ? [ZapItem(path: settings, fate: .forGood)] : []) },
            exists: { FileManager.default.fileExists(atPath: $0) })
        deps.streamRunner = Runner(inner: deps.streamRunner, disk: disk)
        let store = AppStore(deps: deps, settings: testSettings())
        store.autoUpdate.conditions = QuitFakeConditions(apps: [])
        await store.start()
        await settled(store)
        return Rig(store: store, disk: disk, cask: try #require(store.packages.first { $0.name == "google-chrome" }))
    }
    func settled(_ store: AppStore) async {
        _ = await waitUntil { store.refreshTask == nil }
        await store.halfRemovedTask?.value
    }
    /// The sheet with "Also remove its settings and data" on, then Uninstall.
    func uninstall(_ r: Rig, data: Bool = true) async throws -> UpgradeSession {
        r.store.closeUpgrade()
        r.store.requestUninstall(r.cask)
        if data {
            try #require(await waitUntil { r.store.leftoverReview?.state == .offered })
            r.store.setRemovesLeftovers(true)
            try #require(await waitUntil { r.store.leftoverReview?.plan != nil })
        }
        await r.store.startUninstall(r.cask)
        try #require(await waitUntil { r.store.upgrade?.isFinished == true && r.store.upgrade?.checkingInstalled == false })
        let s = try #require(r.store.upgrade)
        await settled(r.store)
        return s
    }

    // MARK: seeing it

    @Test func seesTheStateOnTheDiskAlone() throws {
        let d = try Disk()
        #expect(d.find() == nil, "installed as usual")
        d.half()
        let half = try #require(d.find())
        #expect(half == HalfRemovedCask(version: d.version, apps: [HalfRemovedApp(link: d.link, kept: d.link, target: d.app, occupied: false)]))
        #expect(half.canRecover && half.apps[0].name == "Google Chrome")
        #expect(d.find(["/elsewhere/Other.app"]) == nil, "where it belongs isn't known")
        // The user installed it again by hand.
        try d.putApp(d.app, "153")
        #expect(d.find()?.canRecover == false)
        try d.fm.removeItem(atPath: d.app)
        // A dead link at its place is something too.
        try d.fm.createSymbolicLink(atPath: d.app, withDestinationPath: "/nowhere")
        #expect(d.find()?.canRecover == false)
        try d.fm.removeItem(atPath: d.app)
        // The app is gone altogether, or its record is.
        try d.fm.removeItem(atPath: d.caskroom + "/google-chrome/.metadata")
        #expect(d.find() == nil)
        for bad in ["", ".", "..", "../google-chrome"] { #expect(HalfRemovedCask.find(caskroom: d.caskroom, token: bad, appPaths: [d.app]) == nil) }
    }

    @Test func anAppTheUserDeletedIsNotThisState() throws {
        let d = try Disk()
        try d.fm.removeItem(atPath: d.app)
        #expect(d.find() == nil)
    }

    @Test func aRenamedAppAndOneWithNoReceiptAreFound() throws {
        let d = try Disk()
        d.half()
        let meta = d.caskroom + "/google-chrome/.metadata"
        try d.fm.removeItem(atPath: meta + "/INSTALL_RECEIPT.json")
        #expect(d.find() == nil)
        let artifacts: [Any] = [["app": ["Google Chrome.app", ["target": "Chrome.app"]] as [Any]]]
        try JSONSerialization.data(withJSONObject: ["artifacts": artifacts])
            .write(to: URL(fileURLWithPath: meta + "/\(d.version)/20261226084625.861/Casks/google-chrome.json"))
        // The folder is known from the name the tap has now.
        #expect(d.find()?.apps.first?.target == (d.app as NSString).deletingLastPathComponent + "/Chrome.app")
        #expect(d.find(["/Applications/Chrome.app"])?.apps.first?.target == "/Applications/Chrome.app")
        for bad in ["../Google Chrome.app", "/Google Chrome.app", "a//Google Chrome.app", "Google Chrome"] {
            try JSONSerialization.data(withJSONObject: ["uninstall_artifacts": [["app": [bad]]]]).write(to: URL(fileURLWithPath: meta + "/INSTALL_RECEIPT.json"))
            #expect(d.find() == nil, Comment(rawValue: bad))
        }
    }

    // MARK: the run

    @Test func aCancelledUninstallSaysTheAppIsOutAndOffersBoth() async throws {
        let r = try await rig()
        #expect(r.store.halfRemoved.isEmpty)
        let s = try await uninstall(r)
        #expect(s.items.map(\.state) != [.done])
        #expect(s.halfRemoved == [HalfRemovedNote(package: s.items[0].package, gone: [])])
        #expect(!s.passwordCancelledOnly && s.hasProblems)
        let half = try #require(r.store.halfRemoved[r.cask.id])
        #expect(half.canRecover)
        #expect(HalfRemovedText.title(half) == "Google Chrome is no longer in Applications, but it isn't uninstalled")
        #expect(HalfRemovedText.data(s.halfRemoved.first) == "None of the settings and data on your list were removed. Its background services may be.")
    }

    @Test func whatIsAlreadyGoneIsNamed() async throws {
        let disk = try Disk(), settings = disk.settings
        disk.beforeExit.withLock { $0 = { try? FileManager.default.removeItem(atPath: settings) } }
        let r = try await rig(disk)
        let s = try await uninstall(r)
        #expect(s.halfRemoved.first?.gone == [settings])
        #expect(HalfRemovedText.data(s.halfRemoved.first)?.contains(settings) == true)
    }

    @Test func aNewLaunchFindsItToo() async throws {
        let disk = try Disk()
        disk.half()
        let r = try await rig(disk)
        #expect(r.store.halfRemoved[r.cask.id]?.canRecover == true)
        #expect(HalfRemovedText.data(nil)?.contains("may already be removed") == true)
    }

    @Test func putBackWaitsForAnotherHomebrew() async throws {
        let disk = try Disk(), busy = OSAllocatedUnfairLock(initialState: false)
        disk.half()
        let r = try await rig(disk, busy: busy)
        #expect(!r.store.halfRemoved.isEmpty)
        busy.withLock { $0 = true }
        await r.store.putBackHalfRemoved(r.cask)
        #expect(r.disk.copies == [r.disk.link])
        #expect(r.store.halfRemovedMessage[r.cask.id]?.hasPrefix("Homebrew is busy") == true)
    }

    // MARK: Put Back

    @Test func putBackMovesItAndRestoresTheLink() async throws {
        let r = try await rig()
        _ = try await uninstall(r)
        await r.store.putBackHalfRemoved(r.cask)
        #expect(r.disk.copies == [r.disk.app])
        #expect(r.disk.isLink(r.disk.link))
        #expect(r.store.halfRemoved[r.cask.id] == nil && !r.store.putBackRunning)
        #expect(r.store.halfRemovedMessage[r.cask.id] == "Google Chrome is back in Applications. If something in it doesn't work, reinstall it.")
        // And it uninstalls as before.
        r.disk.password.withLock { $0 = .right }
        let s = try await uninstall(r)
        #expect(s.items.map(\.state) == [.done] && s.halfRemoved.isEmpty)
        #expect(r.disk.runs.withLock { $0.allSatisfy { !$0.contains("--force") } })
    }

    /// Each step fails in turn. The app is always whole, in one place, and
    /// the text says where.
    @Test func putBackLosesNothingWhateverFails() async throws {
        for (code, asksForAccess) in [(EPERM, true), (EACCES, true), (EEXIST, false), (ENOSPC, false), (EXDEV, false), (EIO, false)] {
            let r = try await rig()
            _ = try await uninstall(r)
            r.disk.failMove(1, code)
            await r.store.putBackHalfRemoved(r.cask)
            #expect(r.disk.copies == [r.disk.link])
            let text = try #require(r.store.halfRemovedMessage[r.cask.id])
            #expect(text.contains(LeftoverText.short(r.disk.link)))
            #expect(text.contains("App Management") == asksForAccess)
            #expect(r.store.halfRemoved[r.cask.id]?.canRecover == true, "both buttons stay")
            r.disk.heal()
            await r.store.putBackHalfRemoved(r.cask)
            #expect(r.disk.copies == [r.disk.app])
        }
    }

    @Test func theLinkMissingAfterTheMoveIsNoFailure() async throws {
        let r = try await rig()
        _ = try await uninstall(r)
        r.disk.failLink()
        await r.store.putBackHalfRemoved(r.cask)
        #expect(r.disk.copies == [r.disk.app])
        #expect(r.store.halfRemoved[r.cask.id] == nil)
        r.disk.password.withLock { $0 = .right }
        #expect(try await uninstall(r).items.map(\.state) == [.done])
    }

    @Test func onlyAnAppThatChecksOutIsMoved() async throws {
        let r = try await rig()
        _ = try await uninstall(r)
        let half = try #require(r.store.halfRemoved[r.cask.id])
        for (signature, words) in [(AppReplaceSafety.CodeSignature.unsigned, "isn't signed"), (.invalid, "signature doesn't check out")] {
            r.disk.sign(signature)
            await r.store.putBackHalfRemoved(r.cask)
            #expect(r.store.halfRemovedMessage[r.cask.id]?.contains(words) == true)
            #expect(r.disk.copies == [r.disk.link])
        }
        r.disk.sign(.valid)
        try FileManager.default.removeItem(atPath: r.disk.link + "/Contents/Info.plist")
        await r.store.putBackHalfRemoved(r.cask)
        #expect(r.store.halfRemovedMessage[r.cask.id]?.contains("can't read which version") == true)
        #expect(r.store.halfRemoved[r.cask.id] == half, "Finish Uninstalling stays")
        #expect(FileManager.default.fileExists(atPath: r.disk.link))
    }

    @Test func putBackNeverReplacesAnApp() async throws {
        let r = try await rig()
        _ = try await uninstall(r)
        try r.disk.putApp(r.disk.app, "153")
        await r.store.putBackHalfRemoved(r.cask)
        #expect(r.disk.versionAt(r.disk.app) == "153" && r.disk.versionAt(r.disk.link) == "152")
        // It appears between the look and the move.
        #expect(throws: (any Error).self) { try HalfRemovedFiles.live.move(r.disk.link, r.disk.app) }
        #expect(r.disk.versionAt(r.disk.app) == "153" && r.disk.versionAt(r.disk.link) == "152")
        let half = try #require(r.store.halfRemoved[r.cask.id])
        #expect(!half.canRecover && HalfRemovedText.body(half).contains("Tankard won't touch either"))
    }

    // MARK: Finish Uninstalling

    @Test func finishIsAPlainUninstallAndLeavesNothing() async throws {
        let r = try await rig()
        _ = try await uninstall(r)
        r.disk.password.withLock { $0 = .right }
        r.disk.runs.withLock { $0 = [] }
        r.store.requestUninstall(r.cask)
        let step = r.store.uninstallAsConfirmed(r.cask)
        #expect(AppStore.uninstallDisplay(step).contains("--force") == false)
        #expect(AppStore.uninstallSummary(step, dependenciesStay: true).contains("deletes the copy Homebrew kept, at " + LeftoverText.short(r.disk.link)))
        let s = try await uninstall(r)
        #expect(s.items.map(\.state) == [.done])
        #expect(r.disk.runs.withLock { $0 } == [["uninstall", "--cask", "--zap", r.cask.qualifiedName]])
        #expect(!FileManager.default.fileExists(atPath: r.disk.caskroom + "/google-chrome"))
        #expect(r.store.halfRemoved[r.cask.id] == nil && s.halfRemoved.isEmpty)
    }

    /// With the app at its link, brew refuses, or with `--force` deletes it before it asks for the password.
    @Test func cancellingAgainAndAgainKeepsTheApp() async throws {
        let r = try await rig()
        for _ in 0..<3 {
            let s = try await uninstall(r)
            #expect(r.disk.copies.count == 1 && r.disk.versionAt(r.disk.copies.first ?? "") == "152")
            #expect(r.store.halfRemoved[r.cask.id]?.canRecover == true && s.halfRemoved.count == 1)
        }
        #expect(r.disk.copies == [r.disk.aside])
        await r.store.putBackHalfRemoved(r.cask)
        #expect(r.disk.copies == [r.disk.app] && r.disk.isLink(r.disk.link))
        #expect(!FileManager.default.fileExists(atPath: (r.disk.aside as NSString).deletingLastPathComponent))
    }

    @Test func finishDoesNotStartWhenTheAppCannotBeSetAside() async throws {
        for folder in [true, false] {
            let r = try await rig()
            _ = try await uninstall(r)
            r.disk.runs.withLock { $0 = [] }
            if folder { r.disk.failFolder() } else { r.disk.failMove(1, EPERM) }
            let s = try await uninstall(r)
            #expect(r.disk.runs.withLock { $0.isEmpty })
            #expect(r.disk.copies == [r.disk.link])
            #expect(s.appNotices.contains { $0.contains("was not uninstalled") })
        }
    }

    /// Homebrew would remove the app the user put there.
    @Test func finishIsRefusedWhenAnAppIsAtItsPlaceAgain() async throws {
        let r = try await rig()
        _ = try await uninstall(r)
        r.disk.runs.withLock { $0 = [] }
        // After the sheet opened: the click looks again and goes back to it.
        r.store.closeUpgrade()
        r.store.requestUninstall(r.cask)
        try r.disk.putApp(r.disk.app, "153")
        await r.store.startUninstall(r.cask)
        #expect(r.store.uninstallCandidate?.id == r.cask.id && r.store.upgrade == nil)
        await r.store.startUninstall(r.cask)
        #expect(r.store.upgrade == nil)
        // And after the click, right before brew starts.
        var step = r.cask
        step.confirmedFinish = HalfRemovedCask(version: r.disk.version, apps: [HalfRemovedApp(link: r.disk.link, kept: r.disk.link, target: r.disk.app, occupied: false)])
        let check = try #require(r.store.halfRemovedSkipCheck(.uninstall, then: nil)?(step))
        #expect(await check() != nil)
        #expect(r.disk.runs.withLock { $0.isEmpty })
        #expect(r.disk.versionAt(r.disk.app) == "153" && r.disk.versionAt(r.disk.link) == "152")
    }

    /// No path starts a plain uninstall of it ("there is already an App at").
    @Test func aPlainStepIsHeldInThatState() async throws {
        let disk = try Disk()
        disk.half()
        let r = try await rig(disk)
        await r.store.startSession(.uninstall, packages: [r.cask])
        try #require(await waitUntil { r.store.upgrade?.isFinished == true && r.store.upgrade?.checkingInstalled == false })
        #expect(disk.runs.withLock { $0.isEmpty })
        #expect(r.store.upgrade?.appNotices.first?.contains("stopped partway") == true)
        #expect(r.store.upgrade?.halfRemoved.count == 1)
    }

    /// Inside, `brew reinstall` forces the uninstall, which deletes the kept app before the new one is there.
    @Test(arguments: [SessionAction.reinstall, .upgrade])
    func reinstallAndUpgradeAreHeldInThatState(action: SessionAction) async throws {
        for aside in [false, true] {
            let disk = try Disk()
            disk.half()
            if aside { _ = disk.reader.setAside(try #require(disk.find())) }
            let r = try await rig(disk)
            let check = try #require(r.store.halfRemovedSkipCheck(action, then: nil)?(r.cask))
            #expect(await check()?.contains("stopped partway") == true)
        }
        let whole = try await rig()
        #expect(await whole.store.halfRemovedSkipCheck(action, then: nil)?(whole.cask)?() == nil)
    }

    @Test func aReinstallNeverReachesHomebrewInThatState() async throws {
        let disk = try Disk()
        disk.half()
        let r = try await rig(disk)
        await r.store.startReinstall([r.cask])
        try #require(await waitUntil { r.store.upgrade?.isFinished == true })
        #expect(disk.runs.withLock { $0.isEmpty } && disk.copies == [disk.link])
        #expect(r.store.upgrade?.items.map(\.state).contains(.done) == false)
        #expect(r.store.upgrade?.appNotices.contains { $0.contains("was not changed") } == true)
    }

    /// Right after a refresh Tankard's own checks run brew, which reads as
    /// "Homebrew is busy": what is known stays, and a new find is shown after them.
    @Test func aBusyHomebrewDoesNotHideIt() async throws {
        let busy = OSAllocatedUnfairLock(initialState: false)
        let r = try await rig(busy: busy)
        busy.withLock { $0 = true }
        r.store.halfRemovedRetry = .milliseconds(20)
        r.disk.half()
        r.store.reloadHalfRemoved()
        try await Task.sleep(for: .milliseconds(150))
        #expect(r.store.halfRemoved.isEmpty) // an upgrade in Terminal looks the same
        busy.withLock { $0 = false }
        #expect(await waitUntil { r.store.halfRemoved[r.cask.id] != nil })
        busy.withLock { $0 = true }
        r.store.reloadHalfRemoved()
        try await Task.sleep(for: .milliseconds(150))
        #expect(r.store.halfRemoved[r.cask.id] != nil)
        r.store.halfRemovedTask?.cancel()
    }

    /// The look at every cask takes longer than one Put Back.
    @Test func anOlderLookDoesNotUndoANewerOne() async throws {
        let r = try await rig()
        r.disk.half()
        let gate = OSAllocatedUnfairLock(initialState: false), looks = OSAllocatedUnfairLock(initialState: 0)
        let disk = r.disk
        // The first look waits with what it saw.
        disk.afterLook.withLock { $0 = { if looks.withLock({ $0 += 1; return $0 }) == 1 { while !gate.withLock({ $0 }) { usleep(2000) } } } }
        r.store.halfRemoved[r.cask.id] = disk.find()
        r.store.reloadHalfRemoved()
        try #require(await waitUntil { looks.withLock { $0 } == 1 })
        await r.store.putBackHalfRemoved(r.cask)
        #expect(r.store.halfRemoved[r.cask.id] == nil)
        gate.withLock { $0 = true }
        await r.store.halfRemovedTask?.value
        #expect(r.store.halfRemoved[r.cask.id] == nil && disk.copies == [disk.app])
    }

    @Test func aCaskWithTwoAppsIsDescribedAsItIs() {
        func app(_ n: String, _ occupied: Bool) -> HalfRemovedApp {
            HalfRemovedApp(link: "/c/x/1/\(n).app", kept: "/c/x/1/\(n).app", target: "/Applications/\(n).app", occupied: occupied)
        }
        let title = HalfRemovedText.title(HalfRemovedCask(version: "1", apps: [app("One", false), app("Two", true)]))
        #expect(title.contains("Two") && !title.contains("One"))
        var p = Package.command("x")
        p.appPaths = ["/Applications/One.app", "/Applications/Two.app"]
        // Two is still in Applications: finishing removes it too.
        #expect(HalfRemovedText.summary(p, HalfRemovedCask(version: "1", apps: [app("One", false)])).contains("It also deletes Two from Applications."))
        #expect(!HalfRemovedText.summary(p, HalfRemovedCask(version: "1", apps: [app("One", false), app("Two", false)])).contains("also deletes"))
    }

    @Test func thePasswordLineIsOnlyWhereItIsAskedPartway() {
        var p = Package.command("x")
        #expect(HalfRemovedText.passwordLine(p) == nil)
        p.confirmedZap = ZapPlan(removal: CaskRemoval(rules: [], hasZap: true, needsPassword: true), items: [])
        #expect(HalfRemovedText.passwordLine(p) != nil)
        // Finishing: Homebrew can go on after a Cancel and delete the kept app.
        p.confirmedFinish = HalfRemovedCask(version: "1", apps: [])
        #expect(HalfRemovedText.passwordLine(p)?.contains("may still uninstall the app") == true)
        p.confirmedZap = nil
        #expect(HalfRemovedText.passwordLine(p) == nil)
    }
}

extension AdminPasswordTests {
    /// brew ignores the Cancel, uninstalls the app and leaves its service.
    @Test func anUninstallThatLeftTheServiceIsNoPlainSuccess() async throws {
        let cancels = OSAllocatedUnfairLock(initialState: 0)
        var deps = Demo.dependencies(.arm64, pace: 0)
        deps.appManagementGate = false
        deps.askpassHelper = Self.helper
        deps.streamRunner = FakeStreamRunner(log: CallLog()) { args, out in
            guard args.first == "uninstall", !args.contains("--dry-run") else { return 0 }
            out(Data("==> Removing launchctl service com.google.keystone.agent\n".utf8))
            try? await Task.sleep(for: .milliseconds(400))
            cancels.withLock { $0 += 1 }
            return 0
        }
        deps.askpassFocus = AskpassFocus(find: { nil }, yield: { _ in }, cancelCount: { cancels.withLock { $0 } })
        let store = AppStore(deps: deps, settings: testSettings())
        await store.start()
        await store.startUninstall(try #require(store.packages.first { $0.name == "google-chrome" }))
        await #expect(waitUntil { store.upgrade?.isFinished == true && store.upgrade?.checkingInstalled == false })
        let session = try #require(store.upgrade)
        #expect(session.items.first.flatMap { session.sudoSkippedLine($0) } != nil)
        #expect(session.leftBehind && session.hasProblems)
        #expect(session.title != "Uninstall complete")
    }
}
