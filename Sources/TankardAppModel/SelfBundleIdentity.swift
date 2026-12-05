import Darwin
import Foundation

/// 0.9.11: has the running Tankard been replaced on disk since it started?
///
/// When brew upgrades the tankard cask it copies the old bundle aside,
/// removes /Applications/Tankard.app and moves the new one in, while this
/// process keeps running the old code. From then on Tankard's password
/// helper refuses every sudo: it checks the running Tankard's signature
/// (SecCodeCopyGuestWithAttributes / SecCodeCheckValidity), which then fails
/// (-67049 or -67034: the code on disk no longer matches what is running),
/// so the Team ID can't be verified (AskpassGate). That refusal is correct and
/// stays; Tankard only has to know beforehand, so it holds such steps and
/// says to relaunch instead of letting brew fail with "no password was
/// provided".
///
/// The identity is the main executable's file (device and inode: a moved-in
/// bundle is a new file even at the same path) and the Info.plist versions,
/// read from disk once at launch and again before each step that needs the
/// password. Only stat and one small plist read: cheap, any thread. This
/// is advisory (it decides when Tankard does NOT ask); it never lets the
/// helper skip or relax its own check.
public struct SelfBundleIdentity: Equatable, Sendable {
    public var device: UInt64
    public var inode: UInt64
    public var bundleVersion: String?
    public var shortVersion: String?

    public init(device: UInt64, inode: UInt64, bundleVersion: String?, shortVersion: String?) {
        self.device = device
        self.inode = inode
        self.bundleVersion = bundleVersion
        self.shortVersion = shortVersion
    }

    /// The bundle as it is on disk now; nil when its executable or
    /// Info.plist can't be read (the bundle is gone, or half moved).
    public static func read(bundleURL: URL, executableName: String) -> SelfBundleIdentity? {
        let contents = bundleURL.appendingPathComponent("Contents")
        let exe = contents.appendingPathComponent("MacOS").appendingPathComponent(executableName).path
        var st = stat()
        guard stat(exe, &st) == 0 else { return nil }
        guard let data = FileManager.default.contents(atPath: contents.appendingPathComponent("Info.plist").path),
              let plist = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any] else {
            return nil
        }
        return SelfBundleIdentity(device: UInt64(bitPattern: Int64(st.st_dev)), inode: UInt64(st.st_ino),
                                  bundleVersion: plist["CFBundleVersion"] as? String,
                                  shortVersion: plist["CFBundleShortVersionString"] as? String)
    }

    /// Replaced: the bundle is unreadable now, its executable is another
    /// file, or its versions differ from launch.
    public static func replaced(launch: SelfBundleIdentity, now: SelfBundleIdentity?) -> Bool {
        guard let now else { return true }
        return now != launch
    }

    /// The live check for the running app: the identity read now (at
    /// launch), compared on each call with the disk. nil outside an .app
    /// bundle (`swift run`, tests) or when the bundle can't be read.
    public static func liveCheck(bundle: Bundle = .main) -> (@Sendable () -> Bool)? {
        let url = bundle.bundleURL
        guard url.pathExtension == "app",
              let name = bundle.object(forInfoDictionaryKey: "CFBundleExecutable") as? String,
              let launch = read(bundleURL: url, executableName: name) else { return nil }
        return { replaced(launch: launch, now: read(bundleURL: url, executableName: name)) }
    }
}
