import SharedUI
import SwiftUI
import ThemeKit
import ViewsKit

/// The editor of the definition of an open view (docs/09, docs/18): filters, sort and grouping by clicking, and the
/// text of the definition beside it. Both change the same text (`ViewQueryEditorModel`), so a change in one shows
/// in the other at once. A definition the visual part cannot hold is edited as text only, and the editor says why.
struct ViewQueryEditor: View {
    let query: ViewQueryEditorModel
    @Environment(\.chrome) private var chrome
    @State private var draft = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            visual
            textField
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .chromeFont(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(chrome.chrome)
    }

    @ViewBuilder private var visual: some View {
        if let definition = query.editableDefinition {
            ViewQueryControlsView(query: query, definition: definition)
            if let rejection = query.rejection {
                Label {
                    Text("This change cannot be applied: \(ViewDefinitionError.explanation(of: rejection.kind))")
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                }
                .foregroundStyle(chrome.dangerText)
            }
        } else if case .invalid = query.form {
            Label("Fix the text below to use the editor.", systemImage: "info.circle")
                .foregroundStyle(chrome.muted)
        } else {
            VStack(alignment: .leading, spacing: 4) {
                Label("This view can only be edited as text.", systemImage: "info.circle")
                    .chromeFont(12, .medium)
                ForEach(query.textOnlyReasons, id: \.self) { reason in
                    Text(ViewText.message(reason)).foregroundStyle(chrome.muted)
                }
            }
        }
    }

    private var textField: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Text of the view").chromeFont(12, .medium).foregroundStyle(chrome.muted)
            TextEditor(text: $draft)
                .font(.system(size: 12, design: .monospaced))
                .scrollContentBackground(.hidden)
                .autocorrectionDisabled()
                .padding(4)
                .frame(height: 112)
                .background(RoundedRectangle(cornerRadius: AppButtonStyle.radius).fill(chrome.control))
                .overlay(RoundedRectangle(cornerRadius: AppButtonStyle.radius).strokeBorder(chrome.border))
                .onChange(of: draft) { query.setText(draft) }
                .onChange(of: query.text, initial: true) { if draft != query.text { draft = query.text } }
                .accessibilityLabel(Text("Text of the view"))
            if let error = query.textError {
                Label(
                    "Line \(error.line), column \(error.column): \(ViewDefinitionError.explanation(of: error.kind))",
                    systemImage: "exclamationmark.triangle.fill"
                )
                .foregroundStyle(chrome.dangerText)
            } else {
                Text("The same text as in a view block in a note. A change here or above shows in the other at once.")
                    .foregroundStyle(chrome.muted)
            }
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
                QueryTextField(placeholder: "Add tag", value: "", width: 110) { text in
                    let tag = text.trimmed.trimmingPrefix("#")
                    guard !tag.isEmpty else { return }
                    await query.edit { if !$0.source.tags.contains(String(tag)) { $0.source.tags.append(String(tag)) } }
                }
            }
        }
    }

    // MARK: Filters and sort

    @ViewBuilder private var filterRows: some View {
        QueryRow(title: "Filters") {
            ForEach(Array(definition.filters.enumerated()), id: \.offset) { index, filter in
                FilterRow(query: query, index: index, filter: filter)
            }
            Button {
                edit { $0.filters.append(ViewFilter(field: starterField, condition: .isNotEmpty)) }
            } label: {
                Label("Add Filter", systemImage: "plus")
            }
            .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
        }
    }

    @ViewBuilder private var sortRows: some View {
        QueryRow(title: "Sort") {
            ForEach(Array(definition.sort.enumerated()), id: \.offset) { index, sort in
                SortRow(query: query, index: index, sort: sort)
            }
            HStack(spacing: 8) {
                Button {
                    edit { $0.sort.append(ViewSort(column: starterField)) }
                } label: {
                    Label("Add Sort", systemImage: "plus")
                }
                .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                Text("Limit").foregroundStyle(chrome.muted)
                QueryTextField(
                    placeholder: "No limit", value: definition.limit.map(String.init) ?? "", width: 80,
                    commit: { text in
                        if text.isBlank {
                            await query.edit { $0.limit = nil }
                        } else if let limit = Int(text.trimmed) {
                            await query.edit { $0.limit = limit }
                        }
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
                guard !text.isBlank else { return }
                await query.edit { if $0.filters.indices.contains(index) { $0.filters[index].field = text.trimmed } }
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
                        return
                    }
                    await query.edit {
                        if $0.filters.indices.contains(index) { $0.filters[index].condition = condition }
                    }
                }
            }
            QueryIconButton(symbol: "xmark", label: "Remove Filter") {
                Task { await query.edit { if $0.filters.indices.contains(index) { $0.filters.remove(at: index) } } }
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
                guard !text.isBlank else { return }
                await query.edit { if $0.sort.indices.contains(index) { $0.sort[index].column = text.trimmed } }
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
                Task { await query.edit { if $0.sort.indices.contains(index) { $0.sort.remove(at: index) } } }
            }
        }
    }
}
