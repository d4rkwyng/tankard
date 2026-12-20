import Foundation
import Testing
import TankardCore
@testable import TankardAppModel

// tank-astra-64: Homebrew answers `brew services stop` / `restart` with
// `Warning: Unable to stop ...` and still exits 0. runQuick treated only a
// non-zero exit as failure, so History recorded succeeded and the Services
// pane showed no error. a34-stop-eperm: the subcommand is arguments[1],
// and "Operation not permitted" on that refusal is not a write error.
@MainActor
struct TankAstra64AppTests {
    static let list = Data("""
    [{"name":"postgresql@18","status":"started","user":"test","file":"/Users/test/Library/LaunchAgents/homebrew.mxcl.postgresql@18.plist","exit_code":0},
     {"name":"unbound","status":"started","user":"root","file":"/Library/LaunchDaemons/homebrew.mxcl.unbound.plist","exit_code":0},
     {"name":"php","status":"none","user":null,"file":"/usr/local/opt/php/homebrew.mxcl.php.plist","exit_code":null}]
    """.utf8)

    static let unableToStop = "Warning: Unable to stop `postgresql@18` (label: homebrew.mxcl.postgresql@18)\n"
    static let epermStop = unableToStop + "launchctl bootout gui/501/homebrew.mxcl.postgresql@18: Operation not permitted\n"

    func rig(output: String, code: Int32 = 0) async throws -> (AppStore, ServicesStore, CallLog) {
        let log = CallLog()
        let infoRunner = FakeServicesRunner(log: log, info: demoIntelInfo(), list: Self.list)
        let client = makeClient(infoRunner)
        let runner = FakeStreamRunner(log: log) { args, say in
            if args.first == "services", args.count >= 2, args[1] == "stop" || args[1] == "restart" {
                say(Data(output.utf8))
                return code
            }
            say(Data("==> Successfully started `x`\n".utf8))
            return 0
        }
        let store = AppStore(deps: AppStore.Dependencies(makeClient: { client }, streamRunner: runner, cache: nil, logURL: nil))
        await store.start()
        let services = try #require(store.openServices())
        return (store, services, log)
    }

    @Test func failedExitZeroReadsAsFailed() {
        let e = HistoryEntry(startedAt: Date(timeIntervalSince1970: 1_800_000_000), duration: 1,
                             command: "brew services stop -- postgresql@18",
                             arguments: ["services", "stop", "--", "postgresql@18"],
                             outcome: .failed, exitCode: 0)
        #expect(e.resultText == "failed")
        let nonzero = HistoryEntry(startedAt: Date(timeIntervalSince1970: 1_800_000_000), duration: 1,
                                   command: "brew pin xz", arguments: ["pin", "xz"],
                                   outcome: .failed, exitCode: 1)
        #expect(nonzero.resultText == "failed (exit 1)")
    }

    @Test func historyRecordsARefusedStopAsFailed() async throws {
        let recorder = HistoryRecorder()
        let got = Box<[HistoryEntry]>([])
        recorder.setSink { got.value.append($0) }
        let cmd = QueuedCommand(executable: "/x/brew", arguments: ["services", "stop", "--", "postgresql@18"],
                                environment: [:], display: "brew services stop -- postgresql@18")
        let id = UUID()
        recorder.observe(id, cmd, .started)
        recorder.observe(id, cmd, .output(Data(Self.unableToStop.utf8)))
        recorder.observe(id, cmd, .finished(exitCode: 0))
        #expect(await waitUntil { got.value.count == 1 })
        let e = try #require(got.value.first)
        #expect(e.outcome == .failed)
        #expect(e.exitCode == 0)
        #expect(e.resultText == "failed")
        #expect(e.canRetry)
        #expect(e.outputTail.contains { $0.contains("Unable to stop") })
    }

    @Test func historyRecordsARefusedRestartAsFailed() async throws {
        let recorder = HistoryRecorder()
        let got = Box<[HistoryEntry]>([])
        recorder.setSink { got.value.append($0) }
        let cmd = QueuedCommand(executable: "/x/brew", arguments: ["services", "restart", "--", "postgresql@18"],
                                environment: [:], display: "brew services restart -- postgresql@18")
        let id = UUID()
        recorder.observe(id, cmd, .started)
        recorder.observe(id, cmd, .output(Data(Self.unableToStop.utf8)))
        recorder.observe(id, cmd, .finished(exitCode: 0))
        #expect(await waitUntil { got.value.count == 1 })
        #expect(got.value[0].outcome == .failed)
        #expect(got.value[0].resultText == "failed")
        #expect(got.value[0].canRetry)
    }

