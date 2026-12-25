import Foundation
import TankardCore

// The demo's settings and data of an app: made up, nothing is read.
extension Demo {
    static func leftovers() -> LeftoverReader {
        LeftoverReader(
            definition: { token, _ in
                let library = NSHomeDirectory() + "/Library/", id = demoCaskApps[token]?.bundleID ?? "com.example." + token
                return CaskRemoval(rules: ["Application Support/", "Caches/", "HTTPStorages/", "Logs/"].map { .init(.trash, library + $0 + id) }
                                   + [.init(.trash, library + "Preferences/" + id + ".plist"),
                                      .init(.trash, library + "Saved Application State/" + id + ".savedState"),
                                      .init(.forGood, library + "LaunchAgents/" + id + ".helper.plist"),
                                      .init(.ifEmpty, NSHomeDirectory() + "/Documents/" + token)],
                                   steps: [ZapStep(.launchctl, [id + ".helper"]), ZapStep(.quit, [id])], hasZap: true, needsPassword: true)
            },
            scan: { removal, _ in ZapPlan(removal: removal, items: removal.rules.map { ZapItem(path: $0.pattern, fate: $0.fate) }.sorted { $0.path < $1.path }) },
            exists: { _ in false })
    }
}
