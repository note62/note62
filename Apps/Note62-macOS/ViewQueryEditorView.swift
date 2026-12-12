import SharedUI
import SwiftUI
import ThemeKit
import ViewsKit

/// The editor of the definition of an open view (docs/09, docs/18): filters, sort and grouping by clicking, and the
/// text of the definition beside it. Both change the same text (`ViewQueryEditorModel`), so a change in one shows
/// in the other. The controls are always there (the panel does not jump while the user types) and are off when the
/// text cannot be edited by them; the line under them says why.
struct ViewQueryEditor: View {
    let query: ViewQueryEditorModel
    @Environment(\.chrome) private var chrome

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // The text first: the controls above it would push it around as rows of filters and sort come and go.
            textField
            status
            ViewQueryControlsView(query: query, definition: query.shownDefinition)
                .disabled(query.editableDefinition == nil)
                .opacity(query.editableDefinition == nil ? 0.5 : 1)
            saveStatus
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .chromeFont(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(chrome.chrome)
    }

    /// Whether what is edited is saved, and under what name.
    private var saveStatus: some View {
        let model = query.panel
        let text: String
        if let name = model.name {
            text =
                model.hasUnsavedChanges
                ? String(localized: "Unsaved changes of the view “\(name)”. Save them with Save in the header.")
                : String(localized: "Saved as the view “\(name)”.")
        } else {
            text = String(localized: "This view is not saved. Save it with Save View… in the header.")
        }
        return Text(text).foregroundStyle(chrome.muted)
    }

    /// One line of a fixed height: why the controls are off, why a change was refused, or the error of the text.
    private var status: some View {
        HStack(alignment: .top, spacing: 8) {
            if let message = statusMessage {
                Label {
                    Text(message.text).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: message.symbol)
                }
                .foregroundStyle(message.isError ? chrome.dangerText : chrome.muted)
            }
            Spacer(minLength: 0)
            if query.canConvert {
                Button("Convert to the Form of the Editor") { Task { await query.convertToEditorForm() } }
                    .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
            }
        }
        .frame(maxWidth: .infinity, minHeight: 34, alignment: .topLeading)
    }

    private struct Message {
        let text: String
        let symbol: String
        var isError = false
    }

    private var statusMessage: Message? {
        if let error = query.textError {
            return Message(
                text: String(
                    localized:
                        "Line \(error.line), column \(error.column): \(ViewBlockTexts.definitionErrorText(error.kind))"
                ),
                symbol: "exclamationmark.triangle.fill", isError: true)
        }
        if let rejection = query.rejection {
            return Message(
                text: String(
                    localized:
                        "This change cannot be applied: \(ViewBlockTexts.definitionErrorText(rejection.kind))"),
                symbol: "exclamationmark.triangle.fill", isError: true)
        }
        if let notice = query.notice {
            return Message(text: ViewText.message(notice), symbol: "exclamationmark.triangle.fill", isError: true)
        }
        if query.canConvert {
            return Message(
                text: String(
                    localized: """
                        The text is written differently from how the editor writes it. \
                        Convert it to use the controls above; the meaning stays.
                        """), symbol: "info.circle")
        }
        let reasons = query.textOnlyReasons
        if !reasons.isEmpty {
            let text = reasons.map { ViewText.message($0) }.joined(separator: " ")
            return Message(
                text: String(localized: "This view can only be edited as text. \(text)"), symbol: "info.circle")
        }
        return nil
    }

    private var textField: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Text of the view").chromeFont(12, .medium).foregroundStyle(chrome.muted)
            DefinitionTextEditor(
                text: Binding(get: { query.text }, set: { query.setText($0) }), textColor: chrome.text,
                accessibilityLabel: String(localized: "Text of the view")
            )
            .frame(height: 112)
            .background(RoundedRectangle(cornerRadius: AppButtonStyle.radius).fill(chrome.control))
            .overlay(RoundedRectangle(cornerRadius: AppButtonStyle.radius).strokeBorder(chrome.border))
            Text("The same text as in a view block in a note. A change here or above shows in the other at once.")
                .foregroundStyle(chrome.muted)
        }
    }
}

/// The controls of the visual part: they only call `ViewQueryEditorModel.edit(_:)`.
private struct ViewQueryControlsView: View {
    let query: ViewQueryEditorModel
    let definition: ViewDefinition
    @Environment(\.chrome) private var chrome

    private func edit(_ change: @escaping (inout ViewDefinition) -> Void) {
        Task { await query.edit(change) }
    }

    private var listsRows: Bool {
        if case .calendar = definition.layout { return false }
        return true
    }

