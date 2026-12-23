#if canImport(AppKit) || canImport(UIKit)
import Foundation

/// What the editor adds to the menu of the text on iOS (docs/03), in groups that the menu separates: the rows and
/// columns of the table at the caret, then the actions of the app on the note. Nothing in a read-only note.
@MainActor
enum EditorTextMenu {
    static func groups(
        for session: EditorSession, configuration: EditorConfiguration, isEditable: Bool
    ) -> [[EditorMenuItem]] {
        guard isEditable else { return [] }
        let table = configuration.isPlainText ? [] : EditorTableMenu.items(for: session)
        let note = configuration.contextMenu?()?.noteItems ?? []
        return [table, note].filter { !$0.isEmpty }
    }
}
#endif
