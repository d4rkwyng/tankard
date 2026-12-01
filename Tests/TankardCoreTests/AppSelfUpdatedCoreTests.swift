import Foundation
import Testing
@testable import TankardCore

// A self-updating cask (brave-browser, shottr) stayed in Upgrades after
// Upgrade All: the app had updated itself, so brew called it current, but
// Tankard marked it from Homebrew's stale receipt alone.
struct AppSelfUpdatedCoreTests {
    func brave() throws -> Package {
        let info = try Fixture.info("brave-self-updated-info")
        let packages = StatusClassifier(platform: .armGoldenGate, intelbrewMode: false).classify(info: info)
        return try #require(packages.first { $0.name == "brave-browser" })
    }

    func recovered(_ p: Package) -> Package {
        let report = StatusReport(generatedAt: Date(), host: HostInfo(brewPath: "/opt/homebrew/bin/brew", prefix: "/opt/homebrew", repository: "/opt/homebrew",
                                                                      platform: .armGoldenGate, bottleTag: "arm64_golden_gate"),
                                  intelbrew: IntelbrewDetection(detected: false, reasons: [], env: [:], found: [:]),
                                  fork: ForkStatus(brewRepository: "/opt/homebrew"), packages: [p])
        return SelfUpdatingCasks.recoverFromInfoVersions(report).packages[0]
    }

    @Test func infoDecodesTheBundleVersions() throws {
        let cask = try #require(try Fixture.info("brave-self-updated-info").casks.first)
        #expect(cask.bundleShortVersion == "1.100.59.0")
        #expect(cask.bundleVersion == "200.59")
        let p = try brave()
        #expect(p.bundleShortVersion == "1.100.59.0" && p.bundleVersion == "200.59")
        #expect(p.installedVersion == "1.99.56.0" && p.currentVersion == "1.100.59.0,200.59")
        #expect(!p.upgradeAvailable)
    }

    @Test func nullAndMissingBundleVersionsDecodeAsNil() throws {
        let json = #"{"formulae":[],"casks":[{"token":"a","version":"1","bundle_short_version":null,"bundle_version":""},{"token":"b","version":"1"}]}"#
        let casks = try JSONDecoder().decode(BrewInfoJSON.self, from: Data(json.utf8)).casks
        #expect(casks.count == 2)
        #expect(casks.allSatisfy { $0.bundleShortVersion == nil && $0.bundleVersion == nil })
    }

    /// A report written before these fields existed still decodes.
    @Test func olderPackageJSONStillDecodes() throws {
        var p = try brave()
        p.bundleShortVersion = nil
        p.bundleVersion = nil
        let data = try JSONEncoder().encode(p)
        #expect(!String(decoding: data, as: UTF8.self).contains("bundleShortVersion"))
        #expect(try JSONDecoder().decode(Package.self, from: data) == p)
    }

    @Test(arguments: [
        ("1.100.59.0", "200.59"), ("1.100.59.0", nil), (nil, "200.59"),
        ("1.100.59", "200.59"), ("1.100.59", nil),
        ("1.101.60.0", "201.60"),
        // Chromium's major in front: reads as newer than the cask's.
        ("154.1.100.59", "200.59"),
    ] as [(String?, String?)])
    func aCurrentOrNewerAppIsNotAnUpgrade(short: String?, build: String?) throws {
        var p = try brave()
        p.bundleShortVersion = short
        p.bundleVersion = build
        let out = recovered(p)
        #expect(!out.upgradeAvailable)
        #expect(out.selfUpdatingUpgrade == nil)
    }

    @Test(arguments: [
        ("1.99.56.0", "199.56"), ("1.99.56.0", nil), ("1.99.56", "199.56"),
    ] as [(String?, String?)])
    func anOlderAppIsRecovered(short: String?, build: String?) throws {
        var p = try brave()
        p.bundleShortVersion = short
        p.bundleVersion = build
        let out = recovered(p)
        #expect(out.upgradeAvailable)
        #expect(out.selfUpdatingUpgrade == true)
    }

