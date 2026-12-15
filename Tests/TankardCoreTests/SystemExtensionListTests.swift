import Testing
@testable import TankardCore

/// 0.9.16: `systemextensionsctl list` as text. The fixtures are real
/// captures (tabs are tab characters). Nothing here runs the tool.
struct SystemExtensionListTests {
    /// Happy path: the new extension is activated, an older one waits to
    /// be removed on reboot. The last data line starts with two tabs.
    static let mini = """
    2 extension(s)
    --- com.apple.system_extension.network_extension (Go to 'System Settings > General > Login Items & Extensions > Network Extensions' to modify these system extension(s))
    enabled\tactive\tteamID\tbundleID (version)\tname\t[state]
    *\t*\tW5364U7YZB\tio.tailscale.ipn.macsys.network-extension (1.106.5/101.106.5)\tTailscale Network Extension\t[activated enabled]
    \t\tW5364U7YZB\tio.tailscale.ipn.macsys.network-extension (1.106.4/101.106.4)\tTailscale Network Extension\t[terminated waiting to uninstall on reboot]
    """

    /// The app on disk is 1.106.6; the old process left the extension at
    /// 1.106.3, waiting for the user. The data line starts with an empty
    /// enabled column, then "*" in the active column. No header row.
    static let vmStale = """
    1 extension(s)
    --- com.apple.system_extension.network_extension (Go to 'System Settings > General > Login Items & Extensions > Network Extensions' to modify these system extension(s))
    \t*\tW5364U7YZB\tio.tailscale.ipn.macsys.network-extension (1.106.3/101.106.3)\tTailscale Network Extension\t[activated waiting for user]
    """

    static let none = "0 extension(s)"
    static let tailscale = "io.tailscale.ipn.macsys"

    @Test func parsesTheMiniCapture() throws {
        guard case .entries(let rows) = SystemExtensionList.parse(Self.mini) else {
            Issue.record("MINI did not parse")
            return
        }
        #expect(rows.count == 2)
        let on = rows[0]
        #expect(on.enabled && on.active)
        #expect(on.teamID == "W5364U7YZB")
        #expect(on.bundleID == "io.tailscale.ipn.macsys.network-extension")
        #expect(on.version == "1.106.5/101.106.5")
        #expect(on.shortVersion == "1.106.5" && on.buildVersion == "101.106.5")
        #expect(on.name == "Tailscale Network Extension")
        #expect(on.state == "[activated enabled]")
        let old = rows[1]
        #expect(!old.enabled && !old.active)
        #expect(old.version == "1.106.4/101.106.4")
        #expect(old.state.contains("terminated waiting to uninstall on reboot"))
    }

    @Test func parsesTheVMStaleCaptureWithoutAHeader() throws {
        guard case .entries(let rows) = SystemExtensionList.parse(Self.vmStale) else {
            Issue.record("VM-STALE did not parse")
            return
        }
        #expect(rows.count == 1)
        #expect(rows[0].enabled == false && rows[0].active)
        #expect(rows[0].version == "1.106.3/101.106.3")
        #expect(rows[0].state == "[activated waiting for user]")
    }

    @Test func anEmptyListIsAReadingAndGarbageIsUnknown() {
        #expect(SystemExtensionList.parse(Self.none) == .entries([]))
        #expect(SystemExtensionList.parse("") == .unknown)
        #expect(SystemExtensionList.parse("   \n") == .unknown)
        #expect(SystemExtensionList.parse("not a list\nhello") == .unknown)
    }

    @Test func miniIsCurrentWithAnInformationalRebootNote() throws {
        let v = SystemExtensionCheck.verdict(parsed: SystemExtensionList.parse(Self.mini),
                                             appBundleID: Self.tailscale, shortVersion: "1.106.5", buildVersion: "101.106.5")
        guard case .current(let note) = v else {
            Issue.record("MINI should be current, got \(v)")
            return
        }
        let text = try #require(note)
        #expect(text.contains("1.106.4"))
        #expect(text.localizedCaseInsensitiveContains("reboot") || text.localizedCaseInsensitiveContains("uninstall"))
        #expect(!text.localizedCaseInsensitiveContains("stays connected"))
    }

