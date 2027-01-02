/// The places of the app on the iPhone: those of the bar at the bottom at first, in its order, then the others
/// (docs/09). The rail of the iPad takes its items from them. Favorites, Recent, Tags, Views and Search have no screen of
/// their own on the iPhone: they open Notes with their section (``NotesSection``).
public enum AppPlace: Hashable, CaseIterable, Sendable {
    case home
    case today
    case notes
    case tasks
    case journals
    case favorites
    case search
    case recent
    case tags
    case views

    /// The places that are not in the bar at first: the strip of Notes has them (``NotesSection``).
    public static let outsideBar: [AppPlace] = [.favorites, .search, .recent, .tags, .views]

    /// The places of the bar: Home only with a home page that can be opened, Today only with daily notes on.
    public static func shown(hasHomePage: Bool, dailyNotes: Bool) -> [AppPlace] {
        allCases.filter { !outsideBar.contains($0) }.filter {
            switch $0 {
            case .home: hasHomePage
            case .today: dailyNotes
            default: true
            }
        }
    }

    /// The place to show when the home page or the daily notes are turned off: Notes instead of a place that is gone.
    public func available(hasHomePage: Bool, dailyNotes: Bool) -> AppPlace {
        isOffered(hasHomePage: hasHomePage, dailyNotes: dailyNotes) ? self : .notes
    }

    /// The places that More lists: those the vault has that are neither in `bar` nor in the strip of Notes. So no place
    /// gets lost, whatever is in the bar; without Notes in it Notes is here.
    public static func more(bar: [AppPlace], hasHomePage: Bool, dailyNotes: Bool) -> [AppPlace] {
        allCases.filter {
            !bar.contains($0) && NotesSection(place: $0) == nil
                && $0.isOffered(hasHomePage: hasHomePage, dailyNotes: dailyNotes)
        }
    }

    /// Whether the vault has the place at all, in the bar or somewhere else.
    public func isOffered(hasHomePage: Bool, dailyNotes: Bool) -> Bool {
        switch self {
        case .home: hasHomePage
        case .today: dailyNotes
        case .notes, .tasks, .journals, .favorites, .search, .recent, .tags, .views: true
        }
    }

    /// The name of the place in the stored choice of the bottom bar (``PhoneBarChoice``).
    public var key: String {
        switch self {
        case .home: "home"
        case .today: "today"
        case .notes: "notes"
        case .tasks: "tasks"
        case .journals: "journals"
        case .favorites: "favorites"
        case .search: "search"
        case .recent: "recent"
        case .tags: "tags"
        case .views: "views"
        }
    }

    public init?(key: String) {
        guard let place = Self.allCases.first(where: { $0.key == key }) else { return nil }
        self = place
    }

    /// What a scene keeps of the place: only Search and Tags come back after a restart (docs/09).
    public var stored: String {
        switch self {
        case .search: "search"
        case .tags: "tags"
        case .home, .today, .notes, .tasks, .journals, .favorites, .recent, .views: ""
        }
    }

    public init?(stored: String) {
        guard let place = Self.allCases.first(where: { !stored.isEmpty && $0.stored == stored }) else { return nil }
        self = place
    }

    /// The button of the quick capture that the top bar of the first screen of the place has: only what belongs to
    /// the place.
    public var capture: PlaceCapture? {
        switch self {
        case .notes: .newNote
        case .tasks: .newTask
        case .home, .today, .journals, .favorites, .search, .recent, .tags, .views: nil
        }
    }
}

/// The places of the iPhone that were visited: they stay alive, so each keeps its state while another is on screen.
public struct PlaceVisits: Equatable, Sendable {
    public private(set) var visited: Set<AppPlace> = [.notes]
    /// How often each place was asked back to its first screen.
    public private(set) var returns: [AppPlace: Int] = [:]

    public init() {}

    public mutating func visit(_ place: AppPlace) { visited.insert(place) }

    /// A tap on a place in the bar or in More. `false`: it is another place than `active`, which is to be shown
    /// as it was left. `true`: it is on screen already and goes back to its first screen.
    public mutating func choose(_ place: AppPlace, active: AppPlace) -> Bool {
        visit(place)
        guard place == active else { return false }
        returns[place, default: 0] += 1
        return true
    }
}

public enum PlaceCapture: Hashable, Sendable {
    /// A tap makes a note, a long press offers the other captures.
    case newNote
    case newTask
}

/// What More says about the synchronization of the vault.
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

    /// Something is wrong or waits for the person: More has a dot.
    public var needsAttention: Bool {
        switch self {
        case .needsDecision, .failed, .conflicts, .incomplete: true
        case .off, .synced, .syncing: false
        }
    }
}
