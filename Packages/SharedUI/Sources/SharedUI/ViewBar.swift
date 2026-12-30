import Foundation
import IconKit
import TasksKit
import ViewsKit

/// The buttons of the bar above an open view (docs/09, docs/18).
public enum ViewBarSection: String, CaseIterable, Identifiable, Sendable {
    case filter
    case sort
    case group
    case properties

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .filter: String(localized: "Filter")
        case .sort: String(localized: "Sorting")
        case .group: String(localized: "Grouping")
        case .properties: String(localized: "Properties")
        }
    }

    public var symbol: AppIcon {
        switch self {
        case .filter: .filter
        case .sort: .sort
        case .group: .group
        case .properties: .bulletList
        }
    }
}

/// What a button of the bar says about the setting it opens, so that the bar shows what the view is set to.
public enum ViewBarActivity: Equatable, Sendable {
    case none
    /// The number of filters (the folder and every tag count as one).
    case count(Int)
    /// The setting itself: a sort, a property, a folder.
    case text(String)

    /// What the button adds to its title for VoiceOver; `nil` when it is off.
    public var spoken: String? {
        switch self {
        case .none: nil
        case .count(let count): CountText.number(count)
        case .text(let text): text
        }
    }
}

/// How much the bar says; the first level that fits is shown (#1566).
public enum ViewBarDetail: CaseIterable, Sendable {
    case everything
    /// The buttons of the sections are icons with a tooltip.
    case icons
    /// The state of saving is not shown either; Save says that there is something to save, and VoiceOver reads it.
    case iconsWithoutState
    /// Advanced and Save As… are in a menu, so that Save is whole (#1579).
    case menu

    public var showsTitles: Bool { self == .everything }
    public var showsState: Bool { self == .everything || self == .icons }
    public var showsActions: Bool { self != .menu }
}

public enum ViewBar {
    /// The tooltip of a button that is only an icon: its name and what it is set to.
    public static func tooltip(of section: ViewBarSection, activity: ViewBarActivity) -> String {
        activity.spoken.map { "\(section.title): \($0)" } ?? section.title
    }

    /// The buttons a layout has: every layout has a filter; the table has all four, a board has no properties (a
    /// card is its title), a calendar has no sorting or grouping, and its one property is the folder of the daily
    /// notes.
    public static func sections(for layout: ViewLayout) -> [ViewBarSection] {
        switch layout {
        case .table: [.filter, .sort, .group, .properties]
        case .kanban: [.filter, .sort, .group]
        case .calendar: [.filter, .properties]
        }
    }

    public static func activity(of section: ViewBarSection, in definition: ViewDefinition) -> ViewBarActivity {
        switch section {
        case .filter:
            let count =
                definition.filters.count + definition.source.tags.count
                + (definition.source.folder.map { $0.isEmpty ? 0 : 1 } ?? 0)
            return count == 0 ? .none : .count(count)
        case .sort:
            guard let first = definition.sort.first else { return .none }
            let more = definition.sort.count - 1
            let text = arrow(first) + (more > 0 ? " +\(more)" : "")
            return .text(text)
        case .group:
            switch definition.layout {
            case .table(let table): return table.group.map { .text(arrow($0)) } ?? .none
            case .kanban(let board): return .text(laneName(board.by))
            case .calendar: return .none
            }
        case .properties:
            switch definition.layout {
            case .table(let table): return table.columns.isEmpty ? .none : .count(table.columns.count)
            case .calendar(let calendar):
                guard let folder = calendar.dailyFolder, !folder.isEmpty else { return .none }
                return .text(folder)
            case .kanban: return .none
            }
        }
    }

    private static func arrow(_ sort: ViewSort) -> String {
        sort.column + (sort.direction == .ascending ? " ↑" : " ↓")
    }

    private static func laneName(_ grouping: KanbanGrouping) -> String {
        switch grouping {
        case .property(let name): name
        case .state: String(localized: "State")
        case .tag: String(localized: "Tag")
        }
    }
}

/// The names of the kinds of views: the tab, the header and the menu of a new view use the same one.
public enum ViewTypeName {
    public static func name(of kind: NewViewKind) -> String {
        switch kind {
        case .table: String(localized: "Table")
        case .noteBoard: String(localized: "Board of Notes")
        case .taskBoard: String(localized: "Board of Tasks")
        case .calendar: String(localized: "Calendar")
        }
    }

    public static func name(of layout: ViewLayout) -> String {
        switch layout {
        case .table: name(of: .table)
        case .kanban(let board): name(of: board.items == .tasks ? .taskBoard : .noteBoard)
        case .calendar: name(of: .calendar)
        }
    }
}

/// What the bar says about the saving of a view.
public enum ViewSaveState: Equatable, Sendable {
    /// A view without a name: new, or a saved one that was deleted elsewhere.
    case notSaved
    /// A saved view whose text differs from its file.
    case unsavedChanges
    case saved

    public var label: String? {
        switch self {
        case .notSaved: String(localized: "Not saved")
        case .unsavedChanges: String(localized: "Unsaved changes")
        case .saved: nil
        }
    }
}

extension ViewPanelModel {
    public var saveState: ViewSaveState {
        if name == nil { return .notSaved }
        return hasUnsavedChanges ? .unsavedChanges : .saved
    }

    /// The name of the saved view, or the name of its kind for a new one.
    public var title: String { name ?? ViewTypeName.name(of: definition.layout) }
}
