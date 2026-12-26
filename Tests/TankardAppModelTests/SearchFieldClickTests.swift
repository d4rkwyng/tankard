import AppKit
import Testing
@testable import TankardAppModel

/// The first click on a search result (SearchFieldClick). On macOS 15 the
/// update SwiftUI still owed the table ran inside the click and put the old
/// selection back.
@MainActor
@Suite struct SearchFieldClickTests {
    /// Stands in for SwiftUI's hosting view: when the search field's editing
    /// ends it owes the table an update, done at the next layout, with the
    /// selection it knew then.
    final class Host: NSView {
        let field = NSSearchField(frame: NSRect(x: 0, y: 160, width: 200, height: 24))
        let list = List(frame: NSRect(x: 0, y: 0, width: 200, height: 150))
        var owed: Int??
        nonisolated(unsafe) var observer: NSObjectProtocol?

        func build() {
            addSubview(field)
            addSubview(list)
            observer = NotificationCenter.default.addObserver(forName: NSControl.textDidEndEditingNotification, object: field, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.owed = .some(self.list.selected)
                    self.needsLayout = true
                }
            }
        }

        override func layout() {
            super.layout()
            if let selection = owed { list.selected = selection }
            owed = nil
        }

        deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }
    }

    /// Selects on mouse down, and lays out during it as NSTableView does.
    final class List: NSView {
        var selected: Int?
        override var acceptsFirstResponder: Bool { true }
        override func mouseDown(with event: NSEvent) {
            selected = 0
            window?.layoutIfNeeded()
        }
    }

    private func make() -> (NSWindow, Host) {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        let host = Host(frame: NSRect(x: 0, y: 0, width: 200, height: 200))
        w.contentView = host
        host.build()
        w.layoutIfNeeded()
        return (w, host)
    }

    private func click(_ w: NSWindow, _ at: NSPoint) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: at, modifierFlags: [], timestamp: 0,
                                        windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }

    @Test func theFirstClickAfterTypingSelects() throws {
        let (w, host) = make()
        #expect(w.makeFirstResponder(host.field))
        #expect((w.firstResponder as? NSTextView)?.isFieldEditor == true)
        let e = try click(w, NSPoint(x: 50, y: 50))
        #expect(SearchFieldClick.moveFocus(to: host.list, for: e))
        #expect(w.firstResponder === host.list)
        host.list.mouseDown(with: e)
        #expect(host.list.selected == 0)
    }

    @Test func aClickElsewhereKeepsTheTyping() throws {
        let (w, host) = make()
        #expect(w.makeFirstResponder(host.field))
        #expect(!SearchFieldClick.moveFocus(to: host.list, for: try click(w, NSPoint(x: 50, y: 170))))
        #expect((w.firstResponder as? NSTextView)?.isFieldEditor == true)
    }

    @Test func nothingToDoWhenNoSearchIsBeingTyped() throws {
        let (w, host) = make()
        w.makeFirstResponder(nil)
        #expect(!SearchFieldClick.moveFocus(to: host.list, for: try click(w, NSPoint(x: 50, y: 50))))
        #expect(w.firstResponder === w)
    }
}
