import Foundation
import Testing
@testable import TankardCore

// tank-astra-64 / a34-stop-eperm: a refused `brew services stop` can also
// print "Operation not permitted" from launchctl. That is not Homebrew
// failing to write its folders.
struct TankAstra64Tests {
    static let unableToStop = "Warning: Unable to stop `postgresql@18` (label: homebrew.mxcl.postgresql@18)"
    static let eperm = "launchctl bootout gui/501/homebrew.mxcl.postgresql@18: Operation not permitted"

    @Test func refusedStopWithEpermIsNotAWritePermissionError() {
        let lines = [Self.unableToStop, Self.eperm]
        let kind = BrewFailure.classify(lines)
        #expect(kind != .permissions)
        // A real write failure is still permissions.
        #expect(BrewFailure.classify(["Error: Operation not permitted @ dir_s_mkdir - /usr/local/Cellar/x"]) == .permissions)
    }
}
