import Foundation
import Testing
import TankardCore
@testable import TankardAppModel

// A SUDO_ASKPASS in the user brew.env that a system or prefix
// HOMEBREW_XDG_CONFIG_HOME redirect selects. ForeignAskpass has to see
// that file, or a later sudo-capable step can run the foreign helper.
struct ForeignAskpassRedirectedBrewEnvTests {
    let own = "/Applications/Tankard.app/Contents/MacOS/tankard-askpass"
    static let home = "/Users/you"
    static let prefixes = ["/opt/homebrew", "/usr/local"]

    func files(prefix: String, process: [String: String], disk: [String: String]) -> [(String, [String: String])] {
        var env = process
        env["HOME"] = env["HOME"] ?? Self.home
        return EnvironmentSources.brewEnvFilesNow(prefix: prefix,
                                                  sources: EnvironmentSources(process: env),
                                                  read: { disk[$0] })
    }

    @Test(arguments: prefixes)
    func detectsAForeignHelperInTheFileASystemRedirectSelects(_ prefix: String) {
        let disk = [
            "/etc/homebrew/brew.env": "HOMEBREW_XDG_CONFIG_HOME=/redirected\n",
            "/redirected/homebrew/brew.env": "SUDO_ASKPASS=/foreign/helper\n",
            "\(Self.home)/.homebrew/brew.env": "HOMEBREW_NO_ANALYTICS=1\n",
        ]
        let loaded = files(prefix: prefix, process: [:], disk: disk)
        let found = ForeignAskpass.detect(brewEnvFiles: loaded, own: own)
        #expect(found == ForeignAskpass(helper: "/foreign/helper",
                                        source: "/redirected/homebrew/brew.env",
                                        unstoppable: false))
    }

    @Test(arguments: prefixes)
    func detectsAForeignHelperInTheFileAPrefixRedirectSelects(_ prefix: String) {
        let disk = [
            "\(prefix)/etc/homebrew/brew.env": "HOMEBREW_XDG_CONFIG_HOME=/redirected\n",
            "/redirected/homebrew/brew.env": "SUDO_ASKPASS=/foreign/helper\nHOMEBREW_NO_SUDO=\n",
            "\(Self.home)/.homebrew/brew.env": "SUDO_ASKPASS=\(own)\n",
        ]
        let loaded = files(prefix: prefix, process: [:], disk: disk)
        let found = ForeignAskpass.detect(brewEnvFiles: loaded, own: own)
        #expect(found?.helper == "/foreign/helper")
        #expect(found?.source == "/redirected/homebrew/brew.env")
        #expect(found?.unstoppable == true)
    }

    @Test(arguments: prefixes)
    func ignoresADecoyHelperInTheDefaultFileWhenARedirectIsInEffect(_ prefix: String) {
        let disk = [
            "/etc/homebrew/brew.env": "HOMEBREW_XDG_CONFIG_HOME=/redirected\n",
            "/redirected/homebrew/brew.env": "HOMEBREW_NO_ANALYTICS=1\n",
            "\(Self.home)/.homebrew/brew.env": "SUDO_ASKPASS=/decoy/helper\n",
        ]
        let loaded = files(prefix: prefix, process: [:], disk: disk)
        #expect(ForeignAskpass.detect(brewEnvFiles: loaded, own: own) == nil)
        #expect(loaded.map(\.0).last == "/redirected/homebrew/brew.env")
    }

    @Test(arguments: prefixes)
    func xdgConfigHomeKeepsTheRedirectFromHidingTheXDGHelper(_ prefix: String) {
        let disk = [
            "/etc/homebrew/brew.env": "HOMEBREW_XDG_CONFIG_HOME=/redirected\n",
            "\(prefix)/etc/homebrew/brew.env": "HOMEBREW_XDG_CONFIG_HOME=/also\n",
            "/xdg/homebrew/brew.env": "SUDO_ASKPASS=/xdg/helper\n",
            "/redirected/homebrew/brew.env": "SUDO_ASKPASS=/redirected/helper\n",
            "/also/homebrew/brew.env": "SUDO_ASKPASS=/also/helper\n",
        ]
        let loaded = files(prefix: prefix, process: ["XDG_CONFIG_HOME": "/xdg"], disk: disk)
        let found = ForeignAskpass.detect(brewEnvFiles: loaded, own: own)
        #expect(found?.helper == "/xdg/helper")
        #expect(found?.source == "/xdg/homebrew/brew.env")
    }

    @Test(arguments: prefixes)
    func withoutXDGTheSameRedirectedHelperIsDetected(_ prefix: String) {
        let disk = [
            "/etc/homebrew/brew.env": "HOMEBREW_XDG_CONFIG_HOME=/redirected\n",
            "\(prefix)/etc/homebrew/brew.env": "HOMEBREW_XDG_CONFIG_HOME=/also\n",
            "/xdg/homebrew/brew.env": "SUDO_ASKPASS=/xdg/helper\n",
            "/redirected/homebrew/brew.env": "SUDO_ASKPASS=/redirected/helper\n",
            "/also/homebrew/brew.env": "SUDO_ASKPASS=/also/helper\n",
        ]
        let loaded = files(prefix: prefix, process: [:], disk: disk)
        let found = ForeignAskpass.detect(brewEnvFiles: loaded, own: own)
        #expect(found?.helper == "/also/helper")
        #expect(found?.source == "/also/homebrew/brew.env")
    }

    @Test(arguments: prefixes)
    func prefixRedirectWinsOverTheSystemRedirectForDetection(_ prefix: String) {
        let disk = [
            "/etc/homebrew/brew.env": "HOMEBREW_XDG_CONFIG_HOME=/from-system\n",
            "\(prefix)/etc/homebrew/brew.env": "HOMEBREW_XDG_CONFIG_HOME=/from-prefix\n",
            "/from-system/homebrew/brew.env": "SUDO_ASKPASS=/system-user/helper\n",
            "/from-prefix/homebrew/brew.env": "SUDO_ASKPASS=/prefix-user/helper\n",
        ]
        let loaded = files(prefix: prefix, process: [:], disk: disk)
        let found = ForeignAskpass.detect(brewEnvFiles: loaded, own: own)
        #expect(found?.helper == "/prefix-user/helper")
        #expect(found?.source == "/from-prefix/homebrew/brew.env")
    }
}
