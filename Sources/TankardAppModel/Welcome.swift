import Foundation
import TankardCore

/// What kind of Mac this is, for the welcome screen's install options.
public struct MacHardware: Sendable, Equatable {
    /// `uname -m`: "x86_64" or "arm64" (x86_64 under Rosetta too).
    public var machine: String
    /// sysctl.proc_translated == 1: this process runs under Rosetta.
    public var translated: Bool
    /// hw.optional.arm64 == 1: the CPU is Apple silicon (also seen under Rosetta).
    public var arm64Capable: Bool

    /// `sysctl machdep.cpu.features` as a set of upper-case flags ("SSE4.2",
    /// "AES", ...). nil = unknown (the sysctl could not be read): then the
    /// Intelbrew installer, which makes the same check, has the last word.
    public var cpuFeatures: Set<String>?

    public init(machine: String, translated: Bool, arm64Capable: Bool, cpuFeatures: Set<String>? = nil) {
        self.machine = machine
        self.translated = translated
        self.arm64Capable = arm64Capable
        self.cpuFeatures = cpuFeatures
    }

    /// The CPU features Intelbrew's bottles need (they are built for
    /// -march=westmere). The same list, in the same order, as the CPU gate
    /// in intelbrew's install.sh. Core 2 / Penryn / Nehalem lack AES and
    /// PCLMULQDQ; some Core i3 models lack AES-NI.
    public static let intelbrewRequiredFeatures = ["SSE4.2", "POPCNT", "AES", "PCLMULQDQ"]

    /// The required features this CPU lacks. Empty when they are all there
    /// or when the features are unknown.
    public var missingIntelbrewFeatures: [String] {
        guard let cpuFeatures else { return [] }
        return Self.intelbrewRequiredFeatures.filter { !cpuFeatures.contains($0) }
    }

    /// Intel, and not known to lack a feature Intelbrew's bottles need.
    public var canRunIntelbrew: Bool { isIntel && missingIntelbrewFeatures.isEmpty }

    /// A real Intel Mac: x86_64, not translated, and no arm64 CPU.
    public var isIntel: Bool { machine == "x86_64" && !translated && !arm64Capable }

    public static let intel = MacHardware(machine: "x86_64", translated: false, arm64Capable: false)
    public static let appleSilicon = MacHardware(machine: "arm64", translated: false, arm64Capable: true)

    public static func current() -> MacHardware {
        var u = utsname()
        uname(&u)
        let machine = withUnsafeBytes(of: &u.machine) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
        return MacHardware(machine: machine, translated: sysctlInt("sysctl.proc_translated") == 1,
                           arm64Capable: sysctlInt("hw.optional.arm64") == 1,
                           cpuFeatures: sysctlString("machdep.cpu.features").map(parseFeatures))
    }

    /// "FPU VME SSE4.2 ..." as a set of upper-case flags.
    public static func parseFeatures(_ text: String) -> Set<String> {
        Set(text.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" }).map { $0.uppercased() })
    }

    static func sysctlString(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
        return String(cString: buffer)
    }

    static func sysctlInt(_ name: String) -> Int32? {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
        return value
    }
}

/// A Homebrew installer the welcome screen offers. Installers ask for the
/// admin password and wait for Return, so they run in Terminal, never in
/// the app.
public enum HomebrewInstaller: String, Sendable, CaseIterable, Identifiable {
    case intelbrew
    case homebrew

    public var id: String { rawValue }

    /// The one-liners, verbatim from d4rkwyng/intelbrew's README and
    /// Homebrew/install's README.
    public var command: String {
        switch self {
        case .intelbrew:
            return #"/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/d4rkwyng/intelbrew/main/install.sh)""#
        case .homebrew:
            return #"/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)""#
        }
    }

    public var title: String {
        switch self {
        case .intelbrew: return String(localized: "Install Intelbrew (recommended for Intel Macs)")
        case .homebrew: return String(localized: "Install standard Homebrew")
        }
    }

    public var detail: String {
        switch self {
        case .intelbrew:
            return String(localized: "Homebrew no longer makes bottles (prebuilt packages) for Intel Macs, so standard Homebrew compiles most packages from source here, which is slow. Intelbrew is Homebrew with Intel bottles.")
        case .homebrew:
            return String(localized: "The official installer from brew.sh.")
        }
    }

    /// Intel Macs: Intelbrew first, standard Homebrew second. Apple silicon,
    /// and Intel CPUs Intelbrew's installer would refuse: Homebrew only.
    public static func options(for hw: MacHardware) -> [HomebrewInstaller] {
        hw.canRunIntelbrew ? [.intelbrew, .homebrew] : [.homebrew]
    }

    /// One line for the welcome screen when this is an Intel Mac that gets
    /// no Intelbrew option; nil otherwise.
    public static func intelbrewUnavailableReason(for hw: MacHardware) -> String? {
        let missing = hw.isIntel ? hw.missingIntelbrewFeatures : []
        guard !missing.isEmpty else { return nil }
        let list = missing.joined(separator: ", ")
        return String(localized: "Intelbrew isn't offered: this CPU lacks \(list), which its bottles need (Westmere or newer).")
    }

    /// Next to the script, in its private folder: the script's process.
    static let pidFileName = "pid"

    /// The `.command` file opened in Terminal: the one-liner, then a note.
    public var script: String {
        """
        #!/bin/bash
        # Written by Tankard. Runs the \(self == .intelbrew ? "Intelbrew" : "Homebrew") installer in Terminal.
        # Tankard waits for as long as this process runs.
        echo $$ > "${0%/*}/\(Self.pidFileName)"
        \(command)
        echo
        echo "You can go back to Tankard now. It continues by itself when Homebrew is ready."

        """
    }

    /// Writes the script to `tankard-install-<id>.command` in a new 0700
    /// folder in `directory`, mode 0700, and returns its URL (0.8.8, security
    /// review #10: TerminalScript's unique, exclusively created file).
    public func writeScript(in directory: URL = FileManager.default.temporaryDirectory) throws -> URL {
        try TerminalScript.writeUnique(script, fileName: "tankard-install-\(rawValue).command", in: directory)
    }
}

/// Whether there is a working brew to talk to.
public enum HomebrewState: Equatable, Sendable {
    /// Not checked yet (first launch, before brew has answered).
    case checking
    case ready
    /// No brew at the standard locations (or TANKARD_BREW).
    case missing(searched: [String])
    /// Another account's Homebrew that this account can't open. Never
    /// offered an installer.
    case otherAccount(LockedHomebrew)
    /// The installer has put brew in place and is still working.
    case installing
    /// brew is there but doesn't run: what it printed.
    case broken(path: String, detail: String)

    public var needsWelcome: Bool {
        switch self {
        case .missing, .otherAccount, .installing, .broken: return true
        default: return false
        }
    }
}
