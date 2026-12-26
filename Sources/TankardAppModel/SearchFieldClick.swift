import AppKit

/// The first click on a result after typing in the toolbar's search field.
/// The field keeps the keyboard focus, so AppKit would use the click to end
/// the typing and select nothing: the list takes the focus before the click
/// reaches it.
public enum SearchFieldClick {
    /// Gives `list` the focus when `event` is a click on it while a search
    /// field is being edited. Called before the window handles the click.
    ///
    /// Ending the editing leaves SwiftUI with an update of the list to do,
    /// and that update still carries the selection from before the click. On
    /// macOS 15 it ran in the middle of the click, right after the row was
    /// selected, and deselected it again. It is done here, first.
    @MainActor
    @discardableResult
    public static func moveFocus(to list: NSView, for event: NSEvent) -> Bool {
        guard let w = list.window, event.window === w, !list.isHiddenOrHasHiddenAncestor,
              let editor = w.firstResponder as? NSTextView, editor.isFieldEditor,
              editor.delegate is NSSearchField,
              let hit = w.contentView?.superview?.hitTest(event.locationInWindow) ?? w.contentView?.hitTest(event.locationInWindow),
              hit === list || hit.isDescendant(of: list) else { return false }
        w.makeFirstResponder(list)
        w.layoutIfNeeded()
        return true
    }
}
