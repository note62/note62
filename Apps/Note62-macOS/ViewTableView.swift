import SharedUI
import SwiftUI
import ThemeKit
import ViewsKit

/// A table of notes (docs/18): the columns are properties of the frontmatter and built-in values. A property
/// is edited in place; the value is written to the frontmatter of the note.
struct ViewTableView: View {
    @Environment(\.chrome) private var chrome
    let session: VaultSession
    let model: ViewPanelModel
    let table: TableResult

    private func width(_ column: TableColumnInfo) -> CGFloat {
        switch column.name {
        case "title": 240
        case "path": 260
        case "tags", "area": 180
        default: 140
        }
    }

    var body: some View {
        if table.rowCount == 0 {
            ContentUnavailableView(
                "No notes match", icon: .table,
                description: Text("Change the source or the filter in the definition of the view.")
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView([.horizontal, .vertical]) {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                    Section {
                        ForEach(Array(table.groups.enumerated()), id: \.offset) { _, group in
                            if table.groupColumn != nil { groupHeader(group) }
                            ForEach(group.rows, id: \.noteID) { row in
                                tableRow(row)
                            }
                            if !group.totals.isEmpty, table.groupColumn != nil { totals(group.totals) }
                        }
                        if !table.totals.isEmpty { totals(table.totals) }
                    } header: {
                        headerRow
                    }
                }
                .padding(.bottom, 16)
            }
            .background(chrome.background)
        }
    }

    private var headerRow: some View {
        let own = chrome.ownSurface(.tableHeadBG)
        return HStack(spacing: 0) {
            ForEach(table.columns, id: \.name) { column in
                Text(column.name)
                    .chromeFont(11, .semibold)
                    .textCase(.uppercase)
                    .tracking(0.66)
                    .foregroundStyle((own ?? chrome).muted)
                    .lineLimit(1)
                    .padding(.horizontal, 12)
                    .frame(width: width(column), alignment: .leading)
            }
        }
        .frame(height: 30)
        .background(own?.background ?? chrome.chrome)
        .overlay(alignment: .bottom) { ThinDivider(palette: chrome) }
    }

    private func groupHeader(_ group: TableGroup) -> some View {
        HStack(spacing: 6) {
            Text(group.key.isEmpty ? String(localized: "No value") : group.key.localizedText(locale: model.locale))
                .fontWeight(.semibold)
            Text("\(group.rows.count)").foregroundStyle(chrome.muted)
        }
        .chromeFont(12)
        .padding(.horizontal, 12)
        .frame(height: 32, alignment: .leading)
    }

    private func totals(_ totals: [TableTotal]) -> some View {
        HStack(spacing: 0) {
            ForEach(table.columns, id: \.name) { column in
                let total = totals.first { $0.total.column == column.name }
                Text(
                    total.map { "\($0.total.operation.rawValue): \($0.value.localizedText(locale: model.locale))" }
                        ?? ""
                )
                .chromeFont(11, .medium)
                .foregroundStyle(chrome.muted)
                .padding(.horizontal, 12)
                .frame(width: width(column), alignment: .leading)
            }
        }
        .frame(height: 26)
    }

    private func tableRow(_ row: ViewsKit.TableRow) -> some View {
        HStack(spacing: 0) {
            ForEach(Array(table.columns.enumerated()), id: \.element.name) { position, column in
                cell(
                    row: row, column: column, value: row.cells.indices.contains(position) ? row.cells[position] : .empty
                )
                .frame(width: width(column), alignment: .leading)
            }
        }
        .frame(height: 32)
        .overlay(alignment: .bottom) { ThinDivider(palette: chrome) }
    }

