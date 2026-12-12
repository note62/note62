import SharedUI
import SwiftUI
import ThemeKit
import ViewsKit

/// Columns and grouping of a table.
struct TableControls: View {
    let query: ViewQueryEditorModel
    let table: TableLayout
    @Environment(\.chrome) private var chrome

    var body: some View {
        QueryRow(title: "Columns") {
            HStack(spacing: 6) {
                ForEach(table.columns, id: \.name) { column in
                    QueryChip(title: column.name, removeLabel: "Remove Column") {
                        Task { await query.edit { $0.removeColumn(named: column.name) } }
                    }
                }
                QueryTextField(placeholder: "Add column", value: "", width: 110, keepsRefused: true) { text in
                    guard !text.isBlank else { return false }
                    return await query.addColumn(named: text.trimmed)
                }
            }
            if table.columns.isEmpty {
                Text("Title and modified are shown.").foregroundStyle(chrome.muted)
            }
        }
        QueryRow(title: "Group by") {
            HStack(spacing: 6) {
                QueryTextField(placeholder: "No grouping", value: table.group?.column ?? "", width: 120) { text in
                    await query.edit { definition in
                        guard case .table(var layout) = definition.layout else { return }
                        layout.group =
                            text.isBlank
                            ? nil : ViewSort(column: text.trimmed, direction: layout.group?.direction ?? .ascending)
                        definition.layout = .table(layout)
                    }
                }
                if let group = table.group {
                    AppPopup(
                        options: [
                            (SortDirection.ascending, Text("Ascending")),
                            (SortDirection.descending, Text("Descending")),
                        ],
                        selection: Binding(
                            get: { group.direction },
                            set: { direction in
                                Task {
                                    await query.edit { definition in
                                        guard case .table(var layout) = definition.layout else { return }
                                        layout.group?.direction = direction
                                        definition.layout = .table(layout)
                                    }
                                }
                            })
                    )
                }
            }
        }
    }
}

/// What a board shows, how its lanes are made and the limit of cards of a lane.
struct KanbanControls: View {
    let query: ViewQueryEditorModel
    let board: KanbanLayout

    private enum Grouping: Hashable { case property, state, tag }

    @discardableResult
    private func change(_ change: @escaping (inout KanbanLayout) -> Void) async -> Bool {
        await query.edit { definition in
            guard case .kanban(var layout) = definition.layout else { return }
            change(&layout)
            definition.layout = .kanban(layout)
        }
    }

    var body: some View {
        QueryRow(title: "Cards") {
            AppPopup(
                options: [(KanbanItems.notes, Text("Notes")), (KanbanItems.tasks, Text("Tasks"))],
                selection: Binding(
                    get: { board.items },
                    set: { items in
                        Task {
                            // The lanes of the other kind of cards mean something else, so they are not kept.
                            await change {
                                $0.items = items
                                $0.by = items == .notes ? .property("status") : .state
                                $0.lanes = []
                            }
                        }
                    })
            )
        }
        QueryRow(title: "Lanes by") {
            HStack(spacing: 6) {
                switch board.by {
                case .property(let name):
                    QueryTextField(placeholder: "Property", value: name, width: 140) { text in
                        guard !text.isBlank else { return false }
                        return await change { $0.by = .property(text.trimmed) }
                    }
                case .state, .tag:
                    AppPopup(
                        options: [(Grouping.state, Text("State")), (Grouping.tag, Text("Tag"))],
                        selection: Binding(
                            get: { board.by == .tag ? Grouping.tag : Grouping.state },
                            set: { grouping in
                                Task {
                                    if grouping == .tag {
                                        // A board by tag needs lanes: they are made from the tags of the cards.
                                        await query.groupBoardByTag()
                                    } else {
                                        // The lanes by tag mean nothing for the states (docs/18).
                                        await change {
                                            $0.by = .state
                                            $0.lanes = []
                                        }
                                    }
                                }
                            })
                    )
                }
            }
        }
        QueryRow(title: "Lane order") {
            HStack(spacing: 8) {
                QueryTextField(
                    placeholder: "Values found", value: board.lanes.joined(separator: ", "), width: 260,
                    commit: { text in
                        let lanes = text.split(separator: ",").map { String($0).trimmed }.filter { !$0.isEmpty }
                        return await change { $0.lanes = lanes }
                    })
                QueryTextField(placeholder: "No limit", value: board.wip.map(String.init) ?? "", width: 80) { text in
                    if text.isBlank { return await change { $0.wip = nil } }
                    guard let wip = Int(text.trimmed) else { return false }
                    return await change { $0.wip = wip }
                }
                .accessibilityLabel(Text("Limit of cards in a lane"))
                .help(Text("Limit of cards in a lane"))
            }
        }
    }
}

/// The folder of the daily notes of a calendar.
struct CalendarControls: View {
    let query: ViewQueryEditorModel
    let calendar: CalendarLayout

    var body: some View {
        QueryRow(title: "Daily notes") {
            QueryTextField(placeholder: "Notes named by date", value: calendar.dailyFolder ?? "", width: 220) { text in
                await query.edit { definition in
                    definition.layout = .calendar(CalendarLayout(dailyFolder: text.isBlank ? nil : text.trimmed))
                }
            }
        }
    }
}

extension ViewDefinition {
    /// The table without the column; a table with none of them shows the default ones, which the editor says.
    fileprivate mutating func removeColumn(named name: String) {
        guard case .table(var layout) = self.layout else { return }
        layout.columns.removeAll { $0.name == name }
        self.layout = .table(layout)
    }
}
