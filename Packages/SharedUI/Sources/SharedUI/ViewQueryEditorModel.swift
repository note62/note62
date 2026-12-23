import Foundation
import Observation
import ViewsKit

/// The state of the editor of the definition of an open view (docs/09, docs/18): the text field and the visual
/// controls are two ways to change one text. The text is the source of truth and lives in
/// ``ViewPanelModel/sourceText``, so it survives closing the editor. A valid text is applied to the view after a
/// short pause in typing; a change of the controls is written to the text (and so shown in the text field) and
/// applied at once. The controls work only on a text written the way the editor writes it; for another writing the
/// user converts it first (``convertToEditorForm()``), and a text with something the controls cannot hold stays text
/// only.
@MainActor
@Observable
public final class ViewQueryEditorModel {
    public let panel: ViewPanelModel
    /// What the text field shows.
    public private(set) var text: String
    /// What the controls can do with ``text``.
    public private(set) var form: ViewQueryForm
    /// Why the last change of the controls was refused (the text and the view stayed as they were).
    public private(set) var rejection: ViewDefinitionError?
    /// A change of the controls that was refused for a reason other than the definition it would make.
    public private(set) var notice: Notice?

    public enum Notice: Sendable, Hashable {
        /// A column name with a `:` would read as a column with a type.
        case columnNameHasColon
        /// A board of tasks by tag needs lanes, and the cards of the view have no tags to take them from.
        case noTagsForLanes
    }

    /// Stable identities of the rows of filters and sort, so a row keeps its field when another one is removed.
    public private(set) var filterIDs: [UUID] = []
    public private(set) var sortIDs: [UUID] = []

    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private let pause: Duration
    @ObservationIgnored private let sleep: @Sendable (Duration) async -> Void

    /// - Parameters:
    ///   - pause: how long typing has to stop before the text is applied to the view.
    ///   - sleep: waits for it; tests replace it.
    public init(
        panel: ViewPanelModel, pause: Duration = .milliseconds(300),
        sleep: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    ) {
        self.panel = panel
        self.pause = pause
        self.sleep = sleep
        let text = panel.sourceText
        self.text = text
        self.form = ViewQueryForm.analyze(text)
        syncRowIDs()
    }

    /// The error in the text, if it is not valid; the view keeps the last valid definition meanwhile.
    public var textError: ViewDefinitionError? {
        if case .invalid(let error) = form { return error }
        return nil
    }

    /// The definition the controls change; `nil` unless the text is written the way the editor writes it.
    public var editableDefinition: ViewDefinition? {
        if case .visual(let definition) = form { return definition }
        return nil
    }

    /// The definition the controls show (disabled when it cannot be edited): the one of the text, or the last valid.
    public var shownDefinition: ViewDefinition {
        switch form {
        case .visual(let definition), .otherWriting(let definition), .textOnly(let definition, _): definition
        case .invalid: panel.definition
        }
    }

    /// Whether the text is valid and held by the controls, but written another way than the editor writes it.
    public var canConvert: Bool {
        if case .otherWriting = form { return true }
        return false
    }

    /// Why the controls are off for a valid text that has something they cannot hold; empty otherwise.
    public var textOnlyReasons: [TextOnlyReason] {
        if case .textOnly(_, let reasons) = form { return reasons }
        return []
    }

    /// The text field was edited. The text and what the controls can do with it change at once; a valid text is
    /// applied to the view after a pause in typing (a newer text replaces the one that waits), see ``settle()``.
    public func setText(_ newText: String) {
        followPanel()
        // Byte by byte: `==` takes a text and its other Unicode normalization for the same.
        guard !newText.utf8.elementsEqual(text.utf8) else { return }
        pending?.cancel()
        setSource(newText)
        rejection = nil
        notice = nil
        switch form {
        case .visual(let definition), .otherWriting(let definition), .textOnly(let definition, _):
            let (pause, sleep) = (pause, sleep)
            pending = Task {
                await sleep(pause)
                guard !Task.isCancelled else { return }
                await apply(definition, text: newText)
            }
        case .invalid:
            break
        }
    }

    /// The text of the view was changed under the editor (the saved view was changed in another window or on another
    /// device and the view took the new text): the editor shows and works on that text, not on the old one, so that
    /// the next edit does not write the old definition back.
    public func followPanel() {
        guard !panel.sourceText.utf8.elementsEqual(text.utf8) else { return }
        pending?.cancel()
        text = panel.sourceText
        form = ViewQueryForm.analyze(text)
        syncRowIDs()
        rejection = nil
        notice = nil
    }

