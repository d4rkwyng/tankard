import Foundation
import Testing
@testable import TankardCore

// tank-astra-63: Homebrew reports status `none` whenever a service is not
// loaded, including a registered one whose plist is still in LaunchAgents
// (or LaunchDaemons). `brew services list --json` has no `registered`
// field; the list's `file` is the LaunchAgents dest when registered.
// Those rows must still offer Stop, which unregisters them.
struct TankAstra63Tests {
    @Test func registeredNoneFromListGetsStop() throws {
        let json = """
        [{"name":"redis","status":"none","user":"you",
          "file":"/Users/you/Library/LaunchAgents/homebrew.mxcl.redis.plist",
          "exit_code":null}]
        """
        let s = try #require(try BrewServices.decode(Data(json.utf8)).first)
        #expect(s.status == .none)
        let actions = BrewServices.actions(for: s)
        #expect(actions.contains(.start))
        #expect(actions.contains(.stop))
    }

    @Test func registeredNoneFromInfoGetsStop() throws {
        let json = """
        [{"name":"redis","status":"none","user":"you",
          "file":"/Users/you/Library/LaunchAgents/sh.brew.redis.plist",
          "exit_code":null,"registered":true,"loaded":false,"running":false}]
        """
        let s = try #require(try BrewServices.decode(Data(json.utf8)).first)
        #expect(s.registered == true)
        let actions = BrewServices.actions(for: s)
        #expect(actions.contains(.start))
        #expect(actions.contains(.stop))
    }

    @Test func registeredLaunchDaemonNoneGetsStop() throws {
        let json = """
        [{"name":"unbound","status":"none","user":"root",
          "file":"/Library/LaunchDaemons/homebrew.mxcl.unbound.plist",
          "exit_code":null}]
        """
        let s = try #require(try BrewServices.decode(Data(json.utf8)).first)
        let actions = BrewServices.actions(for: s)
        #expect(actions.contains(.stop))
        #expect(s.needsSudo(currentUser: "you"))
    }

    @Test func unregisteredNoneStillStartOnly() throws {
        let json = """
        [{"name":"php","status":"none","user":null,
          "file":"/opt/homebrew/opt/php/sh.brew.php.plist","exit_code":null}]
        """
        let s = try #require(try BrewServices.decode(Data(json.utf8)).first)
        #expect(BrewServices.actions(for: s) == [.start])
    }
}
