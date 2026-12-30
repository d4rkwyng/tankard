import Foundation
import os
import Testing
import TankardCore
@testable import TankardAppModel

/// The previous version of an app (cask): copied before its upgrade, settled
/// after it, and put back. Everything happens in a temporary folder, with
/// small unsigned bundles; no real app or Homebrew is touched.

private let chrome = "cask:homebrew/cask/foo"

/// A temporary folder with an "Applications" folder and the copies' folder.
final class KeptRig: @unchecked Sendable {
    /// What a faulty step does. `after`: how many calls work first.
    enum Fault: Equatable, CaseIterable { case failed, diskFull, notPermitted
        var error: NSError {
            let code: Int32 = self == .failed ? EIO : self == .diskFull ? ENOSPC : EPERM
            return NSError(domain: NSPOSIXErrorDomain, code: Int(code))
        }
    }
    enum Step: Hashable, CaseIterable { case copy, swap, remove, write, move }
    struct Plan { var fault: Fault; var after = 0; var times = Int.max; var partial = false }

    let base: URL
    let app: String
    let root: URL
    private let state = OSAllocatedUnfairLock(initialState: (plans: [Step: Plan](), calls: [Step: Int](), signature: [String: AppReplaceSafety.CodeSignature]()))

    private let copying = OSAllocatedUnfairLock<(@Sendable () -> Void)?>(initialState: nil)

    init() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("tankard-kept-\(UUID().uuidString)")
        root = base.appendingPathComponent("previous-apps")
        app = base.appendingPathComponent("Applications/Foo.app").path
        try FileManager.default.createDirectory(at: base.appendingPathComponent("Applications"), withIntermediateDirectories: true)
        try install("1.0")
    }
    deinit { try? FileManager.default.removeItem(at: base) }

    /// Puts a whole Foo.app of `version` at `path` (its place when nil).
    func install(_ version: String, at path: String? = nil, content: String? = nil) throws {
        let fm = FileManager.default, path = path ?? app
        try? fm.removeItem(atPath: path)
        try fm.createDirectory(atPath: path + "/Contents/MacOS", withIntermediateDirectories: true)
        let plist: [String: Any] = ["CFBundleIdentifier": "test.foo", "CFBundleShortVersionString": version,
                                    "CFBundleVersion": version, "CFBundleExecutable": "Foo"]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: URL(fileURLWithPath: path + "/Contents/Info.plist"))
        try Data((content ?? "binary \(version)").utf8).write(to: URL(fileURLWithPath: path + "/Contents/MacOS/Foo"))
        try fm.createSymbolicLink(atPath: path + "/Contents/Link", withDestinationPath: "MacOS/Foo")
    }

    /// Runs at the start of the next copy.
    func onCopy(_ body: @escaping @Sendable () -> Void) { copying.withLock { $0 = body } }

    func fail(_ step: Step, _ fault: Fault = .failed, after: Int = 0, times: Int = .max, partial: Bool = false) {
        state.withLock { $0.plans[step] = Plan(fault: fault, after: after, times: times, partial: partial); $0.calls[step] = 0 }
    }
    func heal() { state.withLock { $0.plans = [:] } }
    func sign(_ path: String, _ s: AppReplaceSafety.CodeSignature) { state.withLock { $0.signature[path] = s } }

    private func hit(_ step: Step) -> Plan? {
        state.withLock { s in
            let n = s.calls[step, default: 0]
            s.calls[step] = n + 1
            guard let p = s.plans[step], n >= p.after, n - p.after < p.times else { return nil }
            return p
        }
    }

    func kept(now: @escaping @Sendable () -> Date = { Date() }) -> KeptApps {
        let live = KeptAppFiles.live
        return KeptApps(root: root, files: KeptAppFiles(
            copy: { src, dest, clone in
                self.copying.withLock { b in defer { b = nil }; return b }?()
                if let p = self.hit(.copy) {
                    // Cut short: part of the bundle is there.
                    if p.partial { try FileManager.default.createDirectory(atPath: dest + "/Contents", withIntermediateDirectories: true) }
                    throw p.fault.error
                }
                try live.copy(src, dest, clone)
            },
            swap: { a, b in if let p = self.hit(.swap) { throw p.fault.error }; try live.swap(a, b) },
            remove: { path in
                if let p = self.hit(.remove) {
                    if p.partial { try? FileManager.default.removeItem(atPath: path + "/Contents/MacOS/Foo") }
                    throw p.fault.error
                }
                try live.remove(path)
            },
            write: { d, u in if let p = self.hit(.write) { throw p.fault.error }; try live.write(d, u) },
            signature: { path in self.state.withLock { $0.signature[path] } ?? .unsigned },
            move: { a, b in if let p = self.hit(.move) { throw p.fault.error }; try live.move(a, b) }), now: now)
    }

    func request(_ version: String = "1.0") -> KeptApps.Request {
        .init(packageID: chrome, token: "foo", appPath: app, prefix: "/opt/homebrew", version: version)
    }
    func version(_ path: String? = nil) -> String? { AppReplaceSafety.info(at: path ?? app)?.shortVersion }
    func settle(_ k: KeptApps, _ recorded: String?) -> [KeptApp] {
        k.settle(installed: recorded.map { [chrome: $0] } ?? [:], prefix: "/opt/homebrew")
    }
    /// An upgrade that works, from what is installed to `to`.
    @discardableResult
    func upgrade(_ k: KeptApps, from: String, to: String) throws -> [KeptApp] {
        _ = try k.prepare(request(from))
        try install(to)
        k.release([chrome])
        return settle(k, to)
    }
    var folders: [String] { ((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []).sorted() }
    var apps: [String] { ((try? FileManager.default.contentsOfDirectory(atPath: (app as NSString).deletingLastPathComponent)) ?? []).sorted() }
    /// Rewrites the journals as if another, dead Tankard had left them.
    func orphanJournals() throws { try rewriteOwner { $0.hasPrefix(KeptApps.journalPrefix) ? self.root.appendingPathComponent($0) : nil } }
    func orphanCopies() throws { try rewriteOwner { self.root.appendingPathComponent($0).appendingPathComponent(KeptApps.recordFile) } }
    private func rewriteOwner(_ url: (String) -> URL?) throws {
        for u in folders.compactMap(url) {
            guard let d = try? Data(contentsOf: u), var o = try JSONSerialization.jsonObject(with: d) as? [String: Any] else { continue }
            o["owner"] = ["pid": 999_999, "started": 1]
            try JSONSerialization.data(withJSONObject: o).write(to: u)
        }
    }
}