    /// Waits until the view follows the last text.
    public func settle() async {
        await pending?.value
    }

    /// Writes the text the way the editor writes it, so that the controls can work on it. It means the same.
    public func convertToEditorForm() async {
        followPanel()
        guard case .otherWriting(let definition) = form else { return }
        pending?.cancel()
        setSource(definition.blockText)
        rejection = nil
        notice = nil
        await apply(definition, text: definition.blockText)
    }

    /// A change of the controls. It is written to the text only when the definition it makes is valid; otherwise
    /// nothing changes and ``rejection`` says why.
    /// - Returns: whether the change was accepted (also when it changes nothing).
    @discardableResult
    public func edit(_ change: (inout ViewDefinition) -> Void) async -> Bool {
        followPanel()
        guard case .visual(var definition) = form else { return false }
        change(&definition)
        notice = nil
        switch ViewQueryForm.commit(definition) {
        case .failure(let error):
            rejection = error
            return false
        case .success(let committed):
            rejection = nil
            guard committed != editableDefinition else { return true }
            pending?.cancel()
            setSource(committed.blockText)
            await apply(committed, text: committed.blockText)
            return true
        }
    }

    /// Adds a column to the table. A name with `:` would be read as a column with a type, which the controls do not
    /// set, so it is refused with a ``notice``.
    @discardableResult
    public func addColumn(named name: String) async -> Bool {
        guard !name.contains(":") else {
            notice = .columnNameHasColon
            return false
        }
        return await edit { definition in
            guard case .table(var layout) = definition.layout, !layout.columns.contains(where: { $0.name == name })
            else { return }
            layout.columns.append(ViewColumn(name: name))
            definition.layout = .table(layout)
        }
    }

    /// Adds a filter row; the row has its identity from the start.
    @discardableResult
    public func addFilter(_ filter: ViewFilter) async -> Bool {
        filterIDs.append(UUID())
        let accepted = await edit { $0.filters.append(filter) }
        if !accepted { syncRowIDs() }
        return accepted
    }

    @discardableResult
    public func removeFilter(at index: Int) async -> Bool {
        guard filterIDs.indices.contains(index) else { return false }
        let id = filterIDs.remove(at: index)
        let accepted = await edit { if $0.filters.indices.contains(index) { $0.filters.remove(at: index) } }
        if !accepted { filterIDs.insert(id, at: index) }
        return accepted
    }

    /// Changes the filter of the row `id`; `false` when the row is gone (its field applies its text as it goes).
    @discardableResult
    public func editFilter(_ id: UUID, _ change: (inout ViewFilter) -> Void) async -> Bool {
        guard let index = filterIDs.firstIndex(of: id) else { return false }
        return await edit { if $0.filters.indices.contains(index) { change(&$0.filters[index]) } }
    }

    /// The operand typed for the filter of the row `id`, for the operator it has now.
    @discardableResult
    public func setOperand(_ text: String, ofFilter id: UUID) async -> Bool {
        guard let index = filterIDs.firstIndex(of: id), shownDefinition.filters.indices.contains(index) else {
            return false
        }
        let current = shownDefinition.filters[index].condition.filterOperator
        guard current.hasOperand, let condition = FilterCondition(current, operand: text) else { return false }
        return await editFilter(id) { $0.condition = condition }
    }

    /// Changes the sort of the row `id`; `false` when the row is gone.
    @discardableResult
    public func editSort(_ id: UUID, _ change: (inout ViewSort) -> Void) async -> Bool {
        guard let index = sortIDs.firstIndex(of: id) else { return false }
        return await edit { if $0.sort.indices.contains(index) { change(&$0.sort[index]) } }
    }

    @discardableResult
    public func addSort(_ sort: ViewSort) async -> Bool {
        sortIDs.append(UUID())
        let accepted = await edit { $0.sort.append(sort) }
        if !accepted { syncRowIDs() }
        return accepted
    }

    @discardableResult
    public func removeSort(at index: Int) async -> Bool {
        guard sortIDs.indices.contains(index) else { return false }
        let id = sortIDs.remove(at: index)
        let accepted = await edit { if $0.sort.indices.contains(index) { $0.sort.remove(at: index) } }
        if !accepted { sortIDs.insert(id, at: index) }
        return accepted
    }

