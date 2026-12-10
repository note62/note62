import Foundation
import TasksKit

/// The values of a task as they are stored in the `tasks` table. Built from a parsed task and read back from
/// a row, so both sides of the identity matching compare the same strings.
struct TaskColumns: Sendable, Hashable {
    /// `" "`, `"@"`, `"x"` or `"-"`.
    var status: String
    var text: String
    /// `YYYY-MM-DD` or `YYYY-MM-DD HH:MM`.
    var due: String?
    var priority: Int?
    var recurrence: String?
    var doneDate: String?
    var tags: [String]
    var blockID: String?

    init(_ item: TaskItem) {
        status = String(item.state.marker)
        text = item.text
        due = item.due.map { "\($0.date)" + ($0.time.map { " \($0)" } ?? "") }
        priority = item.priority?.rawValue
        recurrence = Self.recurrenceText(item.recurrence)
        doneDate = item.completedOn?.description
        tags = item.tags
        blockID = item.blockID
    }

    init(
        status: String, text: String, due: String?, priority: Int?, recurrence: String?, doneDate: String?,
        tags: [String], blockID: String?
    ) {
        self.status = status
        self.text = text
        self.due = due
        self.priority = priority
        self.recurrence = recurrence
        self.doneDate = doneDate
        self.tags = tags
        self.blockID = blockID
    }

    var hasTime: Bool { due.map { $0.count > 10 } ?? false }
    var isOpenLike: Bool { status == " " || status == "@" }
    var isDone: Bool { status == "x" || status == "X" }

    /// Text and all tokens (docs/07, step 1 of the matching).
    var fullKey: String {
        [
            status, text, due ?? "", priority.map(String.init) ?? "", recurrence ?? "", doneDate ?? "",
            tags.joined(separator: ","),
        ].joined(separator: "\u{1F}")
    }

    static func recurrenceText(_ recurrence: TaskRecurrence?) -> String? {
        switch recurrence {
        case nil: return nil
        case .interval(let count, let unit)?: return "\(count) \(unit.rawValue)"
        case .weekdays(let days)?: return days.map(\.rawValue).joined(separator: ",")
        }
    }
}

/// Assigns the identities of the tasks of a note after the note changed (docs/07, "Identita úkolu").
///
/// The old tasks of the note (with their ids) are matched with the new ones in this order: a task with a block ID
/// is `<note id>^<block id>`; a hint from the app; the completion of a recurring task done elsewhere; the same
/// text and tokens; the same text; the same line and a similar text; the same order and a similar text. When
/// several tasks fit, the order in the file decides, so two tasks with the same text never share an id.
enum TaskIdentityMatcher {
    /// The id for every new task: a matched old id, a block ID identity, or nil (the caller assigns a new one).
    /// - Parameters:
    ///   - old: the stored tasks of the note in file order.
    ///   - new: the tasks of the new text in file order (`lines[i]` is the line of `new[i]`).
    ///   - hints: ids the app passed directly, by the line the task is on now.
    ///   - acceptableHints: ids a hint may carry although the note does not have them yet (a task moved here).
    static func assign(
        noteID: String, old: [StoredTask], new: [TaskColumns], lines: [Int], hints: [Int: String] = [:],
        acceptableHints: Set<String> = []
    ) -> [String?] {
        var matching = Matching(old: old, new: new, lines: lines)
        matching.assignBlockIDs(noteID: noteID)
        matching.applyHints(hints, acceptable: acceptableHints)
        matching.matchCompletedRecurrences()
        matching.pair(by: { $0.fullKey }, { $0.fullKey })
        matching.pair(by: { $0.text }, { $0.text })
        matching.pairOnTheSameLine()
        matching.pairInOrder()
        return matching.result
    }

    /// Two texts are similar when at least half of the words of the shorter one are in the other one.
    static func similar(_ left: String, _ right: String) -> Bool {
        if left == right { return true }
        let a = words(left)
        let b = words(right)
        guard !a.isEmpty, !b.isEmpty else { return false }
        return Double(a.intersection(b).count) / Double(min(a.count, b.count)) >= 0.5
    }

    private static func words(_ text: String) -> Set<String> {
        var result = Set<String>()
        var current = String.UnicodeScalarView()
        for scalar in text.lowercased().unicodeScalars {
            if scalar.properties.isAlphabetic || scalar.properties.numericType != nil {
                current.append(scalar)
            } else if !current.isEmpty {
                result.insert(String(current))
                current = String.UnicodeScalarView()
            }
        }
        if !current.isEmpty { result.insert(String(current)) }
        return result
    }

