import Foundation
import IndexKit
import Observation
import TasksKit
import VaultKit
import ViewsKit

/// The model of one open view (docs/18): a table, a kanban board or a calendar over the notes of a vault. It
/// evaluates the definition over the index and turns what the user does (a cell typed, a card or a task
/// dragged) into ``ViewEdit``s that ``ViewEditor`` writes to the files. The UI shows the result and nothing
/// else, so the logic is the same for every UI.
@MainActor
@Observable
public final class ViewPanelModel: Identifiable {
    public let id = UUID()
    /// The locale of the person: the cells show dates and numbers in it and read what is typed in it. What is
    /// written to the frontmatter does not depend on it.
    @ObservationIgnored public var locale: Locale = .current
    /// The name of the saved view; `nil` for a view that was not saved.
    public internal(set) var name: String?
    public private(set) var definition: ViewDefinition
    /// The text of the definition as it is stored in the saved view (`nil` for a view that was not saved).
    public private(set) var savedText: String?
    /// Whether the view is, or was, a saved view: a deleted one is "not saved" in the header, not just untouched.
    public private(set) var hasBeenSaved: Bool
    /// The text the view was opened with, or saved with last; what it differs from is an edit.
    @ObservationIgnored private var openedText: String
    /// The text of the definition as the user has it in the editor of the view: it keeps comments and an unfinished
    /// text that is not valid yet, so it survives closing the editor (the view shows the last valid ``definition``).
    public var sourceText: String
    public private(set) var result: ViewResult?
    /// Why the view could not be evaluated (a database error); `noIndex` has no message.
    public private(set) var loadFailure: LoadFailure?
    /// The last edit that was refused or failed; the UI clears it with ``dismissFailure()``.
    public private(set) var actionFailure: (any Error)?
    public private(set) var isLoading = false
    /// The first day of the month the calendar shows.
    public internal(set) var month: TaskDate
    /// The calendar the month and the weeks of the calendar view follow: the Gregorian one with weeks from Monday,
    /// as on the Mac, until ``use(calendar:)`` gives another.
    public internal(set) var calendar = CalendarMonths.monday
    /// The day chosen in a calendar that lists one day at a time; `nil` is the default one (``chosenDay``).
    public var selectedDay: TaskDate?
    /// Whether the calendar shows done and cancelled tasks; off by default and kept for the whole app.
    public var showsFinishedTasks: Bool {
        didSet { defaults.set(showsFinishedTasks, forKey: Self.showsFinishedKey) }
    }
    public static let showsFinishedKey = "calendarShowsFinished"
    @ObservationIgnored private let defaults: UserDefaults

    /// The calendar of the result as the person sees it: without finished tasks unless they are switched on.
    public var displayedCalendar: CalendarModel? {
        guard case .calendar(let calendar)? = result else { return nil }
        return showsFinishedTasks ? calendar : calendar.hidingFinished()
    }

    public enum LoadFailure: Equatable, Sendable {
        case noIndex
        case failed(String)
    }

    let vault: Vault
    @ObservationIgnored var index: VaultIndex?
    /// Whether a note is being encrypted now (set by the session): an edit of it is refused, it would be lost with the
    /// plain file.
    @ObservationIgnored var isBeingLocked: @MainActor (String) -> Bool = { _ in false }
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var scheduledReload: Task<Void, Never>?
    /// How many times the definition was evaluated (for tests).
    @ObservationIgnored private(set) var reloadCount = 0

    public init(
        vault: Vault, index: VaultIndex?, definition: ViewDefinition, name: String? = nil, sourceText: String? = nil,
        now: @escaping @MainActor () -> Date = { Date() }, defaults: UserDefaults = .standard
    ) {
        self.defaults = defaults
        self.showsFinishedTasks = defaults.bool(forKey: Self.showsFinishedKey)
        self.vault = vault
        self.index = index
        self.definition = definition
        self.name = name
        let text = sourceText ?? definition.blockText
        self.sourceText = text
        self.savedText = name == nil ? nil : text
        self.openedText = text
        self.hasBeenSaved = name != nil
        self.now = now
        let today = ViewContext(now: now())?.today
        self.month =
            today.flatMap { TaskDate(year: $0.year, month: $0.month, day: 1) } ?? TaskDate(
                year: 2000, month: 1, day: 1)!
    }

    /// Whether the text differs from the saved one (a view that was not saved always does).
    public var hasUnsavedChanges: Bool { !(savedText?.utf8.elementsEqual(sourceText.utf8) ?? false) }

    /// Whether the text was edited since the view was opened or saved.
    public var hasEdits: Bool { !openedText.utf8.elementsEqual(sourceText.utf8) }

