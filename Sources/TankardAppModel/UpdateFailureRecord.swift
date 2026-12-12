import Foundation
import TankardCore

/// 0.8.8 (final gauntlet, bug 3): the last `brew update` failure, saved
/// (`AppSettings.lastUpdateFailure`) so "Last refresh failed" survives a
/// relaunch: it stays until the next update or Dismiss, as it does within
/// a session. A brew update that succeeded after it (any of Tankard's:
/// `AppSettings.lastBrewUpdate`, such as a background check's) drops it.
struct UpdateFailureRecord: Codable, Equatable, Sendable {
    var error: StoreError
    var at: Date

    /// 0.9.12 (tank-astra-88): saved with no credential in its text.
    func encoded() -> Data? { try? JSONEncoder().encode(masked()) }

    func masked() -> UpdateFailureRecord {
        var r = self
        r.error.title = CredentialMask.text(error.title)
        r.error.detail = CredentialMask.text(error.detail)
        return r
    }

    @MainActor
    static func load(_ settings: AppSettings) -> StoreError? {
        guard let data = settings.lastUpdateFailure,
              let r = try? JSONDecoder().decode(UpdateFailureRecord.self, from: data) else { return nil }
        if let ok = settings.lastBrewUpdate, ok >= r.at {
            settings.lastUpdateFailure = nil
            return nil
        }
        // 0.9.12: one saved before masking is masked here; it is saved
        // without the credential the next time AppStore.updateFailure is
        // set (a new failure, Dismiss, a successful update). Rework 2: never
        // written at load.
        return r.masked().error
    }
}
