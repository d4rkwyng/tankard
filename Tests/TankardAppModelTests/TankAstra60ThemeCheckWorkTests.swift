import Foundation
import Testing
@testable import TankardAppModel

// tank-astra-60: Scripts/theme-geometry-check.sh runs `rm -rf "$OUT"
// "$WORK/Tankard.app"` before it copies the app, and never checks that the
// app it was given is not that path. WORK = the folder that holds the input
// app deletes the input app.
private let packageRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

struct TankAstra60ThemeCheckWorkTests {
    @Test func theScriptDoesNotDeleteTheAppItWasGiven() throws {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("tankard-astra60-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: work) }
        let app = work.appendingPathComponent("Tankard.app")
        let macOS = app.appendingPathComponent("Contents/MacOS")
        try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
        let exe = macOS.appendingPathComponent("Tankard")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: exe)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: exe.path)
        // A made-up bundle id: never net.mindtricks.tankard.
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <plist version="1.0"><dict><key>CFBundleIdentifier</key><string>net.mindtricks.redtest.astra60</string></dict></plist>
        """
        try Data(plist.utf8).write(to: app.appendingPathComponent("Contents/Info.plist"))

        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        p.arguments = ["WORK=\(work.path)", "ALLOW_RUNNING=1", "/bin/bash",
                       packageRoot.appendingPathComponent("Scripts/theme-geometry-check.sh").path, app.path]
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        let exited = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in exited.signal() }
        try p.run()
        if exited.wait(timeout: .now() + 60) == .timedOut { p.terminate(); _ = exited.wait(timeout: .now() + 5) }
        #expect(FileManager.default.fileExists(atPath: exe.path), "the script removed the app it was given: \(app.path)")
    }
}
