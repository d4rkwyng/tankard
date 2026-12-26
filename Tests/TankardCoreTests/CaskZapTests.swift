import Foundation
import Testing
@testable import TankardCore

/// A folder with a made-up home and Caskroom.
private final class Box {
    let root: String
    var home: String { root + "/home" }
    var caskroom: String { root + "/Caskroom" }
    init() throws {
        root = (NSTemporaryDirectory() as NSString).appendingPathComponent("zap-\(UUID().uuidString)")
        try FileManager.default.createDirectory(atPath: root + "/home/Library", withIntermediateDirectories: true)
    }
    deinit {
        _ = chmod(home + "/Library/Locked", 0o700)
        try? FileManager.default.removeItem(atPath: root)
    }
    func file(_ path: String, _ text: String = "x") throws {
        let full = path.hasPrefix("/") ? path : home + "/" + path
        try FileManager.default.createDirectory(atPath: (full as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: URL(fileURLWithPath: full))
    }
    func dir(_ path: String) throws {
        try FileManager.default.createDirectory(atPath: home + "/" + path, withIntermediateDirectories: true)
    }
    func removal(_ rules: [CaskRemoval.Rule], steps: [ZapStep] = []) -> CaskRemoval {
        CaskRemoval(rules: rules, steps: steps, hasZap: true)
    }
    /// Paths relative to the home, with their fate.
    func scan(_ rules: [CaskRemoval.Rule], steps: [ZapStep] = [], protected: [String] = []) throws -> [String: ZapFate] {
        let plan = try removal(rules, steps: steps).scan(home: home, protected: protected)
        return Dictionary(uniqueKeysWithValues: plan.items.map { ($0.path.replacingOccurrences(of: home + "/", with: ""), $0.fate) })
    }
    func install(_ token: String = "foo", version: String = "1.0", time: String = "20261201000000.000", ext: String = "json",
                 caskfile: String = "{}", receipt: String? = nil) throws {
        try file("\(caskroom)/\(token)/.metadata/\(version)/\(time)/Casks/\(token).\(ext)", caskfile)
        if let receipt { try file("\(caskroom)/\(token)/.metadata/INSTALL_RECEIPT.json", receipt) }
    }
    func read(_ token: String = "foo", macOS: Int = 26) throws -> CaskRemoval {
        try CaskRemoval.installed(caskroom: caskroom, token: token, prefix: "/opt/homebrew", home: home, macOSMajor: macOS)
    }
}

private func json(_ s: String) throws -> Any { try JSONSerialization.jsonObject(with: Data(s.utf8)) }

struct CaskRemovalParseTests {
    @Test func bothStanzasAreReadBecauseBrewRunsBoth() throws {
        let r = try CaskRemoval.parse(artifacts: json("""
        [{"uninstall": [{"quit": "com.x.app", "delete": "/Library/X"}]}, {"app": ["X.app"]},
         {"zap": [{"trash": ["~/Library/X", "~/Library/Y*"], "delete": "/var/x", "rmdir": "~/X"}]}]
        """))
        #expect(r.hasZap)
        #expect(Set(r.rules) == [.init(.forGood, "/Library/X"), .init(.trash, "~/Library/X"), .init(.trash, "~/Library/Y*"),
                                 .init(.forGood, "/var/x"), .init(.ifEmpty, "~/X")])
        #expect(r.steps == [ZapStep(.quit, ["com.x.app"])])
        #expect(r.needsPassword) // brew deletes with sudo
    }

    @Test func noZapAndAnEmptyZapHaveNothingToOffer() throws {
        for a in [#"[{"app": ["X.app"]}, {"uninstall": [{"delete": "/x"}]}]"#, #"[{"zap": []}]"#, #"[{"zap": [{}]}]"#, #"[{"zap": [{"trash": []}]}]"#, #"[{"zap": null}]"#] {
            #expect(try !CaskRemoval.parse(artifacts: json(a)).hasZap, "\(a)")
        }
        #expect(try CaskRemoval.parse(artifacts: json(#"[{"zap": [{"trash": "~/x"}]}]"#)).hasZap)
    }

    @Test func everyStepThatIsNotAFileIsNamed() throws {
        let r = try CaskRemoval.parse(artifacts: json("""
        [{"uninstall_postflight": null},
         {"zap": [{"launchctl": ["a.b", "c.*"], "signal": [["TERM", "x.y"]], "login_item": "X", "kext": "k.e",
                   "script": {"executable": "/bin/clean", "args": ["-a"], "sudo": true}, "early_script": "one.sh",
                   "pkgutil": ["p.*"], "on_upgrade": ["quit"]}]}]
        """))
        #expect(Set(r.steps) == [ZapStep(.caskCommands), ZapStep(.launchctl, ["a.b", "c.*"]), ZapStep(.signal, ["x.y"]),
                                 ZapStep(.loginItem, ["X"]), ZapStep(.kext, ["k.e"]), ZapStep(.script, ["/bin/clean"]),
                                 ZapStep(.script, ["one.sh"]), ZapStep(.pkgutil, ["p.*"])])
        #expect(r.needsPassword)
        #expect(try !CaskRemoval.parse(artifacts: json(#"[{"zap": [{"trash": "~/x"}]}]"#)).needsPassword)
        #expect(try CaskRemoval.parse(artifacts: json(#"[{"zap": [{"trash": "/Library/x"}]}]"#)).needsPassword)
    }

    /// A directive a later brew adds could delete anything: no list, no zap.
    @Test func whatIsNotKnownIsRefused() throws {
        #expect(throws: ZapUnavailable.unknownStep("shred")) { try CaskRemoval.parse(artifacts: json(#"[{"zap": [{"trash": "~/x", "shred": "~/y"}]}]"#)) }
        #expect(throws: ZapUnavailable.unknownStep("shred")) { try CaskRemoval.parse(artifacts: json(#"[{"uninstall": [{"shred": "~/y"}]}]"#)) }
        for a in [#"[{"zap": [{"trash": {"a": "b"}}]}]"#, #"[{"zap": [{"trash": ["a", 3]}]}]"#, #"[{"zap": "x"}]"#, #"[{"zap": ["x"]}]"#, #"{"zap": []}"#, #"["zap"]"#,
                  #"[{"zap": [{"script": {"args": ["x"]}}]}]"#] {
            #expect(throws: ZapUnavailable.unreadableRecord, "\(a)") { try CaskRemoval.parse(artifacts: json(a)) }
        }
        #expect(throws: ZapUnavailable.unreadableRecord) { try CaskRemoval.parse(artifacts: nil) }
    }
}

