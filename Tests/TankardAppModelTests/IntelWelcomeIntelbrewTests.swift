import Foundation
import Testing
import TankardCore
@testable import TankardAppModel

/// The welcome screen for people on Intel Macs who have no Homebrew: does
/// Tankard offer Intelbrew first, only where Intelbrew's installer would run,
/// and write the right Terminal script. Hardware and the brew locator are
/// fakes; nothing reads this Mac's CPU, its Homebrew, or its home folder.
@MainActor
struct IntelWelcomeIntelbrewTests {
    /// `machdep.cpu.features` of a Westmere-or-newer Intel Mac (abridged).
    static let westmere: Set<String> = MacHardware.parseFeatures(
        "FPU VME DE PSE TSC MSR PAE MCE CX8 APIC SEP MTRR PGE MCA CMOV PAT PSE36 CLFSH MMX FXSR SSE SSE2 SS HTT SSE3 PCLMULQDQ SSSE3 CX16 SSE4.1 SSE4.2 POPCNT AES")
    static func intel(_ features: Set<String>?) -> MacHardware {
        MacHardware(machine: "x86_64", translated: false, arm64Capable: false, cpuFeatures: features)
    }

    /// The intelbrew README's one-liner, written out here on purpose: a change
    /// to Tankard's copy has to be a change to this test too.
    static let documentedOneLiner = #"/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/d4rkwyng/intelbrew/main/install.sh)""#

    /// A store with no brew anywhere until `found` is switched on: the faked
    /// locator then returns the brew on its next call. (Not "on call N": the
    /// store may also look when its window activates, so the count of looks
    /// before the switch is not fixed.)
    func noBrewStore(_ hw: MacHardware, found: Switch = Switch()) -> (AppStore, CallCounter) {
        let log = CallLog()
        let client = makeClient(FakeInfoRunner(log: log, info: demoIntelInfo()))
        let calls = CallCounter()
        let deps = AppStore.Dependencies(
            makeClient: {
                _ = calls.next()
                guard found.isOn else {
                    throw BrewClientError.brewNotFound(searched: BrewInstallation.candidates)
                }
                return client
            },
            streamRunner: FakeStreamRunner(log: log) { _, _ in 0 }, cache: nil, logURL: nil, hardware: hw)
        return (AppStore(deps: deps), calls)
    }

    @Test func intelWithNoBrewShowsWelcomeWithIntelbrewFirstAndHomebrewSecond() async throws {
        let (store, _) = noBrewStore(Self.intel(Self.westmere))
        await store.start()
        #expect(store.homebrewState.needsWelcome)
        #expect(store.report == nil)
        let options = HomebrewInstaller.options(for: store.deps.hardware)
        #expect(options == [.intelbrew, .homebrew])
        #expect(options.first == .intelbrew) // WelcomeView gives index 0 the prominent card
        #expect(HomebrewInstaller.intelbrewUnavailableReason(for: store.deps.hardware) == nil)
    }

    @Test func appleSiliconWithNoBrewShowsHomebrewOnly() async throws {
        let (store, _) = noBrewStore(.appleSilicon)
        await store.start()
        #expect(store.homebrewState.needsWelcome)
        let options = HomebrewInstaller.options(for: store.deps.hardware)
        #expect(options == [.homebrew])
        #expect(!options.contains(.intelbrew))
        #expect(HomebrewInstaller.intelbrewUnavailableReason(for: store.deps.hardware) == nil)
        // An Intel binary under Rosetta on Apple silicon is the same case.
        let rosetta = MacHardware(machine: "x86_64", translated: true, arm64Capable: true, cpuFeatures: nil)
        #expect(HomebrewInstaller.options(for: rosetta) == [.homebrew])
    }

    @Test func intelbrewScriptIsTheDocumentedOneLinerAndExecutable() throws {
        #expect(HomebrewInstaller.intelbrew.command == Self.documentedOneLiner)
        let base = try tempDir() // under the temp directory, never the home folder
        defer { try? FileManager.default.removeItem(at: base) }
        let url = try HomebrewInstaller.intelbrew.writeScript(in: base)
        #expect(url.standardizedFileURL.path.hasPrefix(base.standardizedFileURL.path + "/"))
        #expect(url.lastPathComponent == "tankard-install-intelbrew.command")
        let text = try String(contentsOf: url, encoding: .utf8)
        let lines = text.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        #expect(lines.first == "#!/bin/bash")
        // The one command in the file is the documented one-liner, byte for byte.
        let commands = lines.filter { !$0.hasPrefix("#") && !$0.hasPrefix("echo") }
        #expect(commands == [Self.documentedOneLiner])
        let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        #expect(mode.map { $0 & 0o100 != 0 } == true) // the user's execute bit
        #expect(mode == 0o700)
        #expect(FileManager.default.isExecutableFile(atPath: url.path))
        // It parses as shell (bash -n reads it, runs nothing).
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = ["-n", url.path]
        try p.run()
        p.waitUntilExit()
        #expect(p.terminationStatus == 0)
    }

