#if canImport(AppKit) || canImport(UIKit)
import Foundation

/// The items of the context menu that work on the table at the caret; the menu has none outside a table.
@MainActor
enum EditorTableMenu {
    static func items(for session: EditorSession) -> [EditorMenuItem] {
        let rows = session.availableTableRowActions()
        guard !rows.isEmpty else { return [] }
        let columns = session.availableTableColumnActions()
        let rowItems = TableRowAction.allCases.map { action in
            EditorMenuItem(title: title(of: action), isEnabled: rows.contains(action)) {
                session.editTableRow(action)
            }
        }
        let columnItems = TableColumnAction.allCases.map { action in
            EditorMenuItem(title: title(of: action), isEnabled: columns.contains(action)) {
                session.editTableColumn(action)
            }
        }
        return rowItems + columnItems
    }

    static func title(of action: TableRowAction) -> String {
        switch action {
        case .insertAbove: String(localized: "table.insertRowAbove", bundle: .module)
        case .insertBelow: String(localized: "table.insertRowBelow", bundle: .module)
        case .delete: String(localized: "table.deleteRow", bundle: .module)
        }
    }

    static func title(of action: TableColumnAction) -> String {
        switch action {
        case .insertLeft: String(localized: "table.insertColumnLeft", bundle: .module)
        case .insertRight: String(localized: "table.insertColumnRight", bundle: .module)
        case .delete: String(localized: "table.deleteColumn", bundle: .module)
        case .moveLeft: String(localized: "table.moveColumnLeft", bundle: .module)
        case .moveRight: String(localized: "table.moveColumnRight", bundle: .module)
        }
    }
}
#endif
