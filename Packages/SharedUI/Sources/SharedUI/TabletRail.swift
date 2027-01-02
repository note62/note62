import CoreGraphics
import Foundation
import VaultKit

// The rail at the left edge of the iPad (docs/09, "iPad", #1229): its items, which of them is lit, its measures and
// the path of the folder in the bar of the note.

/// An item of the rail. The places of the top are those of the iPhone (``AppPlace``) and the saved views; Sync and
/// Settings are at the bottom.
public enum RailItem: String, CaseIterable, Sendable {
    case home
    case today
    case notes
    case tasks
    case journals
    case tags
    case search
    case favorites
    case recent
    case views
    case sync
    case settings

    /// The items of the top, in their order: Home only with a home page that can be opened, Today only with daily
    /// notes on.
    public static func places(hasHomePage: Bool, dailyNotes: Bool) -> [RailItem] {
        let shared = AppPlace.shown(hasHomePage: hasHomePage, dailyNotes: dailyNotes).filter { $0 != .favorites }
        return shared.map(RailItem.init) + [.journals, .tags, .search, .favorites, .recent, .views]
    }

    /// The items of the bottom: Sync only for a vault that can be synchronized.
    public static func bottom(hasSync: Bool) -> [RailItem] {
        hasSync ? [.sync, .settings] : [.settings]
    }

    public init(_ place: AppPlace) {
        switch place {
        case .home: self = .home
        case .today: self = .today
        case .notes: self = .notes
        case .tasks: self = .tasks
        case .journals: self = .journals
        case .tags: self = .tags
        case .search: self = .search
        case .favorites: self = .favorites
        case .recent: self = .recent
        }
    }

    /// What the item shows in the column beside the rail. `nil` for the items that open a note or a sheet and leave
    /// the column as it is.
    public var column: ContentSection? {
        switch self {
        case .notes: .notes
        case .tasks: .tasks
        case .journals: .journals
        case .tags: .tags
        case .search: .search
        case .favorites: .favorites
        case .recent: .recent
        case .views: .views
        case .home, .today, .sync, .settings: nil
        }
    }

    /// The accent color: the place of the column, and Home or Today while its note is on screen (as on the Mac,
    /// #1208).
    public func isLit(column shown: ContentSection, isHomeNoteShown: Bool, isTodaysNoteShown: Bool) -> Bool {
        switch self {
        case .home: isHomeNoteShown
        case .today: isTodaysNoteShown
        default: column == shown
        }
    }

    /// Whether the item is the place the column shows. Only this one has the mark of the theme (a tile or a stripe);
    /// Home and Today have the color alone, as on the Mac.
    public func isActive(column shown: ContentSection) -> Bool { column == shown }

    /// The short name under the icon; those the Mac has are its names (``RibbonItem``).
    public var label: String {
        switch self {
        case .home: RibbonItem.home.label
        case .today: RibbonItem.dailyNote.label
        case .notes: String(localized: "ribbon.label.notes", defaultValue: "Notes")
        case .tasks: RibbonItem.tasks.label
        case .journals: RibbonItem.journals.label
        case .tags: RibbonItem.tags.label
        case .search: RibbonItem.search.label
        case .favorites: RibbonItem.favorites.label
        case .recent: RibbonItem.recent.label
        case .views: RibbonItem.views.label
        case .sync: String(localized: "ribbon.label.sync", defaultValue: "Sync")
        case .settings: RibbonItem.settings.label
        }
    }

    /// The key of ``label`` in the string catalog of an app.
    public var labelKey: String {
        switch self {
        case .today: RibbonItem.dailyNote.labelKey
        default: "ribbon.label.\(rawValue)"
        }
    }
}

/// What the column beside the rail of the iPad shows.
public enum ContentSection: String, Hashable, Sendable {
    case notes
    case tasks
    case journals
    case tags
    case search
    case favorites
    case recent
    case views
}

/// The measures of the rail: a touch target of at least 44 pt in both looks.
public enum TabletRailMetrics {
    public static let labeledWidth: CGFloat = 68
    public static let iconWidth: CGFloat = 52
    public static let minItemHeight: CGFloat = 44

    public static func width(showsLabels: Bool) -> CGFloat { showsLabels ? labeledWidth : iconWidth }
}

/// Where the column beside the rail goes: beside the note in a window that is wide (landscape), over the note otherwise
/// (portrait), where a tap on its place slides it in.
public enum TabletColumnArrangement {
    public static let columnWidth: CGFloat = 300
    /// Below this the note would be too narrow beside the rail and the column.
    public static let besideMinWidth: CGFloat = 860

    public static func isBeside(width: CGFloat, height: CGFloat) -> Bool {
        width > height && width >= besideMinWidth
    }

    /// What a tap on an item of the rail does with a column over the note: a place shows it, the place on screen hides
    /// it again (as a tap beside it), and an item that opens a note or a sheet closes it. A tap on Tasks while its column
    /// shows anything else than Today (another view, the list of views) keeps the column and goes to Today (#1330).
    public static func isShown(
        afterChoosing item: RailItem, shown: Bool, section: ContentSection, tasks: TasksPlace = TasksPlace()
    ) -> Bool {
        guard let target = item.column else { return false }
        if item == .tasks && !tasks.showsToday { return true }
        return !shown || target != section
    }

    /// Whether the column is on screen: beside the note until the user hides it, over the note while it is shown.
    public static func isOnScreen(beside: Bool, shown: Bool, hidden: Bool) -> Bool {
        beside ? !hidden : shown
    }

    /// Whether the column stays hidden after a tap on an item of the rail: choosing a place brings a column beside
    /// the note back. A column over the note leaves the choice of the wide window alone.
    public static func staysHidden(afterChoosing item: RailItem, hidden: Bool, beside: Bool) -> Bool {
        hidden && !(beside && item.column != nil)
    }
}

/// A window of the iPad that gets narrow takes the layout of the iPhone, and back; the open note stays.
public enum TabletResize {
    /// The place of the narrow window: the open note is shown in Notes, otherwise the place of the column stays. The
    /// lists of the strip are in Notes (``NotesSection/init(column:)``).
    public static func place(for section: ContentSection, showsNote: Bool) -> AppPlace {
        if showsNote { return .notes }
        return switch section {
        case .tasks: .tasks
        case .journals: .journals
        case .tags: .tags
        case .search: .search
        case .notes, .favorites, .recent, .views: .notes
        }
    }

    /// What the column of the wide window shows: in Notes the list chosen in the strip. `nil` leaves it (Home and Today
    /// have no column).
    public static func section(for place: AppPlace, list: NotesSection) -> ContentSection? {
        place == .notes ? list.column : RailItem(place).column
    }
}

/// The path of the folder of a note as its bar shows it: `Projects / Garden`, nothing for a note outside folders.
public enum NoteFolderPath {
    public static func text(ofNoteAt path: String?) -> String {
        guard let path else { return "" }
        return VaultPath.parent(of: path).split(separator: "/").joined(separator: " / ")
    }
}
