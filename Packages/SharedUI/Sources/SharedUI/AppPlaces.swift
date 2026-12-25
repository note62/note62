/// The places of the app on the iPhone (and later the rail of the iPad), in the order of the bar (docs/09).
public enum AppPlace: Hashable, CaseIterable, Sendable {
    case home
    case today
    case notes
    case tasks
    case tags
    case search

    /// The places on offer: Home only with a home page that can be opened, Today only with daily notes on.
    public static func shown(hasHomePage: Bool, dailyNotes: Bool) -> [AppPlace] {
        allCases.filter {
            switch $0 {
            case .home: hasHomePage
            case .today: dailyNotes
            default: true
            }
        }
    }

    /// The button of the quick capture that the top bar of the first screen of the place has: only what belongs to
    /// the place.
    public var capture: PlaceCapture? {
        switch self {
        case .notes: .newNote
        case .tasks: .newTask
        case .home, .today, .tags, .search: nil
        }
    }
}

public enum PlaceCapture: Hashable, Sendable {
    /// A tap makes a note, a long press offers the other captures.
    case newNote
    case newTask
}
