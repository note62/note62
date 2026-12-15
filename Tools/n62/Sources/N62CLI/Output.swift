import Foundation
import IndexKit
import TasksKit
import VaultKit

// The JSON output of the commands (`--json`). The schema is documented in the README and tested; a change that
// is not backward compatible raises `schemaVersion`.

enum JSONOutput {
    static let schemaVersion = 1

    static func render<T: Encodable>(_ value: T) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(value)
        return String(bytes: data, encoding: .utf8) ?? ""
    }
}

/// Text of the vault (titles, task texts, paths) can contain control characters, including terminal escape
/// sequences. Plain text output replaces them (line breaks and tabs by a space, other controls by `?`).
extension String {
    var terminalSafe: String {
        var result = String.UnicodeScalarView()
        for scalar in unicodeScalars {
            switch scalar {
            case "\n", "\r", "\t": result.append(" ")
            default: result.append(scalar.properties.generalCategory == .control ? "?" : scalar)
            }
        }
        return String(result)
    }
}

// MARK: index

struct VaultInfoJSON: Encodable {
    var id: String
    var name: String
    var path: String

    init(_ vault: Vault) {
        id = vault.id.uuidString
        name = vault.name
        path = vault.rootURL.path
    }
}

struct StatsJSON: Encodable {
    var notes: Int
    var attachments: Int
    var links: Int
    var unresolvedLinks: Int
    var tags: Int
    var tasks: Int
    var issues: Int

    init(_ stats: IndexStats) {
        notes = stats.notes
        attachments = stats.attachments
        links = stats.links
        unresolvedLinks = stats.unresolvedLinks
        tags = stats.tags
        tasks = stats.tasks
        issues = stats.issues
    }
}

struct ReportJSON: Encodable {
    var added: Int
    var updated: Int
    var moved: Int
    var removed: Int
    var problems: Int
    var attachmentsChanged: Int
    var durationSeconds: Double

    init(_ report: IndexReport) {
        added = report.added
        updated = report.updated
        moved = report.moved
        removed = report.removed
        problems = report.problems
        attachmentsChanged = report.attachmentsChanged
        durationSeconds = report.duration
    }
}

struct IssueJSON: Encodable {
    var path: String
    var kind: String
    var message: String

    init(_ issue: IndexIssue) {
        path = issue.path
        kind = issue.kind.rawValue
        message = issue.message
    }
}

struct IndexResultJSON: Encodable {
    var schemaVersion = JSONOutput.schemaVersion
    var command = "index"
    var vault: VaultInfoJSON
    var indexPath: String
    var rebuilt: Bool
    var rebuildReason: String?
    var report: ReportJSON
    var stats: StatsJSON
    var issues: [IssueJSON]
}

/// `n62 index --check`: paths and reasons only, never the content of a note.
struct IndexCheckJSON: Encodable {
    struct DifferenceJSON: Encodable {
        var path: String
        var side: String
        var reason: String
        var otherPath: String?
    }

    var schemaVersion = JSONOutput.schemaVersion
    var command = "index"
    var check = true
    var vault: VaultInfoJSON
    var indexPath: String
    var indexNotes: Int
    var diskNotes: Int
    var indexNotesInHiddenFolders: Int
    var consistent: Bool
    var differences: [DifferenceJSON]

    init(vault: VaultInfoJSON, indexPath: String, _ comparison: IndexComparison) {
        self.vault = vault
        self.indexPath = indexPath
        indexNotes = comparison.indexNotes
        diskNotes = comparison.diskNotes
        indexNotesInHiddenFolders = comparison.indexNotesInHiddenFolders
        consistent = comparison.isConsistent
        differences = comparison.entries.map {
            DifferenceJSON(
                path: $0.path, side: $0.side.rawValue, reason: $0.reason.code, otherPath: $0.reason.relatedPath)
        }
    }
}

// MARK: search

struct HighlightJSON: Encodable {
    /// Offset in Unicode scalars from the start of `snippet`.
    var offset: Int
    /// Length in Unicode scalars.
    var length: Int
}

struct SearchHitJSON: Encodable {
    var id: String
    var path: String
    var title: String
    var snippet: String
    var highlights: [HighlightJSON]
    var rank: Double

