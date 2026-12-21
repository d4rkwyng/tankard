import Foundation
import TankardCore

/// User-facing words for the standard-user launch check.
public enum AccountRunabilityCopy {
    public static func bannerTitle(_ result: AccountRunability) -> String? {
        switch result.mode {
        case .full: return nil
        case .limitedNoSudo:
            return String(localized: "Tankard can manage Homebrew formulae on this account, but not administrator operations")
        case .readOnly:
            return String(localized: "Tankard can only browse Homebrew on this account")
        case .blocked:
            return String(localized: "Tankard cannot manage Homebrew on this account")
        }
    }

    public static func bannerDetail(_ result: AccountRunability) -> String? {
        switch result.mode {
        case .full:
            return nil
        case .limitedNoSudo:
            return String(localized: "This Mac account is not an administrator, so sudo cannot run even with this account's password. Homebrew's folder is writable, so formulae can still be installed, upgraded and removed. Apps and other steps that need an administrator password cannot. Switch to an administrator account for those.")
        case .readOnly:
            return String(localized: "This Mac account is not an administrator, and Homebrew's folder (\(result.prefix)) is not writable by this user. Tankard can still show installed packages if Homebrew can run. To install, upgrade or remove packages, switch to the administrator account that owns Homebrew, grant this account write access, or use a Homebrew prefix this account owns.")
        case .blocked:
            return String(localized: "This Mac account is not an administrator, and Homebrew's folder (\(result.prefix)) is missing or cannot be read. Switch to the administrator account that owns Homebrew, or install Homebrew in a prefix this account owns.")
        }
    }

    public static func healthTitle(_ result: AccountRunability) -> String {
        switch result.user {
        case .administrator:
            return String(localized: "Administrator account")
        case .standard:
            return String(localized: "Standard user account")
        }
    }

    public static func healthDetail(_ result: AccountRunability) -> String {
        if result.user == .administrator {
            return String(localized: "This account is an administrator. Tankard can ask for the administrator password when a Homebrew step needs it.")
        }
        return bannerDetail(result) ?? String(localized: "This Mac account is not an administrator.")
    }

    public static func folderStatus(_ result: AccountRunability) -> String {
        switch result.tree.prefix {
        case .writable:
            return result.tree.isManageable
                ? String(localized: "Homebrew folder is writable")
                : String(localized: "Homebrew folder is not writable")
        case .notWritable:
            return String(localized: "Homebrew folder is not writable")
        case .missing:
            return String(localized: "Homebrew folder is missing")
        case .unreadable:
            return String(localized: "Homebrew folder cannot be read")
        }
    }

    public static var mutationsBlockedTitle: String {
        String(localized: "Homebrew's folder isn't writable by this standard user account")
    }

    public static var mutationsBlockedDetail: String {
        String(localized: "This account can browse installed packages. Switch to the administrator account that owns Homebrew, or use a Homebrew prefix this account owns, to install, upgrade or remove packages.")
    }

    public static var sudoBlockedTitle: String {
        String(localized: "This account cannot use sudo")
    }

    public static var sudoBlockedDetail: String {
        String(localized: "This Mac account is not an administrator, so Tankard cannot ask for an administrator password. Apps and other steps that need sudo cannot be installed, upgraded or removed here.")
    }

    public static var onboardingPasswordNote: String {
        String(localized: "This account is not an administrator, so Tankard cannot ask for an administrator password. Formulae can still be managed when Homebrew's folder is writable. Apps that need sudo cannot be changed from this account.")
    }

    public static var welcomeStandardUserNote: String {
        String(localized: "Installing Homebrew needs an administrator account. This account is a standard user, so the installer will fail unless an administrator runs it.")
    }
}