struct InstalledCaskRecordTests {
    let receipt = #"{"uninstall_artifacts": [{"zap": [{"trash": "~/Library/Receipt"}]}], "built_on": {"os_version": "macOS 26.1"}}"#

    /// brew 7 writes `{}` as the installed cask file and keeps the stanzas in the receipt.
    @Test func anEmptyCaskFileMeansTheReceipt() throws {
        let box = try Box()
        try box.install(receipt: receipt)
        #expect(try box.read().rules == [.init(.trash, "~/Library/Receipt")])
    }

    /// brew's `api_source["artifacts"] ||=`: the file's own come first.
    @Test func theCaskFilesOwnArtifactsWin() throws {
        let box = try Box()
        try box.install(caskfile: #"{"artifacts": [{"zap": [{"trash": "~/Library/File"}]}]}"#, receipt: receipt)
        #expect(try box.read().rules == [.init(.trash, "~/Library/File")])
    }

    @Test func theNewestRecordIsTheOneBrewLoads() throws {
        let box = try Box()
        try box.install(version: "2.0", time: "20261101000000.000", caskfile: #"{"artifacts": [{"zap": [{"trash": "~/old"}]}]}"#)
        try box.install(version: "1.0", time: "20261201000000.000", caskfile: #"{"artifacts": [{"zap": [{"trash": "~/new"}]}]}"#)
        #expect(try box.read().rules == [.init(.trash, "~/new")])
    }

    /// Without a record brew uses the tap's current definition, which may name other files.
    @Test func aLostDefinitionIsRefused() throws {
        let box = try Box()
        #expect(throws: ZapUnavailable.noRecord) { try box.read() }
        try box.install()
        #expect(throws: ZapUnavailable.noRecord) { try box.read() }
        try box.install("bar", receipt: #"{"uninstall_artifacts": []}"#)
        #expect(throws: ZapUnavailable.noRecord) { try box.read("bar") }
        try box.install("bad", receipt: "{not json")
        #expect(throws: ZapUnavailable.unreadableRecord) { try box.read("bad") }
        try box.install("badfile", caskfile: "{", receipt: receipt)
        #expect(throws: ZapUnavailable.unreadableRecord) { try box.read("badfile") }
        // Written for several systems at once: brew picks one.
        try box.install("vary", caskfile: #"{"artifacts": [{"zap": [{"trash": "~/x"}]}], "variations": {"sonoma": {"artifacts": []}}}"#)
        #expect(throws: ZapUnavailable.unreadableRecord) { try box.read("vary") }
        try box.install("old", ext: "internal.json", receipt: receipt)
        #expect(throws: ZapUnavailable.unreadableRecord) { try box.read("old") }
        // Two files for one record: which one brew takes depends on its version.
        try box.install("two", receipt: receipt)
        try box.install("two", ext: "rb", receipt: receipt)
        #expect(throws: ZapUnavailable.unreadableRecord) { try box.read("two") }
    }

    /// brew skips a Caskroom folder that is a link (a renamed cask), so Tankard must not read through it.
    @Test func aLinkedCaskroomFolderIsNotTheRecord() throws {
        let box = try Box()
        try box.install("new", receipt: receipt)
        try FileManager.default.createSymbolicLink(atPath: box.caskroom + "/foo", withDestinationPath: "new")
        #expect(throws: ZapUnavailable.noRecord) { try box.read() }
    }

    @Test func aTokenIsNeverAPath() throws {
        let box = try Box()
        try box.install("a", receipt: receipt)
        for t in ["../Caskroom/a", "", ".", "..", "a/"] { #expect(throws: ZapUnavailable.noRecord, "\(t)") { try box.read(t) } }
    }

    /// A Ruby cask file is evaluated again by brew, so the receipt stands for it only on the macOS it was made on.
    @Test func aRubyRecordCountsOnTheSameMacOS() throws {
        let box = try Box()
        try box.install(ext: "rb", caskfile: "cask 'foo' do\nend", receipt: receipt)
        #expect(try box.read(macOS: 26).rules == [.init(.trash, "~/Library/Receipt")])
        #expect(throws: ZapUnavailable.otherMacOS) { try box.read(macOS: 27) }
        try box.install("nover", ext: "rb", receipt: #"{"uninstall_artifacts": [{"zap": [{"trash": "~/x"}]}]}"#)
        #expect(throws: ZapUnavailable.otherMacOS) { try box.read("nover") }
    }

    @Test func brewsPlaceholdersAreFilledIn() throws {
        let box = try Box()
        try box.install(receipt: ##"{"uninstall_artifacts": [{"zap": [{"trash": ["$HOMEBREW_PREFIX/share/x", "/$HOME/y", "~/$(Team)z"]}]}]}"##)
        #expect(try box.read().rules.map(\.pattern) == ["/opt/homebrew/share/x", box.home + "/y", "~/$(Team)z"])
        try box.install("app", receipt: #"{"uninstall_artifacts": [{"zap": [{"trash": "$APPDIR/x"}]}]}"#)
        #expect(throws: ZapUnavailable.unreadableRecord) { try box.read("app") }
    }

    @Test func aReceiptWithCommandsOfItsOwnSaysSo() throws {
        let box = try Box()
        try box.install(receipt: #"{"uninstall_flight_blocks": true, "uninstall_artifacts": [{"zap": [{"trash": "~/x"}]}]}"#)
        #expect(try box.read().steps == [ZapStep(.caskCommands)])
    }
}

struct ZapScanTests {
    @Test func onlyWhatExistsIsListedWithWhatHappensToIt() throws {
        let box = try Box()
        try box.file("Library/Preferences/com.x.plist"); try box.dir("Library/X"); try box.dir("Empty")
        let found = try box.scan([.init(.trash, "~/Library/Preferences/com.x.plist"), .init(.forGood, "~/Library/X"),
                                  .init(.ifEmpty, "~/Empty"), .init(.trash, "~/Library/Missing"), .init(.trash, "~/Missing/deep/x")])
        #expect(found == ["Library/Preferences/com.x.plist": .trash, "Library/X": .forGood, "Empty": .ifEmpty])
    }

    /// The home folder is `~` and `~/` only; brew skips relative paths and paths with dots.
    @Test func pathsBrewSkipsAreNotListed() throws {
        let box = try Box()
        try box.dir("Library/X"); try box.dir("~other")
        #expect(try box.scan([.init(.trash, "Library/X"), .init(.trash, "~other"), .init(.trash, "~/Library/../Library/X"),
                              .init(.trash, "~/./Library/X"), .init(.trash, "")]).isEmpty)
    }

    /// The worse of two fates, and nothing is safe inside a folder that is deleted.
    @Test func overlappingRulesShowTheWorst() throws {
        let box = try Box()
        try box.file("Library/X/a"); try box.file("Library/X/b/c")
        #expect(try box.scan([.init(.trash, "~/Library/X/a"), .init(.forGood, "~/Library/X/a"), .init(.ifEmpty, "~/Library/X/a")])
                == ["Library/X/a": .forGood])
        #expect(try box.scan([.init(.trash, "~/Library/X/b"), .init(.forGood, "~/Library/X")])
                == ["Library/X": .forGood, "Library/X/b": .forGood])
        #expect(try box.scan([.init(.trash, "~/Library/X"), .init(.trash, "~/Library/X/"), .init(.trash, "~//Library/X")]) == ["Library/X": .trash])
    }

    @Test func rmdirIsForFoldersOnly() throws {
        let box = try Box()
        try box.file("Library/file")
        #expect(try box.scan([.init(.ifEmpty, "~/Library/file")]).isEmpty)
    }

    /// `trash` and `rm -rf` take the link, wherever it points, and a broken one too.
    @Test func aLinkIsListedAsItself() throws {
        let box = try Box()
        try box.file("Documents/keep")
        try FileManager.default.createSymbolicLink(atPath: box.home + "/Library/L", withDestinationPath: "../Documents")
        try FileManager.default.createSymbolicLink(atPath: box.home + "/Library/B", withDestinationPath: "nowhere")
        #expect(try box.scan([.init(.trash, "~/Library/L"), .init(.trash, "~/Library/B")]) == ["Library/L": .trash, "Library/B": .trash])
    }

    /// `launchctl` also deletes the service's plist with `rm -f`.
    @Test func aServicesFileIsDeletedToo() throws {
        let box = try Box()
        try box.file("Library/LaunchAgents/a.b.plist"); try box.file("Library/LaunchAgents/c.d.plist")
        #expect(try box.scan([], steps: [ZapStep(.launchctl, ["a.b", "c.*"])]) == ["Library/LaunchAgents/a.b.plist": .forGood,
                                                                                              "Library/LaunchAgents/c.d.plist": .forGood])
    }

    @Test func aFolderThatCannotBeReadIsNamed() throws {
        let box = try Box()
        try box.file("Library/Locked/x"); try box.file("Library/ok")
        #expect(chmod(box.home + "/Library/Locked", 0) == 0)
        let plan = try box.removal([.init(.trash, "~/Library/Locked/*"), .init(.trash, "~/Library/Locked/x"), .init(.trash, "~/Library/ok")])
            .scan(home: box.home, protected: [])
        #expect(plan.items.map(\.path) == [box.home + "/Library/ok"])
        #expect(plan.unreadable == ["~/Library/Locked/*", "~/Library/Locked/x"])
    }

    /// Tankard's own folder (with the kept previous versions), the home folder, or anything that holds them.
    @Test func aRuleThatReachesTooFarIsRefused() throws {
        let box = try Box()
        try box.file("Library/Application Support/net.mindtricks.tankard/kept/x"); try box.file("Library/Application Support/X/y")
        let mine = box.home + "/Library/Application Support/net.mindtricks.tankard"
        for p in ["~/Library/Application Support/*", "~/Library", "~", "~/Library/application support", "~/Library/Application Support/net.mindtricks.tankard/kept", "/"] {
            for fate in [ZapFate.trash, .forGood] {
                #expect(performing: { try box.scan([.init(fate, p)], protected: [mine]) }, throws: { if case ZapUnavailable.tooBroad = $0 { true } else { false } })
            }
        }
        #expect(try box.scan([.init(.trash, "~/Library/Application Support/X")], protected: [mine]) == ["Library/Application Support/X": .trash])
        // Homebrew itself, or its record of every app.
        try box.file("brew/Caskroom/x/y"); try box.file("brew/share/x/y")
        for p in ["~/brew", "~/brew/Caskroom", "~/brew/*"] {
            #expect(performing: { try box.removal([.init(.forGood, p)]).scan(home: box.home, prefix: box.home + "/brew", protected: []) },
                    throws: { if case ZapUnavailable.tooBroad = $0 { true } else { false } })
        }
        #expect(try box.removal([.init(.trash, "~/brew/share/x")]).scan(home: box.home, prefix: box.home + "/brew", protected: []).items.count == 1)
        // An `rmdir` leaves a folder with anything in it.
        #expect(try box.scan([.init(.ifEmpty, "~/Library")], protected: [mine]) == ["Library": .ifEmpty])
    }
}

struct BrewGlobTests {
    func names(_ box: Box2, _ p: String) throws -> [String] {
        try BrewGlob.expand(box.root + "/" + p).matches.map { String($0.dropFirst(box.root.count + 1)) }.sorted()
    }
    final class Box2 {
        let root = NSTemporaryDirectory() + "glob-\(UUID().uuidString)"
        init(_ files: [String]) throws {
            for f in files {
                let p = root + "/" + f
                try FileManager.default.createDirectory(atPath: (p as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
                try Data().write(to: URL(fileURLWithPath: p))
            }
        }
        deinit { try? FileManager.default.removeItem(atPath: root) }
    }

    @Test func wildcardsMatchAsRubysGlob() throws {
        let box = try Box2(["com.x.plist", "com.x.y.plist", "com.xy.plist", ".com.x.plist", "m8/a", "m9/a", "m10/a", "d/one/z", "d/two/z", "d/.h/z"])
        #expect(try names(box, "com.x.*") == ["com.x.plist", "com.x.y.plist"])
        #expect(try names(box, "*com.x*").contains(".com.x.plist") == false)
        #expect(try names(box, ".com*") == [".com.x.plist"])
        #expect(try names(box, "m8/") == ["m8"])
        #expect(try names(box, "com.x.plist/") == [])
        #expect(try names(box, "m*/") == ["m10", "m8", "m9"])
        #expect(try names(box, "m?") == ["m8", "m9"])
        #expect(try names(box, "d/*/z") == ["d/one/z", "d/two/z"])
        #expect(try names(box, "com.x.plist/*") == [])
        #expect(try names(box, "nothing*") == [])
    }

    /// On a Mac's usual disk Ruby ignores case, in wildcards too, and gives the name as it is on disk.
    @Test func caseCountsOnlyWhereTheDiskSaysSo() throws {
        let box = try Box2(["Max 8/Prefs", "MAX 9/Prefs"])
        let folds = pathconf(box.root, _PC_CASE_SENSITIVE) == 0
        #expect(try names(box, "max *") == (folds ? ["MAX 9", "Max 8"] : []))
        #expect(try names(box, "?a*/prefs") == (folds ? ["MAX 9/Prefs", "Max 8/Prefs"] : []))
        #expect(try names(box, "max 8/prefs") == (folds ? ["Max 8/Prefs"] : []))
    }

    /// Ruby expands these, Tankard doesn't: refused, never read as plain text or left out.
    @Test func otherWildcardsAreRefused() throws {
        for p in ["/a/{b,c}", "/a/**/b", "/a/b\\*", "/a/[b", "/a/[0-9]", "/a/.*", "/a/.*/b"] {
            #expect(throws: ZapUnavailable.unsupportedPattern(p), "\(p)") { try BrewGlob.expand(p) }
        }
    }
}

struct ZapConsentTests {
    let base = ZapPlan(removal: CaskRemoval(rules: [.init(.trash, "~/a*")], hasZap: true),
                       items: [ZapItem(path: "/h/a", fate: .trash), ZapItem(path: "/h/ab", fate: .ifEmpty)], unreadable: ["~/b"])

    @Test func theSameOrLessNeedsNoNewLook() {
        #expect(!base.needsNewConsent(after: base))
        var less = base
        less.items = [ZapItem(path: "/h/a", fate: .ifEmpty)]
        less.unreadable = []
        #expect(!less.needsNewConsent(after: base))
    }

    @Test func anythingNewOrWorseDoes() {
        var more = base
        more.items.append(ZapItem(path: "/h/ac", fate: .ifEmpty))
        #expect(more.needsNewConsent(after: base))
        var worse = base
        worse.items[0].fate = .forGood
        #expect(worse.needsNewConsent(after: base))
        var hidden = base
        hidden.unreadable.append("~/c")
        #expect(hidden.needsNewConsent(after: base))
        var step = base
        step.removal.steps = [ZapStep(.script, ["x"])]
        #expect(step.needsNewConsent(after: base))
        var rule = base
        rule.removal.rules.append(.init(.trash, "~/c"))
        #expect(rule.needsNewConsent(after: base))
    }
}
