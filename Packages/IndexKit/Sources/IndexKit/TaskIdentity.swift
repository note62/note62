import Foundation
import TasksKit

/// The values of a task as they are stored in the `tasks` table. Built from a parsed task and read back from
/// a row, so both sides of the identity matching compare the same strings.
struct TaskColumns: Sendable, Hashable {
    /// `" "`, `"@"`, `"x"`, `"-"` or `"~"`.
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
    /// A task that completing turns into a done line (docs/07): open, in progress or postponed.
    var isCompletable: Bool { isOpenLike || status == "~" }
    var isDone: Bool { status == "x" || status == "X" }

    /// Text and all tokens (docs/07, step 1 of the matching).
    var fullKey: String {
        [
            status, text, due ?? "", priority.map(String.init) ?? "", recurrence ?? "", doneDate ?? "",
            tags.joined(separator: ","),
        ].joined(separator: "\u{1F}")
    }

    /// What the index stores of ``fullKey`` to find a task again (`orphan_tasks`, `pending_tasks`, `pending_hints`): a
    /// digest, because the text of a task of a note that was locked (docs/16) must not stay in the index.
    var keyDigest: String { noteContentHash(fullKey) }

    /// The stored form: `2 week`, `mon,thu` as before #1031, the newer forms as their token without `every `
    /// (`2 weeks on mon,thu`, `weekday`, `month after done`, `week until 2027-06-30`, `week 10x`).
    static func recurrenceText(_ recurrence: TaskRecurrence?) -> String? {
        guard let recurrence else { return nil }
        if !recurrence.afterDone, recurrence.end == nil {
            switch recurrence.rule {
            case .interval(let count, let unit): return "\(count) \(unit.rawValue)"
            case .weekdays(let days, 1): return days.map(\.rawValue).joined(separator: ",")
            default: break
            }
        }
        return String(recurrence.token.dropFirst("every ".count))
    }

    /// `after done`: the next occurrence counts from the completion, so it can keep the due date.
    var isAfterDone: Bool { recurrence?.contains("after done") ?? false }

