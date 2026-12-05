import AskpassSupport
import Foundation
import Security

/// 0.9.11 (hardening): before Relaunch opens the bundle at Tankard's path,
/// that bundle must be signed the way this Tankard is.
///
/// Relaunch (after a self-upgrade, or after App Management was allowed)
/// runs `open -n` on Bundle.main.bundlePath once this process has quit.
/// Whatever is at that path then is what starts, with the user's trust
/// ("Relaunch Tankard" was their click). So the bundle there must satisfy
/// Tankard's code requirement: a valid signature (strict validation, all
/// architectures, nested code) by the same Team ID as the running app,
/// with Tankard's identifier. Anything else (another team, unsigned,
/// ad-hoc, a bundle that doesn't validate) is not opened, and the user is
/// told to reopen Tankard themselves.
///
/// Two checks: the app's (`verdict`, before it quits, so it can still say
/// so) and the relaunch helper's (`codesign` right before `exec open`, in
/// AppManagement.relaunchCommand), which narrows the window between the
/// check and the open to the helper's last two commands. A swap between
/// those two is still possible; closing it fully would need LaunchServices
/// to open a code object rather than a path, which `open` can't.
///
/// The Team ID is this process's own, read once at launch (`launchPolicy`):
/// once the bundle is replaced on disk, a fresh read of "my own" signature
/// reads the new bundle's, which is the thing being checked.
public enum RelaunchTrust {
    /// The code signing identifier of Tankard.app (Scripts/release.sh signs
    /// the app with its bundle id; `codesign -dv` shows it).
    public static let identifier = AppPaths.bundleID

    /// What this build requires of the bundle it reopens.
    public enum Policy: Equatable, Sendable {
        /// A Developer ID build: the bundle must satisfy `requirement(team:)`.
        case team(String)
        /// A build without a Team ID (ad-hoc or unsigned: `swift build`,
        /// Scripts/bundle-app.sh, the e2e and snapshot runs). The same
        /// builds TestHooks lets read the TANKARD_* switches; they reopen
        /// without a check, since there is no team to require.
        case devBuild
        /// This build's own signature couldn't be read: nothing to compare
        /// against, so nothing is opened.
        case unverifiable
    }

    public static func policy(_ signing: TestHooks.Signing) -> Policy {
        switch signing {
        case .team(let t): return isTeamID(t) ? .team(t) : .unverifiable
        case .adhoc, .unsigned: return .devBuild
        case .unknown: return .unverifiable
        }
    }

    /// This process's policy, from its own signature. Call at launch, before
    /// anything can replace the bundle (see the type's comment).
    public static func launchPolicy() -> Policy {
        OffMain.run { policy(TestHooks.ownSigning()) }
    }

    /// Apple's Team IDs: ten upper-case letters or digits. Anything else is
    /// never spliced into a requirement.
    static func isTeamID(_ s: String) -> Bool {
        s.count == 10 && s.allSatisfy { ("A"..."Z").contains($0) || ("0"..."9").contains($0) }
    }

    /// The code requirement for a Developer ID Tankard of `team`.
    public static func requirement(team: String) -> String? {
        guard isTeamID(team) else { return nil }
        return "anchor apple generic and identifier \"\(identifier)\" and certificate leaf[subject.OU] = \"\(team)\""
    }

    /// The requirement the relaunch helper re-checks (nil: none, a dev build).
    public static func helperRequirement(_ policy: Policy) -> String? {
        if case .team(let t) = policy { return requirement(team: t) }
        return nil
    }

    public enum Verdict: Equatable, Sendable {
        case open
        /// Not opened; why, for the log.
        case refuse(String)
    }

    /// Checks the bundle at a path against a requirement: an OSStatus
    /// (errSecSuccess: it satisfies it). Tests pass their own.
    public typealias Evaluate = @Sendable (_ bundlePath: String, _ requirement: String) -> OSStatus

    public static func verdict(bundlePath: String, policy: Policy, evaluate: Evaluate) -> Verdict {
        switch policy {
        case .devBuild:
            return .open
        case .unverifiable:
            return .refuse("this Tankard's own signature can't be read, so the bundle at \(bundlePath) can't be compared with it")
        case .team(let team):
            guard let req = requirement(team: team) else { return .refuse("invalid Team ID") }
            let status = evaluate(bundlePath, req)
            if status == errSecSuccess { return .open }
            return .refuse("the bundle at \(bundlePath) doesn't satisfy Tankard's code requirement (\(describe(status)))")
        }
    }

    /// The live check: the policy read at launch, the real evaluation.
    public static func liveVerdict(bundlePath: String, policy: Policy) -> Verdict {
        verdict(bundlePath: bundlePath, policy: policy, evaluate: { path, req in staticCheck(bundlePath: path, requirement: req) })
    }

    /// Security's own check of the bundle on disk: SecStaticCodeCheckValidity
    /// with strict validation, every architecture and nested code, against
    /// `requirement`. Off the main thread (OffMain): Security evaluates
    /// certificate trust here.
    public static func staticCheck(bundlePath: String, requirement: String) -> OSStatus {
        OffMain.run { checkNow(bundlePath: bundlePath, requirement: requirement) }
    }

    private static func checkNow(bundlePath: String, requirement: String) -> OSStatus {
        OffMain.assertOffMain("RelaunchTrust.staticCheck")
        var code: SecStaticCode?
        let created = SecStaticCodeCreateWithPath(URL(fileURLWithPath: bundlePath) as CFURL, [], &code)
        guard created == errSecSuccess, let code else { return created == errSecSuccess ? errSecCSStaticCodeNotFound : created }
        var req: SecRequirement?
        let parsed = SecRequirementCreateWithString(requirement as CFString, [], &req)
        guard parsed == errSecSuccess, let req else { return parsed == errSecSuccess ? errSecCSReqInvalid : parsed }
        let flags = SecCSFlags(rawValue: UInt32(kSecCSStrictValidate) | UInt32(kSecCSCheckAllArchitectures) | UInt32(kSecCSCheckNestedCode))
        return SecStaticCodeCheckValidity(code, flags, req)
    }

    /// The status in words, for the log.
    static func describe(_ status: OSStatus) -> String {
        switch status {
        case errSecCSUnsigned: return "not signed"
        case errSecCSReqFailed: return "another signer or identifier, or ad-hoc signed"
        case errSecCSStaticCodeNotFound: return "no app there"
        default:
            let text = SecCopyErrorMessageString(status, nil).map { $0 as String } ?? "error"
            return "\(text), \(status)"
        }
    }
}
