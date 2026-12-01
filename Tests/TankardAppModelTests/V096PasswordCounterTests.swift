import AskpassSupport
import Foundation
import Testing
import TankardCore
@testable import TankardAppModel

// 0.9.6: Upgrade All's password dialogs say "about N of M" when several
// casks need the administrator password; the plan notes each asks separately.

struct V096PasswordStepCountTests {
    func cask(_ name: String, password: Bool = false, dependsOn: [String] = []) -> Package {
        var p = pkg(name, kind: .cask, apps: [], quit: [])
        p.installsPkg = password
        p.caskDependencies = dependsOn
        return p
    }

    @Test func singlePasswordStepHasNoCounter() {
        let list = [pkg("a"), cask("word", password: true), cask("chrome")]
        #expect(AdminPassword.passwordStepCounts(list).isEmpty)
        #expect(AdminPassword.passwordStepCounts([cask("only", password: true)]).isEmpty)
    }

    @Test func groupOfThreeGivesOneThroughThree() {
        let list = [cask("word", password: true), pkg("a"), cask("teams", password: true),
                    cask("zoom"), cask("vpn", password: true)]
        let ordered = AdminPassword.passwordStepsLast(list)
        let counts = AdminPassword.passwordStepCounts(ordered)
        #expect(counts.count == 3)
        #expect(counts[cask("word", password: true).id]?.n == 1)
        #expect(counts[cask("word", password: true).id]?.m == 3)
        #expect(counts[cask("teams", password: true).id]?.n == 2)
        #expect(counts[cask("teams", password: true).id]?.m == 3)
        #expect(counts[cask("vpn", password: true).id]?.n == 3)
        #expect(counts[cask("vpn", password: true).id]?.m == 3)
        #expect(counts[cask("zoom").id] == nil)
        #expect(counts[pkg("a").id] == nil)
    }

    @Test func dependentsMovingWithPasswordStepsDoNotCountUnlessTheyNeedIt() {
        // plugin depends on driver (password); addon depends on plugin.
        // passwordStepsLast moves plugin and addon with driver; only driver
        // needs the password, so no counter (M = 1).
        let list = [cask("plugin", dependsOn: ["homebrew/cask/driver"]), cask("driver", password: true),
                    cask("addon", dependsOn: ["plugin"]), cask("other")]
        let ordered = AdminPassword.passwordStepsLast(list)
        #expect(ordered.map(\.name) == ["other", "plugin", "driver", "addon"])
        #expect(AdminPassword.passwordStepCounts(ordered).isEmpty)

        // Two password casks, plus a dependent of one: M = 2, dependent omitted.
        let two = [cask("plugin", dependsOn: ["driver"]), cask("driver", password: true),
                   cask("word", password: true), cask("other")]
        let orderedTwo = AdminPassword.passwordStepsLast(two)
        let counts = AdminPassword.passwordStepCounts(orderedTwo)
        #expect(Set(counts.keys) == Set([cask("driver", password: true).id, cask("word", password: true).id]))
        #expect(counts.count == 2)
        #expect(counts[cask("plugin", dependsOn: ["driver"]).id] == nil)
        // Order among the password group follows the plan list.
        #expect(counts[cask("driver", password: true).id]?.m == 2)
        #expect(counts[cask("word", password: true).id]?.m == 2)
        let ns = [counts[cask("driver", password: true).id]!.n, counts[cask("word", password: true).id]!.n].sorted()
        #expect(ns == [1, 2])
    }
}

struct V096PasswordContextTests {
    @Test func contextCarriesASanitizedCounter() throws {
        let command = "brew upgrade --cask homebrew/cask/windows-app"
        #expect(Askpass.context(command: command, passwordOf: nil) == command)
        #expect(Askpass.context(command: command, passwordOf: .init(n: 1, m: 1)) == command) // single: no counter
        let with = Askpass.context(command: command, passwordOf: .init(n: 2, m: 4))
        #expect(with == "TANKARD_PASSWORD=2/4 brew upgrade --cask homebrew/cask/windows-app")
        #expect(Askpass.passwordOf(context: with) == .init(n: 2, m: 4))
        #expect(Askpass.displayCommand(from: with) == command)

        let env = Askpass.environment(helper: "/h", context: Askpass.context(
            command: "brew upgrade --cask a\nb", passwordOf: .init(n: 1, m: 3)))
        let set = try #require(env[Askpass.contextKey])
        #expect(set == "TANKARD_PASSWORD=1/3 brew upgrade --cask a b")
        #expect(set.contains("1/3"))
        #expect(!set.contains("\n"))
        #expect(Askpass.sanitize(set, limit: Askpass.maxContextLength) == set)
    }

    @Test func purposeIncludesTheCounterAndDetailsStayTheCommand() {
        let context = Askpass.context(command: "brew upgrade --cask homebrew/cask/windows-app",
                                      passwordOf: .init(n: 2, m: 4))
        let r = Askpass.Request(prompt: "Password:", context: context, isRetry: false)
        #expect(AskpassText.purpose(r) == "To upgrade windows-app (about 2 of 4 that need your password).")
        #expect(AskpassText.command(r) == "brew upgrade --cask homebrew/cask/windows-app")
        #expect(Askpass.step(command: context) == Askpass.Step(action: .upgrade, names: ["windows-app"],
                                                               passwordOf: .init(n: 2, m: 4)))
        // Without a counter: unchanged.
        let plain = Askpass.Request(prompt: "Password:", context: "brew upgrade --cask windows-app", isRetry: false)
        #expect(AskpassText.purpose(plain) == "To upgrade windows-app.")
    }

    @Test func adminPasswordEnvironmentPassesTheCounter() {
        let helper = "/Applications/Tankard.app/Contents/MacOS/tankard-askpass"
        let display = "brew upgrade --cask windows-app"
        let env = AdminPassword.environment(helper: helper, arguments: ["upgrade", "--cask", "windows-app"],
                                            display: display, passwordOf: .init(n: 2, m: 4))
        #expect(env[Askpass.contextKey] == "TANKARD_PASSWORD=2/4 brew upgrade --cask windows-app")
        #expect(env[Askpass.askpassKey] == helper)
        let single = AdminPassword.environment(helper: helper, arguments: ["upgrade", "--cask", "windows-app"],
                                               display: display, passwordOf: .init(n: 1, m: 1))
        #expect(single[Askpass.contextKey] == display)
    }

    @Test func separatePasswordNoteWording() {
        #expect(AdminPassword.separatePasswordNote == "Each of these asks for your password separately.")
    }
}