    init(_ hit: SearchHit) {
        id = hit.note.id.uuidString
        path = hit.note.path
        title = hit.note.title
        snippet = hit.snippet.text
        let scalars = hit.snippet.text.unicodeScalars
        highlights = hit.snippet.highlights.map { range in
            HighlightJSON(
                offset: scalars.distance(from: scalars.startIndex, to: range.lowerBound),
                length: scalars.distance(from: range.lowerBound, to: range.upperBound))
        }
        rank = hit.rank
    }
}

struct SearchResultJSON: Encodable {
    var schemaVersion = JSONOutput.schemaVersion
    var command = "search"
    var query: String
    var hits: [SearchHitJSON]
}

// MARK: tasks

struct DueJSON: Encodable {
    var date: String
    var time: String?
}

struct TaskJSON: Encodable {
    var id: String
    var path: String
    /// 1-based line of the task in the note.
    var line: Int
    var state: String
    var text: String
    var due: DueJSON?
    /// 1 (`!`), 2 (`!!`) or 3 (`!!!`).
    var priority: Int?
    var recurrence: String?
    var tags: [String]
    var doneDate: String?
    var blockID: String?
    var subtasks: Subtasks

    struct Subtasks: Encodable {
        var total: Int
        var done: Int
    }

    init(_ indexed: IndexedTask) {
        let task = indexed.task
        id = indexed.id
        path = indexed.notePath
        line = indexed.line + 1
        state = Self.stateName(task.state)
        text = task.text
        due = task.due.map { DueJSON(date: $0.date.description, time: $0.time?.description) }
        priority = task.priority?.rawValue
        recurrence = task.recurrence.map(Self.recurrenceText)
        tags = task.tags
        doneDate = task.completedOn?.description
        blockID = task.blockID
        subtasks = Subtasks(total: indexed.subtaskCount, done: indexed.completedSubtaskCount)
    }

    static func stateName(_ state: TaskState) -> String {
        switch state {
        case .open: "open"
        case .inProgress: "in-progress"
        case .done: "done"
        case .cancelled: "cancelled"
        case .postponed: "postponed"
        }
    }

    static func recurrenceText(_ recurrence: TaskRecurrence) -> String {
        switch recurrence {
        case .interval(let count, let unit): count == 1 ? "every \(unit.rawValue)" : "every \(count) \(unit.rawValue)s"
        case .weekdays(let days): "every " + days.map(\.rawValue).joined(separator: ",")
        }
    }
}

struct TaskGroupJSON: Encodable {
    /// `overdue`, `today`, `day` (with `date`), `all` or `priority` (with `priority`).
    var kind: String
    var date: String?
    /// The priority token (`!`, `!!`, `!!!`) of a `priority` group.
    var priority: String?
    var tasks: [TaskJSON]

    init(_ group: IndexedTaskGroup) {
        switch group.kind {
        case .overdue: kind = "overdue"
        case .today: kind = "today"
        case .day(let day):
            kind = "day"
            date = day.description
        case .all: kind = "all"
        case .priority(let level):
            kind = "priority"
            priority = level.token
        }
        tasks = group.tasks.map(TaskJSON.init)
    }
}

struct TasksResultJSON: Encodable {
    var schemaVersion = JSONOutput.schemaVersion
    var command = "tasks"
    var view: String
    /// The day the view was computed for (`YYYY-MM-DD`).
    var today: String
    var groups: [TaskGroupJSON]
}

// MARK: links

struct BrokenLinkJSON: Encodable {
    var path: String
    /// 1-based line of the link in the note.
    var line: Int
    var kind: String
    var target: String
    var heading: String?
    var blockID: String?
    /// `unresolved` (nothing matches) or `ambiguous` (several equally near candidates).
    var status: String
}

struct LinksResultJSON: Encodable {
    var schemaVersion = JSONOutput.schemaVersion
    var command = "links"
    var links: [BrokenLinkJSON]
}

// MARK: lock / unlock

struct LockResultJSON: Encodable {
    var schemaVersion = JSONOutput.schemaVersion
    var command: String
    var source: String
    var output: String
    /// ID of the key pair the file is (or was) locked with.
    var kid: String
    /// Fingerprint of the public key (`lock` only).
    var fingerprint: String?
    /// True when `lock` created the key pair of the vault.
    var keysCreated: Bool?
    /// True when the input file was kept (`--keep`).
    var keptSource: Bool
}
