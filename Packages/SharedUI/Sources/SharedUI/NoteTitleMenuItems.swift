/// What the title menu of the open note offers on the iPhone and the iPad (docs/09).
public struct NoteTitleMenuItems: Equatable, Sendable {
    public let rename: Bool
    /// Previous Day and Next Day.
    public let days: Bool

    /// - Parameter showsPlaceName: the title is the name of a place (Home, Today), not of the note. Such a title offers
    ///   Rename only where it already holds the menu of a daily note.
    public init(hasNote: Bool, isDaily: Bool, showsPlaceName: Bool) {
        days = isDaily
        rename = hasNote && (isDaily || !showsPlaceName)
    }

    public var isEmpty: Bool { !rename && !days }
}
