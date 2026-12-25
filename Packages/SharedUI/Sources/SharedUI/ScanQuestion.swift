/// Where a scanned document goes.
public enum ScanDestination: Equatable, Sendable {
    /// The end of today's daily note.
    case dailyNote
    /// A new note of the Inbox.
    case inbox
    /// The end of the note at the path.
    case note(String)
}

/// What the app asks once the pages of a scan are confirmed (docs/09).
public struct ScanQuestion: Equatable, Sendable {
    public enum Choice: Equatable, Sendable {
        case dailyNote
        case inbox
        case otherNote
    }

    public let choices: [Choice]
    /// The choice that is offered first and marked as the default.
    public let preferred: Choice
    /// Today's daily note is protected, so it takes no scan: the question says why it is missing.
    public let dailyNoteIsProtected: Bool

    /// - Parameter fromOutside: the scan was started outside the app (the menu of its icon); the default is then the
    ///   daily note, inside the app the Inbox.
    public init(fromOutside: Bool, dailyNotesEnabled: Bool, dailyNoteIsProtected: Bool) {
        let offersDaily = dailyNotesEnabled && !dailyNoteIsProtected
        choices = (offersDaily ? [.dailyNote] : []) + [.inbox, .otherNote]
        preferred = offersDaily && fromOutside ? .dailyNote : .inbox
        self.dailyNoteIsProtected = dailyNotesEnabled && dailyNoteIsProtected
    }
}