    /// A property to start a new filter or sort with: tasks have their own fields (docs/18).
    private var starterField: String {
        if case .kanban(let board) = definition.layout, board.items == .tasks { return "text" }
        if case .calendar = definition.layout { return "text" }
        return "title"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            sourceRows
            filterRows
            if listsRows { sortRows }
            switch definition.layout {
            case .table(let table): TableControls(query: query, table: table)
            case .kanban(let board): KanbanControls(query: query, board: board)
            case .calendar(let calendar): CalendarControls(query: query, calendar: calendar)
            }
        }
    }

    // MARK: Source

    @ViewBuilder private var sourceRows: some View {
        QueryRow(title: "Folder") {
            HStack(spacing: 8) {
                QueryTextField(placeholder: "Whole vault", value: definition.source.folder ?? "", width: 220) { text in
                    await query.edit { $0.source.folder = text.isBlank ? nil : text.trimmed }
                }
                Button {
                    edit { $0.source.includesSubfolders.toggle() }
                } label: {
                    Label("Subfolders", systemImage: definition.source.includesSubfolders ? "checkmark" : "xmark")
                }
                .buttonStyle(
                    AppButtonStyle(definition.source.includesSubfolders ? .selected : .secondary, palette: chrome)
                )
                .accessibilityValue(definition.source.includesSubfolders ? Text("Included") : Text("Not included"))
            }
        }
        QueryRow(title: "Tags") {
            HStack(spacing: 6) {
                ForEach(definition.source.tags, id: \.self) { tag in
                    QueryChip(title: "#" + tag, removeLabel: "Remove Tag") {
                        edit { $0.source.tags.removeAll { $0 == tag } }
                    }
                }
                QueryTextField(placeholder: "Add tag", value: "", width: 110, keepsRefused: true) { text in
                    let tag = text.trimmed.trimmingPrefix("#")
                    guard !tag.isEmpty else { return false }
                    return await query.edit {
                        if !$0.source.tags.contains(String(tag)) { $0.source.tags.append(String(tag)) }
                    }
                }
            }
        }
    }

    // MARK: Filters and sort

    @ViewBuilder private var filterRows: some View {
        QueryRow(title: "Filters") {
            ForEach(Array(zip(query.filterIDs, definition.filters).enumerated()), id: \.element.0) { index, row in
                FilterRow(query: query, index: index, filter: row.1)
            }
            Button {
                Task { await query.addFilter(ViewFilter(field: starterField, condition: .isNotEmpty)) }
            } label: {
                Label("Add Filter", systemImage: "plus")
            }
            .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
        }
    }

    @ViewBuilder private var sortRows: some View {
        QueryRow(title: "Sort") {
            ForEach(Array(zip(query.sortIDs, definition.sort).enumerated()), id: \.element.0) { index, row in
                SortRow(query: query, index: index, sort: row.1)
            }
            HStack(spacing: 8) {
                Button {
                    Task { await query.addSort(ViewSort(column: starterField)) }
                } label: {
                    Label("Add Sort", systemImage: "plus")
                }
                .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                Text("Limit").foregroundStyle(chrome.muted)
                QueryTextField(
                    placeholder: "No limit", value: definition.limit.map(String.init) ?? "", width: 80,
                    commit: { text in
                        if text.isBlank { return await query.edit { $0.limit = nil } }
                        guard let limit = Int(text.trimmed) else { return false }
                        return await query.edit { $0.limit = limit }
                    })
            }
        }
    }
}

private struct FilterRow: View {
    let query: ViewQueryEditorModel
    let index: Int
    let filter: ViewFilter

    var body: some View {
        HStack(spacing: 6) {
            QueryTextField(placeholder: "Property", value: filter.field, width: 120) { text in
                guard !text.isBlank else { return false }
                return await query.edit {
                    if $0.filters.indices.contains(index) { $0.filters[index].field = text.trimmed }
                }
            }
            AppPopup(
                options: FilterOperator.allCases.map { ($0, ViewText.title(of: $0)) },
                selection: Binding(
                    get: { filter.condition.filterOperator },
                    set: { newOperator in
                        let operand = filter.condition.operand
                        let value = newOperator == .withinLastDays && Int(operand) == nil ? "7" : operand
                        guard let condition = FilterCondition(newOperator, operand: value) else { return }
                        Task {
                            await query.edit {
                                if $0.filters.indices.contains(index) { $0.filters[index].condition = condition }
                            }
                        }
                    })
            )
            if filter.condition.filterOperator.hasOperand {
                QueryTextField(placeholder: "Value", value: filter.condition.operand, width: 140) { text in
                    guard let condition = FilterCondition(filter.condition.filterOperator, operand: text) else {
                        return false
                    }
                    return await query.edit {
                        if $0.filters.indices.contains(index) { $0.filters[index].condition = condition }
                    }
                }
            }
            QueryIconButton(symbol: "xmark", label: "Remove Filter") {
                Task { await query.removeFilter(at: index) }
            }
        }
    }
}

private struct SortRow: View {
    let query: ViewQueryEditorModel
    let index: Int
    let sort: ViewSort

    var body: some View {
        HStack(spacing: 6) {
            QueryTextField(placeholder: "Property", value: sort.column, width: 120) { text in
                guard !text.isBlank else { return false }
                return await query.edit {
                    if $0.sort.indices.contains(index) { $0.sort[index].column = text.trimmed }
                }
            }
            AppPopup(
                options: [
                    (SortDirection.ascending, Text("Ascending")), (SortDirection.descending, Text("Descending")),
                ],
                selection: Binding(
                    get: { sort.direction },
                    set: { direction in
                        Task {
                            await query.edit {
                                if $0.sort.indices.contains(index) { $0.sort[index].direction = direction }
                            }
                        }
                    })
            )
            QueryIconButton(symbol: "xmark", label: "Remove Sort") {
                Task { await query.removeSort(at: index) }
            }
        }
    }
}