struct KeptAppsCopyTests {
    @Test func aCopyIsMadeCheckedAndRecorded() async throws {
        let r = try KeptRig(), k = r.kept()
        guard case .copied(let c) = try k.prepare(r.request()) else { Issue.record("no copy"); return }
        #expect(r.version(c.path) == "1.0" && c.record.version == "1.0" && c.record.state == .pending)
        #expect(AppReplaceSafety.isReliableCopy(c.path, of: r.app))
        #expect(c.path.hasPrefix(r.root.path), "\(c.path)")
        #expect(k.list().map(\.id) == [c.id] && k.hasUnfinishedWork)
    }

    /// Each way the copy can fail throws (the upgrade is held), leaves no
    /// half copy behind, and touches neither the app nor the older copy.
    @Test(arguments: [KeptRig.Step.copy, .write], KeptRig.Fault.allCases)
    func aCopyThatFailsHoldsAndLeavesNothing(_ step: KeptRig.Step, _ fault: KeptRig.Fault) async throws {
        let r = try KeptRig(), k = r.kept()
        try r.upgrade(k, from: "1.0", to: "2.0")
        let before = r.folders
        #expect(before.count == 1)
        r.fail(step, fault, partial: true)
        #expect(throws: (any Error).self) { try k.prepare(r.request("2.0")) }
        #expect(r.folders == before && r.version() == "2.0")
        #expect(k.list().map(\.record.version) == ["1.0"])
    }

    @Test func aCopyThatDoesNotMatchIsRefused() async throws {
        let r = try KeptRig()
        var files = KeptAppFiles.live
        files.copy = { src, dest, clone in
            try KeptAppFiles.live.copy(src, dest, clone)
            try Data("x".utf8).write(to: URL(fileURLWithPath: dest + "/Contents/MacOS/Foo"))
        }
        #expect(throws: AppReplaceSafety.BackupError.unreliable) { try KeptApps(root: r.root, files: files).prepare(r.request()) }
        #expect(r.folders.isEmpty)
    }

    @Test func anAppThatCannotBeReadIsNotCopied() async throws {
        let r = try KeptRig()
        try FileManager.default.removeItem(atPath: r.app + "/Contents/Info.plist")
        #expect(try r.kept().prepare(r.request()) == .unreadable)
        #expect(r.folders.isEmpty)
    }

    /// A crash while copying: brew never started, the app is as it was, and
    /// the cut-short copy is never offered. It goes a day later.
    @Test func aCopyCutShortIsNeverUsed() async throws {
        let r = try KeptRig()
        let dir = r.root.appendingPathComponent(UUID().uuidString)
        try r.install("1.0", at: dir.appendingPathComponent("Foo.app").path)
        try Data().write(to: dir.appendingPathComponent(AppReplaceSafety.copyingFile))
        #expect(r.kept().list().isEmpty)
        _ = try r.kept().prepare(r.request())
        #expect(r.folders.count == 2, "a fresh one may be another Tankard's")
        _ = try r.kept(now: { Date().addingTimeInterval(90_000) }).prepare(r.request())
        #expect(!r.folders.contains(dir.lastPathComponent))
    }
}

struct KeptAppsSettleTests {
    @Test func oneCopyPerCaskTheOlderGoesAfterTheUpgradeWorked() async throws {
        let r = try KeptRig(), k = r.kept()
        #expect(try r.upgrade(k, from: "1.0", to: "2.0").isEmpty)
        #expect(k.list().map(\.record.version) == ["1.0"] && k.list().first?.record.state == .kept)
        _ = try k.prepare(r.request("2.0"))
        #expect(k.list().map(\.record.version) == ["1.0", "2.0"], "the older copy stays while brew runs")
        try r.install("3.0")
        #expect(r.settle(k, "3.0").isEmpty && k.list().count == 2, "not while the run has it")
        k.release([chrome])
        #expect(r.settle(k, "3.0").isEmpty)
        #expect(k.list().map(\.record.version) == ["2.0"] && r.folders.count == 1)
    }

    @Test func aFailedUpgradeKeepsTheOlderCopyAndDropsTheNewOne() async throws {
        let r = try KeptRig(), k = r.kept()
        try r.upgrade(k, from: "1.0", to: "2.0")
        _ = try k.prepare(r.request("2.0"))
        k.release([chrome])
        #expect(r.settle(k, "2.0").isEmpty)
        #expect(k.list().map(\.record.version) == ["1.0"])
    }

    /// brew left something else behind: no app, half an app, or a new app
    /// while its record didn't move. Both copies stay, said once.
    @Test(arguments: ["gone", "half", "record"])
    func anUnclearUpgradeKeepsBothCopies(_ how: String) async throws {
        let r = try KeptRig(), k = r.kept()
        try r.upgrade(k, from: "1.0", to: "2.0")
        _ = try k.prepare(r.request("2.0"))
        switch how {
        case "gone": try FileManager.default.removeItem(atPath: r.app)
        case "half": try FileManager.default.removeItem(atPath: r.app + "/Contents/MacOS/Foo")
        default: try r.install("3.0")
        }
        k.release([chrome])
        #expect(r.settle(k, how == "record" ? "2.0" : "3.0").map(\.record.version) == ["2.0"])
        #expect(k.list().map(\.record.version) == ["1.0", "2.0"])
        #expect(r.settle(k, how == "record" ? "2.0" : "3.0").isEmpty, "said once")
        #expect(k.list().count == 2)
    }