    /// Groups the cards of a board of tasks by tag. The lanes of a board by tag are required, so they are made in
    /// the same change from the tags of the cards the view shows now (the most used first, at most six). The
    /// lanes of the grouping by state mean nothing there, so they are not kept.
    @discardableResult
    public func groupBoardByTag() async -> Bool {
        // Tags that differ only in the case are one tag (as for the lanes of a board), counted together and shown
        // as written first.
        var counts: [String: Int] = [:]
        var spelling: [String: String] = [:]
        var order: [String] = []
        if case .kanban(let board)? = panel.result {
            for card in board.lanes.flatMap(\.cards) {
                for tag in card.tags {
                    let name = (tag.hasPrefix("#") ? String(tag.dropFirst()) : tag)
                        .precomposedStringWithCanonicalMapping
                    guard !name.isEmpty else { continue }
                    let key = name.lowercased()
                    if counts[key] == nil {
                        order.append(key)
                        spelling[key] = name
                    }
                    counts[key, default: 0] += 1
                }
            }
        }
        let lanes = order.enumerated().sorted {
            (counts[$0.element] ?? 0, -$0.offset) > (counts[$1.element] ?? 0, -$1.offset)
        }
        .compactMap { spelling[$0.element] }.prefix(6)
        guard !lanes.isEmpty else {
            notice = .noTagsForLanes
            return false
        }
        return await edit { definition in
            guard case .kanban(var board) = definition.layout else { return }
            board.by = .tag
            board.lanes = Array(lanes)
            definition.layout = .kanban(board)
        }
    }

    /// How the lanes of a board of tasks are made.
    public enum LaneGrouping: Sendable, Hashable { case state, tag }

    /// Makes the lanes of a board of tasks by state or by tag. Choosing the grouping the board has already changes
    /// nothing (the lanes it has stay, also the ones written by hand).
    @discardableResult
    public func setLaneGrouping(_ grouping: LaneGrouping) async -> Bool {
        if case .kanban(let board)? = editableDefinition?.layout {
            if board.by == .tag, grouping == .tag { return true }
            if board.by == .state, grouping == .state { return true }
        }
        switch grouping {
        case .tag:
            return await groupBoardByTag()
        case .state:
            // The lanes by tag mean nothing for the states (docs/18).
            return await edit { definition in
                guard case .kanban(var board) = definition.layout else { return }
                board.by = .state
                board.lanes = []
                definition.layout = .kanban(board)
            }
        }
    }

    /// The operator of a filter. Its value stays when the new operator can hold it; the same operator changes nothing.
    @discardableResult
    public func setFilterOperator(at index: Int, to newOperator: FilterOperator) async -> Bool {
        guard let definition = editableDefinition, definition.filters.indices.contains(index) else { return false }
        let current = definition.filters[index].condition
        if current.filterOperator == newOperator { return true }
        let operand = current.operand
        let value = newOperator == .withinLastDays && Int(operand) == nil ? "7" : operand
        guard let condition = FilterCondition(newOperator, operand: value) else { return false }
        return await edit { if $0.filters.indices.contains(index) { $0.filters[index].condition = condition } }
    }

    /// The kind of cards of a board. Choosing the kind the board has already changes nothing (the lanes stay);
    /// another kind starts with the lanes it means (the lanes of the other kind mean something else).
    @discardableResult
    public func setCardKind(_ items: KanbanItems) async -> Bool {
        await edit { definition in
            guard case .kanban(var board) = definition.layout, board.items != items else { return }
            board.items = items
            board.by = items == .notes ? .property("status") : .state
            board.lanes = []
            definition.layout = .kanban(board)
        }
    }

    private func setSource(_ newText: String) {
        text = newText
        panel.sourceText = newText
        form = ViewQueryForm.analyze(newText)
        syncRowIDs()
    }

    /// New identities for the rows when their number is not the number of the rows shown (the text was edited).
    private func syncRowIDs() {
        let definition = shownDefinition
        if filterIDs.count != definition.filters.count { filterIDs = definition.filters.map { _ in UUID() } }
        if sortIDs.count != definition.sort.count { sortIDs = definition.sort.map { _ in UUID() } }
    }

    /// Makes the view show `definition`, which `text` says. The panel is given that text, not a rewritten one.
    private func apply(_ definition: ViewDefinition, text: String) async {
        // A pause that was waiting when the editor was closed (and another opened) must not undo a newer text.
        guard panel.sourceText.utf8.elementsEqual(text.utf8), definition != panel.definition else { return }
        await panel.setDefinition(text: text)
    }
}
