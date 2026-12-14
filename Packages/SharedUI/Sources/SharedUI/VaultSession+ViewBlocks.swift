import Foundation
import IndexKit
import PreviewKit
import TasksKit
import VaultKit
import ViewsKit

/// The words of the ```` ```view ```` blocks that the package cannot localize itself (the app passes localized ones).
public struct ViewBlockTexts: Sendable {
    /// The title of a group or lane of the items without a value.
    public var noValue = "No value"
    /// The label of the row of totals.
    public var total = "Total"
    public var stateOpen = "Open"
    public var stateInProgress = "In Progress"
    public var stateDone = "Done"
    public var stateCancelled = "Cancelled"
    public var statePostponed = "Postponed"

    /// The explanation of an error of a definition, without its position.
    public var definitionError: @Sendable (ViewDefinitionError.Kind) -> String = {
        ViewDefinitionError.explanation(of: $0)
    }
    /// `view: <name>` names a view that is not saved.
    public var savedViewMissing: @Sendable (String) -> String = { "There is no saved view “\($0)”." }
    /// The saved view is there but this version cannot read it (a newer format, a damaged file).
    public var savedViewUnreadable: @Sendable (String) -> String = { "The saved view “\($0)” cannot be read." }
    /// The index failed to answer; the argument is what it said.
    public var evaluationFailed: @Sendable (String) -> String = { "The view could not be evaluated: \($0)" }

    public init() {}

    func message(for error: ViewDefinitionError) -> String {
        "\(error.line):\(error.column): \(definitionError(error.kind))"
    }
}

/// Where a ```` ```view ```` block gets its definition from, to open it in the window.
public enum ViewBlockSource: Sendable, Hashable {
    /// `view: <name>`: a saved view.
    case saved(String)
    /// The text between the fences.
    case definition(String)
}

/// What the ```` ```view ```` blocks of a note show, by the key of the block (`PreviewTaskView.key(forBlock:)`), and
/// where each of them comes from.
public struct ViewBlockResults: Sendable, Equatable {
    public var views: [String: PreviewViewBlock] = [:]
    public var sources: [String: ViewBlockSource] = [:]

    public init() {}
}

extension VaultSession {
    /// Evaluates the ```` ```view ```` blocks of a note (docs/18, "Kde pohledy žijí") over the index, by the same
    /// engine as the views of the window. A block is either a definition (`type: table` …) or one line
    /// `view: <name>` that refers to a saved view; a wrong definition, or a saved view that is missing or cannot
    /// be read, gives the error and nothing else. Locked notes are not in the index (docs/16), so they are not in
    /// any result. Without an index the blocks stay placeholders (they are not in the result).
    public func viewBlocks(in text: String, now: Date = Date(), locale: Locale = .current) async -> ViewBlockResults {
        let blocks = ViewBlock.find(in: text)
        guard !blocks.isEmpty, let index, let context = ViewContext(now: now, timeZone: .current) else {
            return ViewBlockResults()
        }
        let engine = ViewEngine(index: index, context: context)
        let texts = viewBlockTexts
        let vault = vault
        let lines = Self.sourceLines(of: text)
        var results = ViewBlockResults()
        for block in blocks {
            let body = Self.body(from: block.startLine, to: block.endLine, in: lines)
            let key = PreviewTaskView.key(forBlock: body)
            if results.views[key] != nil { continue }

            let definition: ViewDefinition
            var savedName: String?
            if let name = Self.savedViewReference(in: body) {
                let loaded = await Task.detached(priority: .userInitiated) {
                    Result { try SavedViewStore(vault: vault).load(name: name) }
                }.value
                switch loaded {
                case .failure(let error):
                    var missing = false
                    switch error as? SavedViewError {
                    case .notFound?, .invalidName?: missing = true
                    default: break
                    }
                    let message = missing ? texts.savedViewMissing(name) : texts.savedViewUnreadable(name)
                    results.views[key] = PreviewViewBlock(error: message, savedName: name)
                    continue
                case .success(let saved):
                    switch saved.parsedDefinition() {
                    case .failure(let error):
                        results.views[key] = PreviewViewBlock(
                            error: "\(name): " + texts.message(for: error), savedName: name)
                        continue
                    case .success(let parsed):
                        definition = parsed
                        savedName = name
                        results.sources[key] = .saved(name)
                    }
                }
            } else {
                switch block.definition {
                case .failure(let error):
                    results.views[key] = PreviewViewBlock(error: texts.message(for: error))
                    continue
                case .success(let parsed):
                    definition = parsed
                    results.sources[key] = .definition(body)
                }
            }

            do {
                let range = ViewPanelModel.calendarRange(month: Self.firstDay(of: context.today))
                let result = try await engine.evaluate(definition, calendarRange: range)
                results.views[key] = ViewBlockRenderer(texts: texts, context: context, locale: locale).block(
                    result, savedName: savedName)
            } catch {
                results.views[key] = PreviewViewBlock(
                    error: texts.evaluationFailed((error as NSError).localizedDescription), savedName: savedName)
                results.sources[key] = nil
            }
        }
        return results
    }

