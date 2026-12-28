import Foundation
import Testing

// After Put Back on macOS 14, the Installed column kept Homebrew's version
// (0.87) for an app that is 0.86 on disk: the kept copies are read after the
// packages, and the table's cell closure didn't run again when they arrived. A
// cell view that reads the store in its own body does. A SwiftUI view can't be
// inspected from this target, so the wiring is checked in the view's source.

private let contentView = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("Sources/TankardApp/ContentView.swift")

struct PutBackInstalledColumnTests {
    @Test func theInstalledColumnReadsTheKeptCopiesInItsOwnView() throws {
        let src = try String(contentsOf: contentView, encoding: .utf8)
        let column = try #require(src.range(of: "TableColumn(\"Installed\""))
        let next = try #require(src.range(of: "TableColumn(\"Available\")", range: column.upperBound..<src.endIndex))
        let closure = src[column.upperBound..<next.lowerBound]
        #expect(closure.contains("InstalledVersionCell(store: store, package: p)"))
        #expect(!closure.contains("putBackCopy"), "read in the cell's own body, or the table misses the change")

        let cell = try #require(src.range(of: "struct InstalledVersionCell: View"))
        let end = try #require(src.range(of: "\n}\n", range: cell.upperBound..<src.endIndex))
        #expect(src[cell.upperBound..<end.lowerBound].contains("store.putBackCopy(package)"))
    }
}