    /// The recurrence without its count (`<N>x`), which the open occurrence has one lower than the done one.
    var series: String? {
        guard let recurrence, let space = recurrence.lastIndex(of: " "), recurrence.last == "x",
            Int(recurrence[recurrence.index(after: space)...].dropLast()) != nil
        else { return recurrence }
        return String(recurrence[..<space])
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
        matching.pairUnchangedClosedTasks()
        matching.matchCompletedRecurrences()
        matching.matchReopenedRecurrences()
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

        /// Done, cancelled and postponed tasks that are still on a line as they were are history, not new completions: they
        /// keep their ids before the lines that completed an open task are looked for.
        mutating func pairUnchangedClosedTasks() {
            let closed = oldFree.filter { !old[$0].columns.isOpenLike }
            for (oldIndex, newIndex) in keyPairs(olds: closed, { $0.fullKey }, { $0.fullKey }) {
                pair(oldIndex, newIndex)
            }
        }

        /// A recurring task completed on another device: the old open (or postponed) task is now two lines, the done one with the
        /// same due date and the open one (directly above it) with a later date. The done one is the old task, the
        /// open one is new.
        ///
        /// Identical old tasks are handled as a group with a count: the new lines that are still the same as the
        /// old ones are unchanged copies, and only as many old tasks as there are missing copies were completed.
        /// The old ids go, in file order, to the unchanged copies and the completed lines in file order, so the
        /// completed occurrence keeps its id and an unchanged duplicate keeps its own.
        mutating func matchCompletedRecurrences() {
            var groups: [String: [Int]] = [:]
            for oldIndex in oldFree
            where old[oldIndex].columns.isCompletable && old[oldIndex].columns.recurrence != nil {
                groups[old[oldIndex].columns.fullKey, default: []].append(oldIndex)
            }
            for olds in groups.values.sorted(by: { $0[0] < $1[0] }) {
                let columns = old[olds[0]].columns
                var copies = newFree.filter { new[$0].fullKey == columns.fullKey }
                var completed: [Int] = []
                var reopened = Set<Int>()
                // `after done` completed early can give the next occurrence the old due date: then it looks like an
                // unchanged copy. A copy right above a completion is that occurrence, but only as many as the copies
                // outnumber the old tasks that were not completed (an ended series inserts none).
                if columns.isAfterDone {
                    let completions = newFree.filter { isCompletion(of: columns, new[$0]) }
                    var inserted = copies.count + completions.count - olds.count
                    for done in completions where inserted > 0 {
                        guard let copy = copies.first(where: { lines[$0] == lines[done] - 1 }) else { continue }
                        copies.removeAll { $0 == copy }
                        completed.append(done)
                        reopened.insert(copy)
                        inserted -= 1
                    }
                }
                var missing = olds.count - copies.count - completed.count
                for done in newFree
                where missing > 0 && !completed.contains(done) && isCompletion(of: columns, new[done]) {
                    guard let open = reopenedLine(above: done, of: columns, excluding: reopened) else { continue }
                    completed.append(done)
                    if !open.reused { reopened.insert(open.line) }
                    missing -= 1
                }
                guard !completed.isEmpty else { continue }
                let slots = (copies + completed).sorted()
                for (oldIndex, slot) in zip(olds, slots) { pair(oldIndex, slot) }
                // The open occurrences are new tasks: they must not take an old id in the steps below.
                newFree.removeAll { reopened.contains($0) }
            }
        }

        /// A completed recurring task that was reopened (the undo of the completion): the old done line and the open
        /// occurrence right above it are now one open line with the due date of the done one. The done one is the
        /// old task, so it keeps its id, and the occurrence is gone (its id is not taken by the open line).
        mutating func matchReopenedRecurrences() {
            for doneIndex in oldFree {
                let done = old[doneIndex].columns
                guard done.isDone, done.recurrence != nil,
                    let open = oldFree.first(where: { isOccurrence(old[$0], above: old[doneIndex]) }),
                    // the occurrence has no new line of its own: it was removed, not left alone (an `after done`
                    // occurrence with the date of the done line has the key of the reopened line, which takes one)
                    surplus(of: old[open].columns, besides: [doneIndex, open])
                        <= (old[open].columns.due == done.due ? 1 : 0),
                    let line = reopenedLine(of: old[doneIndex], besides: [doneIndex, open])
                else { continue }
                pair(doneIndex, line)
                oldFree.removeAll { $0 == open }
            }
        }

        /// The open occurrence of `done` (the old line right above it, same text and recurrence, a later date).
        private func isOccurrence(_ candidate: StoredTask, above done: StoredTask) -> Bool {
            let columns = candidate.columns
            return columns.isOpenLike && candidate.line == done.line - 1 && columns.text == done.columns.text
                && columns.series == done.columns.series && (columns.due != done.columns.due || columns.isAfterDone)
        }

        /// The new line of a reopened task: where the done line was (the removed occurrence above it is gone), else
        /// the last fitting one, because identical lines before it are the unchanged copies (file order).
        private func reopenedLine(of done: StoredTask, besides skipped: [Int]) -> Int? {
            let fits = newFree.filter {
                isReopening(of: done.columns, new[$0]) && hasSurplus(new[$0], besides: skipped)
            }
            return fits.first { lines[$0] == done.line - 1 } ?? fits.last
        }

        /// Whether `candidate` is a line that no unchanged old task accounts for: of the new lines with its full key,
        /// as many as there are other old tasks with that key are those unchanged tasks, only the surplus is new.
        private func hasSurplus(_ candidate: TaskColumns, besides skipped: [Int]) -> Bool {
            surplus(of: candidate, besides: skipped) > 0
        }

        /// How many more new lines have the full key of `candidate` than the other old tasks with that key.
        private func surplus(of candidate: TaskColumns, besides skipped: [Int]) -> Int {
            let key = candidate.fullKey
            let olds = oldFree.filter { !skipped.contains($0) && old[$0].columns.fullKey == key }.count
            return newFree.filter { new[$0].fullKey == key }.count - olds
        }

        private func isReopening(of done: TaskColumns, _ candidate: TaskColumns) -> Bool {
            candidate.isOpenLike && candidate.text == done.text && candidate.recurrence == done.recurrence
                && candidate.due == done.due && candidate.doneDate == nil && candidate.priority == done.priority
                && candidate.tags == done.tags
        }

        private func isCompletion(of columns: TaskColumns, _ candidate: TaskColumns) -> Bool {
            candidate.isDone && candidate.text == columns.text && candidate.due == columns.due
                && candidate.doneDate != nil
        }

        /// The new open occurrence of a completed one: the line right above it, else the first one that fits. A line
        /// that an unchanged old task accounts for was there already (the completion found its next occurrence and
        /// inserted none): it is only used when no inserted line fits, and it keeps its own id (`reused`).
        private func reopenedLine(
            above done: Int, of columns: TaskColumns, excluding used: Set<Int>
        ) -> (line: Int, reused: Bool)? {
            let fits = newFree.filter {
                !used.contains($0) && new[$0].isOpenLike && new[$0].text == columns.text
                    && new[$0].recurrence != nil && new[$0].due != nil && new[$0].due != columns.due
            }
            let spare = fits.filter { hasSurplus(new[$0], besides: []) }
            if let line = spare.first(where: { lines[$0] == lines[done] - 1 }) ?? spare.first { return (line, false) }
            guard let line = fits.first(where: { lines[$0] == lines[done] - 1 }) ?? fits.first else { return nil }
            return (line, true)
        }

        /// Pairs old and new tasks with the same key, the k-th with the k-th in file order.
        mutating func pair(by oldKey: (TaskColumns) -> String, _ newKey: (TaskColumns) -> String) {
            for (oldIndex, newIndex) in keyPairs(olds: oldFree, oldKey, newKey) { pair(oldIndex, newIndex) }
        }

        private func keyPairs(
            olds: [Int], _ oldKey: (TaskColumns) -> String, _ newKey: (TaskColumns) -> String
        ) -> [(Int, Int)] {
            var queues: [String: [Int]] = [:]
            for index in newFree { queues[newKey(new[index]), default: []].append(index) }
            var positions: [String: Int] = [:]
            var pairs: [(Int, Int)] = []
            for oldIndex in olds {
                let key = oldKey(old[oldIndex].columns)
                let position = positions[key, default: 0]
                guard let queue = queues[key], position < queue.count else { continue }
                positions[key] = position + 1
                pairs.append((oldIndex, queue[position]))
            }
            return pairs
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
