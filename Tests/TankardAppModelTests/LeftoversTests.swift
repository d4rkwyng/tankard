import Foundation
import os
import Testing
import TankardCore
@testable import TankardAppModel

/// "Also remove its settings and data". Every way it could remove something
/// the user didn't see must end without `--zap`.
@MainActor
struct LeftoversTests {
    /// What the made-up cask names and what is on the made-up disk.
    final class Disk: @unchecked Sendable {
        struct State {
            var removal = CaskRemoval(rules: [.init(.trash, "~/Library/Foo*")], hasZap: true)
            var items = [ZapItem(path: "/h/Library/Foo", fate: .trash)]
            var unreadable: [String] = []
            var failure: ZapUnavailable?
            var scanFailure: ZapUnavailable?
            var scans = 0
            /// Applied when the scan with this number starts.
            var later: [Int: @Sendable (inout State) -> Void] = [:]
        }
        let state = OSAllocatedUnfairLock(initialState: State())
        func change(_ f: @Sendable (inout State) -> Void) { state.withLock(f) }
        var reader: LeftoverReader {
            LeftoverReader(definition: { _, _ in try self.state.withLock { if let f = $0.failure { throw f }; return $0.removal } },
                           scan: { removal, _ in
                               try self.state.withLock { s in
                                   s.scans += 1
                                   s.later[s.scans]?(&s)
                                   if let f = s.scanFailure { throw f }
                                   return ZapPlan(removal: removal, items: s.items, unreadable: s.unreadable)
                               }
                           },
                           exists: { p in self.state.withLock { $0.items.contains { $0.path == p } } })
        }
    }
    struct Recorder: StreamingCommandRunning {
        let inner: any StreamingCommandRunning
        let runs: OSAllocatedUnfairLock<[[String]]>
        let disk: Disk
        var removes = true
        var says = ""
        func stream(_ executable: String, _ arguments: [String], environment: [String: String],
                    output: @escaping @Sendable (Data) -> Void) async throws -> Int32 {
            runs.withLock { $0.append(arguments) }
            if removes, arguments.contains("--zap") { disk.change { $0.items = [] } }
            if arguments.first == "uninstall", !arguments.contains("--dry-run"), !says.isEmpty { output(Data((says + "\n").utf8)) }
            return try await inner.stream(executable, arguments, environment: environment, output: output)
        }
    }
    @MainActor struct Rig {
        let store: AppStore, disk: Disk, runs: OSAllocatedUnfairLock<[[String]]>, conditions: QuitFakeConditions, cask: Package
        var uninstalls: [[String]] { runs.withLock { $0.filter { $0.first == "uninstall" } } }
        var plan: ZapPlan? { if case .ready(let p)? = store.leftoverReview?.state { p } else { nil } }
    }

