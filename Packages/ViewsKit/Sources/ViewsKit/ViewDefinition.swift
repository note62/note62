import Foundation
import TasksKit

/// Which notes a view looks at (`source:` in docs/18). Folder and tags are combined with "and".
public struct ViewSource: Sendable, Hashable {
    /// Vault-relative folder, nil for the whole vault.
    public var folder: String?
    /// With the notes of the subfolders (the default); false for the notes directly in the folder.
    public var includesSubfolders: Bool
    /// Tags without `#`; a note needs all of them (a tag also matches its subtags, as in the index).
    public var tags: [String]

    public init(folder: String? = nil, includesSubfolders: Bool = true, tags: [String] = []) {
        self.folder = folder
        self.includesSubfolders = includesSubfolders
        self.tags = tags
    }
}

/// A column of a table: a built-in column (`title`, `path`, `created`, `modified`, `size`, `tags`, `tasks`,
/// `tasks-total`, `links`) or a key of the frontmatter, with the type it is read as.
public struct ViewColumn: Sendable, Hashable {
    public var name: String
    /// nil: the type is inferred from the values.
    public var type: ViewValueType?

    public init(name: String, type: ViewValueType? = nil) {
        self.name = name
        self.type = type
    }
}

public enum SortDirection: String, Sendable, Hashable {
    case ascending = "asc"
    case descending = "desc"
}

public struct ViewSort: Sendable, Hashable {
    public var column: String
    public var direction: SortDirection

    public init(column: String, direction: SortDirection = .ascending) {
        self.column = column
        self.direction = direction
    }
}

public enum TotalOperation: String, Sendable, Hashable, CaseIterable {
    case sum
    case average = "avg"
    /// The number of non-empty values.
    case count
}

public struct ViewTotal: Sendable, Hashable {
    public var column: String
    public var operation: TotalOperation

    public init(column: String, operation: TotalOperation) {
        self.column = column
        self.operation = operation
    }
}

/// One condition of a filter (docs/18). The values are the text as written; they are read as the type of the
/// value they are compared with.
public enum FilterCondition: Sendable, Hashable {
    case equals(String)
    case notEquals(String)
    case less(String)
    case lessOrEqual(String)
    case greater(String)
    case greaterOrEqual(String)
    case contains(String)
    case isEmpty
    case isNotEmpty
    /// A date within the last `n` days, today included, and not in the future (like `done` of tasks, docs/07).
    case withinLastDays(Int)
}

public struct ViewFilter: Sendable, Hashable {
    public var field: String
    public var condition: FilterCondition

    public init(field: String, condition: FilterCondition) {
        self.field = field
        self.condition = condition
    }
}

public struct TableLayout: Sendable, Hashable {
    public var columns: [ViewColumn]
    /// The column (or property) rows are grouped by, one group per distinct value.
    public var group: ViewSort?
    public var totals: [ViewTotal]

    public init(columns: [ViewColumn] = [], group: ViewSort? = nil, totals: [ViewTotal] = []) {
        self.columns = columns
        self.group = group
        self.totals = totals
    }

    /// The columns of a table that has none written.
    public static let defaultColumns = [ViewColumn(name: "title"), ViewColumn(name: "modified")]
}

public enum KanbanItems: String, Sendable, Hashable {
    case notes
    case tasks
}

/// What the lanes of a board are.
public enum KanbanGrouping: Sendable, Hashable {
    /// Notes: the value of a property of the frontmatter.
    case property(String)
    /// Tasks: the state (`open`, `in-progress`, `done`, `cancelled`, `postponed`).
    case state
    /// Tasks: the lane tags (`lanes: [k-udělání, čeká]`).
    case tag
}

public struct KanbanLayout: Sendable, Hashable {
    public var items: KanbanItems
    public var by: KanbanGrouping
    /// The lanes in the order shown. Empty: the lanes are the values found (state: open, in-progress, done).
    public var lanes: [String]
    /// Most cards a lane should hold; more cards are shown and the lane is marked over the limit.
    public var wip: Int?

    public init(items: KanbanItems, by: KanbanGrouping, lanes: [String] = [], wip: Int? = nil) {
        self.items = items
        self.by = by
        self.lanes = lanes
        self.wip = wip
    }
}

public struct CalendarLayout: Sendable, Hashable {
    /// The folder of the daily notes (a day with a note gets a dot); nil: notes named `YYYY-MM-DD` anywhere.
    public var dailyFolder: String?

    public init(dailyFolder: String? = nil) {
        self.dailyFolder = dailyFolder
    }
}

public enum ViewLayout: Sendable, Hashable {
    case table(TableLayout)
    case kanban(KanbanLayout)
    case calendar(CalendarLayout)

    public var typeName: String {
        switch self {
        case .table: "table"
        case .kanban: "kanban"
        case .calendar: "calendar"
        }
    }
}

/// A view as a ` ```view ` block or a saved view describes it (docs/18). There is no query language, only this
/// fixed set of settings.
public struct ViewDefinition: Sendable, Hashable {
    public var source: ViewSource
    /// All of them have to hold.
    public var filters: [ViewFilter]
    public var sort: [ViewSort]
    /// At most this many rows or cards, taken from the sorted list.
    public var limit: Int?
    public var layout: ViewLayout

    public init(
        source: ViewSource = ViewSource(), filters: [ViewFilter] = [], sort: [ViewSort] = [], limit: Int? = nil,
        layout: ViewLayout
    ) {
        self.source = source
        self.filters = filters
        self.sort = sort
        self.limit = limit
        self.layout = layout
    }
}
