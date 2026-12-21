import Foundation
import Testing
@testable import TankardCore
@testable import TankardAppModel

@MainActor
struct InstallSafetyTests {
    func mariadb(conflicts: [String] = ["mysql"]) -> CatalogEntry {
        var e = CatalogEntry(kind: .formula, name: "mariadb", fullName: "mariadb", tap: "homebrew/core",
                             desc: "Drop-in replacement for MySQL", bottle: .forThisMac)
        e.conflictsWith = conflicts
        e.conflictsWithReasons = ["mariadb, mysql, and percona install the same binaries"]
        return e
    }

    func mysqlPackage() -> Package {
        Package(id: "formula:homebrew/core/mysql", kind: .formula, name: "mysql", fullName: "mysql",
                tap: "homebrew/core", desc: nil, status: .bottle, statusLabel: "bottle",
                installedVersion: "9.0", installedVersions: ["9.0"], currentVersion: "9.0",
                requested: true, pinned: false, kegOnly: nil, deprecated: false, disabled: false,
                pouredFromBottle: true, currentHasBottle: true, bottleTag: nil, bottleOrigin: nil,
                bottleURL: nil, installedAt: nil, upgradeAvailable: false, upgradeHasBottle: nil, autoUpdates: nil)
    }

    @Test func conflictTextNamesTheInstalledPackage() {
        let notices: [PackageSafety.Notice] = [
            .conflicts([PackageSafety.Conflict(name: "mysql", reason: "same binaries", installed: true)])
        ]
        let lines = InstallSafetyText.lines(notices, packageName: "mariadb")
        #expect(lines.count == 1)
        #expect(lines[0].contains("mariadb"))
        #expect(lines[0].contains("mysql"))
        #expect(lines[0].contains("already installed"))
        #expect(InstallSafetyText.confirmTitle("mariadb", notices: notices).contains("conflicts"))
    }

    @Test func linuxRosettaAndPostInstallCopy() {
        #expect(InstallSafetyText.line(.linuxOnly, packageName: "hcxtools")?.contains("Linux") == true)
        #expect(InstallSafetyText.line(.needsRosetta, packageName: "wine-stable")?.contains("Rosetta") == true)
        #expect(InstallSafetyText.line(.postInstall, packageName: "openssl@3")?.contains("post-install") == true)
        #expect(InstallSafetyText.line(.unsupportedMacOS(required: "15", current: "14", tooOld: true),
                                       packageName: "geekbench")?.contains("15") == true)
    }

    @Test func bottledInstallAsksFirstWhenAConflictIsInstalled() async throws {
        var deps = Demo.dependencies(.arm64, pace: 0)
        deps.streamRunner = FakeStreamRunner(log: CallLog()) { _, _ in 0 }
        let store = AppStore(deps: deps, settings: testSettings())
        await store.start()
        var report = try #require(store.report)
        report.packages.append(mysqlPackage())
        store.report = report

        let entry = mariadb()
        #expect(store.installNeedsSafetyConfirmation(entry))
        let item = ContextMenus.discoverInstall(entry, compileWarning: nil, busy: false,
                                                safetyConfirm: store.installNeedsSafetyConfirmation(entry))
        #expect(item.action == .install(confirmCompile: true))
        #expect(item.title == "Install mariadb…")
        #expect(store.installNotices(for: entry).contains { if case .conflicts = $0 { return true }; return false })
    }

    @Test func bottledInstallWithoutAConflictDoesNotAsk() async throws {
        var deps = Demo.dependencies(.arm64, pace: 0)
        deps.streamRunner = FakeStreamRunner(log: CallLog()) { _, _ in 0 }
        let store = AppStore(deps: deps, settings: testSettings())
        await store.start()
        var entry = mariadb(conflicts: [])
        entry.conflictsWithReasons = []
        #expect(!store.installNeedsSafetyConfirmation(entry))
        let item = ContextMenus.discoverInstall(entry, compileWarning: nil, busy: false,
                                                safetyConfirm: store.installNeedsSafetyConfirmation(entry))
        #expect(item.action == .install(confirmCompile: false))
        #expect(item.title == "Install mariadb")
    }

    @Test func linuxOnlyAndUnsupportedMacOSAskBeforeInstall() async throws {
        var deps = Demo.dependencies(.arm64, pace: 0)
        deps.streamRunner = FakeStreamRunner(log: CallLog()) { _, _ in 0 }
        let store = AppStore(deps: deps, settings: testSettings())
        await store.start()

        var linux = CatalogEntry(kind: .formula, name: "hcxtools", fullName: "hcxtools", tap: "homebrew/core",
                                 desc: nil, bottle: .fromSource)
        linux.requiresLinux = true
        #expect(store.installNeedsSafetyConfirmation(linux))
        #expect(store.installNotices(for: linux).contains(.linuxOnly))

        var cask = CatalogEntry(kind: .cask, name: "geekbench", fullName: "geekbench", tap: "homebrew/cask",
                                desc: nil, bottle: .cask)
        cask.macosMinimum = "99"
        #expect(store.installNeedsSafetyConfirmation(cask))
    }

    @Test func demoInstalledPackagesSurfacePostInstallAndRosettaWhenPresent() async throws {
        var deps = Demo.dependencies(.arm64, pace: 0)
        deps.streamRunner = FakeStreamRunner(log: CallLog()) { _, _ in 0 }
        let store = AppStore(deps: deps, settings: testSettings())
        await store.start()
        var p = try #require(store.packages.first)
        p.hasPostInstall = true
        p.caveatsRosetta = true
        let notices = store.packageNotices(for: p)
        #expect(notices.contains(.postInstall))
        #expect(notices.contains(.needsRosetta))
    }
}