    /// A signed app replaced by one whose signature doesn't verify isn't an
    /// upgrade that worked.
    @Test func aBadSignatureIsNotSuccess() async throws {
        let r = try KeptRig(), k = r.kept()
        try r.upgrade(k, from: "1.0", to: "2.0")
        _ = try k.prepare(r.request("2.0"))
        try r.install("3.0")
        r.sign(r.app, .invalid)
        k.release([chrome])
        #expect(r.settle(k, "3.0").count == 1 && k.list().count == 2)
    }

    @Test(arguments: KeptRig.Fault.allCases)
    func whenTheResultCannotBeSavedNothingIsDeleted(_ fault: KeptRig.Fault) async throws {
        let r = try KeptRig(), k = r.kept()
        try r.upgrade(k, from: "1.0", to: "2.0")
        _ = try k.prepare(r.request("2.0"))
        try r.install("3.0")
        k.release([chrome])
        r.fail(.write, fault)
        #expect(r.settle(k, "3.0").isEmpty)
        #expect(k.list().map(\.record.version) == ["1.0", "2.0"])
        r.heal()
        _ = r.settle(k, "3.0")
        #expect(k.list().map(\.record.version) == ["2.0"], "the next read finishes it")
    }

    @Test func anOlderCopyThatCannotBeDeletedLosesNothing() async throws {
        let r = try KeptRig(), k = r.kept()
        try r.upgrade(k, from: "1.0", to: "2.0")
        r.fail(.remove)
        try r.upgrade(k, from: "2.0", to: "3.0")
        #expect(k.list().map(\.record.version) == ["1.0", "2.0"] && k.list().last?.record.state == .kept)
    }

    /// Tankard quit or crashed while brew ran: the next one settles it. One
    /// still running keeps its own.
    @Test func theNextLaunchSettlesAnInterruptedUpgrade() async throws {
        let r = try KeptRig()
        _ = try r.kept().prepare(r.request())
        try r.install("2.0")
        try r.orphanCopies()
        let next = r.kept()
        #expect(next.hasUnfinishedWork)
        #expect(r.settle(next, "2.0").isEmpty && next.list().first?.record.state == .kept)
        #expect(!next.hasUnfinishedWork)
    }

    @Test func anotherHomebrewsCopiesAreLeftAlone() async throws {
        let r = try KeptRig(), k = r.kept()
        _ = try k.prepare(r.request())
        k.release([chrome])
        #expect(k.settle(installed: [chrome: "2.0"], prefix: "/usr/local").isEmpty)
        #expect(k.list().first?.record.state == .pending)
    }
}