    /// The name in a block that holds nothing but `view: <name>` (comments and blank lines aside).
    static func savedViewReference(in body: String) -> String? {
        let lines = body.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }
        guard lines.count == 1, lines[0].hasPrefix("view:") else { return nil }
        var name = lines[0].dropFirst("view:".count).trimmingCharacters(in: .whitespaces)
        if name.count >= 2, name.hasPrefix("\""), name.hasSuffix("\"") { name = String(name.dropFirst().dropLast()) }
        return name.isEmpty ? nil : name.precomposedStringWithCanonicalMapping
    }

    static func firstDay(of day: TaskDate) -> TaskDate {
        TaskDate(year: day.year, month: day.month, day: 1) ?? day
    }
}

/// Turns the result of a view into what the page draws: texts only, already formatted. The values of the cells
/// (dates, numbers) are written the way `locale` does; the times of the entries of a calendar stay `HH:MM` for the
/// page, which formats them for the locale it was given.
struct ViewBlockRenderer {
    let texts: ViewBlockTexts
    let context: ViewContext
    var locale: Locale = .current

    /// Notes of the items, by path, in order of first use.
    private final class NoteTable {
        var paths: [String] = []
        private var indexes: [String: Int] = [:]
        func index(of path: String) -> Int {
            if let found = indexes[path] { return found }
            indexes[path] = paths.count
            paths.append(path)
            return paths.count - 1
        }
    }

    /// How many more items may be drawn.
    private final class Budget {
        var left = PreviewViewBlock.maxItems
        var hidden = 0
        func take() -> Bool {
            if left > 0 {
                left -= 1
                return true
            }
            hidden += 1
            return false
        }
    }

    func block(_ result: ViewResult, savedName: String?) -> PreviewViewBlock {
        let notes = NoteTable()
        let budget = Budget()
        let content: PreviewViewBlock.Content
        switch result {
        case .table(let table): content = .table(self.table(table, notes, budget))
        case .kanban(let board): content = .kanban(self.kanban(board, notes, budget))
        case .calendar(let calendar): content = .calendar(self.calendar(calendar, notes, budget))
        }
        return PreviewViewBlock(content: content, notes: notes.paths, hidden: budget.hidden, savedName: savedName)
    }

    // MARK: Table

    private func table(_ table: TableResult, _ notes: NoteTable, _ budget: Budget) -> PreviewViewBlock.Table {
        let columns = table.columns.map {
            PreviewViewBlock.Table.Column(label: $0.name, isNumeric: $0.type == .number)
        }
        func totals(_ totals: [TableTotal]) -> [String]? {
            guard !totals.isEmpty else { return nil }
            var cells = table.columns.map { column in
                totals.filter { $0.total.column == column.name && !$0.value.isEmpty }.map { total in
                    Self.symbol(of: total.total.operation) + " " + total.value.localizedText(locale: locale)
                }.joined(separator: " · ")
            }
            if cells.first?.isEmpty == true { cells[0] = texts.total }
            return cells
        }
        let groups = table.groups.map { group in
            let rows = group.rows.compactMap { row -> PreviewViewBlock.Table.Row? in
                guard budget.take() else { return nil }
                return PreviewViewBlock.Table.Row(
                    note: notes.index(of: row.path), title: row.title,
                    cells: row.cells.map { $0.localizedText(locale: locale) })
            }
            return PreviewViewBlock.Table.Group(
                title: table.groupColumn == nil
                    ? nil : (group.key.isEmpty ? texts.noValue : group.key.localizedText(locale: locale)),
                count: group.rows.count, rows: rows, totals: table.groupColumn == nil ? nil : totals(group.totals))
        }
        return PreviewViewBlock.Table(
            columns: columns, groups: groups, totals: totals(table.totals), rowCount: table.rowCount)
    }