    /// Whether the bar says "not saved": every view without a name, a fresh one as well as a saved view that was
    /// deleted elsewhere.
    public var isNotSaved: Bool { name == nil }

    /// Whether the text is a definition that can be saved.
    public var canSave: Bool {
        if case .success = ViewDefinition.parse(block: sourceText) { return true }
        return false
    }

    private var context: ViewContext {
        ViewContext(now: now()) ?? ViewContext(today: month)
    }

    public var today: TaskDate { context.today }

    // MARK: Loading

    /// Evaluates the definition again. A slower evaluation that was overtaken by a newer one is dropped.
    public func reload() async {
        reloadCount += 1
        generation += 1
        let mine = generation
        guard let index else {
            loadFailure = .noIndex
            result = nil
            return
        }
        isLoading = true
        let outcome: Result<ViewResult, any Error>
        do {
            outcome = .success(
                try await ViewEngine(index: index, context: context)
                    .evaluate(definition, calendarRange: calendarRange))
        } catch {
            outcome = .failure(error)
        }
        guard mine == generation else { return }
        isLoading = false
        switch outcome {
        case .success(let value):
            result = value
            loadFailure = nil
        case .failure(let error):
            result = nil
            loadFailure = .failed((error as NSError).localizedDescription)
        }
    }

