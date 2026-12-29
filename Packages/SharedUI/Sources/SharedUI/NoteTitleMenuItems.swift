/// What a long press on the title of the open note offers on the iPhone and the iPad (docs/09).
public struct NoteTitleMenuItems: Equatable, Sendable {
    public enum Action: Equatable, Sendable {
        case rename, previousDay, nextDay
    }

    public let rename: Bool
    /// Previous Day and Next Day.
    public let days: Bool

    /// - Parameter showsPlaceName: the title is the name of a place (Home, Today), not of the note. Such a title offers
    ///   Rename only where it already holds the items of a daily note.
    public init(hasNote: Bool, isDaily: Bool, showsPlaceName: Bool) {
        days = isDaily
        rename = hasNote && (isDaily || !showsPlaceName)
    }

    public var isEmpty: Bool { !rename && !days }

    /// The items of the menu, which are the accessibility actions of the title too, in their order.
    public var actions: [Action] {
        (rename ? [.rename] : []) + (days ? [.previousDay, .nextDay] : [])
    }
}