    /// The state of one matching: the new tasks that still need an id and the old ids that are still free.
    private struct Matching {
        let old: [StoredTask]
        let new: [TaskColumns]
        let lines: [Int]
        var result: [String?]
        var oldFree: [Int] = []
        var newFree: [Int] = []

        init(old: [StoredTask], new: [TaskColumns], lines: [Int]) {
            self.old = old
            self.new = new
            self.lines = lines
            result = [String?](repeating: nil, count: new.count)
            // Generated ids never contain `^`; the ones of block ID tasks are derived from the block ID.
            oldFree = old.indices.filter { !old[$0].id.contains("^") }
            newFree = Array(new.indices)
        }

        mutating func assignBlockIDs(noteID: String) {
            var used = Set<String>()
            for index in new.indices {
                if let block = new[index].blockID, used.insert(block).inserted {
                    result[index] = "\(noteID)^\(block)"
                    newFree.removeAll { $0 == index }
                }
            }
        }

        mutating func pair(_ oldIndex: Int, _ newIndex: Int) {
            result[newIndex] = old[oldIndex].id
            oldFree.removeAll { $0 == oldIndex }
            newFree.removeAll { $0 == newIndex }
        }

        /// Ids the app passed for lines of the note.
        mutating func applyHints(_ hints: [Int: String], acceptable: Set<String>) {
            guard !hints.isEmpty else { return }
            let oldByID = Dictionary(old.indices.map { (old[$0].id, $0) }, uniquingKeysWith: { first, _ in first })
            var used = Set<String>()
            for index in newFree {
                guard let id = hints[lines[index]], !id.contains("^"), used.insert(id).inserted else { continue }
                if let oldIndex = oldByID[id] {
                    if oldFree.contains(oldIndex) { pair(oldIndex, index) }
                } else if acceptable.contains(id) {
                    result[index] = id
                    newFree.removeAll { $0 == index }
                }
            }
        }

        /// A recurring task completed on another device: the old open task is now two lines, the done one with the
        /// same due date and the open one with a later date. The done one is the old task, the open one is new.
        mutating func matchCompletedRecurrences() {
            for oldIndex in oldFree {
                let columns = old[oldIndex].columns
                // The original may have no due date: the new occurrence gets one counted from the day of completion.
                guard columns.isOpenLike, columns.recurrence != nil else { continue }
                if newFree.contains(where: { new[$0].fullKey == columns.fullKey }) { continue }
                let done = newFree.first {
                    new[$0].isDone && new[$0].text == columns.text && new[$0].due == columns.due
                        && new[$0].doneDate != nil
                }
                let reopened = newFree.first {
                    $0 != done && new[$0].isOpenLike && new[$0].text == columns.text && new[$0].recurrence != nil
                        && new[$0].due != nil && new[$0].due != columns.due
                }
                if let done, let reopened {
                    pair(oldIndex, done)
                    // The open occurrence is a new task: it must not take an old id in the steps below.
                    newFree.removeAll { $0 == reopened }
                }
            }
        }

        /// Pairs old and new tasks with the same key, the k-th with the k-th in file order.
        mutating func pair(by oldKey: (TaskColumns) -> String, _ newKey: (TaskColumns) -> String) {
            var queues: [String: [Int]] = [:]
            for index in newFree { queues[newKey(new[index]), default: []].append(index) }
            var positions: [String: Int] = [:]
            var pairs: [(Int, Int)] = []
            for oldIndex in oldFree {
                let key = oldKey(old[oldIndex].columns)
                let position = positions[key, default: 0]
                guard let queue = queues[key], position < queue.count else { continue }
                positions[key] = position + 1
                pairs.append((oldIndex, queue[position]))
            }
            for (oldIndex, newIndex) in pairs { pair(oldIndex, newIndex) }
        }

        /// The same line and a similar text: an edited task.
        mutating func pairOnTheSameLine() {
            for oldIndex in oldFree {
                let match = newFree.first {
                    lines[$0] == old[oldIndex].line
                        && TaskIdentityMatcher.similar(old[oldIndex].columns.text, new[$0].text)
                }
                if let match { pair(oldIndex, match) }
            }
        }

        /// The same order and a similar text: the line moved because something was inserted above.
        mutating func pairInOrder() {
            var cursor = 0
            for oldIndex in oldFree {
                let found = newFree[cursor...].firstIndex {
                    TaskIdentityMatcher.similar(old[oldIndex].columns.text, new[$0].text)
                }
                guard let position = found else { continue }
                pair(oldIndex, newFree[position])
                cursor = position
            }
        }
    }
}