    @Test func checkAgainMovesPastWelcomeOnceBrewAppears() async throws {
        let found = Switch()
        let (store, calls) = noBrewStore(Self.intel(Self.westmere), found: found)
        await store.start()
        #expect(calls.count >= 1)
        #expect(store.homebrewState == .missing(searched: BrewInstallation.candidates))
        await store.checkAgain() // still nothing
        #expect(store.homebrewState.needsWelcome)
        let before = calls.count
        found.set(true) // the installer finished: the locator now returns brew
        await store.checkAgain()
        #expect(calls.count > before)
        #expect(store.homebrewState == .ready)
        #expect(!store.homebrewState.needsWelcome)
        #expect(store.packages.count == 20)
    }

    @Test func intelCPUsWithoutWestmereFeaturesGetHomebrewOnly() {
        let core2 = MacHardware.parseFeatures("FPU VME SSE SSE2 SSE3 SSSE3 SSE4.1 CX16") // Penryn: no SSE4.2, POPCNT, AES, PCLMULQDQ
        let nehalem = MacHardware.parseFeatures("FPU SSE SSE2 SSE3 SSSE3 SSE4.1 SSE4.2 POPCNT") // no AES, PCLMULQDQ
        let i3NoAES = Self.westmere.subtracting(["AES"]) // Core i3 without AES-NI
        let noCLMUL = Self.westmere.subtracting(["PCLMULQDQ"])
        let cases: [(Set<String>, [String])] = [
            (core2, ["SSE4.2", "POPCNT", "AES", "PCLMULQDQ"]),
            (nehalem, ["AES", "PCLMULQDQ"]),
            (i3NoAES, ["AES"]),
            (noCLMUL, ["PCLMULQDQ"]),
        ]
        for (features, missing) in cases {
            let hw = Self.intel(features)
            #expect(hw.isIntel)
            #expect(hw.missingIntelbrewFeatures == missing)
            #expect(!hw.canRunIntelbrew)
            #expect(HomebrewInstaller.options(for: hw) == [.homebrew])
            let reason = HomebrewInstaller.intelbrewUnavailableReason(for: hw)
            #expect(reason?.contains(missing.joined(separator: ", ")) == true)
            #expect(reason?.contains("\n") == false) // one line
        }
        // A Westmere-or-newer CPU, and one with extra flags, keeps Intelbrew.
        #expect(HomebrewInstaller.options(for: Self.intel(Self.westmere)) == [.intelbrew, .homebrew])
        #expect(HomebrewInstaller.options(for: Self.intel(Self.westmere.union(["AVX1.0", "RDRAND"]))) == [.intelbrew, .homebrew])
    }

    @Test func unreadableCPUFeaturesStillOfferIntelbrew() {
        // The sysctl could not be read: Tankard does not guess, and
        // Intelbrew's own installer makes the same check before it changes anything.
        let hw = Self.intel(nil)
        #expect(hw.missingIntelbrewFeatures.isEmpty)
        #expect(HomebrewInstaller.options(for: hw) == [.intelbrew, .homebrew])
        #expect(HomebrewInstaller.intelbrewUnavailableReason(for: hw) == nil)
        #expect(HomebrewInstaller.options(for: .intel) == [.intelbrew, .homebrew]) // the demo preset
        // Apple silicon never gets a reason line, whatever the feature list says.
        let arm = MacHardware(machine: "arm64", translated: false, arm64Capable: true, cpuFeatures: [])
        #expect(HomebrewInstaller.intelbrewUnavailableReason(for: arm) == nil)
    }

    @Test func unsupportedIntelWithNoBrewShowsWelcomeWithHomebrewAndAReason() async throws {
        let core2 = Self.intel(MacHardware.parseFeatures("FPU SSE SSE2 SSE3 SSSE3 SSE4.1"))
        let (store, _) = noBrewStore(core2)
        await store.start()
        #expect(store.homebrewState.needsWelcome)
        #expect(HomebrewInstaller.options(for: store.deps.hardware) == [.homebrew])
        let reason = try #require(HomebrewInstaller.intelbrewUnavailableReason(for: store.deps.hardware))
        #expect(reason.contains("AES") && reason.contains("PCLMULQDQ"))
        // Check Again keeps showing it until brew appears.
        await store.checkAgain()
        #expect(store.homebrewState.needsWelcome)
    }

    @Test func parsedFeaturesAndRequiredListMatchInstallSh() {
        // install.sh: for feature in SSE4.2 POPCNT AES PCLMULQDQ
        #expect(MacHardware.intelbrewRequiredFeatures == ["SSE4.2", "POPCNT", "AES", "PCLMULQDQ"])
        #expect(MacHardware.parseFeatures("FPU  sse4.2\tAES\nPCLMULQDQ ") == ["FPU", "SSE4.2", "AES", "PCLMULQDQ"])
        #expect(MacHardware.parseFeatures("").isEmpty)
        // Whole-word match, as install.sh's `*" $feature "*`: SSE4.1 is not SSE4.2.
        #expect(Self.intel(["SSE4.1", "POPCNT", "AES", "PCLMULQDQ"]).missingIntelbrewFeatures == ["SSE4.2"])
    }
}

/// Counts calls to the faked brew locator.
final class CallCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    var count: Int { lock.withLock { n } }
    func next() -> Int { lock.withLock { n += 1; return n } }
}
