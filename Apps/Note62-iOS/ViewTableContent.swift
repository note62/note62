import SharedUI
import SwiftUI
import ThemeKit
import ViewsKit

/// A table of notes, read only: a list of cards with the chosen columns, on a wide window of the iPad a table. The
/// order is the one of the definition; a tap opens the note.
struct ViewTableContent: View {
    let model: ViewPanelModel
    let table: TableResult
    let open: (String, Int?) -> Void
    @Environment(\.themePalette) private var palette
    @ScaledMetric private var columnWidth: CGFloat = 140
    @ScaledMetric private var titleWidth: CGFloat = 220

    /// The narrowest window that shows a table instead of cards.
    private static let tableWidth: CGFloat = 640

    var body: some View {
        if table.rowCount == 0 {
            ContentUnavailableView(
                "No notes match", icon: .table,
                description: Text("Change the source or the filter in the definition of the view."))
        } else {
            GeometryReader { proxy in
                if UIDevice.current.userInterfaceIdiom == .pad, proxy.size.width >= Self.tableWidth {
                    grid
                } else {
                    cards
                }
            }
        }
    }

    private func text(_ value: ViewValue) -> String { value.localizedText(locale: model.locale) }

    private func cell(_ row: ViewsKit.TableRow, _ position: Int) -> ViewValue {
        row.cells.indices.contains(position) ? row.cells[position] : .empty
    }

    private func groupTitle(_ group: TableGroup) -> String {
        let key = group.key.isEmpty ? String(localized: "No value") : text(group.key)
        return "\(key) (\(group.rows.count))"
    }

    private func totals(_ totals: [TableTotal]) -> String {
        totals.map { "\($0.total.column) \($0.total.operation.rawValue): \(text($0.value))" }.joined(separator: ", ")
    }

    // MARK: Cards

    private var cards: some View {
        List {
            ForEach(Array(table.groups.enumerated()), id: \.offset) { _, group in
                Section {
                    ForEach(group.rows, id: \.noteID) { row in card(row) }
                    if table.groupColumn != nil, !group.totals.isEmpty { totalRow(group.totals) }
                } header: {
                    if table.groupColumn != nil { Text(groupTitle(group)) }
                }
            }
            if !table.totals.isEmpty { totalRow(table.totals) }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
    }

    private func card(_ row: ViewsKit.TableRow) -> some View {
        Button {
            open(row.path, nil)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(title(of: row)).font(.body.weight(.semibold)).foregroundStyle(palette.accent)
                ForEach(Array(table.columns.enumerated()), id: \.element.name) { position, column in
                    let value = cell(row, position)
                    if column.name != "title", !value.isEmpty {
                        LabeledContent(column.name, value: text(value))
                            .font(.footnote)
                            .foregroundStyle(palette.text)
                    }
                }
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .rowLine(leading: 16)
    }

    /// The title cell, or the file name when the view does not show the title column.
    private func title(of row: ViewsKit.TableRow) -> String {
        if let position = table.columns.firstIndex(where: { $0.name == "title" }) { return text(cell(row, position)) }
        return (row.path as NSString).deletingPathExtension
    }

    private func totalRow(_ values: [TableTotal]) -> some View {
        Text(totals(values))
            .font(.footnote)
            .foregroundStyle(palette.muted)
            .listRowBackground(Color.clear)
    }

    // MARK: Table of the iPad

    private func width(_ column: TableColumnInfo) -> CGFloat {
        column.name == "title" || column.name == "path" ? titleWidth : columnWidth
    }

    private var grid: some View {
        ScrollView([.horizontal, .vertical]) {
            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                Section {
                    ForEach(Array(table.groups.enumerated()), id: \.offset) { _, group in
                        if table.groupColumn != nil {
                            Text(groupTitle(group)).font(.subheadline.weight(.semibold)).padding(12)
                        }
                        ForEach(group.rows, id: \.noteID) { row in gridRow(row) }
                        if table.groupColumn != nil, !group.totals.isEmpty {
                            totalRow(group.totals).padding(12)
                        }
                    }
                    if !table.totals.isEmpty { totalRow(table.totals).padding(12) }
                } header: {
                    gridHeader
                }
            }
            .foregroundStyle(palette.text)
        }
    }

    private var gridHeader: some View {
        let own = palette.ownSurface(.tableHeadBG)
        return HStack(spacing: 0) {
            ForEach(table.columns, id: \.name) { column in
                Text(column.name)
                    .font(.caption.weight(.semibold))
                    .textCase(.uppercase)
                    .foregroundStyle((own ?? palette).muted)
                    .padding(.horizontal, 12)
                    .frame(width: width(column), alignment: .leading)
            }
        }
        .frame(minHeight: 32)
        .background(own?.background ?? palette.chrome)
        .accessibilityAddTraits(.isHeader)
    }

    private func gridRow(_ row: ViewsKit.TableRow) -> some View {
        Button {
            open(row.path, nil)
        } label: {
            HStack(spacing: 0) {
                ForEach(Array(table.columns.enumerated()), id: \.element.name) { position, column in
                    Text(text(cell(row, position)))
                        .font(.subheadline)
                        .lineLimit(2)
                        .foregroundStyle(column.name == "title" ? palette.accent : palette.text)
                        .padding(.horizontal, 12)
                        .frame(width: width(column), alignment: .leading)
                }
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .bottom) { ThinDivider(palette: palette) }
    }
}
