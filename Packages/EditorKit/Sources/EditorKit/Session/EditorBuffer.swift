import Foundation

/// The text of an editor as the session sees it. The platform text view implements it; tests use a string.
@MainActor
public protocol EditorBuffer: AnyObject {
    /// The whole current text.
    var text: String { get }
    /// Replaces a part of the text by program (a merged change from disk), not as an edit of the user: the
    /// selection moves with it and the session is not told about an edit.
    func replace(_ range: NSRange, with replacement: String)
    /// Replaces the whole text (a note was opened) and forgets the undo history.
    func load(_ text: String)
    /// Applies an edit as if the user typed it (undoable, the session hears about it through
    /// `EditorSession.userDidEdit()`), keeping the selection where it was. The default replaces the text
    /// without any of that; the text views override it.
    func applyUserEdit(_ edit: TextEdit)
    /// An edit the app makes on its own, not the user typing (a task changed from the preview). It goes through
    /// also when the view is read-only only because it is covered (`EditorConfiguration.isHidden`), but never
    /// when the note is read-only for real. Undoable like a user edit. The default is `applyUserEdit(_:)`.
    func applyAppEdit(_ edit: TextEdit)
    /// The same, but the selection becomes `edit.selection` (a command of the editor, such as accepting a
    /// suggestion). The default is `applyUserEdit(_:)`.
    func applyCommand(_ edit: TextEdit)
    /// Selects `range`, scrolls it into view and points it out. The default does nothing.
    func reveal(_ range: NSRange)
    /// Puts the cursor at `location` (no selection), scrolls it into view and gives the keyboard to the text. The
    /// default selects an empty range with `reveal(_:)`.
    func placeCaret(at location: Int)
    /// The same for a note that opens to be written in. The default is `placeCaret(at:)`; on the iPhone, where a
    /// jump in the text leaves the keyboard away, only this one brings it up.
    func beginWriting(at location: Int)
    /// The (fractional) 0-based source line at the top of the view; 0 by default.
    func topLine() -> Double
    /// Scrolls so that this (fractional) source line is at the top, without moving the caret. It is not reported
    /// back through `EditorSession.onScroll`. The default does nothing.
    func scroll(toTopLine line: Double)
    /// The states of the links (see `EditorSession.linkStateProvider`) may have changed: draw them again. The
    /// default does nothing.
    func linksDidChange()
    /// Opens the list of colors of the badge the caret is in (a badge was just inserted); the choice goes to
    /// ``EditorSession/recolorBadge(_:to:)``. The default does nothing.
    func showBadgeMenu(at location: Int)
    /// The selection of the view, for the commands that work on it; `nil` when the buffer has none.
    func currentSelection() -> NSRange?
    /// Marks the matches of the search of the note (an empty list removes the marks); `current` is the one the user
    /// is at. The marks are only drawn: the text and the undo history are not touched. The default does nothing.
    func showSearchMatches(_ ranges: [NSRange], current: NSRange?)
    /// Gives the keyboard back to the text (the search bar was closed). The default does nothing.
    func focusEditor()
    /// Shows the find panel of the system, with the row of the replacement when `replace` and it can replace.
    /// The default does nothing.
    func presentFindPanel(replace: Bool)
    /// Goes to the next or the previous match of the panel. The default does nothing.
    func findAgain(forward: Bool)
    func dismissFindPanel()
}

extension EditorBuffer {
    public func reveal(_ range: NSRange) {}

    public func placeCaret(at location: Int) {
        reveal(NSRange(location: location, length: 0))
    }

    public func beginWriting(at location: Int) {
        placeCaret(at: location)
    }

    public func topLine() -> Double { 0 }

    public func scroll(toTopLine line: Double) {}

    public func linksDidChange() {}

    public func showBadgeMenu(at location: Int) {}

    public func currentSelection() -> NSRange? { nil }

    public func showSearchMatches(_ ranges: [NSRange], current: NSRange?) {}

    public func focusEditor() {}

    public func presentFindPanel(replace: Bool) {}

    public func findAgain(forward: Bool) {}

    public func dismissFindPanel() {}

    public func applyCommand(_ edit: TextEdit) {
        applyUserEdit(edit)
    }

    public func applyAppEdit(_ edit: TextEdit) {
        applyUserEdit(edit)
    }

    public func applyUserEdit(_ edit: TextEdit) {
        replace(edit.range, with: edit.replacement)
    }
}
