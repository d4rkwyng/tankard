import Foundation
import Testing
@testable import TankardCore

// bin/brew loads /etc/homebrew/brew.env and <prefix>/etc/homebrew/brew.env
// before it picks the user file. A HOMEBREW_XDG_CONFIG_HOME line in either
// of those files moves the user brew.env unless XDG_CONFIG_HOME is set.
struct BrewEnvConfigHomeRedirectTests {
    static let redirect = "HOMEBREW_XDG_CONFIG_HOME"
    static let home = "/Users/you"
    static let prefixes = ["/opt/homebrew", "/usr/local"]

    func paths(prefix: String, env: [String: String] = [:],
               system: [String: String] = [:], prefixFile: [String: String] = [:]) -> [String] {
        EnvironmentSources.brewEnvPaths(prefix: prefix, home: Self.home, env: env,
                                        systemBrewEnv: system, prefixBrewEnv: prefixFile)
    }

    @Test(arguments: prefixes)
    func systemRedirectMovesTheUserFileWhenXDGIsUnset(_ prefix: String) {
        #expect(paths(prefix: prefix, system: [Self.redirect: "/from-system"]).last
                == "/from-system/homebrew/brew.env")
        #expect(paths(prefix: prefix).last == "\(Self.home)/.homebrew/brew.env")
    }

    @Test(arguments: prefixes)
    func prefixRedirectMovesTheUserFileWhenXDGIsUnset(_ prefix: String) {
        #expect(paths(prefix: prefix, prefixFile: [Self.redirect: "/from-prefix"]).last
                == "/from-prefix/homebrew/brew.env")
    }

    @Test(arguments: prefixes)
    func prefixRedirectBeatsTheSystemRedirect(_ prefix: String) {
        #expect(paths(prefix: prefix,
                      system: [Self.redirect: "/from-system"],
                      prefixFile: [Self.redirect: "/from-prefix"]).last
                == "/from-prefix/homebrew/brew.env")
    }

    @Test(arguments: prefixes)
    func brewEnvRedirectBeatsTheProcessHomebrewXDG(_ prefix: String) {
        #expect(paths(prefix: prefix,
                      env: [Self.redirect: "/from-env"],
                      prefixFile: [Self.redirect: "/from-prefix"]).last
                == "/from-prefix/homebrew/brew.env")
    }

    @Test(arguments: prefixes)
    func xdgConfigHomeBeatsASystemOrPrefixRedirect(_ prefix: String) {
        let redirected = paths(prefix: prefix,
                               env: ["XDG_CONFIG_HOME": "/xdg"],
                               system: [Self.redirect: "/from-system"],
                               prefixFile: [Self.redirect: "/from-prefix"])
        #expect(redirected.last == "/xdg/homebrew/brew.env")
        // Unset XDG: the same files move the user file.
        #expect(paths(prefix: prefix,
                      system: [Self.redirect: "/from-system"],
                      prefixFile: [Self.redirect: "/from-prefix"]).last
                == "/from-prefix/homebrew/brew.env")
    }

    @Test(arguments: prefixes)
    func emptyXDGConfigHomeDoesNotBeatARedirect(_ prefix: String) {
        #expect(paths(prefix: prefix,
                      env: ["XDG_CONFIG_HOME": ""],
                      system: [Self.redirect: "/from-system"]).last
                == "/from-system/homebrew/brew.env")
    }

    @Test(arguments: prefixes)
    func emptyPrefixRedirectClearsAnEarlierValue(_ prefix: String) {
        #expect(paths(prefix: prefix,
                      env: [Self.redirect: "/from-env"],
                      system: [Self.redirect: "/from-system"],
                      prefixFile: [Self.redirect: ""]).last
                == "\(Self.home)/.homebrew/brew.env")
    }

    @Test(arguments: prefixes)
    func brewEnvCannotSetXDGConfigHome(_ prefix: String) {
        // bin/brew loads only HOMEBREW_*, SUDO_ASKPASS and proxy lines.
        #expect(paths(prefix: prefix,
                      system: ["XDG_CONFIG_HOME": "/xdg-from-file"],
                      prefixFile: ["XDG_CONFIG_HOME": "/xdg-from-prefix"]).last
                == "\(Self.home)/.homebrew/brew.env")
    }

    @Test(arguments: prefixes)
    func filesNowReadsTheRedirectedUserFile(_ prefix: String) {
        let disk: [String: String] = [
            "/etc/homebrew/brew.env": "HOMEBREW_XDG_CONFIG_HOME=/redirected\n",
            "\(prefix)/etc/homebrew/brew.env": "HOMEBREW_NO_ANALYTICS=1\n",
            "/redirected/homebrew/brew.env": "SUDO_ASKPASS=/foreign/helper\n",
            "\(Self.home)/.homebrew/brew.env": "SUDO_ASKPASS=/decoy/helper\n",
        ]
        let sources = EnvironmentSources(process: ["HOME": Self.home])
        let files = EnvironmentSources.brewEnvFilesNow(prefix: prefix, sources: sources, read: { disk[$0] })
        #expect(files.map(\.0) == ["/etc/homebrew/brew.env", "\(prefix)/etc/homebrew/brew.env",
                                   "/redirected/homebrew/brew.env"])
        #expect(files.last?.1["SUDO_ASKPASS"] == "/foreign/helper")
        #expect(!files.contains { $0.1["SUDO_ASKPASS"] == "/decoy/helper" })
    }

    @Test(arguments: prefixes)
    func filesNowKeepsTheXDGFileWhenXDGConfigHomeIsSet(_ prefix: String) {
        let disk: [String: String] = [
            "/etc/homebrew/brew.env": "HOMEBREW_XDG_CONFIG_HOME=/redirected\n",
            "\(prefix)/etc/homebrew/brew.env": "HOMEBREW_XDG_CONFIG_HOME=/also-redirected\n",
            "/xdg/homebrew/brew.env": "SUDO_ASKPASS=/xdg/helper\n",
            "/redirected/homebrew/brew.env": "SUDO_ASKPASS=/foreign/helper\n",
            "/also-redirected/homebrew/brew.env": "SUDO_ASKPASS=/other/helper\n",
        ]
        let sources = EnvironmentSources(process: ["HOME": Self.home, "XDG_CONFIG_HOME": "/xdg"])
        let files = EnvironmentSources.brewEnvFilesNow(prefix: prefix, sources: sources, read: { disk[$0] })
        #expect(files.map(\.0).last == "/xdg/homebrew/brew.env")
        #expect(files.last?.1["SUDO_ASKPASS"] == "/xdg/helper")
    }

    @Test(arguments: prefixes)
    func filesNowFollowsAPrefixRedirectOverTheSystemOne(_ prefix: String) {
        let disk: [String: String] = [
            "/etc/homebrew/brew.env": "HOMEBREW_XDG_CONFIG_HOME=/from-system\n",
            "\(prefix)/etc/homebrew/brew.env": "HOMEBREW_XDG_CONFIG_HOME=/from-prefix\n",
            "/from-system/homebrew/brew.env": "SUDO_ASKPASS=/system-user/helper\n",
            "/from-prefix/homebrew/brew.env": "SUDO_ASKPASS=/prefix-user/helper\n",
        ]
        let sources = EnvironmentSources(process: ["HOME": Self.home])
        let files = EnvironmentSources.brewEnvFilesNow(prefix: prefix, sources: sources, read: { disk[$0] })
        #expect(files.map(\.0).last == "/from-prefix/homebrew/brew.env")
        #expect(files.last?.1["SUDO_ASKPASS"] == "/prefix-user/helper")
    }
}