    @Test func aSuccessfulStopIsStillSucceeded() async throws {
        let recorder = HistoryRecorder()
        let got = Box<[HistoryEntry]>([])
        recorder.setSink { got.value.append($0) }
        let cmd = QueuedCommand(executable: "/x/brew", arguments: ["services", "stop", "--", "postgresql@18"],
                                environment: [:], display: "brew services stop -- postgresql@18")
        let id = UUID()
        recorder.observe(id, cmd, .started)
        recorder.observe(id, cmd, .output(Data("==> Successfully stopped `postgresql@18` (label: homebrew.mxcl.postgresql@18)\n".utf8)))
        recorder.observe(id, cmd, .finished(exitCode: 0))
        #expect(await waitUntil { got.value.count == 1 })
        #expect(got.value[0].outcome == .succeeded)
        #expect(got.value[0].resultText == "succeeded")
    }

    @Test func startWithAStopTokenIsNotARefusedStop() async throws {
        let recorder = HistoryRecorder()
        let got = Box<[HistoryEntry]>([])
        recorder.setSink { got.value.append($0) }
        // a34-stop-eperm: `stop` is the service name, not the subcommand.
        let cmd = QueuedCommand(executable: "/x/brew", arguments: ["services", "start", "--", "stop"],
                                environment: [:], display: "brew services start -- stop")
        let id = UUID()
        recorder.observe(id, cmd, .started)
        recorder.observe(id, cmd, .output(Data(Self.unableToStop.utf8)))
        recorder.observe(id, cmd, .finished(exitCode: 0))
        #expect(await waitUntil { got.value.count == 1 })
        #expect(got.value[0].outcome == .succeeded)
    }

    @Test func refusedStopWithEpermIsNotAPermissionsFailure() async throws {
        let recorder = HistoryRecorder()
        let got = Box<[HistoryEntry]>([])
        recorder.setSink { got.value.append($0) }
        let cmd = QueuedCommand(executable: "/x/brew", arguments: ["services", "stop", "--", "postgresql@18"],
                                environment: [:], display: "brew services stop -- postgresql@18")
        let id = UUID()
        recorder.observe(id, cmd, .started)
        recorder.observe(id, cmd, .output(Data(Self.epermStop.utf8)))
        recorder.observe(id, cmd, .finished(exitCode: 0))
        #expect(await waitUntil { got.value.count == 1 })
        let e = try #require(got.value.first)
        #expect(e.outcome == .failed)
        #expect(e.failureKind != .permissions)
        #expect(e.resultText == "failed")
    }

    @Test func runQuickTreatsARefusedStopAsFailed() async throws {
        let (store, _, _) = try await rig(output: Self.unableToStop)
        let refused = await store.runQuick(["services", "stop", "--", "postgresql@18"])
        let stop = try #require(refused)
        #expect(stop.exitCode == 0)
        #expect(stop.failed)
        let started = await store.runQuick(["services", "start", "--", "stop"])
        let start = try #require(started)
        #expect(start.exitCode == 0)
        #expect(!start.failed)
    }

    @Test func servicesStoreShowsTheRefusedStopAndHistoryCanRetry() async throws {
        let (store, services, _) = try await rig(output: Self.unableToStop)
        await services.load()
        let pg = try #require(services.services.first { $0.name == "postgresql@18" })
        services.selection = pg.id
        await services.perform(.stop, on: pg, store: store)
        let err = try #require(services.actionError)
        #expect(err.title.contains("postgresql@18"))
        #expect(err.detail.contains("Unable to stop"))
        #expect(await waitUntil { store.history.entries.contains { $0.arguments.starts(with: ["services", "stop"]) } })
        let entry = try #require(store.history.entries.first { $0.arguments.starts(with: ["services", "stop"]) })
        #expect(entry.outcome == .failed)
        #expect(entry.resultText == "failed")
        #expect(entry.canRetry)
    }

    @Test func servicesStoreDoesNotCallAnEpermStopAWriteError() async throws {
        let (store, services, _) = try await rig(output: Self.epermStop)
        await services.load()
        let pg = try #require(services.services.first { $0.name == "postgresql@18" })
        services.selection = pg.id
        await services.perform(.stop, on: pg, store: store)
        let err = try #require(services.actionError)
        #expect(err.title != "Stop postgresql@18: \(BrewFailureKind.permissions.title)")
        #expect(!err.title.contains(BrewFailureKind.permissions.title))
        #expect(err.detail.contains("Unable to stop") || err.detail.contains("Operation not permitted"))
        #expect(await waitUntil { store.history.entries.contains { $0.outcome == .failed } })
        let entry = try #require(store.history.entries.first { $0.outcome == .failed })
        #expect(entry.failureKind != .permissions)
    }
}
