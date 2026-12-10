import Foundation
import Testing
@testable import TankardCore

/// 0.9.12.1 (sweep K1): `uninstall signal` bundle IDs are read from real
/// `brew info --json=v2 --cask` output (captured in a VM, 2026-12-09) for
/// every InputHookApps token. They are used to recognise a running app only.
struct K1SignalIDsTests {
    func cask(_ token: String) throws -> BrewInfoJSON.Cask {
        let url = try #require(Bundle.module.url(forResource: token, withExtension: "json", subdirectory: "Fixtures/K1"),
                               "no fixture for \(token)")
        return try #require(JSONDecoder().decode(BrewInfoJSON.self, from: Data(contentsOf: url)).casks.first)
    }

    @Test func karabinerElementsSignalIDsAreReadAndSignalNamesDropped() throws {
        let c = try cask("karabiner-elements")
        #expect(c.signalBundleIDs == ["org.pqrs.Karabiner-Menu", "org.pqrs.Karabiner-NotificationWindow"])
        #expect(c.appPaths?.isEmpty == true && c.quitBundleIDs?.isEmpty == true, "a pkg cask: no app, no quit ID")
    }

    /// Every listed cask has a fixture; each decodes, is flagged, and is
    /// either findable by an app path or a quit ID, or (the pkg cask) by a signal ID.
    @Test(arguments: Array(InputHookApps.caskTokens).sorted())
    func everyListedTokenHasRealDataAndSomethingToMatchBy(token: String) throws {
        let c = try cask(token)
        #expect(c.token == token)
        #expect(InputHookApps.isFlagged(cask: token, quitBundleIDs: c.quitBundleIDs))
        let handles = (c.appPaths ?? []) + (c.quitBundleIDs ?? []) + (c.signalBundleIDs ?? [])
        #expect(!handles.isEmpty, "\(token): nothing in the real JSON names its app")
    }

    @Test func aCaskWithoutASignalStanzaHasNoSignalIDs() throws {
        #expect(try cask("alfred").signalBundleIDs == [])
    }
}
