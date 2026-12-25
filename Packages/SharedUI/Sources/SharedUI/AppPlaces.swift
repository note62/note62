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

    /// What the top bar of the first screen of the place has on the right: only what belongs to the place.
    public var barItems: [PlaceBarItem] {
        switch self {
        case .notes: [.sortNotes, .newNote]
        case .tasks: [.taskViews, .newTask]
        case .tags: [.sortTags]
        case .home, .today, .search: []
        }
    }
}

public enum PlaceBarItem: Hashable, Sendable {
    case sortNotes
    /// A tap makes a note, a long press offers the other captures.
    case newNote
    case newTask
    /// The board and the calendar of tasks.
    case taskViews
    case sortTags
}

/// What the menu says about the synchronization of the vault.
public enum MenuSyncState: Equatable, Sendable {
    case off
    case synced
    case syncing
    case needsDecision
    case failed
    case conflicts
    case incomplete

    /// The first synchronization waiting for the person wins over whatever the indicator says.
    public init(indicator: SyncIndicator, needsDecision: Bool) {
        if needsDecision {
            self = .needsDecision
            return
        }
        self =
            switch indicator {
            case .off: .off
            case .synced: .synced
            case .syncing: .syncing
            case .error: .failed
            case .conflicts: .conflicts
            case .incomplete: .incomplete
            }
    }

    /// Something is wrong or waits for the person: the menu button has a dot.
    public var needsAttention: Bool {
        switch self {
        case .needsDecision, .failed, .conflicts, .incomplete: true
        case .off, .synced, .syncing: false
        }
    }
}
