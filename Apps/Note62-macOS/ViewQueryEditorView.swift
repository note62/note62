import SharedUI
import SwiftUI
import ThemeKit
import ViewsKit

/// The advanced part of the editor of the definition of an open view (docs/09, docs/18): the text of the definition,
/// shown under the bar on request. The controls of the bar (`ViewQuerySection`) and the text change the same text
/// (`ViewQueryEditorModel`), so a change in one shows in the other. The controls are off when the text cannot be
/// edited by them; the line under the text says why.
struct ViewQueryEditor: View {
    let query: ViewQueryEditorModel
    @Environment(\.chrome) private var chrome

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            textField
            status
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .chromeFont(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(chrome.chrome)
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

    private var statusMessage: QueryStatusMessage? {
        if let refusal = query.refusal { return refusal }
        if query.canConvert {
            return QueryStatusMessage(
                text: String(
                    localized: """
                        The text is written differently from how the editor writes it. \
                        Convert it to use the controls of the bar; the meaning stays.
                        """), symbol: "info.circle")
        }
        let reasons = query.textOnlyReasons
        if !reasons.isEmpty {
            let text = reasons.map { ViewText.message($0) }.joined(separator: " ")
            return QueryStatusMessage(
                text: String(localized: "This view can only be edited as text. \(text)"), symbol: "info.circle")
        }
        return nil
    }

    /// The keys the parser takes for the layout of the shown view, so the field says what can be written in it.
    private var keyHint: String {
        let common = ViewDefinition.commonKeys
        let keys =
            switch query.shownDefinition.layout {
            case .table: common + ViewDefinition.tableKeys
            case .kanban: common + ViewDefinition.kanbanKeys
            case .calendar: common.filter { $0 != "sort" && $0 != "limit" } + ViewDefinition.calendarKeys
            }
        return keys.joined(separator: ", ")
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
            Text("Keys for this type of view: \(keyHint)")
                .foregroundStyle(chrome.muted)
                .textSelection(.enabled)
            Text("The same text as in a view block in a note. A change here or in the bar shows in the other at once.")
                .foregroundStyle(chrome.muted)
            if let guide = URL(string: "https://github.com/note62/note62/blob/main/docs/pruvodce/mac.md#pohledy") {
                Link("How a view is written", destination: guide)
            }
        }
    }
}

/// A line that says why a change or the text was refused (the advanced text and the popovers of the bar show it).
struct QueryStatusMessage {
    let text: String
    let symbol: String
    var isError = false
}

extension ViewQueryEditorModel {
    /// The error of the text, a refused change or a notice; `nil` when there is nothing to correct.
    var refusal: QueryStatusMessage? {
        if let error = textError {
            return QueryStatusMessage(
                text: String(
                    localized:
                        "Line \(error.line), column \(error.column): \(ViewBlockTexts.definitionErrorText(error.kind))"
                ),
                symbol: "exclamationmark.triangle.fill", isError: true)
        }
        if let rejection {
            return QueryStatusMessage(
                text: String(
                    localized:
                        "This change cannot be applied: \(ViewBlockTexts.definitionErrorText(rejection.kind))"),
                symbol: "exclamationmark.triangle.fill", isError: true)
        }
        if let notice {
            return QueryStatusMessage(
                text: ViewText.message(notice), symbol: "exclamationmark.triangle.fill", isError: true)
        }
        return nil
    }
}

/// The controls of one button of the bar: they only call `ViewQueryEditorModel.edit(_:)`. They are off when the text
/// is not written the way the editor writes it.
struct ViewQuerySection: View {
    let query: ViewQueryEditorModel
    let section: ViewBarSection
    @Environment(\.chrome) private var chrome

    private var definition: ViewDefinition { query.shownDefinition }

    private func edit(_ change: @escaping (inout ViewDefinition) -> Void) {
        Task { await query.edit(change) }
    }

    /// A property to start a new filter or sort with: tasks have their own fields (docs/18).
    private var starterField: String {
        if case .kanban(let board) = definition.layout, board.items == .tasks { return "text" }
        if case .calendar = definition.layout { return "text" }
        return "title"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if query.editableDefinition == nil {
                Text("The text of the view is written differently from how the editor writes it. Use Advanced.")
                    .foregroundStyle(chrome.muted)
                    .frame(maxWidth: 380, alignment: .leading)
            }
            if let refusal = query.refusal {
                Label {
                    Text(refusal.text).fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: refusal.symbol)
                }
                .foregroundStyle(chrome.dangerText)
                .frame(maxWidth: 380, alignment: .leading)
            }
            Group {
                switch section {
                case .filter:
                    sourceRows
                    filterRows
                case .sort: sortRows
                case .group: groupRows
                case .properties: propertyRows
                }
            }
            .disabled(query.editableDefinition == nil)
            .opacity(query.editableDefinition == nil ? 0.5 : 1)
        }
        .padding(14)
        .chromeFont(12)
        .frame(minWidth: 380, alignment: .leading)
    }

    @ViewBuilder private var groupRows: some View {
        switch definition.layout {
        case .table(let table): TableGroupControls(query: query, table: table)
        case .kanban(let board): KanbanControls(query: query, board: board)
        case .calendar: EmptyView()
        }
    }

    @ViewBuilder private var propertyRows: some View {
        switch definition.layout {
        case .table(let table): TableColumnsControls(query: query, table: table)
        case .calendar(let calendar): CalendarControls(query: query, calendar: calendar)
        case .kanban: EmptyView()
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

    private func chooseOperator(_ newOperator: FilterOperator) {
        Task { await query.setFilterOperator(at: index, to: newOperator) }
    }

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
                    set: { chooseOperator($0) })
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
