import Darwin
import Foundation

// An uninstall that stopped partway. `brew uninstall --cask` first moves the
// app from Applications into the Caskroom and only later does what needs the
// administrator password. When that part fails (Cancel, a wrong password, a
// crash), the app is gone from Applications, Homebrew's folder has the real
// app instead of its link, and the cask is still recorded as installed. A
// plain uninstall then fails with "there is already an App at …".
//
// This only looks at the disk: it doesn't matter how the state came about.

/// One app of the cask that Homebrew holds instead of a link to it.
public struct HalfRemovedApp: Codable, Hashable, Sendable {
    /// Where brew puts it: "/opt/homebrew/Caskroom/foo/1.0/Foo.app". Its
    /// link to `target` belongs here.
    public var link: String
    /// Where the app is now: `link`, or `setAside` when Tankard moved it.
    public var kept: String
    /// "/Applications/Foo.app"
    public var target: String
    /// Something is at `target` (or that can't be told).
    public var occupied: Bool

    public init(link: String, kept: String, target: String, occupied: Bool) {
        self.link = link
        self.kept = kept
        self.target = target
        self.occupied = occupied
    }

    /// "Foo"
    public var name: String { ((target as NSString).lastPathComponent as NSString).deletingPathExtension }
    /// Where the app waits while Homebrew finishes: with it at `link`, a
    /// plain uninstall fails and a forced one deletes it before it asks for
    /// the password. In the version's own folder, which Homebrew removes
    /// when it is done.
    public var setAside: String {
        (link as NSString).deletingLastPathComponent + "/" + HalfRemovedCask.asideFolder + "/" + (link as NSString).lastPathComponent
    }
}

public struct HalfRemovedCask: Codable, Hashable, Sendable {
    public static let asideFolder = ".tankard-kept"
    public var version: String
    public var apps: [HalfRemovedApp]

    public init(version: String, apps: [HalfRemovedApp]) {
        self.version = version
        self.apps = apps
    }

    /// Nothing is in the way of putting them back or finishing.
    public var canRecover: Bool { !apps.contains(where: \.occupied) }

    /// nil: the cask isn't in that state, or its record can't be read.
    /// `appPaths`: where `brew info` says its apps go.
    public static func find(caskroom: String, token: String, appPaths: [String]) -> HalfRemovedCask? {
        guard !token.isEmpty, token != ".", token != "..", !token.contains("/") else { return nil }
        let folder = caskroom + "/" + token
        guard kind(folder) == .folder, let found = try? BrewGlob.expandLiteral(folder + "/.metadata", "*/*"),
              !found.unreadable,
              let record = found.matches.max(by: { ($0 as NSString).lastPathComponent < ($1 as NSString).lastPathComponent }) else { return nil }
        let version = ((record as NSString).deletingLastPathComponent as NSString).lastPathComponent
        let artifacts = object(folder + "/.metadata/INSTALL_RECEIPT.json")?["uninstall_artifacts"] as? [Any]
            ?? object(record + "/Casks/" + token + ".json")?["artifacts"] as? [Any] ?? []
        var apps: [HalfRemovedApp] = []
        for case let artifact as [String: Any] in artifacts {
            guard let app = artifact["app"] as? [Any], let source = app.first as? String, isPlain(source) else { continue }
            let renamed = app.dropFirst().compactMap { ($0 as? [String: Any])?["target"] as? String }.first
            let name = ((renamed ?? source) as NSString).lastPathComponent
            // The tap may call the app something else by now: then the folder
            // the others go to.
            guard let target = appPaths.first(where: { ($0 as NSString).lastPathComponent == name && $0.hasPrefix("/") })
                ?? appPaths.map({ ($0 as NSString).deletingLastPathComponent })
                    .first(where: { $0.hasPrefix("/") && $0.hasSuffix("/Applications") }).map({ $0 + "/" + name })
            else { continue }
            let link = folder + "/" + version + "/" + source
            var a = HalfRemovedApp(link: link, kept: link, target: target, occupied: false)
            if kind(link) != .folder {
                guard kind(link) == .nothing, kind(a.setAside) == .folder else { continue }
                a.kept = a.setAside
            }
            a.occupied = kind(target) != .nothing
            apps.append(a)
        }
        return apps.isEmpty ? nil : HalfRemovedCask(version: version, apps: apps)
    }

    enum Kind { case nothing, folder, other }

    /// Never through a link. What can't be read is not "nothing".
    static func kind(_ path: String) -> Kind {
        var st = stat()
        guard lstat(path, &st) == 0 else { return errno == ENOENT ? .nothing : .other }
        return st.st_mode & S_IFMT == S_IFDIR ? .folder : .other
    }

    private static func isPlain(_ source: String) -> Bool {
        source.lowercased().hasSuffix(".app") && !source.hasPrefix("/")
            && !source.split(separator: "/", omittingEmptySubsequences: false).contains { $0.isEmpty || $0 == "." || $0 == ".." }
    }

    private static func object(_ path: String) -> [String: Any]? {
        FileManager.default.contents(atPath: path).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }
}