    private static func symbol(of operation: TotalOperation) -> String {
        switch operation {
        case .sum: "Σ"
        case .average: "⌀"
        case .count: "#"
        }
    }

    // MARK: Kanban

    private func kanban(_ board: KanbanBoard, _ notes: NoteTable, _ budget: Budget) -> PreviewViewBlock.Kanban {
        PreviewViewBlock.Kanban(
            lanes: board.lanes.map { lane in
                let cards = lane.cards.compactMap { card -> PreviewViewBlock.Kanban.Card? in
                    guard budget.take() else { return nil }
                    return PreviewViewBlock.Kanban.Card(
                        note: notes.index(of: card.notePath), title: card.title, due: card.due.map(\.description),
                        priority: card.priority?.rawValue ?? 0, state: card.taskState.map(Self.stateName),
                        tags: card.tags)
                }
                return PreviewViewBlock.Kanban.Lane(
                    title: laneTitle(lane.id, by: board.layout), limit: lane.limit, isOverLimit: lane.isOverLimit,
                    count: lane.cards.count, cards: cards)
            })
    }

    private func laneTitle(_ id: String?, by grouping: KanbanLayout) -> String {
        guard let id else { return texts.noValue }
        if case .state = grouping.by {
            switch id {
            case "open": return texts.stateOpen
            case "in-progress": return texts.stateInProgress
            case "done": return texts.stateDone
            case "cancelled": return texts.stateCancelled
            case "postponed": return texts.statePostponed
            default: break
            }
        }
        return id
    }

    // MARK: Calendar

    private func calendar(
        _ model: CalendarModel, _ notes: NoteTable, _ budget: Budget
    ) -> PreviewViewBlock.Calendar {
        func entry(_ entry: CalendarEntry) -> PreviewViewBlock.Calendar.Entry? {
            guard budget.take() else { return nil }
            return PreviewViewBlock.Calendar.Entry(
                note: notes.index(of: entry.notePath), text: entry.text, time: entry.due?.time.map(\.description),
                state: Self.stateName(entry.state), priority: entry.priority?.rawValue ?? 0,
                isPreview: entry.isPreview)
        }
        let month = context.today.month
        let days = model.days.map { day in
            PreviewViewBlock.Calendar.Day(
                date: "\(day.date)", number: day.date.day, isToday: day.isToday, isOutside: day.date.month != month,
                dailyNote: day.dailyNote.map { notes.index(of: $0) }, entries: day.entries.compactMap(entry))
        }
        var symbolCalendar = Foundation.Calendar(identifier: .gregorian)
        symbolCalendar.locale = locale
        let symbols = symbolCalendar.shortStandaloneWeekdaySymbols
        // The symbols start with Sunday; the calendar starts with Monday.
        let weekdays = symbols.count == 7 ? Array(symbols[1...]) + [symbols[0]] : symbols
        return PreviewViewBlock.Calendar(
            title: monthTitle(), weekdays: weekdays, days: days, undated: model.undated.compactMap(entry))
    }

    private func monthTitle() -> String {
        var calendar = Foundation.Calendar(identifier: .gregorian)
        calendar.timeZone = context.timeZone
        let first = TaskDate(year: context.today.year, month: context.today.month, day: 1) ?? context.today
        guard
            let date = calendar.date(from: DateComponents(year: first.year, month: first.month, day: 1, hour: 12))
        else { return "\(first.year)-\(first.month)" }
        return date.formatted(.dateTime.month(.wide).year().locale(locale))
    }

    private static func stateName(_ state: TaskState) -> String {
        switch state {
        case .open: "open"
        case .inProgress: "progress"
        case .done: "done"
        case .cancelled: "cancelled"
        case .postponed: "postponed"
        }
    }
}
