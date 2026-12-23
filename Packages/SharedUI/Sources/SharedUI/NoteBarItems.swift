/// Which items the bar of the note has on the iPhone and iPad (docs/09).
public struct NoteBarItems: Equatable, Sendable {
    public enum ModeControl: Equatable, Sendable {
        case none
        /// The segmented picker of the wide window.
        case picker
        /// One button that goes to the other mode (editor or preview).
        case toggle(ViewMode)
    }

    public var modeControl: ModeControl
    /// The agent is the first item of the note menu; otherwise it is a button of its own.
    public var agentIsInMenu: Bool
    public var showsNoteMenu: Bool

    /// - Parameters:
    ///   - hasNote: A note is open.
    ///   - offersNoteMenu: The open note has actions for its menu.
    ///   - isNarrow: The phone or a narrow window.
    ///   - modes: The modes on offer; a phone wide enough for side by side keeps the picker.
    ///   - shown: The mode on screen.
    public init(hasNote: Bool, offersNoteMenu: Bool, isNarrow: Bool, modes: [ViewMode], shown: ViewMode) {
        let isCompact = isNarrow && !modes.contains(.split)
        if !hasNote {
            modeControl = .none
        } else if isCompact {
            modeControl = .toggle(shown == .preview ? .editor : .preview)
        } else {
            modeControl = .picker
        }
        showsNoteMenu = hasNote && offersNoteMenu
        agentIsInMenu = isCompact && showsNoteMenu
    }
}
