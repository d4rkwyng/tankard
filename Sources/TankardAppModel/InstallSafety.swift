import Foundation
import TankardCore

/// User-facing sentences for Homebrew safety metadata.
public enum InstallSafetyText {
    public static func lines(_ notices: [PackageSafety.Notice], packageName: String) -> [String] {
        notices.compactMap { line($0, packageName: packageName) }
    }

    public static func line(_ notice: PackageSafety.Notice, packageName: String) -> String? {
        switch notice {
        case .conflicts(let hits):
            let names = hits.map(\.name).joined(separator: ", ")
            let reasons = hits.compactMap(\.reason)
            let base: String
            if hits.contains(where: \.inInstallAction) && !hits.contains(where: \.installed) {
                base = String(localized: "\(packageName) conflicts with \(names), which is also in this install. Homebrew won't install both.")
            } else if hits.count == 1 {
                base = String(localized: "\(packageName) conflicts with \(names), which is already installed. Homebrew won't install it until the conflicting package is removed.")
            } else {
                base = String(localized: "\(packageName) conflicts with \(names), which are already installed. Homebrew won't install it until the conflicting packages are removed.")
            }
            if let reason = reasons.first, reasons.allSatisfy({ $0 == reason }) {
                return base + " " + reason
            }
            return base
        case .declaredConflicts(let names):
            return String(localized: "Conflicts with \(names.joined(separator: ", ")).")
        case .linuxOnly:
            return String(localized: "This package needs Linux and can't be installed on this Mac.")
        case .unsupportedMacOS(let required, let current, let tooOld):
            if tooOld {
                return String(localized: "This package needs macOS \(required) or later. This Mac is running macOS \(current).")
            }
            return String(localized: "This package isn't supported on macOS \(current) (it needs macOS \(required)).")
        case .unsupportedArch(let required, let current):
            return String(localized: "This package isn't supported on this Mac's processor (\(current); it needs \(required.joined(separator: ", "))).")
        case .needsRosetta:
            return String(localized: "This package needs Rosetta 2 on Apple silicon. Homebrew may ask to install Rosetta before it can run.")
        case .postInstall:
            return String(localized: "Homebrew runs a post-install step after installing this formula.")
        }
    }

    public static func confirmTitle(_ name: String, notices: [PackageSafety.Notice]) -> String {
        if notices.contains(where: { if case .conflicts = $0 { return true }; return false }) {
            return String(localized: "Install \(name)? It conflicts with another package.")
        }
        if notices.contains(where: {
            switch $0 {
            case .linuxOnly, .unsupportedMacOS, .unsupportedArch: return true
            default: return false
            }
        }) {
            return String(localized: "Install \(name)? It may not work on this Mac.")
        }
        return String(localized: "Install \(name)?")
    }
}

public extension AppStore {
    /// Notices for a Discover entry, using this Mac and the installed packages.
    func installNotices(for entry: CatalogEntry) -> [PackageSafety.Notice] {
        PackageSafety.notices(entry.safetyMetadata, platform: report?.host.platform,
                              installed: packages, alsoInstalling: [])
    }

    func installNeedsSafetyConfirmation(_ entry: CatalogEntry) -> Bool {
        PackageSafety.installNeedsConfirmation(entry.safetyMetadata, platform: report?.host.platform,
                                               installed: packages)
    }

    func packageNotices(for package: Package) -> [PackageSafety.Notice] {
        PackageSafety.notices(package.safetyMetadata, platform: report?.host.platform,
                              installed: packages.filter { $0.id != package.id })
    }
}