    @Test func vmStaleIsPending() {
        let v = SystemExtensionCheck.verdict(parsed: SystemExtensionList.parse(Self.vmStale),
                                             appBundleID: Self.tailscale, shortVersion: "1.106.6", buildVersion: "101.106.6")
        #expect(v == .stale)
    }

    @Test func anEnabledExtensionOnAnOlderVersionIsStale() {
        let text = """
        1 extension(s)
        ---\tcom.apple.system_extension.network_extension
        *\t*\tW5364U7YZB\tio.tailscale.ipn.macsys.network-extension (1.106.3/101.106.3)\tTailscale Network Extension\t[activated enabled]
        """
        let v = SystemExtensionCheck.verdict(parsed: SystemExtensionList.parse(text),
                                             appBundleID: Self.tailscale, shortVersion: "1.106.6", buildVersion: "101.106.6")
        #expect(v == .stale)
    }

    @Test func noneAndADifferentAppHaveNothingToCheckButAnUnreadListIsUnknown() {
        let none = SystemExtensionCheck.verdict(parsed: SystemExtensionList.parse(Self.none),
                                                appBundleID: Self.tailscale, shortVersion: "1.106.6", buildVersion: "101.106.6")
        #expect(none == .absent)
        let other = SystemExtensionCheck.verdict(parsed: SystemExtensionList.parse(Self.mini),
                                                 appBundleID: "com.google.Chrome", shortVersion: "1.106.5", buildVersion: "101.106.5")
        #expect(other == .absent)
        let unread = SystemExtensionCheck.verdict(parsed: .unknown, appBundleID: Self.tailscale,
                                                  shortVersion: "1.106.6", buildVersion: "101.106.6")
        #expect(unread == .unknown)
        // No on-disk version to compare: never claim the extension is stale.
        let unknownBundle = SystemExtensionCheck.verdict(parsed: SystemExtensionList.parse(Self.vmStale),
                                                         appBundleID: Self.tailscale, shortVersion: nil, buildVersion: nil)
        #expect(unknownBundle == .unknown)
    }

    static func enabled(_ versions: String) -> String {
        """
        1 extension(s)
        ---\tcom.apple.system_extension.network_extension
        *\t*\tW5364U7YZB\tio.tailscale.ipn.macsys.network-extension (\(versions))\tTailscale Network Extension\t[activated enabled]
        """
    }

    func check(_ versions: String, short: String? = "1.106.6", build: String? = "101.106.6") -> SystemExtensionVerdict {
        SystemExtensionCheck.verdict(parsed: SystemExtensionList.parse(Self.enabled(versions)),
                                     appBundleID: Self.tailscale, shortVersion: short, buildVersion: build)
    }

    @Test func aBuildOnlyOrShortOnlyMatchDoesNotHideAStaleExtension() {
        #expect(check("1.106.6/101.106.6") == .current(rebootNote: nil))
        // The short version matches the app's, the build is still the old one.
        #expect(check("1.106.6/101.106.3") == .stale)
        // The build matches the app's, the short version is still the old one.
        #expect(check("1.106.3/101.106.6") == .stale)
    }

    @Test func withOnlyOneOnDiskVersionEitherOfTheExtensionsMayMatch() {
        #expect(check("1.106.6/101.106.3", build: nil) == .current(rebootNote: nil))
        #expect(check("1.106.3/101.106.6", short: nil) == .current(rebootNote: nil))
        #expect(check("1.106.3/101.106.3", build: nil) == .stale)
    }

    @Test func anAppWithNoKnownBundleIDHasNothingToCheckButAnUnreadListIsStillUnknown() {
        let read = SystemExtensionCheck.verdict(parsed: SystemExtensionList.parse(Self.vmStale),
                                                appBundleID: "", shortVersion: "1.106.6", buildVersion: "101.106.6")
        #expect(read == .absent)
        let unread = SystemExtensionCheck.verdict(parsed: .unknown, appBundleID: "",
                                                  shortVersion: "1.106.6", buildVersion: "101.106.6")
        #expect(unread == .unknown)
    }
}
