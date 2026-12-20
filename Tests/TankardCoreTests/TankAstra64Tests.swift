import Foundation
import Testing
@testable import TankardCore

// tank-astra-64 / a34-stop-eperm: a refused `brew services stop` can also
// print "Operation not permitted" from launchctl. That is not Homebrew
// failing to write its folders.
struct TankAstra64Tests {
    static let unableToStop = "Warning: Unable to stop `postgresql@18` (label: homebrew.mxcl.postgresql@18)"
    static let eperm = "launchctl bootout gui/501/homebrew.mxcl.postgresql@18: Operation not permitted"

    @Test func unableToStopWarningIsARefusal() {
        #expect(BrewRefusal.unableToStop([Self.unableToStop]))
        #expect(BrewRefusal.unableToStop(["Stopping `postgresql@18`...", Self.unableToStop]))
        #expect(!BrewRefusal.unableToStop(["==> Successfully stopped `postgresql@18` (label: homebrew.mxcl.postgresql@18)"]))
        #expect(!BrewRefusal.unableToStop(["Warning: Service `php` is not started."]))
        #expect(!BrewRefusal.unableToStop([String]()))
    }

    @Test func refusedStopNeedsTheStopOrRestartSubcommand() {
        let lines = [Self.unableToStop]
        #expect(BrewRefusal.refusedServiceStop(arguments: ["services", "stop", "--", "postgresql@18"], exitCode: 0, lines: lines))
        #expect(BrewRefusal.refusedServiceStop(arguments: ["services", "restart", "--", "postgresql@18"], exitCode: 0, lines: lines))
        // a34-stop-eperm: a later `stop` token is not the subcommand.
        #expect(!BrewRefusal.refusedServiceStop(arguments: ["services", "start", "--", "stop"], exitCode: 0, lines: lines))
        #expect(!BrewRefusal.refusedServiceStop(arguments: ["services", "stop", "--", "postgresql@18"], exitCode: 1, lines: lines))
        #expect(!BrewRefusal.refusedServiceStop(arguments: ["pin", "stop"], exitCode: 0, lines: lines))
        #expect(!BrewRefusal.refusedServiceStop(arguments: ["services"], exitCode: 0, lines: lines))
    }

    @Test func refusedStopWithEpermIsNotAWritePermissionError() {
        let lines = [Self.unableToStop, Self.eperm]
        let kind = BrewFailure.classify(lines)
        #expect(kind != .permissions)
        // A real write failure is still permissions.
        #expect(BrewFailure.classify(["Error: Operation not permitted @ dir_s_mkdir - /usr/local/Cellar/x"]) == .permissions)
    }
}