struct KeptAppsPutBackTests {
    private func upgraded() throws -> (KeptRig, KeptApps, KeptApp) {
        let r = try KeptRig(), k = r.kept()
        try r.upgrade(k, from: "1.0", to: "2.0")
        return (r, k, try #require(k.list().first))
    }

    @Test func theOlderAppGoesInAndTheNewerOneGoes() async throws {
        let (r, k, c) = try upgraded()
        #expect(await k.putBack(c, recorded: "2.0") { false } == .done(newerLeftAt: nil))
        #expect(r.version() == "1.0" && r.apps == ["Foo.app"])
        #expect(AppReplaceSafety.isReliableCopy(r.app, of: c.path), "the kept copy stays")
        let now = try #require(k.list().first)
        #expect(now.isPutBack(recorded: "2.0") && !now.isPutBack(recorded: "3.0"))
        #expect(!k.hasUnfinishedWork, "no journal left")
    }

    @Test func anOpenAppIsNeverReplaced() async throws {
        let (r, k, c) = try upgraded()
        #expect(await k.putBack(c, recorded: "2.0") { true } == .unchanged(.appOpen))
        #expect(r.version() == "2.0" && r.apps == ["Foo.app"])
    }

    /// Opened while the copy was staged, or right after the swap.
    @Test(arguments: [1, 2])
    func anAppOpenedMeanwhileKeepsTheNewerOne(_ calls: Int) async throws {
        let (r, k, c) = try upgraded()
        let n = OSAllocatedUnfairLock(initialState: 0)
        let out = await k.putBack(c, recorded: "2.0") { n.withLock { $0 += 1; return $0 == calls + 1 } }
        #expect(out == .unchanged(.appOpen))
        #expect(r.version() == "2.0" && r.apps == ["Foo.app"] && k.list().count == 1)
    }

    /// Every step before the newer app is deleted: it fails, and the newer
    /// app is in place, the copy is whole and nothing else is left.
    @Test(arguments: KeptRig.Fault.allCases)
    func aFailedStepLeavesTheNewerApp(_ fault: KeptRig.Fault) async throws {
        let cases: [(KeptRig.Step, Int)] = [(.write, 0), (.copy, 0), (.swap, 0), (.write, 1)]
        for (step, after) in cases {
            let (r, k, c) = try upgraded()
            r.fail(step, fault, after: after, times: 1, partial: true)
            guard case .unchanged = await k.putBack(c, recorded: "2.0", isOpen: { false }) else {
                Issue.record("\(step) \(after) didn't stop it"); continue
            }
            #expect(r.version() == "2.0" && r.apps == ["Foo.app"], "\(step) \(after): \(r.apps)")
            #expect(k.list().map(\.record.version) == ["1.0"] && r.folders.count == 1, "\(step) \(after)")
            #expect(k.list().first?.record.putBackOver == nil)
        }
    }

    @Test func aBadSignatureInPlaceSwapsBack() async throws {
        let r = try KeptRig(), k = r.kept()
        guard case .copied(let made) = try { r.sign(r.app, .valid); return try k.prepare(r.request()) }() else { return }
        _ = made
        // The rig signs by path: the copy verified only if it says so.
        let c = try #require(k.list().first)
        var signed = c
        signed.record.signed = true
        r.sign(c.path, .valid)
        try r.install("2.0")
        r.sign(r.app, .invalid)
        #expect(await k.putBack(signed, recorded: "2.0") { false } != .done(newerLeftAt: nil))
        #expect(r.version() == "2.0" && r.apps == ["Foo.app"])
    }

    @Test func aDamagedCopyIsNotPutBack() async throws {
        let (r, k, c) = try upgraded()
        try FileManager.default.removeItem(atPath: c.path + "/Contents/MacOS/Foo")
        #expect(await k.putBack(c, recorded: "2.0") { false } == .unchanged(.copyDamaged))
        #expect(r.version() == "2.0")
    }

    @Test func aMissingAppIsNotPutBackOver() async throws {
        let (r, k, c) = try upgraded()
        try FileManager.default.removeItem(atPath: r.app)
        #expect(await k.putBack(c, recorded: "2.0") { false } == .unchanged(.appMissing))
        #expect(r.apps.isEmpty)
    }

    /// The swap back fails too: both apps are there, and it stays reported.
    @Test func whenSwappingBackFailsBothAppsStay() async throws {
        let (r, k, c) = try upgraded()
        r.fail(.write, after: 1)
        // The first swap works, the one back doesn't.
        r.fail(.swap, after: 1)
        guard case .stuck(let newer, _) = await k.putBack(c, recorded: "2.0", isOpen: { false }) else { Issue.record("not stuck"); return }
        #expect(r.version() == "1.0" && r.version(newer) == "2.0")
        #expect(k.hasUnfinishedWork)
    }

    /// The newer app can't be deleted: the older one is in, and the other is named.
    @Test(arguments: KeptRig.Fault.allCases)
    func aNewerAppThatCannotBeDeletedIsReported(_ fault: KeptRig.Fault) async throws {
        let (r, k, c) = try upgraded()
        r.fail(.remove, fault)
        guard case .done(let left?) = await k.putBack(c, recorded: "2.0", isOpen: { false }) else { Issue.record("not reported"); return }
        #expect(r.version() == "1.0" && r.version(left) == "2.0")
        r.heal()
        try r.orphanJournals()
        let next = r.kept()
        #expect(next.interrupted().map(\.otherPath) == [left], "and again at the next launch")
    }

    /// Cut off at each point; a new Tankard reports it and deletes no app.
    @Test func anInterruptedPutBackIsReportedAndLosesNothing() async throws {
        for (swapped, half) in [(false, false), (false, true), (true, false)] {
            let (r, k, c) = try upgraded()
            r.fail(.swap)
            r.fail(.remove)
            _ = await k.putBack(c, recorded: "2.0") { false }
            r.heal()
            let staged = try #require(r.apps.first { $0 != "Foo.app" })
            let other = (r.app as NSString).deletingLastPathComponent + "/" + staged
            if half { try FileManager.default.removeItem(atPath: other + "/Contents/MacOS/Foo") }
            if swapped { try KeptAppFiles.live.swap(other, r.app) }
            try r.orphanJournals()
            let next = r.kept()
            #expect(next.hasUnfinishedWork)
            let i = try #require(next.interrupted().first)
            #expect(i.versionInPlace == (swapped ? "1.0" : "2.0") && i.olderInPlace == swapped)
            #expect(i.otherPath == other && i.otherVersion == (half ? nil : swapped ? "2.0" : "1.0"))
            #expect(r.apps.count == 2 && next.list().count == 1)
            #expect(next.list().first?.isPutBack(recorded: "2.0") == swapped)
            #expect(next.interrupted().count == 1, "until it is dealt with")
            try FileManager.default.removeItem(atPath: other)
            #expect(next.interrupted().isEmpty && !next.hasUnfinishedWork)
        }
    }

    /// Killed while the older app was being copied (seen in a macOS 26 VM):
    /// Info.plist and the program are there, other files aren't. That is no
    /// app to keep, so it has no version, and the message says so.
    @Test func aHalfCopiedAppIsNotOfferedAsAVersion() async throws {
        let (r, k, c) = try upgraded()
        r.fail(.swap)
        r.fail(.remove)
        _ = await k.putBack(c, recorded: "2.0") { false }
        let other = (r.app as NSString).deletingLastPathComponent + "/" + (try #require(r.apps.first { $0 != "Foo.app" }))
        try FileManager.default.removeItem(atPath: other + "/Contents/Link")
        try r.orphanJournals()
        let i = try #require(r.kept().interrupted().first)
        #expect(r.version(other) == "1.0", "it still looks like one")
        #expect(i.versionInPlace == "2.0" && i.otherPath == other && i.otherVersion == nil)
        let text = await AppStore.interruptedText(i)
        #expect(!text.contains("Keep the one you want") && text.contains("Nothing was deleted"), "\(text)")
    }

    /// Killed while the newer app was being deleted: what is left isn't an
    /// app to go back to, and something was deleted.
    @Test func aHalfDeletedNewerAppIsNotOfferedAsAVersion() async throws {
        let (r, k, c) = try upgraded()
        r.fail(.remove)
        guard case .done(let other?) = await k.putBack(c, recorded: "2.0", isOpen: { false }) else { Issue.record("not left"); return }
        try FileManager.default.removeItem(atPath: other + "/Contents/Link")
        try r.orphanJournals()
        let i = try #require(r.kept().interrupted().first)
        #expect(i.versionInPlace == "1.0" && i.olderInPlace && i.otherPath == other && i.otherVersion == nil)
        let text = await AppStore.interruptedText(i)
        #expect(!text.contains("Keep the one you want") && !text.contains("Nothing was deleted"), "\(text)")
    }

    /// No record that the delete starts, no delete.
    @Test(arguments: KeptRig.Fault.allCases)
    func theNewerAppStaysWhenItsDeleteCannotBeRecorded(_ fault: KeptRig.Fault) async throws {
        let (r, k, c) = try upgraded()
        // The journal and the copy's record are written first.
        r.fail(.write, fault, after: 2)
        guard case .done(let left?) = await k.putBack(c, recorded: "2.0", isOpen: { false }) else { Issue.record("deleted"); return }
        #expect(r.version() == "1.0" && r.version(left) == "2.0")
    }

    /// The app that was put back is upgraded again: its copy is used as it
    /// is, under its own version, and stays the previous version.
    @Test func upgradingAPutBackAppReusesItsCopy() async throws {
        let (r, k, c) = try upgraded()
        _ = await k.putBack(c, recorded: "2.0") { false }
        guard case .reused(let same) = try k.prepare(r.request("2.0")) else { Issue.record("copied again"); return }
        #expect(same.id == c.id)
        try r.install("3.0")
        k.release([chrome])
        #expect(r.settle(k, "3.0").isEmpty)
        #expect(k.list().map(\.record.version) == ["1.0"])
        #expect(k.list().first?.record.putBackOver == nil)
    }

    /// Reinstall: the same recorded version, another app on disk.
    @Test func aReinstallClearsTheMark() async throws {
        let (r, k, c) = try upgraded()
        _ = await k.putBack(c, recorded: "2.0") { false }
        // Even when the newer app calls itself 1.0 too.
        try r.install("1.0", content: "a different binary")
        k.release([chrome])
        _ = r.settle(k, "2.0")
        #expect(k.list().first?.isPutBack(recorded: "2.0") == false)
    }
}

// MARK: Restore Points

struct KeptAppsEligibilityTests {
    private func cask(_ version: String, kinds: [String]? = ["app"], change: (inout Package) -> Void = { _ in }) -> Package {
        var p = pkg("foo", kind: .cask, outdated: false)
        p.id = chrome
        p.installedVersion = version
        p.currentVersion = version
        p.appPaths = ["/Applications/Foo.app"]
        p.caskArtifacts = kinds
        change(&p)
        return p
    }
    private func copy(_ version: String, over: String? = nil, onDisk: Bool = false, state: KeptAppRecord.State = .kept) -> KeptApp {
        KeptApp(id: UUID().uuidString, path: "/x/Foo.app", record: KeptAppRecord(
            packageID: chrome, token: "foo", appPath: "/Applications/Foo.app", prefix: "/opt/homebrew", version: version, bundleID: "test.foo",
            shortVersion: version, bundleVersion: version, signed: true, madeAt: Date(), state: state, owner: .current(), putBackOver: over), onDisk: onDisk)
    }
    private func eligibility(_ now: Package, then: String = "1.0", kept: KeptAppsStatus = .init()) -> RollbackEligibility {
        let d = RestoreDiff.between(RestorePoint.capture([cask(then)], at: Date(), reason: .upgrade), [now])
        return RollbackPolicy.eligibility(d.upgraded[0], installed: [now], kept: kept)
    }

    @Test func putBackIsOfferedOnlyForTheCopysOwnVersion() {
        let c = copy("1.0")
        #expect(eligibility(cask("2.0"), kept: .init(copies: [c])) == .putBack(c))
        #expect(eligibility(cask("2.0"), then: "0.9", kept: .init(copies: [c])) == .manual(.caskOtherCopy))
        #expect(eligibility(cask("2.0"), kept: .init(copies: [copy("1.0", state: .pending)])) == .manual(.cask))
        #expect(eligibility(cask("2.0")) == .manual(.cask))
        let back = copy("1.0", over: "2.0", onDisk: true)
        #expect(eligibility(cask("2.0"), kept: .init(copies: [back])) == .isPutBack(back))
    }

    @Test func casksWithoutACopySayWhy() {
        let cases: [(Package, RollbackBlock)] = [
            (cask("2.0", kinds: ["pkg"]) { $0.installsPkg = true }, .caskInstaller),
            (cask("2.0", kinds: ["app", "binary"]), .caskSeveral),
            (cask("2.0") { $0.appPaths = ["/Applications/A.app", "/Applications/B.app"] }, .caskSeveral),
            (cask("2.0") { $0.suitePaths = ["/Applications/Suite"] }, .caskSeveral),
            (cask("2.0", kinds: nil), .caskUnreadable),
            (cask("2.0") { $0.currentVersion = "latest" }, .caskNoVersion),
        ]
        for (p, block) in cases {
            #expect(eligibility(p) == .manual(block), "\(block)")
            #expect(!block.title.isEmpty && !block.explanation.isEmpty)
        }
        #expect(eligibility(cask("2.0"), kept: .init(unreadable: [chrome])) == .manual(.caskUnreadable))
        #expect(KeptAppsStatus.block(cask("2.0")) == nil)
    }

    @Test func theRestorePlanLeavesPutBacksToTheirButton() {
        let now = cask("2.0"), c = copy("1.0")
        let d = RestoreDiff.between(RestorePoint.capture([cask("1.0")], at: Date(), reason: .upgrade), [now])
        let plan = RestorePlan.make(d, installed: [now], pinAfter: true, kept: .init(copies: [c]))
        #expect(plan.steps.isEmpty && plan.manual.isEmpty && plan.putBackNames == ["foo"])
        #expect(plan.nothingToRestoreReason.contains("Put Back"))
    }

    @Test func theVersionShownIsTheAppsOwnWhenItUpdatedItself() {
        #expect(copy("1.0").displayVersion == "1.0")
        var c = copy("1.0")
        c.record.shortVersion = "1.5"
        c.record.bundleVersion = "150"
        #expect(c.displayVersion == "1.5")
        c.record.version = "1.5,150"
        #expect(c.displayVersion == "1.5,150")
        c.record.version = "150"
        #expect(c.displayVersion == "150")
    }
}

// MARK: the store

@MainActor
struct KeptAppsStoreTests {
    /// A brew that records its arguments and, on an upgrade, puts version
    /// 2.0 in the app's place.
    final class Runner: StreamingCommandRunning, @unchecked Sendable {
        let rig: KeptRig
        let exit: Int32
        let log = OSAllocatedUnfairLock(initialState: [[String]]())
        init(_ rig: KeptRig, exit: Int32 = 0) { self.rig = rig; self.exit = exit }
        func stream(_ executable: String, _ arguments: [String], environment: [String: String],
                    output: @escaping @Sendable (Data) -> Void) async throws -> Int32 {
            log.withLock { $0.append(arguments) }
            guard arguments.contains(where: { $0.hasSuffix("foo") }) else { return 0 }
            if arguments.first == "upgrade", exit == 0 { try rig.install("2.0") }
            return arguments.first == "upgrade" ? exit : 0
        }
        var upgrades: Int { log.withLock { $0.filter { $0.first == "upgrade" }.count } }
        func ran(_ verb: String) -> Bool { log.withLock { $0.contains { $0.first == verb } } }
    }

    struct Setup { let store: AppStore; let rig: KeptRig; let runner: Runner; let kept: KeptApps; let conditions: QuitFakeConditions; var foo: Package }

    func setup(keep: Bool = true, exit: Int32 = 0, kinds: [String] = ["app"], pinned: Bool = false) async throws -> Setup {
        let rig = try KeptRig(), kept = rig.kept(), runner = Runner(rig, exit: exit)
        var deps = Demo.dependencies(.arm64, pace: 0)
        deps.appManagementGate = false
        deps.streamRunner = runner
        deps.keptApps = kept
        let settings = testSettings()
        let store = AppStore(deps: deps, settings: settings)
        store.restorePoints.settings.keepPreviousVersion = keep
        let conditions = QuitFakeConditions(apps: [])
        store.autoUpdate.conditions = conditions
        await store.start()
        await store.keptAppsTask?.value
        var r = try #require(store.report)
        let i = try #require(r.packages.firstIndex { $0.name == "google-chrome" && $0.isManualUpgradeTarget })
        r.packages[i].id = chrome
        r.packages[i].name = "foo"
        r.packages[i].fullName = "homebrew/cask/foo"
        r.packages[i].appPaths = [rig.app]
        r.packages[i].suitePaths = nil
        r.packages[i].caskArtifacts = kinds
        r.packages[i].installedVersion = "1.0"
        r.packages[i].currentVersion = "2.0"
        r.packages[i].quitBundleIDs = nil
        r.packages[i].pinned = pinned
        store.report = r
        return Setup(store: store, rig: rig, runner: runner, kept: kept, conditions: conditions, foo: r.packages[i])
    }

    func upgrade(_ s: Setup) async throws -> UpgradeSession {
        await s.store.requestUpgrade([s.foo])
        if s.store.upgradePlan != nil { await s.store.confirmUpgradePlan() }
        let session = try #require(s.store.upgrade)
        #expect(await waitUntil { session.isFinished })
        return session
    }

    @Test func aManualUpgradeCopiesTheAppFirst() async throws {
        let s = try await setup()
        _ = try await upgrade(s)
        #expect(s.runner.upgrades == 1 && s.rig.version() == "2.0")
        #expect(s.kept.list().map(\.record.version) == ["1.0"], "copied before brew replaced it")
        #expect(s.kept.list().first?.record.shortVersion == "1.0")
    }

    @Test func aCopyThatFailsHoldsTheUpgradeAndSaysWhy() async throws {
        let s = try await setup()
        s.rig.fail(.copy, .diskFull, partial: true)
        let session = try await upgrade(s)
        #expect(s.runner.upgrades == 0 && s.rig.version() == "1.0")
        #expect(session.items.first?.state == .skipped)
        #expect(session.appNotices.contains { $0.contains("Foo upgrade held") && $0.contains("space") }, "\(session.appNotices)")
        #expect(s.rig.folders.isEmpty)
    }

    @Test func withTheSettingOffOrAnotherKindOfCaskNothingIsCopied() async throws {
        for s in [try await setup(keep: false), try await setup(kinds: ["app", "binary"])] {
            s.rig.fail(.copy)
            _ = try await upgrade(s)
            #expect(s.runner.upgrades == 1 && s.rig.folders.isEmpty)
        }
    }

    /// The automatic run asks the same question before brew.
    @Test func theAutomaticRunsCheckHoldsToo() async throws {
        let s = try await setup()
        #expect(await s.store.keepCopyBeforeUpgrade(s.foo) == nil && s.kept.list().count == 1)
        let t = try await setup()
        t.rig.fail(.write, .diskFull)
        #expect(await t.store.keepCopyBeforeUpgrade(t.foo)?.contains("Foo upgrade held") == true)
    }

    @Test func aCaskThatNeedsACopyIsNotInThePasswordGroup() async throws {
        let s = try await setup()
        #expect(s.store.keepsCopy(of: s.foo))
        s.store.restorePoints.settings.keepPreviousVersion = false
        #expect(!s.store.keepsCopy(of: s.foo))
    }

    /// Installed 2.0 with a kept 1.0, ready to put back.
    func upgradedSetup(pinned: Bool = false) async throws -> (Setup, KeptApp) {
        var s = try await setup(pinned: pinned)
        try s.rig.upgrade(s.kept, from: "1.0", to: "2.0")
        let i = try #require(s.store.report?.packages.firstIndex { $0.id == chrome })
        s.store.report?.packages[i].installedVersion = "2.0"
        s.foo = try #require(s.store.report?.packages[i])
        return (s, try #require(s.kept.list().first))
    }

    @Test func putBackWaitsForTheAppToBeQuitAndNeverQuitsIt() async throws {
        let (s, copy) = try await upgradedSetup()
        s.conditions.apps = [RunningApp(path: s.rig.app, bundleID: "test.foo")]
        s.store.requestPutBack(copy, of: s.foo)
        #expect(s.store.pendingPutBack?.isOpen == true)
        await s.store.confirmPutBack()
        #expect(s.rig.version() == "2.0" && s.conditions.calls.isEmpty)
        s.conditions.apps = []
        s.store.checkPutBackAppOpen()
        #expect(s.store.pendingPutBack?.isOpen == false)
    }

    @Test func putBackSwapsTheAppAndPinsTheCask() async throws {
        let (s, copy) = try await upgradedSetup()
        s.store.requestPutBack(copy, of: s.foo)
        #expect(s.store.pendingPutBack?.lines.contains { $0.contains("may not be able to open data") } == true)
        await s.store.confirmPutBack()
        #expect(s.rig.version() == "1.0" && s.store.pendingPutBack == nil && !s.store.putBackRunning)
        #expect(s.runner.log.withLock { $0.contains(["pin", "--cask", "homebrew/cask/foo"]) }, "\(s.runner.log.withLock { $0 })")
    }

    @Test func aFailedPutBackStaysOnTheConfirmationAndPinsNothing() async throws {
        let (s, copy) = try await upgradedSetup()
        s.rig.fail(.swap, .notPermitted)
        s.store.requestPutBack(copy, of: s.foo)
        await s.store.confirmPutBack()
        #expect(s.store.pendingPutBack?.problem?.contains("App Management") == true)
        #expect(s.rig.version() == "2.0" && !s.runner.ran("pin"))
    }

    @Test func afterPutBackTheVersionOnDiskIsShownAndReinstallUnpinsFirst() async throws {
        let (s, copy) = try await upgradedSetup(pinned: true)
        _ = await s.kept.putBack(copy, recorded: "2.0") { false }
        s.store.reloadKeptApps()
        await s.store.keptAppsTask?.value
        #expect(s.store.installedVersionText(s.foo) == "1.0 (Homebrew record: 2.0)")
        // Alone, for the list's narrow column and "Pinned at": the app on disk, never the record.
        #expect(s.store.versionOnDisk(s.foo) == "1.0")
        await s.store.reinstallAfterPutBack(s.foo)
        #expect(s.runner.log.withLock { $0.contains(["unpin", "--cask", "homebrew/cask/foo"]) })
    }

    /// A launch soon after the last read shows the saved list and doesn't ask
    /// brew: it said Homebrew's version, and Details had no Reinstall.
    @Test func aLaunchFromTheSavedListKnowsWhatWasPutBack() async throws {
        let (s, copy) = try await upgradedSetup(pinned: true)
        _ = await s.kept.putBack(copy, recorded: "2.0") { false }
        let report = try #require(s.store.report), read = try #require(s.store.lastUpdated)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("kept-launch-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let cache = StatusCache(url: dir.appendingPathComponent("status.json"))
        try cache.save(report)
        var deps = Demo.dependencies(.arm64, pace: 0)
        deps.appManagementGate = false
        deps.streamRunner = s.runner
        deps.keptApps = s.kept
        deps.cache = cache
        deps.homebrewChangedAt = nil
        deps.now = { read.addingTimeInterval(1) }
        let next = AppStore(deps: deps, settings: testSettings())
        await next.start()
        #expect(next.reportFromCache, "the launch read brew; this test is about one that doesn't")
        await next.keptAppsTask?.value
        #expect(next.putBackCopy(s.foo)?.id == copy.id)
        #expect(next.versionOnDisk(s.foo) == "1.0")
    }

    @Test func aLaunchReportsAnInterruptedPutBack() async throws {
        let (s, copy) = try await upgradedSetup()
        // Cut off before the newer app's delete began.
        s.rig.fail(.write, after: 2)
        _ = await s.kept.putBack(copy, recorded: "2.0") { false }
        s.rig.heal()
        try s.rig.orphanJournals()
        await s.store.reportInterruptedPutBacks()
        let n = try #require(s.store.keptAppNotices.first)
        #expect(n.message.contains("interrupted") && n.message.contains("1.0") && n.message.contains("2.0"), "\(n.message)")
        #expect(n.paths.count == 2 && n.paths.allSatisfy { s.rig.version($0) != nil })
        s.store.dismissKeptAppNotice(n)
        #expect(s.store.keptAppNotices.isEmpty && s.rig.apps.count == 2)
    }

    /// The store itself: nothing else starts while the apps are swapped.
    @Test func aPutBackBlocksOtherRuns() async throws {
        let s = try await setup()
        s.store.putBackRunning = true
        #expect(s.store.isBusy && s.store.newRunBlocked)
        await s.store.requestUpgrade([s.foo])
        #expect(s.runner.upgrades == 0)
    }

    @Test func onlyTheRealAppKeepsCopies() {
        #expect(Demo.dependencies(.arm64, pace: 0).keptApps == nil)
        #expect(AppStore.Dependencies.live().keptApps?.root.lastPathComponent == "previous-apps")
        #expect(KeptApps.defaultRoot != AppReplaceSafety.defaultRoot)
    }
}

// MARK: whole runs, with the status read after them

/// The demo's google-chrome cask, as an app at the rig's path: what brew
/// lists says so before and after the upgrade.
@MainActor
struct KeptAppsRunTests {
    private struct Info: CommandRunning {
        let inner: any CommandRunning
        let app: String
        func run(_ executable: String, _ arguments: [String], environment: [String: String]) async throws -> ProcessResult {
            var r = try await inner.run(executable, arguments, environment: environment)
            guard var d = (try? JSONSerialization.jsonObject(with: r.stdout)) as? [String: Any], var casks = d["casks"] as? [[String: Any]],
                  let i = casks.firstIndex(where: { $0["token"] as? String == "google-chrome" }), casks[i]["version"] != nil else { return r }
            casks[i]["artifacts"] = [["app": ["Foo.app", ["target": app]]]]
            d["casks"] = casks
            r.stdout = try JSONSerialization.data(withJSONObject: d)
            return r
        }
    }
    /// brew replaces the app, then the demo's record moves on.
    private struct Brew: StreamingCommandRunning {
        let inner: any StreamingCommandRunning
        let rig: KeptRig
        func stream(_ executable: String, _ arguments: [String], environment: [String: String],
                    output: @escaping @Sendable (Data) -> Void) async throws -> Int32 {
            if arguments.first == "upgrade", arguments.contains(where: { $0.hasSuffix("google-chrome") }) { try rig.install("2.0") }
            return try await inner.stream(executable, arguments, environment: environment, output: output)
        }
    }

    func setup() async throws -> (store: AppStore, rig: KeptRig, kept: KeptApps, cask: Package) {
        let rig = try KeptRig(), kept = rig.kept()
        var deps = Demo.dependencies(.arm64, pace: 0)
        deps.appManagementGate = false
        deps.keptApps = kept
        deps.streamRunner = Brew(inner: deps.streamRunner, rig: rig)
        let make = deps.makeClient, app = rig.app
        deps.makeClient = { var c = try make(); c.runner = Info(inner: c.runner, app: app); return c }
        let store = AppStore(deps: deps, settings: testSettings())
        store.restorePoints.settings.keepPreviousVersion = true
        store.insights.settings.includeSelfUpdatingApps = true
        store.autoUpdate.conditions = QuitFakeConditions(apps: [])
        await store.start()
        let cask = try #require(store.packages.first { $0.name == "google-chrome" })
        try #require(store.keepsCopy(of: cask) && cask.appPaths == [rig.app], "\(String(describing: cask.appPaths)) \(String(describing: cask.caskArtifacts))")
        return (store, rig, kept, cask)
    }

    private func settled(_ s: (store: AppStore, rig: KeptRig, kept: KeptApps, cask: Package)) async throws {
        #expect(await waitUntil { s.store.keptApps.copies.first?.record.state == .kept }, "\(s.kept.list().map(\.record.state))")
        await s.store.keptAppsTask?.value
        #expect(s.kept.list().map(\.record.version) == [s.cask.installedVersion] && s.store.keptAppNotices.isEmpty)
        // And the point saved before the run offers it.
        let point = try #require(s.store.restorePoints.points.first)
        let change = try #require(s.store.restoreDiff(point).upgraded.first { $0.now.id == s.cask.id })
        guard case .putBack = RollbackPolicy.eligibility(change, installed: s.store.packages, kept: s.store.keptApps) else {
            Issue.record("Put Back isn't offered"); return
        }
    }

    @Test func aManualUpgradeEndsWithPutBackOffered() async throws {
        let s = try await setup()
        await s.store.requestUpgrade([s.cask])
        if s.store.upgradePlan != nil { await s.store.confirmUpgradePlan() }
        let session = try #require(s.store.upgrade)
        #expect(await waitUntil { session.isFinished })
        try await settled(s)
    }

    @Test func anAutomaticUpgradeCopiesTheAppToo() async throws {
        let s = try await setup()
        s.store.autoUpdate.settings.enabled = true
        s.store.autoUpdate.settings.defaults.set(["google-chrome"], forKey: "autoUpdateOnly")
        let run = try #require(await s.store.autoUpdate.run(store: s.store, notifier: nil))
        #expect(run.upgraded.map(\.name) == ["google-chrome"], "\(run)")
        try await settled(s)
    }

    @Test func anAutomaticUpgradeIsHeldWithoutACopy() async throws {
        let s = try await setup()
        s.store.autoUpdate.settings.enabled = true
        s.store.autoUpdate.settings.defaults.set(["google-chrome"], forKey: "autoUpdateOnly")
        s.rig.fail(.copy, .diskFull)
        let run = try #require(await s.store.autoUpdate.run(store: s.store, notifier: nil))
        #expect(run.upgraded.isEmpty && run.skipped.contains { $0.name == "google-chrome" && $0.detail.contains("Foo upgrade held") }, "\(run)")
        #expect(s.rig.version() == "1.0")
    }

    /// One brew for several casks has no moment to copy each app before it.
    @Test func casksThatNeedACopyStayOutOfThePasswordGroup() async throws {
        var deps = Demo.dependencies(.arm64, pace: 0)
        deps.askpassHelper = "/Applications/Tankard.app/Contents/Helpers/x/tankard-askpass"
        deps.keptApps = KeptApps(root: FileManager.default.temporaryDirectory.appendingPathComponent("tankard-kept-\(UUID().uuidString)"))
        let store = AppStore(deps: deps, settings: testSettings())
        let casks = ["a", "b", "c"].map { n -> Package in
            var p = pkg(n, kind: .cask, apps: ["/nonexistent/\(n).app"])
            p.sudoUninstall = true
            p.caskArtifacts = n == "c" ? ["app"] : ["app", "binary"]
            return p
        }
        try #require(casks.allSatisfy(AdminPassword.required))
        func group() -> Set<String>? { store.passwordGroupPlan(.upgrade, casks, env: [:], brew: "/x/brew", foreign: nil)?.packageIDs }
        #expect(group() == Set(casks.map(\.id)))
        store.restorePoints.settings.keepPreviousVersion = true
        #expect(group() == Set(casks.prefix(2).map(\.id)))
    }
}
