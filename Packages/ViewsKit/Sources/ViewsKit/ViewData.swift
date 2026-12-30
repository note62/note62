import Foundation
import IndexKit
import TasksKit
import VaultKit

/// A note with what the views read of it: the typed properties of the frontmatter, and the numbers taken from
/// the index. Built by ``ViewDataLoader`` from the index, or by hand in tests.
public struct ViewNote: Sendable, Hashable {
    public var id: UUID
    /// Path relative to the vault root.
    public var path: String
    /// The title of the note (docs/02).
    public var title: String
    public var modified: Date
    /// Size of the file in bytes.
    public var size: Int
    /// The frontmatter by key, typed (docs/18: text, number, date, bool, list, link).
    public var properties: [String: ViewValue]
    /// All tags of the note (frontmatter and text), by name.
    public var tags: [String]
    public var openTasks: Int
    public var totalTasks: Int
    /// The number of notes that link here.
    public var backlinks: Int

    public init(
        id: UUID = UUID(), path: String, title: String, modified: Date = Date(timeIntervalSince1970: 0), size: Int = 0,
        properties: [String: ViewValue] = [:], tags: [String] = [], openTasks: Int = 0, totalTasks: Int = 0,
        backlinks: Int = 0
    ) {
        self.id = id
        self.path = path
        self.title = title
        self.modified = modified
        self.size = size
        self.properties = properties
        self.tags = tags
        self.openTasks = openTasks
        self.totalTasks = totalTasks
        self.backlinks = backlinks
    }

    init(_ note: IndexedNote, properties: [String: ViewValue]) {
        self.init(
            id: note.id, path: note.path, title: note.title, modified: note.modified, size: note.size,
            properties: properties)
    }

    /// The names of the built-in columns (docs/18). `tasks` is the number of open tasks (open and in progress),
    /// `tasks-total` the number of all of them, so a table can show "open / total".
    public static let builtinColumns = [
        "title", "path", "created", "modified", "size", "tags", "tasks", "tasks-total", "links",
    ]

    /// The value of a built-in column or a property. A built-in column wins over a property of the same name,
    /// except `created`: the index does not know when a file was created, so it is the property `created`.
    public func value(of column: String, context: ViewContext) -> ViewValue {
        switch column {
        case "title": return .text(title)
        case "path": return .text(path)
        case "modified": return ViewDate(modified, in: context.timeZone).map(ViewValue.date) ?? .empty
        case "size": return .number(Double(size))
        case "tags": return .list(tags.map { .text($0) })
        case "tasks": return .number(Double(openTasks))
        case "tasks-total": return .number(Double(totalTasks))
        case "links": return .number(Double(backlinks))
        default: return properties[column] ?? .empty
        }
    }
}

/// What a view needs beyond the notes themselves; each costs queries, so only what the definition uses is read.
struct ViewNeeds: OptionSet, Sendable {
    let rawValue: Int
    static let tags = ViewNeeds(rawValue: 1)
    static let tasks = ViewNeeds(rawValue: 2)
    static let backlinks = ViewNeeds(rawValue: 4)

    init(rawValue: Int) { self.rawValue = rawValue }

    init(fields: [String]) {
        var needs: ViewNeeds = []
        for field in fields {
            switch field {
            case "tags": needs.insert(.tags)
            case "tasks", "tasks-total": needs.insert(.tasks)
            case "links": needs.insert(.backlinks)
            default: break
            }
        }
        self = needs
    }
}

extension ViewDefinition {
    /// The columns and properties the definition reads.
    var referencedFields: [String] {
        var fields = filters.map(\.field) + sort.map(\.column)
        switch layout {
        case .table(let table):
            fields += table.columns.map(\.name) + table.totals.map(\.column)
            if let group = table.group { fields.append(group.column) }
            if table.columns.isEmpty { fields += TableLayout.defaultColumns.map(\.name) }
        case .kanban(let kanban):
            if case .property(let name) = kanban.by { fields.append(name) }
            // The cards of notes show the tags of the note.
            if kanban.items == .notes { fields.append("tags") }
        case .calendar: break
        }
        return fields
    }
}

/// Reads notes and tasks for a view from the index.
struct ViewDataLoader: Sendable {
    let index: VaultIndex

    /// The notes of a source, by path, with what `needs` asks for. The templates are left out (#1535), unless the
    /// source is their folder or a folder in it.
    func notes(in source: ViewSource, needs: ViewNeeds) async throws -> [ViewNote] {
        let isTemplate = index.templatesLeftOutFilter(folder: source.folder)
        var notes = try await index.notes(inFolder: source.folder).filter { !isTemplate($0.path) }
        if let folder = source.folder, !source.includesSubfolders {
            let wanted = folder.precomposedStringWithCanonicalMapping
            notes = notes.filter { VaultPath.parent(of: $0.path).precomposedStringWithCanonicalMapping == wanted }
        }
        for tag in source.tags {
            let allowed = Set(try await index.notes(taggedWith: tag).map(\.id))
            notes = notes.filter { allowed.contains($0.id) }
        }
        var tagsByNote: [UUID: [String]] = [:]
        if needs.contains(.tags) {
            for tag in try await index.tags() {
                for note in try await index.notes(taggedWith: tag.tag, includeSubtags: false) {
                    tagsByNote[note.id, default: []].append(tag.name)
                }
            }
        }
        var result: [ViewNote] = []
        result.reserveCapacity(notes.count)
        let leavesTasksOut = index.tasksLeftOutFilter()
        for note in notes {
            var item = ViewNote(note, properties: FrontmatterJSON.properties(of: note.frontmatterJSON))
            item.tags = (tagsByNote[note.id] ?? []).sorted { ViewValue.compareText($0, $1) < 0 }
            if needs.contains(.tasks), !leavesTasksOut(note.path) {
                let tasks = try await index.tasks(inNote: note.id)
                item.totalTasks = tasks.count
                item.openTasks = tasks.filter { $0.task.state == .open || $0.task.state == .inProgress }.count
            }
            if needs.contains(.backlinks) {
                // One row per link: count the notes that link here, not the links.
                item.backlinks = Set(try await index.backlinks(to: note.id).map(\.source.id)).count
            }
            result.append(item)
        }
        return result
    }

    /// The tasks of the given notes in file order.
    func tasks(of notes: [UUID]) async throws -> [IndexedTask] {
        var result: [IndexedTask] = []
        for note in notes { result += try await index.tasks(inNote: note) }
        return result
    }
}
