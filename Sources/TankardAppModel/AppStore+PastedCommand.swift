import Foundation
import TankardCore

extension AppStore {
    /// Runs a pasted brew command. Search still uses `PastedCommand.searchTerm`
    /// and does not call this.
    ///
    /// Uninstall (`uninstall`, `rm`, `remove`) never starts `brew uninstall`.
    /// It opens the same confirmation as Uninstall…; the sheet's Uninstall
    /// then asks `brew uninstall --dry-run` and, when Homebrew would also
    /// remove other packages, lists them with Cancel as the default.
    /// A dry run that fails or cannot be read refuses the uninstall.
    ///
    /// Other verbs are left alone: paste still searches, as before.
    /// Returns whether the command was an uninstall Tankard handled
    /// (confirmation opened, or a refusal shown).
    @discardableResult
    public func runPastedCommand(_ text: String) -> Bool {
        switch PastedCommand.parseResult(text) {
        case .failure(.notACommand), .failure(.incomplete):
            return false
        case .failure(.unsafeOption):
            guard let verb = PastedCommand.commandVerb(text), PastedCommand.uninstallVerbs.contains(verb) else {
                return false
            }
            showBusyNotice(String(localized: "Uninstall did not start. Tankard does not run a pasted uninstall with extra options. Use Uninstall… so the confirmation and Homebrew's dry-run list stay in front of the removal."))
            return true
        case .success(let parsed):
            guard parsed.verb == .uninstall else { return false }
            return runPastedUninstall(parsed)
        }
    }

    /// Opens the uninstall confirmation for the packages a pasted
    /// `brew uninstall` named. Never starts the session.
    func runPastedUninstall(_ parsed: PastedCommand.Parsed) -> Bool {
        var targets: [Package] = []
        var missing: [String] = []
        for name in parsed.names {
            if let p = installedPackage(named: name, cask: parsed.cask) {
                if !targets.contains(where: { $0.id == p.id }) { targets.append(p) }
            } else {
                missing.append(name)
            }
        }
        if !missing.isEmpty {
            let list = missing.joined(separator: ", ")
            showBusyNotice(String(localized: "Uninstall did not start. \(list) is not installed."))
            return true
        }
        guard !targets.isEmpty else { return true }
        requestUninstall(targets)
        return true
    }

    /// The installed package a pasted name refers to.
    func installedPackage(named name: String, cask: Bool?) -> Package? {
        // "user/repo/name": the tap says which one is meant.
        let parts = name.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        let tap = parts.count == 3 ? parts[0] + "/" + parts[1] : nil
        let short = (name as NSString).lastPathComponent
        let cask = cask ?? (tap?.lowercased() == "homebrew/cask" ? true : tap?.lowercased() == "homebrew/core" ? false : nil)
        let candidates = packages.filter { p in cask.map { $0 == (p.kind == .cask) } ?? true }
        return candidates.first { $0.name == name || $0.fullName == name || $0.qualifiedName == name }
            ?? candidates.first { p in
                if let tap, let own = p.tap, own.caseInsensitiveCompare(tap) != .orderedSame { return false }
                return p.name == short || p.qualifiedName.hasSuffix("/" + short)
            }
    }
}
