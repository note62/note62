#if canImport(AppKit) || canImport(UIKit)
import Foundation

/// The items of the context menu that work on the table at the caret; the menu has none outside a table. The
/// commands for columns add their items to `items(for:)`.
@MainActor
enum EditorTableMenu {
    static func items(for session: EditorSession) -> [EditorMenuItem] {
        let available = session.availableTableRowActions()
        guard !available.isEmpty else { return [] }
        return TableRowAction.allCases.map { action in
            EditorMenuItem(title: title(of: action), isEnabled: available.contains(action)) {
                session.editTableRow(action)
            }
        }
    }

    static func title(of action: TableRowAction) -> String {
        switch action {
        case .insertAbove: String(localized: "table.insertRowAbove", bundle: .module)
        case .insertBelow: String(localized: "table.insertRowBelow", bundle: .module)
        case .delete: String(localized: "table.deleteRow", bundle: .module)
        }
    }
}
#endif
