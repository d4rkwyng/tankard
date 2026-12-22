import Foundation
import TankardCore

// 0.9.15: the steps for Scripts/e2e.sh's `autoreview`
// scenario: the Uninstall confirmation that lists what Homebrew's autoremove
// would also remove, when brew.env may turn autoremove on. Each calls what
// the sheet's buttons call.

extension ScriptRunner {
    static var uninstallReviewSteps: [String: ScriptStepDef] { [
        "uninstall-review": ScriptStepDef("uninstall-review formula|cask <name> [<extra>...]  (Uninstall…, then the sheet's Uninstall: the confirmation lists what brew would also remove, exactly the <extra> names; written to uninstall-review.txt)") { c in
            let kind = try c.kind(0)
            let name = try c.arg(1, "name")
            let want = Array(c.args.dropFirst(2)).sorted()
            let p = try c.requirePackage(name, kind: kind)
            c.store.tab = .installed
            c.store.reveal(p.id)
            c.store.requestUninstall(p)
            c.store.uninstallRemovesOrphans = false
            await c.store.startUninstall(p)
            try await c.waitUntil("the confirmation or a notice", timeout: 120) {
                c.store.uninstallAutoremoveReview != nil || c.store.busyNotice != nil || c.store.upgrade != nil
            }
            guard let review = c.store.uninstallAutoremoveReview else {
                await c.snapshot("no-review")
                throw ScriptFailure("no confirmation: \(c.store.busyNotice ?? (c.store.upgrade != nil ? "the uninstall started without one" : "nothing"))")
            }
            try await Task.sleep(for: .milliseconds(800))
            await c.snapshot("review")
            let listed = review.extras.sorted()
            try listed.joined(separator: "\n").appending("\n")
                .write(to: c.runner.outputDirectory.appendingPathComponent("uninstall-review.txt"), atomically: true, encoding: .utf8)
            c.check("the confirmation lists \(want.joined(separator: ", "))", listed == want, listed.joined(separator: ", "))
            c.check("nothing started yet", c.store.upgrade == nil)
        },
        "uninstall-review-cancel": ScriptStepDef("uninstall-review-cancel  (Cancel in the confirmation: nothing is uninstalled)") { c in
            guard c.store.uninstallAutoremoveReview != nil else { throw ScriptFailure("no confirmation is up") }
            c.store.cancelUninstallAutoremoveReview()
            try await Task.sleep(for: .seconds(2))
            await c.snapshot("cancelled")
            c.check("the confirmation is gone", c.store.uninstallAutoremoveReview == nil)
            c.check("no uninstall started", c.store.upgrade == nil)
        },
        "uninstall-review-confirm": ScriptStepDef("uninstall-review-confirm  (\"Uninstall and remove these\" in the confirmation, then the run to its end)") { c in
            guard c.store.uninstallAutoremoveReview != nil else { throw ScriptFailure("no confirmation is up") }
            try await c.runSession("confirmed uninstall") { c.store.confirmUninstallAutoremoveReview() }
        },
        "uninstall-old-brew": ScriptStepDef("uninstall-old-brew formula|cask <name>  (Uninstall…, then Uninstall on a brew older than 7.0.13: the \"Homebrew is too old\" alert comes up, nothing starts; Update Homebrew is not clicked)") { c in
            let kind = try c.kind(0)
            let name = try c.arg(1, "name")
            let p = try c.requirePackage(name, kind: kind)
            c.store.tab = .installed
            c.store.reveal(p.id)
            c.store.requestUninstall(p)
            c.store.uninstallRemovesOrphans = false
            await c.store.startUninstall(p)
            try await c.waitUntil("the too-old alert or a notice", timeout: 120) {
                c.store.brewTooOldForUninstall || c.store.uninstallAutoremoveReview != nil || c.store.busyNotice != nil || c.store.upgrade != nil
            }
            try await Task.sleep(for: .milliseconds(1500))
            await c.snapshot("too-old-alert")
            c.check("the too-old alert is up", c.store.brewTooOldForUninstall)
            c.check("no confirmation", c.store.uninstallAutoremoveReview == nil)
            c.check("no uninstall started", c.store.upgrade == nil)
        },
        "uninstall-review-refused": ScriptStepDef("uninstall-review-refused formula|cask <name>  (Uninstall…, then Uninstall: brew's list can't be read, so the uninstall is refused with a notice; nothing starts)") { c in
            let kind = try c.kind(0)
            let name = try c.arg(1, "name")
            let p = try c.requirePackage(name, kind: kind)
            c.store.tab = .installed
            c.store.reveal(p.id)
            c.store.requestUninstall(p)
            c.store.uninstallRemovesOrphans = false
            await c.store.startUninstall(p)
            try await c.waitUntil("the refusal or a confirmation", timeout: 120) {
                c.store.uninstallAutoremoveReview != nil || c.store.busyNotice != nil || c.store.upgrade != nil
            }
            try await Task.sleep(for: .milliseconds(800))
            await c.snapshot("refused")
            let notice = c.store.busyNotice ?? ""
            try notice.appending("\n").write(to: c.runner.outputDirectory.appendingPathComponent("uninstall-refusal.txt"), atomically: true, encoding: .utf8)
            c.check("no confirmation", c.store.uninstallAutoremoveReview == nil)
            c.check("no uninstall started", c.store.upgrade == nil)
            c.check("the notice says what to run: brew uninstall --dry-run", notice.contains("brew uninstall --dry-run"), notice)
        },
    ] }
}