    @ViewBuilder private func cell(row: ViewsKit.TableRow, column: TableColumnInfo, value: ViewValue) -> some View {
        if column.name == "title" {
            Button {
                session.open(row.path)
            } label: {
                Text(value.localizedText(locale: model.locale)).lineLimit(1).foregroundStyle(chrome.accent)
                    .padding(.horizontal, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(row.path)
        } else if model.canEdit(column: column.name) {
            ViewTableCell(session: session, model: model, row: row, column: column.name, value: value)
        } else {
            Text(value.localizedText(locale: model.locale)).lineLimit(1)
                .foregroundStyle(chrome.muted)
                .padding(.horizontal, 12)
        }
    }
}

/// One editable cell: the text is written when Return is pressed or the field loses the focus.
private struct ViewTableCell: View {
    @Environment(\.chrome) private var chrome
    let session: VaultSession
    let model: ViewPanelModel
    let row: ViewsKit.TableRow
    let column: String
    let value: ViewValue

    /// What the field shows; the session writes it when the view goes away with the field focused.
    @State private var edit = FieldEdit()
    /// The text that was written last and the index has not shown yet: Return and the loss of the focus must not
    /// write it twice (the second write would be refused, the file no longer has the value the row shows).
    @State private var written: String?
    /// The row and value the edit started from; the write is checked against them, not against what the index
    /// shows when it is committed (the note may have changed on disk meanwhile, and the edit must not replace that).
    @State private var baseline = CellEditBaseline()
    @FocusState private var focused: Bool

    private var isValid: Bool { model.accepts(edit.text, inColumn: column) }

    /// What the field shows for a value: dates and numbers the way the person writes them, which is also what
    /// `ViewPanelModel.setCell` reads back (the file keeps its own form).
    private func fieldText(_ value: ViewValue) -> String { value.editText(locale: model.locale) }

    var body: some View {
        TextField("", text: Binding(get: { edit.text }, set: { edit.text = $0 }))
            .textFieldStyle(.plain)
            .focused($focused)
            .padding(.horizontal, 12)
            .frame(maxHeight: .infinity)
            .background(focused ? chrome.accent.opacity(0.08) : .clear)
            .overlay(alignment: .trailing) {
                if focused, !isValid {
                    AppIconView(.errorCircle).foregroundStyle(chrome.danger).padding(
                        .trailing, 6
                    )
                    .help("This is not a value of the type of the column.")
                }
            }
            .onAppear { if !edit.isActive { edit.text = fieldText(value) } }
            .onChange(of: value) {
                written = nil
                if !focused { edit.text = fieldText(value) }
            }
            // Written by the session while the field stays: the edit is over. A text that was not stored gives way to
            // the value; neither is written again by the loss of the focus.
            .onChange(of: edit.isActive) {
                guard !edit.isActive, let stored = edit.stored, focused else { return }
                baseline.end()
                if !stored { edit.text = fieldText(value) }
                written = stored ? edit.text : nil
                focused = false
            }
            .onSubmit(commit)
            .onChange(of: focused) {
                if focused {
                    baseline.begin(row: row, value: value)
                    hold()
                } else {
                    commit()
                    baseline.end()
                }
            }
            .onChange(of: edit.text) {
                if focused, edit.text != fieldText(value) {
                    baseline.begin(row: row, value: value)
                    hold()
                }
            }
            .accessibilityLabel(Text(column))
    }

    /// Hands what is typed to the session, with the state the edit started from.
    private func hold() {
        let start = baseline.expectation(currentRow: row, currentValue: value)
        model.beginCellEdit(edit, row: start.row, column: column, value: start.value, in: session)
    }

    private func commit() {
        edit.cancel()
        let start = baseline.expectation(currentRow: row, currentValue: value)
        guard edit.text != fieldText(start.value), edit.text != written else { return }
        guard isValid else {
            edit.text = fieldText(value)
            baseline.end()
            return
        }
        let typed = edit.text
        written = typed
        baseline.end()
        Task {
            // A refused or failed write leaves the old value in the file: the cell shows it again.
            if await !model.setCell(row: start.row, column: column, text: typed) {
                written = nil
                edit.text = fieldText(value)
            }
        }
    }
}
