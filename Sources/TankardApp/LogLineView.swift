import AppKit
import SwiftUI
import TankardAppModel

/// 0.9.12: the "Full log saved to ..." line of the upgrade sheet and the
/// progress panel. Click opens the log; right-click offers Show in Finder,
/// Open Log and Copy Path. What each does, and which state the line is in,
/// is `LogLineActions`; this only draws it.
///
/// The file does not exist yet when the sheet first appears (the run creates
/// it at its first write), so existence is never judged once at draw time:
/// the line is re-evaluated every second, on hover and when `runActive`
/// changes, and every action checks the file again when it runs. The open
/// button is never `.disabled` (a disabled button swallows the click); it is
/// dimmed instead when there is nothing to open.
struct LogLineView: View {
    let url: URL?
    /// The run that writes the log is still going.
    var runActive: Bool = false
    // `State(...)`, not `@State`: the macro's plugin needs Xcode (see PackageTable).
    private let hoversState = State(initialValue: 0)

    private func actions() -> LogLineActions {
        LogLineActions(url: url, runActive: runActive, host: .init(
            fileExists: { FileManager.default.fileExists(atPath: $0.path) },
            open: { NSWorkspace.shared.open($0) },
            reveal: { NSWorkspace.shared.activateFileViewerSelecting([$0]) },
            copy: { s in
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(s, forType: .string)
            }))
    }

    var body: some View {
        if let url {
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                line(url)
            }
        } else {
            Text("Demo mode: no log file written")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }

    private func line(_ url: URL) -> some View {
        _ = hoversState.wrappedValue   // a hover re-evaluates the state
        let a = actions()
        let state = a.state
        let text = String(localized: "Full log saved to \(AppPaths.tilde(url))")
        return Button { actions().perform(.open) } label: {
            Text(text)
                .font(.system(size: 11))
                .underline()
                .lineLimit(1)
                .truncationMode(.middle)
                .opacity(state == .available ? 1 : 0.55)
        }
        .buttonStyle(.link)
        .help(a.tooltip ?? "")
        .onHover { _ in hoversState.wrappedValue &+= 1 }
        .contextMenu {
            Button("Show in Finder") { actions().perform(.showInFinder) }.disabled(!a.isEnabled(.showInFinder))
            Button("Open Log") { actions().perform(.open) }.disabled(!a.isEnabled(.open))
            Button("Copy Path") { actions().perform(.copyPath) }.disabled(!a.isEnabled(.copyPath))
        }
    }
}