    /// Evaluates the definition again after a short pause. The index changes in many small steps while a vault is
    /// indexed or synchronized; evaluating a view over 10 000 notes after each of them would keep the CPU busy, so
    /// a new request replaces the one that is waiting.
    func scheduleReload(after delay: Duration = .milliseconds(300)) {
        scheduledReload?.cancel()
        scheduledReload = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await self?.reload()
        }
    }

    /// Whole weeks around the month, so the grid has no gaps.
    var calendarRange: CalendarRange { CalendarMonths.grid(month: month, in: calendar) }

    /// The same for a calendar with weeks from Monday (the `view` blocks of a note).
    static func calendarRange(month: TaskDate) -> CalendarRange {
        CalendarMonths.grid(month: month, in: CalendarMonths.monday)
    }

    // MARK: Definition

    public var definitionText: String { definition.blockText }

    /// Replaces the definition with the one the text describes (the body of a `view` block).
    /// - Returns: the error in the text (with line and column), or `nil` when it was applied.
    @discardableResult
    public func setDefinition(text: String) async -> ViewDefinitionError? {
        switch ViewDefinition.parse(block: text) {
        case .failure(let error):
            return error
        case .success(let parsed):
            definition = parsed
            await reload()
            return nil
        }
    }

    // MARK: Calendar

    public func showMonth(offset: Int) async {
        guard let next = CalendarMonths.month(month, offset: offset, in: calendar) else { return }
        month = next
        selectedDay = nil
        await reload()
    }

    public func showCurrentMonth() async {
        month = CalendarMonths.start(of: context.today, in: calendar)
        selectedDay = nil
        await reload()
    }

    // MARK: Edits

    /// Columns the table can edit: the properties of the frontmatter, not what the index computes.
    public func canEdit(column: String) -> Bool {
        !ViewNote.builtinColumns.contains(column) || column == "created"
    }

    /// Whether a text can be stored in a cell of the column (`abc` is not a number); the text is read in the locale.
    public func accepts(_ text: String, inColumn column: String) -> Bool {
        guard let type = tableResult?.columns.first(where: { $0.name == column })?.type else { return true }
        return type == .text || ViewValue.parse(text, as: type, locale: locale) != nil
    }

    /// Stores the text typed in a cell. Blank removes the value of the property.
    /// - Returns: whether the cell now holds the text; `false` when the edit was refused or failed (the UI
    ///   shows the stored value again, not the text that was not written).
    @discardableResult
    public func setCell(row: TableRow, column: String, text: String) async -> Bool {
        guard let table = tableResult, let position = table.columns.firstIndex(where: { $0.name == column }),
            row.cells.indices.contains(position), canEdit(column: column)
        else { return false }
        let value =
            ViewValue.parse(text, as: table.columns[position].type, locale: locale) ?? ViewValue.infer(text)
        guard value != row.cells[position] else { return true }
        return await perform(
            .setProperty(
                notePath: row.path, key: column, value: value.isEmpty ? nil : value,
                expected: .value(row.cells[position])))
    }

    /// The identity of the vault of the view. What is dragged carries it, so a card or a task dropped on a view of
    /// another vault is refused (the ids of cards are paths, which two vaults can share).
    public var vaultIdentity: UUID { vault.id }

    /// Remembers what the view shows now, for a drag that starts. The drop builds its edit from this snapshot, not
    /// from what the view shows by then: when the note changed meanwhile, the edit is refused instead of replacing
    /// the other change.
    public func dragSnapshot() -> UUID {
        ViewDragSnapshots.shared.register(result)
    }

    /// Whether a card of a board with `layout` can be dropped here: the same kind of cards, grouped the same way.
    /// The edit is built from the source board, so a board grouped by another property (or by other lane tags)
    /// would have the lane written to the wrong place.
    private func acceptsDrop(of layout: KanbanLayout) -> Bool {
        guard case .kanban(let mine) = definition.layout, mine.items == layout.items, mine.by == layout.by else {
            return false
        }
        if case .tag = mine.by { return mine.lanes == layout.lanes }
        return true
    }

    public func moveCard(_ cardID: String, fromVault source: UUID, snapshot: UUID, toLane lane: String?) async {
        guard source == vaultIdentity, case .kanban(let board)? = ViewDragSnapshots.shared.result(snapshot),
            acceptsDrop(of: board.layout)
        else { return }
        do {
            // The destination can show other lanes than the source board: validate against its own.
            var destinationLanes: [String?]?
            if case .kanban(let mine)? = result { destinationLanes = mine.lanes.map(\.id) }
            await perform(try board.edit(movingCard: cardID, toLane: lane, destinationLaneIDs: destinationLanes))
        } catch {
            actionFailure = error
        }
    }

    public func moveEntry(_ entryID: String, fromVault source: UUID, snapshot: UUID, toDay day: TaskDate) async {
        guard source == vaultIdentity else { return }
        await moveEntry(entryID, snapshot: snapshot) { try $0.edit(movingEntry: entryID, toDay: day) }
    }

    /// Writes the edit that `edit` makes from the calendar shown when the move started (`snapshot`).
    func moveEntry(_ entryID: String, snapshot: UUID, edit: (CalendarModel) throws -> ViewEdit) async {
        guard case .calendar(let calendar)? = ViewDragSnapshots.shared.result(snapshot) else { return }
        do {
            await perform(try edit(calendar))
        } catch {
            actionFailure = error
        }
    }

    public func dismissFailure() { actionFailure = nil }

    /// Shows an error that is not of an edit (a view that could not be saved) in the same place.
    public func report(_ error: any Error) { actionFailure = error }

    private var tableResult: TableResult? {
        if case .table(let table)? = result { return table }
        return nil
    }

    /// ``setCell(row:column:text:)`` on the calling thread, for a window that is leaving the view or the vault.
    func setCellNow(row: TableRow, column: String, text: String) -> Bool {
        guard let table = tableResult, let position = table.columns.firstIndex(where: { $0.name == column }),
            row.cells.indices.contains(position), canEdit(column: column)
        else { return false }
        let value = ViewValue.parse(text, as: table.columns[position].type, locale: locale) ?? ViewValue.infer(text)
        guard value != row.cells[position] else { return true }
        guard !isBeingLocked(VaultPath.normalized(row.path)) else { return false }
        let edit = ViewEdit.setProperty(
            notePath: row.path, key: column, value: value.isEmpty ? nil : value,
            expected: .value(row.cells[position]))
        // The window may stay on the view: it shows the new value.
        defer { Task { await reload() } }
        do {
            _ = try ViewEditGate.perform { try ViewEditor(vault: vault).apply(edit) }
            return true
        } catch {
            actionFailure = error
            return false
        }
    }

    @discardableResult
    private func perform(_ edit: ViewEdit) async -> Bool {
        let vault = vault
        guard !isBeingLocked(VaultPath.normalized(edit.notePath)) else {
            actionFailure = ViewEditError.noteBeingLocked(path: edit.notePath)
            await reload()
            return false
        }
        var done = true
        do {
            _ = try await Task.detached(priority: .userInitiated) {
                try ViewEditGate.perform { try ViewEditor(vault: vault).apply(edit) }
            }.value
            actionFailure = nil
        } catch {
            actionFailure = error
            done = false
        }
        await reload()
        return done
    }

    // MARK: Saving

    func didSave(as name: String, text: String) {
        self.name = name
        hasBeenSaved = true
        savedText = text
        openedText = text
    }

    /// The file of the saved view has another text than the one the view was opened with, and the view has no edits:
    /// the view shows the new text.
    func adoptFileText(_ text: String) async {
        guard !hasEdits, case .success = ViewDefinition.parse(block: text) else { return }
        sourceText = text
        savedText = text
        openedText = text
        await setDefinition(text: text)
    }

    /// The saved view got another name.
    func didRename(to name: String) {
        self.name = name
    }

    /// The saved view was deleted: what is open is a view that was not saved.
    func didDelete() {
        name = nil
        savedText = nil
    }
}
