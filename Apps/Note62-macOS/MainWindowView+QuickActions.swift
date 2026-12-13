import EditorKit
import IntelligenceKit
import SharedUI
import SwiftUI

extension MainWindowView {
    /// The board and the calendar of tasks, like the icons of the ribbon.
    var viewCommands: [PaletteCommand] {
        [
            PaletteCommand(id: "taskBoard", title: String(localized: "Kanban Board of Tasks")) {
                session.openFixedView(.taskBoard)
            },
            PaletteCommand(id: "taskCalendar", title: String(localized: "Calendar of Tasks")) {
                session.openFixedView(.calendar)
            },
        ]
    }

    /// Move to Trash (the open note) and its undo (docs/09).
    var trashCommands: [PaletteCommand] {
        [
            PaletteCommand(
                id: "trashNote", title: String(localized: "Move to Trash"), isEnabled: session.openNotePath != nil
            ) {
                if let path = session.openNotePath { trashing.request(path, in: session) }
            },
            PaletteCommand(
                id: "archive", title: String(localized: "Move to Archive"), shortcut: "⌃⌘A",
                isEnabled: session.openNotePath.map { session.archiveOffer(for: $0) != .hidden } ?? false
            ) {
                if let path = session.openNotePath, let archiving = trashing.archive(path, in: session) {
                    refactor = archiving
                }
            },
            PaletteCommand(
                id: "undoTrash", title: String(localized: "Undo Move to Trash"), isEnabled: session.lastTrashed != nil
            ) {
                trashing.undo(in: session)
            },
        ]
    }

    /// Insert Badge: inserts a badge at the caret of the editor and asks for its color (docs/03).
    var insertBadgeCommand: PaletteCommand {
        PaletteCommand(
            id: "insertBadge", title: String(localized: "Insert Badge"),
            isEnabled: session.openNote != nil && viewMode != .preview
        ) {
            // the palette closes first: the list of colors needs the editor to be the first responder
            Task {
                try? await Task.sleep(for: .milliseconds(200))
                session.openNote?.editor.insertBadge()
            }
        }
    }

    /// A command for each quick action on the selection and on the note (docs/08). The context is read when the
    /// palette opens, so only what can run now is listed.
    var quickActionCommands: [PaletteCommand] {
        guard let agent else { return [] }
        agent.refreshContext()
        return QuickAction.allCases.flatMap { action in
            QuickActionTarget.allCases.map { target in
                PaletteCommand(
                    id: "quick.\(action.rawValue).\(target == .selection ? "selection" : "note")",
                    title: QuickActionText.title(action, target), isEnabled: agent.canRunQuickAction(on: target)
                ) {
                    runQuickAction(action, target)
                }
            }
        }
    }

    /// The submenu "AI" of the context menu of the editor, made when the menu opens (so it follows the selection).
    func editorContextMenu() -> EditorContextMenu? {
        guard let agent else { return nil }
        agent.refreshContext()
        let items = QuickActionTarget.allCases.flatMap { target in
            QuickAction.allCases.map { action in
                EditorMenuItem(
                    title: QuickActionText.title(action, target), isEnabled: agent.canRunQuickAction(on: target)
                ) {
                    runQuickAction(action, target)
                }
            }
        }
        return EditorContextMenu(title: String(localized: "AI Actions"), items: items)
    }

    /// Shows the agent panel, where the proposal appears, and starts the action.
    func runQuickAction(_ action: QuickAction, _ target: QuickActionTarget) {
        guard let agent else { return }
        agentPanelVisible = true
        inspectorTab = .agent
        agent.runQuickAction(action, on: target)
    }
}