    func rig(_ name: String = "google-chrome", pinned: Set<String> = [], removes: Bool = true, reader: Bool = true, says: String = "", _ setUp: @Sendable (inout Disk.State) -> Void = { _ in }) async throws -> Rig {
        let disk = Disk(), runs = OSAllocatedUnfairLock(initialState: [[String]]())
        disk.change(setUp)
        var deps = Demo.dependencies(.arm64, pace: 0, pinned: pinned)
        deps.appManagementGate = false
        deps.leftovers = reader ? disk.reader : nil
        deps.streamRunner = Recorder(inner: deps.streamRunner, runs: runs, disk: disk, removes: removes, says: says)
        let store = AppStore(deps: deps, settings: testSettings())
        let conditions = QuitFakeConditions(apps: [])
        store.autoUpdate.conditions = conditions
        await store.start()
        return Rig(store: store, disk: disk, runs: runs, conditions: conditions, cask: try #require(store.packages.first { $0.name == name }))
    }
    /// The sheet open, the box on, the list in.
    func ticked(_ r: Rig) async throws {
        r.store.requestUninstall(r.cask)
        try #require(await waitUntil { r.store.leftoverReview?.state == .offered })
        r.store.setRemovesLeftovers(true)
        try #require(await waitUntil { r.plan != nil })
    }
    func finished(_ r: Rig) async throws -> UpgradeSession {
        try #require(await waitUntil { r.store.upgrade?.isFinished == true && r.store.upgrade?.checkingInstalled == false })
        return try #require(r.store.upgrade)
    }

    @Test func theConfirmedListRunsWithZapAndTheCommandShownIsTheOneRun() async throws {
        let r = try await rig()
        try await ticked(r)
        #expect(r.plan?.items == [ZapItem(path: "/h/Library/Foo", fate: .trash)])
        let shown = AppStore.uninstallDisplay(r.store.uninstallAsConfirmed(r.cask))
        #expect(shown.contains("brew uninstall --cask --zap "))
        await r.store.startUninstall(r.cask)
        let s = try await finished(r)
        #expect(r.uninstalls == [["uninstall", "--cask", "--zap", r.cask.qualifiedName]])
        #expect(s.items.map(\.command.display) == [shown])
        #expect(s.appNotices.isEmpty)
        #expect(s.subtitle == "brew uninstall --cask --zap also removes its settings and data")
        #expect(r.store.packages.allSatisfy { $0.confirmedZap == nil })
    }

    @Test func offByDefaultAndEachTime() async throws {
        let r = try await rig()
        r.store.requestUninstall(r.cask)
        #expect(await waitUntil { r.store.leftoverReview?.state == .offered })
        #expect(!r.store.removesLeftovers)
        #expect(r.disk.state.withLock { $0.scans } == 0, "nothing is looked for before the box is on")
        r.store.setRemovesLeftovers(true)
        #expect(await waitUntil { r.plan != nil })
        r.store.dismissUninstallSheet()
        #expect(!r.store.removesLeftovers && r.store.leftoverReview == nil)
        r.store.requestUninstall(r.cask)
        #expect(!r.store.removesLeftovers)
        #expect(!AppStore.uninstallDisplay(r.store.uninstallAsConfirmed(r.cask)).contains("--zap"))
        await r.store.startUninstall(r.cask)
        _ = try await finished(r)
        #expect(r.uninstalls == [["uninstall", "--cask", r.cask.qualifiedName]])
    }

    @Test func untickingGoesBackToAPlainUninstall() async throws {
        let r = try await rig()
        try await ticked(r)
        r.store.setRemovesLeftovers(false)
        await r.store.startUninstall(r.cask)
        _ = try await finished(r)
        #expect(r.uninstalls == [["uninstall", "--cask", r.cask.qualifiedName]])
    }

    /// A box ticked for one app says nothing about the next.
    @Test func theBoxIsForOnePackage() async throws {
        let r = try await rig()
        try await ticked(r)
        let other = try #require(r.store.packages.first { $0.kind == .cask && $0.id != r.cask.id && !$0.pinned })
        #expect(r.store.uninstallAsConfirmed(other).confirmedZap == nil)
        await r.store.startUninstall(other)
        _ = try await finished(r)
        #expect(r.uninstalls == [["uninstall", "--cask", other.qualifiedName]])
    }

    @Test func notOfferedWhereItMustNotBe() async throws {
        let r = try await rig()
        let formula = try #require(r.store.packages.first { $0.kind == .formula && !$0.pinned && r.store.dependents(of: $0).isEmpty })
        r.store.requestUninstall(formula)
        #expect(r.store.leftoverReview == nil)
        // Several packages.
        let casks = r.store.packages.filter { $0.kind == .cask && !$0.pinned }.prefix(2)
        r.store.requestUninstall(Array(casks))
        r.store.setRemovesLeftovers(true)
        #expect(casks.count == 2 && r.store.leftoverReview == nil && !r.store.removesLeftovers)
        r.store.dismissUninstallSheet()
        // Tankard itself.
        for tap in ["d4rkwyng/tap", "homebrew/cask", nil] {
            var me = r.cask
            me.name = "tankard"; me.fullName = "tankard"; me.tap = tap
            #expect(!AppStore.offersLeftovers(me))
        }
        #expect(AppStore.offersLeftovers(r.cask))
        // Pinned: brew refuses it.
        let p = try await rig(pinned: ["google-chrome"])
        try #require(p.cask.pinned)
        p.store.requestUninstall(p.cask)
        #expect(p.store.leftoverReview == nil)
    }

    @Test func aCaskWithoutAZapHasNoBox() async throws {
        let r = try await rig { $0.removal.hasZap = false }
        r.store.requestUninstall(r.cask)
        #expect(await waitUntil { r.store.leftoverTask == nil })
        #expect(r.store.leftoverReview == nil)
        r.store.setRemovesLeftovers(true)
        #expect(!r.store.removesLeftovers)
    }

    @Test func aListThatCannotBeMadeTurnsTheBoxOff() async throws {
        let r = try await rig { $0.failure = .noRecord }
        r.store.requestUninstall(r.cask)
        #expect(await waitUntil { r.store.leftoverReview?.state == .unavailable(.noRecord) })
        r.store.setRemovesLeftovers(true)
        #expect(!r.store.removesLeftovers)
        let q = try await rig { $0.scanFailure = .tooBroad("~/Library") }
        q.store.requestUninstall(q.cask)
        #expect(await waitUntil { q.store.leftoverReview?.state == .offered })
        q.store.setRemovesLeftovers(true)
        #expect(await waitUntil { q.store.leftoverReview?.state == .unavailable(.tooBroad("~/Library")) })
        #expect(!q.store.removesLeftovers)
        #expect(!AppStore.uninstallDisplay(q.store.uninstallAsConfirmed(q.cask)).contains("--zap"))
    }

    /// The click while the list is still being made does nothing.
    @Test func noListNoRun() async throws {
        let r = try await rig()
        r.store.requestUninstall(r.cask)
        #expect(await waitUntil { r.store.leftoverReview?.state == .offered })
        r.store.setRemovesLeftovers(true)
        await r.store.startUninstall(r.cask)
        #expect(r.store.uninstallCandidate != nil && r.store.upgrade == nil && r.uninstalls.isEmpty)
    }

    @Test func aListThatGrewIsShownAgainBeforeAnythingRuns() async throws {
        let changes: [@Sendable (inout Disk.State) -> Void] = [
            { $0.items.append(ZapItem(path: "/h/Library/Foo2", fate: .trash)) },
            { $0.items[0].fate = .forGood },
            { $0.unreadable = ["~/Library/Foo*"] },
            { $0.removal.steps = [ZapStep(.script, ["x.sh"])] },
        ]
        for change in changes {
            let r = try await rig()
            try await ticked(r)
            r.disk.change(change)
            await r.store.startUninstall(r.cask)
            #expect(r.store.uninstallCandidate?.id == r.cask.id, "the sheet stays")
            #expect(r.store.leftoverReview?.changed == true)
            #expect(r.store.upgrade == nil && r.uninstalls.isEmpty)
            #expect(r.plan == r.disk.state.withLock { ZapPlan(removal: $0.removal, items: $0.items, unreadable: $0.unreadable) })
            // The second click is for the new list.
            await r.store.startUninstall(r.cask)
            _ = try await finished(r)
            #expect(r.uninstalls.count == 1 && r.uninstalls[0].contains("--zap"))
        }
    }

    @Test func aDefinitionLostBeforeTheClickStopsIt() async throws {
        let r = try await rig()
        try await ticked(r)
        r.disk.change { $0.failure = .noRecord }
        await r.store.startUninstall(r.cask)
        #expect(r.store.uninstallCandidate != nil && r.uninstalls.isEmpty && !r.store.removesLeftovers)
        #expect(r.store.leftoverReview?.state == .unavailable(.noRecord))
    }

    /// Scan 1 is the list, 2 the click, 3 the look right before brew.
    @Test func aChangeAfterTheClickSkipsTheStep() async throws {
        let changes: [@Sendable (inout Disk.State) -> Void] = [
            { $0.items.append(ZapItem(path: "/h/Library/Foo2", fate: .trash)) },
            { $0.items[0].fate = .forGood },
            { $0.scanFailure = .unreadableRecord },
        ]
        for change in changes {
            let r = try await rig { $0.later[3] = change }
            try await ticked(r)
            await r.store.startUninstall(r.cask)
            let s = try await finished(r)
            #expect(r.uninstalls.isEmpty)
            #expect(s.items.map(\.state) == [.skipped])
            #expect(s.appNotices.count == 1)
            #expect(r.store.packages.contains { $0.id == r.cask.id })
        }
    }

    /// Less than was confirmed is fine.
    @Test func aShorterListRuns() async throws {
        let r = try await rig { $0.items.append(ZapItem(path: "/h/Library/Foo2", fate: .trash)); $0.later[3] = { $0.items.removeLast() } }
        try await ticked(r)
        await r.store.startUninstall(r.cask)
        _ = try await finished(r)
        #expect(r.uninstalls.count == 1)
    }

    @Test func anOpenAppIsQuitByTheUserFirst() async throws {
        let r = try await rig()
        try await ticked(r)
        let path = try #require(r.cask.appPaths?.first)
        r.conditions.apps = [RunningApp(path: path, bundleID: "x")]
        await r.store.startUninstall(r.cask)
        #expect(r.store.uninstallCandidate != nil && r.uninstalls.isEmpty)
        #expect(r.store.leftoverReview?.openApp == (path as NSString).lastPathComponent)
        #expect(r.conditions.quitRequests.isEmpty)
        r.conditions.apps = []
        await r.store.startUninstall(r.cask)
        _ = try await finished(r)
        #expect(r.uninstalls.count == 1)
    }

    @Test func anAppOpenedAfterTheClickSkipsTheStep() async throws {
        let r = try await rig()
        try await ticked(r)
        let path = try #require(r.cask.appPaths?.first)
        let conditions = r.conditions
        r.disk.change { $0.later[3] = { _ in DispatchQueue.main.async { MainActor.assumeIsolated { conditions.apps = [RunningApp(path: path, bundleID: "x")] } } } }
        await r.store.startUninstall(r.cask)
        let s = try await finished(r)
        #expect(r.uninstalls.isEmpty && s.items.map(\.state) == [.skipped])
    }

    /// The sheet was closed, or the box cleared, while the click looked again.
    @Test func cancelDuringTheLastLookRunsNothing() async throws {
        for untick in [false, true] {
            let r = try await rig()
            try await ticked(r)
            let click = Task { await r.store.startUninstall(r.cask) }
            await Task.yield()
            if untick { r.store.setRemovesLeftovers(false) } else { r.store.dismissUninstallSheet() }
            await click.value
            try await Task.sleep(for: .milliseconds(100))
            #expect(r.uninstalls.isEmpty && r.store.upgrade == nil, "untick: \(untick)")
        }
    }

    @Test func twoClicksRunOnce() async throws {
        let r = try await rig()
        try await ticked(r)
        async let a: Void = r.store.startUninstall(r.cask)
        async let b: Void = r.store.startUninstall(r.cask)
        _ = await (a, b)
        _ = try await finished(r)
        #expect(r.uninstalls.count == 1)
    }

    /// brew exits 0 when it couldn't trash a file.
    @Test func whatIsStillThereIsNamed() async throws {
        let r = try await rig(removes: false)
        try await ticked(r)
        await r.store.startUninstall(r.cask)
        let s = try await finished(r)
        #expect(s.appNotices.contains { $0.contains("/h/Library/Foo") })
        #expect(s.title == "Uninstall finished with a warning" && s.hasProblems)
    }

    /// brew exits 0 when macOS didn't let it remove the login item.
    @Test func aLoginItemBrewCouldNotRemoveIsNamed() async throws {
        let warning = """
        Warning: Removal of login item /Applications/Foo.app failed. Enable Automation access for "Terminal → System Events" in:
          System Settings → Privacy & Security → Automation
        if you haven't already.
        Warning: Removal of login item Foo failed. Enable Automation access for "Terminal → System Events" in:
        """
        let r = try await rig(says: warning)
        try await ticked(r)
        await r.store.startUninstall(r.cask)
        let s = try await finished(r)
        #expect(s.items.map(\.state) == [.done])
        #expect(s.appNotices == ["Homebrew couldn't remove from your login items: Foo. Remove what is still listed in System Settings ▸ General ▸ Login Items."])
        #expect(s.title == "Uninstall finished with a warning" && s.hasProblems && !s.finishedCleanly)
    }

    /// The same without the box: the cask's own uninstall removes login items too.
    @Test func aPlainUninstallNamesItToo() async throws {
        let r = try await rig(says: "Warning: Removal of login item Foo failed. Enable")
        r.store.requestUninstall(r.cask)
        await r.store.startUninstall(r.cask)
        let s = try await finished(r)
        #expect(s.appNotices.count == 1 && s.title == "Uninstall finished with a warning")
    }

    @Test func otherWarningsAreShown() async throws {
        let r = try await rig(says: """
        Warning: Application 'com.foo.app' did not quit. Enable
        Warning: Skipping trash for undeletable path '/h/Library'.
        Warning: The following files could not be trashed, please do so manually:
        /h/Library/Other
        """)
        try await ticked(r)
        await r.store.startUninstall(r.cask)
        let s = try await finished(r)
        #expect(s.appNotices == ["Homebrew couldn't quit: com.foo.app",
                                 "Homebrew couldn't move these to the Trash:\n/h/Library/Other",
                                 "Homebrew warned: Skipping trash for undeletable path '/h/Library'."])
        #expect(s.hasProblems)
    }

    /// A file on the confirmed list is looked at on the disk, and named once.
    @Test func aFileThatStayedIsNamedOnce() async throws {
        let r = try await rig(removes: false, says: "Warning: The following files could not be trashed, please do so manually:\n/h/Library/Foo")
        try await ticked(r)
        await r.store.startUninstall(r.cask)
        let s = try await finished(r)
        #expect(s.appNotices.count == 1 && s.appNotices[0].contains("/h/Library/Foo"))
    }

    @Test func aCleanRunHasNoWarning() async throws {
        let r = try await rig()
        try await ticked(r)
        await r.store.startUninstall(r.cask)
        let s = try await finished(r)
        #expect(s.title == "Uninstall complete" && !s.hasProblems && s.finishedCleanly)
    }

    /// Said before the run, for a cask with login items.
    @Test func theSheetSaysMacOSMayAsk() {
        let asks = ZapPlan(removal: CaskRemoval(steps: [ZapStep(.loginItem, ["Foo"])], hasZap: true))
        #expect(LeftoverText.systemEvents(asks)?.contains("System Events") == true)
        #expect(LeftoverText.systemEvents(ZapPlan(removal: CaskRemoval(steps: [ZapStep(.quit, ["com.foo"])], hasZap: true))) == nil)
    }

    /// A step that carries a list but can't be checked doesn't run.
    @Test func aStepThatCannotBeCheckedIsSkipped() async throws {
        let r = try await rig(reader: false)
        var p = r.cask
        p.confirmedZap = ZapPlan(removal: CaskRemoval(hasZap: true))
        await r.store.startSession(.uninstall, packages: [p])
        let s = try await finished(r)
        #expect(r.uninstalls.isEmpty && s.items.map(\.state) == [.skipped])
    }

    @Test func thePasswordNoteFollowsTheList() async throws {
        let r = try await rig { $0.removal.needsPassword = true }
        try #require(!AdminPassword.required(r.cask))
        try await ticked(r)
        #expect(AdminPassword.required(r.store.uninstallAsConfirmed(r.cask)))
    }

    /// The preview for brew's autoremove stays a plain dry run.
    @Test func theDryRunHasNoZap() throws {
        var p = Package.command("x")
        p.kind = .cask
        p.confirmedZap = ZapPlan(removal: CaskRemoval(hasZap: true))
        #expect(AppStore.uninstallDryRunArguments([p])?.contains("--zap") == false)
        #expect(BrewCommands.uninstallArguments(for: p).contains("--zap"))
        p.kind = .formula
        #expect(!BrewCommands.uninstallArguments(for: p).contains("--zap"))
    }

    @Test func theOtherQuestionsAreNamedOnlyWhenFilesAreMoved() {
        let removal = CaskRemoval(rules: [], hasZap: true)
        #expect(LeftoverText.otherQuestions(ZapPlan(removal: removal, items: [])) == nil)
        #expect(LeftoverText.otherQuestions(ZapPlan(removal: removal, items: [ZapItem(path: "/Library/x", fate: .forGood)])) == nil)
        let text = LeftoverText.otherQuestions(ZapPlan(removal: removal, items: [ZapItem(path: "/h/Library/x", fate: .trash)]))
        #expect(text?.contains("data from other apps") == true && text?.contains("Desktop and Downloads") == true)
    }

    /// Full Disk Access is named only for a container that stayed, and only without it.
    @Test(arguments: [(true, false, true), (true, true, false), (false, false, false)])
    func fullDiskAccessIsNamedOnlyWhenItIsLikelyWhatIsMissing(container: Bool, access: Bool, named: Bool) async throws {
        let path = NSHomeDirectory() + (container ? "/Library/Containers/com.example.foo" : "/Library/Caches/com.example.foo")
        let disk = Disk()
        disk.change { $0.items = [ZapItem(path: path, fate: .trash)] }
        var reader = disk.reader
        reader.fullDiskAccess = { access }
        var deps = Demo.dependencies(.arm64, pace: 0)
        deps.appManagementGate = false
        deps.leftovers = reader
        let store = AppStore(deps: deps, settings: testSettings())
        store.autoUpdate.conditions = QuitFakeConditions(apps: [])
        await store.start()
        let r = Rig(store: store, disk: disk, runs: .init(initialState: []), conditions: QuitFakeConditions(apps: []),
                    cask: try #require(store.packages.first { $0.name == "google-chrome" }))
        try await ticked(r)
        await store.startUninstall(r.cask)
        let s = try await finished(r)
        #expect(s.leftBehind && s.appNotices.contains { $0.contains("still on this Mac") })
        #expect(s.appNotices.contains { $0.contains("Full Disk Access") } == named)
    }
}
