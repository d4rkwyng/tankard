import AppKit
import SwiftUI
import TankardAppModel

/// 0.9.12: the "Full log saved to ..." line of the upgrade sheet and the
/// progress panel. Click opens the log; right-click offers Show in Finder,
/// Open Log and Copy Path. What each does is `LogLineActions`; this only draws it.
struct LogLineView: View {
    let url: URL?

    private var actions: LogLineActions {
        LogLineActions(url: url, host: .init(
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
            let a = actions
            let text = String(localized: "Full log saved to \(AppPaths.tilde(url))")
            Button { a.perform(.open) } label: {
                Text(text)
                    .font(.system(size: 11))
                    .underline()
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .buttonStyle(.link)
            .disabled(!a.isEnabled(.open))
            .help(a.fileExists ? String(localized: "Open the full log in its default app") : String(localized: "The log file is no longer there"))
            .contextMenu {
                Button("Show in Finder") { a.perform(.showInFinder) }.disabled(!a.isEnabled(.showInFinder))
                Button("Open Log") { a.perform(.open) }.disabled(!a.isEnabled(.open))
                Button("Copy Path") { a.perform(.copyPath) }.disabled(!a.isEnabled(.copyPath))
            }
        } else {
            Text("Demo mode: no log file written")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }
}
