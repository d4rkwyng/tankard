import Foundation
import TankardCore

extension AppStore {
    /// True when this account cannot write Homebrew's folders.
    public var homebrewMutationsBlocked: Bool {
        switch accountRunability?.mode {
        case .readOnly, .blocked: return true
        default: return false
        }
    }

    /// True when this standard account cannot run sudo.
    public var sudoOperationsBlocked: Bool {
        accountRunability?.user == .standard
    }

    /// Banner text at the top of the window; nil for an administrator (unless
    /// Homebrew belongs to another account), a dismissed notice, or before the check has finished.
    public var accountRunabilityBanner: (title: String, detail: String)? {
        guard !accountRunabilityBannerDismissed, let result = accountRunability,
              let title = AccountRunabilityCopy.bannerTitle(result),
              let detail = AccountRunabilityCopy.bannerDetail(result) else { return nil }
        return (title, detail)
    }

    public func dismissAccountRunabilityBanner() {
        accountRunabilityBannerDismissed = true
    }

    /// Off the main thread: group membership and folder access. No-op when
    /// no probe is set (tests, demo).
    func refreshAccountRunability() async {
        guard let probe = deps.accountRunability else { return }
        let installation = try? resolvedClient().installation
        let result = await Task.detached(priority: .userInitiated) {
            probe.evaluate(installation: installation)
        }.value
        accountRunability = result
    }

    /// Manual Refresh's `brew update` writes the repository. Skip it when
    /// this account cannot write Homebrew's folders.
    var skipsBrewUpdateBecauseReadOnly: Bool { homebrewMutationsBlocked }

    /// A mutating brew action this account cannot run. Shows why and
    /// returns true when the caller should stop.
    func refuseIfAccountCannotMutate() -> Bool {
        guard homebrewMutationsBlocked else { return false }
        if let result = accountRunability, result.user == .administrator,
           let title = AccountRunabilityCopy.bannerTitle(result), let detail = AccountRunabilityCopy.bannerDetail(result) {
            error = StoreError(title: title, detail: detail)
        } else {
            error = StoreError(title: AccountRunabilityCopy.mutationsBlockedTitle,
                               detail: AccountRunabilityCopy.mutationsBlockedDetail)
        }
        return true
    }

    /// Packages this standard account cannot change because they need sudo.
    func packagesBlockedByStandardUserSudo(_ packages: [Package]) -> [Package] {
        guard sudoOperationsBlocked else { return [] }
        return packages.filter { AdminPassword.required($0) }
    }

    /// Drops sudo-only packages from a run on a standard account. When
    /// nothing remains, shows why and returns nil.
    func packagesAllowedOnThisAccount(_ packages: [Package]) -> [Package]? {
        let blocked = packagesBlockedByStandardUserSudo(packages)
        guard !blocked.isEmpty else { return packages }
        let allowed = packages.filter { !AdminPassword.required($0) }
        if allowed.isEmpty {
            error = StoreError(title: AccountRunabilityCopy.sudoBlockedTitle,
                               detail: AccountRunabilityCopy.sudoBlockedDetail)
            return nil
        }
        showBusyNotice(AccountRunabilityCopy.sudoBlockedDetail)
        return allowed
    }
}