    @Test(arguments: [
        (nil, nil),
        ("1.100.59-beta", nil),
        // Stops early: could be the same version written shorter.
        ("1.100", nil),
        // A build alone says nothing about the part before the comma.
        (nil, "5956"),
        // Even one shaped like the part after the comma: that part may be a
        // download id.
        (nil, "199.56"),
        // The two disagree.
        ("1.99.56.0", "201.1"),
    ] as [(String?, String?)])
    func missingOrUnclearBundleVersionsInventNothing(short: String?, build: String?) throws {
        var p = try brave()
        p.bundleShortVersion = short
        p.bundleVersion = build
        let out = recovered(p)
        #expect(!out.upgradeAvailable)
        #expect(out.selfUpdatingUpgrade == nil)
    }

    /// brew's own flag is left as the classifier set it.
    @Test func brewsOwnOutdatedFlagStands() throws {
        var p = try brave()
        p.upgradeAvailable = true
        let out = recovered(p)
        #expect(out.upgradeAvailable)
        #expect(out.selfUpdatingUpgrade == nil)
    }

    @Test func bundleVersionsAgainstCaskVersions() {
        #expect(CaskBundleVersion.isOlder(short: "4.2", build: "100", than: "4.3"))
        // The build is the cask's version.
        #expect(!CaskBundleVersion.isOlder(short: "4.18", build: "4180", than: "4180"))
        // One number against a dotted one: different schemes.
        #expect(!CaskBundleVersion.isOlder(short: "3.2", build: nil, than: "20261101"))
        // Same short version: the part after the comma may be a download id.
        #expect(!CaskBundleVersion.isOlder(short: "4.2", build: "420", than: "4.2,12345"))
        // No short version: a build against the part after the comma is
        // incomparable, though the two have the same dotted shape.
        #expect(!CaskBundleVersion.isOlder(short: nil, build: "199.56", than: "4.3,200.59"))
    }

    @Test func appVersionBeyondTheReceipt() throws {
        var p = try brave()
        #expect(p.appVersionBeyondReceipt == "1.100.59.0")
        p.bundleShortVersion = "1.99.56.0"
        #expect(p.appVersionBeyondReceipt == nil)
        p.bundleShortVersion = "1.99.56" // the same version, written shorter
        #expect(p.appVersionBeyondReceipt == nil)
        p.bundleShortVersion = nil
        #expect(p.appVersionBeyondReceipt == nil)
        p.installedVersion = "1.100.59.0,200.59" // the receipt as the tap writes it
        p.bundleShortVersion = "1.100.59"
        #expect(p.appVersionBeyondReceipt == nil)
        p = try brave()
        p.autoUpdates = nil
        #expect(p.appVersionBeyondReceipt == nil)
    }

    /// The app kept its short version but its build moved on: "4.2,420"
    /// contains "4.2", yet the app is not the recorded one.
    @Test func onlyTheBuildMovedOnShowsTheApp() throws {
        var p = try brave()
        p.installedVersion = "4.2,420"
        p.bundleShortVersion = "4.2"
        p.bundleVersion = "421"
        #expect(p.appVersionBeyondReceipt == "4.2,421")
        p.bundleVersion = "420" // both parts agree: the receipt alone
        #expect(p.appVersionBeyondReceipt == nil)
        p.bundleVersion = nil
        #expect(p.appVersionBeyondReceipt == nil)
        p.bundleShortVersion = "4.3"
        p.bundleVersion = "430"
        #expect(p.appVersionBeyondReceipt == "4.3")
        // A build-numbered cask records the build.
        p.installedVersion = "4180"
        p.bundleShortVersion = "4.18"
        p.bundleVersion = "4180"
        #expect(p.appVersionBeyondReceipt == nil)
    }

    static let notNewer = "Warning: Not upgrading brave-browser, no newer app version was detected"

    @Test func detectsBrewsNoNewerAppVersion() {
        #expect(BrewRefusal.appUpdatedItself([Self.notNewer]))
        #expect(!BrewRefusal.appUpdatedItself([Self.notNewer, "==> Upgrading brave-browser"]))
        #expect(!BrewRefusal.appUpdatedItself([Self.notNewer, "==> Moving App 'Brave Browser.app' to '/Applications'"]))
        #expect(!BrewRefusal.appUpdatedItself(["Warning: Not upgrading brave-browser, the latest version is already installed"]))
        #expect(!BrewRefusal.appUpdatedItself(["Error: no newer app version was detected"]))
        #expect(!BrewRefusal.alreadyInstalled([Self.notNewer]))
    }
}
