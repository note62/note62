import Foundation

/// Where the window goes when something other than a tap opened a note (an intent, a result in Spotlight, a restored
/// window): the note has to be on the screen, whatever the phone showed before.
public struct OpenedNoteDestination: Equatable, Sendable {
    /// Select the Notes tab first (the phone has tabs; Tasks and Search keep their own lists).
    public var selectsNotesTab: Bool
    /// Show the note column (on a narrow window the columns are a stack).
    public var showsNote: Bool

    public static func destination(isPhone: Bool, notesTabSelected: Bool) -> OpenedNoteDestination {
        OpenedNoteDestination(selectsNotesTab: isPhone && !notesTabSelected, showsNote: true)
    }
}
