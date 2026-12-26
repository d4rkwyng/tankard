import Foundation

/// What `brew uninstall --cask` says it could not do. brew exits 0 after
/// each of these (cask/artifact/abstract_uninstall.rb), so the exit code
/// alone reads as a complete uninstall.
public struct UninstallWarnings: Equatable, Sendable {
    /// Login items by name. brew tries the app's path and then the names in
    /// the cask, each with a warning of its own: "/Applications/Foo.app" and
    /// "Foo" are one item here.
    public var loginItems: [String] = []
    /// Bundle ids of apps that didn't quit.
    public var stillOpen: [String] = []
    /// Files that could not be moved to the Trash.
    public var files: [String] = []
    /// Any other warning, as brew wrote it (its first line).
    public var other: [String] = []

    public init() {}
    public var isEmpty: Bool { self == UninstallWarnings() }

    public static func parse(_ lines: [String]) -> UninstallWarnings {
        var out = UninstallWarnings()
        var inFiles = false
        func add(_ s: String, to list: inout [String]) { if !s.isEmpty, !list.contains(s) { list.append(s) } }
        for line in lines {
            guard line.hasPrefix(mark) else {
                if inFiles, line.hasPrefix("/") { add(line, to: &out.files) } else { inFiles = false }
                continue
            }
            let text = line.dropFirst(mark.count).trimmingCharacters(in: .whitespaces)
            inFiles = text.hasPrefix("The following files could not be trashed")
            if inFiles { continue }
            if text.hasPrefix(loginItem), let end = text.range(of: " failed.", options: .backwards) {
                let name = String(text[text.index(text.startIndex, offsetBy: loginItem.count)..<end.lowerBound])
                add(name.hasPrefix("/") ? ((name as NSString).lastPathComponent as NSString).deletingPathExtension : name, to: &out.loginItems)
            } else if text.hasPrefix(app), let end = text.range(of: "' did not quit.") {
                add(String(text[text.index(text.startIndex, offsetBy: app.count)..<end.lowerBound]), to: &out.stillOpen)
            } else if !text.contains("deprecated") {
                add(text, to: &out.other)
            }
        }
        return out
    }

    private static let mark = "Warning: ", loginItem = "Removal of login item ", app = "Application '"
}
