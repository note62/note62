import EditorKit
import IntelligenceKit
import SharedUI
import SwiftUI
import VaultKit

extension MainWindowView {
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
            favoriteCommand,
            PaletteCommand(
                id: "undoTrash", title: String(localized: "Undo Move to Trash"), isEnabled: session.lastTrashed != nil
            ) {
                trashing.undo(in: session)
            },
        ]
    }

    /// Add to Favorites or Remove from Favorites for the open note (docs/09).
    private var favoriteCommand: PaletteCommand {
        let path = session.openNotePath
        let isFavorite = path.map(session.isFavorite) ?? false
        return PaletteCommand(
            id: "favorite",
            title: isFavorite ? String(localized: "Remove from Favorites") : String(localized: "Add to Favorites"),
            shortcut: "⇧⌘B", isEnabled: path.map(session.canFavorite) == true && session.canChangeFavorites
        ) {
            if let path { session.toggleFavorite(path) }
        }
    }

    /// New Diagram (Mermaid, PlantUML): a new file with the skeleton of the language, opened in the editor (docs/05).
    func newDiagramCommand(_ language: DiagramFile) -> PaletteCommand {
        PaletteCommand(id: "newDiagram-\(language.rawValue)", title: language.paletteTitle) {
            newItem = session.newItemModel(.diagram(language))
        }
    }

    /// New Template, Save as Template and a new note from every template (docs/03).
    var templateCommands: [PaletteCommand] {
        let path = session.openNotePath
        return [
            PaletteCommand(id: "newTemplate", title: String(localized: "New Template…")) {
                newItem = session.newTemplateModel()
            },
            PaletteCommand(
                id: "saveAsTemplate", title: String(localized: "Save as Template…"),
                isEnabled: path.map(session.canSaveAsTemplate) == true
            ) {
                if let path { newItem = session.saveAsTemplateModel(for: path) }
            },
        ]
            + session.templates.map { template in
                PaletteCommand(
                    id: "insertTemplate:" + template.path,
                    title: String(localized: "Insert Template: \(template.name)"),
                    isEnabled: AttachmentPicker.isAvailable(in: session, viewMode: viewMode)
                ) {
                    // the palette closes first: the editor has to be the one with the caret
                    Task {
                        try? await Task.sleep(for: .milliseconds(200))
                        session.openNote?.editor.insertTemplate(template.path)
                    }
                }
            }
            + session.templates.map { template in
                PaletteCommand(
                    id: "template:" + template.path,
                    title: String(localized: "New Note from Template: \(template.name)")
                ) {
                    newItem = session.newItemModel(.template(template.path))
                }
            }
    }

    /// Insert Badge: inserts a badge at the caret of the editor and asks for its color (docs/03).
    var insertBadgeCommand: PaletteCommand {
        PaletteCommand(
            id: "insertBadge", title: String(localized: "Insert Badge"),
            isEnabled: session.openNote?.isPlainText == false && viewMode != .preview
        ) {
            // the palette closes first: the list of colors needs the editor to be the first responder
            Task {
                try? await Task.sleep(for: .milliseconds(200))
                session.openNote?.editor.insertBadge()
            }
        }
    }

    /// Insert Attachment…: picks files and inserts them at the caret, in the page or as links (docs/03). Only in
    /// the editor and the split view.
    var insertAttachmentCommand: PaletteCommand {
        PaletteCommand(
            id: "insertAttachment", title: String(localized: "Insert Attachment…"), shortcut: "⇧⌘U",
            isEnabled: AttachmentPicker.isAvailable(in: session, viewMode: viewMode)
        ) {
            // the palette closes first: the editor has to be the one with the caret
            Task {
                try? await Task.sleep(for: .milliseconds(200))
                session.openNote?.editor.requestAttachmentPicker()
            }
        }
    }

    /// Align Table: pads the cells of the table at the caret so that the columns line up (docs/02). It does
    /// nothing when the caret is in no table.
    var alignTableCommand: PaletteCommand {
        PaletteCommand(
            id: "alignTable", title: String(localized: "Align Table"),
            isEnabled: session.openNote?.isPlainText == false && viewMode != .preview
        ) {
            // the palette closes first: the edit has to land in the editor that has the caret
            Task {
                try? await Task.sleep(for: .milliseconds(200))
                session.openNote?.editor.alignTable()
            }
        }
    }

    /// Insert Row Above, Insert Row Below, Delete Row (docs/03): they are listed only when the caret is in a table
    /// and the command applies to its row. What works is read once, when the palette is built. The commands for
    /// columns go next to them.
    var tableRowCommands: [PaletteCommand] {
        let available =
            session.openNote?.isPlainText == false && viewMode != .preview
            ? session.openNote?.editor.availableTableRowActions() ?? [] : []
        return TableRowAction.allCases.map { tableRowCommand($0, available: available) }
    }

    private func tableRowCommand(_ action: TableRowAction, available: [TableRowAction]) -> PaletteCommand {
        let title: String
        let shortcut: String
        switch action {
        case .insertAbove: (title, shortcut) = (String(localized: "Insert Table Row Above"), "⇧⌥⌘↩")
        case .insertBelow: (title, shortcut) = (String(localized: "Insert Table Row Below"), "⌥⌘↩")
        case .delete: (title, shortcut) = (String(localized: "Delete Table Row"), "⌥⌘⌫")
        }
        return PaletteCommand(
            id: "tableRow.\(action)", title: title, shortcut: shortcut, isEnabled: available.contains(action)
        ) {
            // the palette closes first: the edit has to land in the editor that has the caret
            Task {
                try? await Task.sleep(for: .milliseconds(200))
                session.openNote?.editor.editTableRow(action)
            }
        }
    }

    /// Insert Column Left/Right, Delete Column, Move Column Left/Right (docs/03): listed only when the caret is in a
    /// table and the command applies to its column (not in a table with merged cells). What works is read once,
    /// when the palette is built.
    var tableCommands: [PaletteCommand] { tableRowCommands + tableColumnCommands }

    var tableColumnCommands: [PaletteCommand] {
        let available =
            session.openNote?.isPlainText == false && viewMode != .preview
            ? session.openNote?.editor.availableTableColumnActions() ?? [] : []
        return TableColumnAction.allCases.map { tableColumnCommand($0, available: available) }
    }

    private func tableColumnCommand(_ action: TableColumnAction, available: [TableColumnAction]) -> PaletteCommand {
        let title: String
        let shortcut: String
        switch action {
        case .insertLeft: (title, shortcut) = (String(localized: "Insert Table Column Left"), "⇧⌥⌘←")
        case .insertRight: (title, shortcut) = (String(localized: "Insert Table Column Right"), "⇧⌥⌘→")
        case .delete: (title, shortcut) = (String(localized: "Delete Table Column"), "⌃⌥⌘⌫")
        case .moveLeft: (title, shortcut) = (String(localized: "Move Table Column Left"), "⌃⌥⌘←")
        case .moveRight: (title, shortcut) = (String(localized: "Move Table Column Right"), "⌃⌥⌘→")
        }
        return PaletteCommand(
            id: "tableColumn.\(action)", title: title, shortcut: shortcut, isEnabled: available.contains(action)
        ) {
            // the palette closes first: the edit has to land in the editor that has the caret
            Task {
                try? await Task.sleep(for: .milliseconds(200))
                session.openNote?.editor.editTableColumn(action)
            }
        }
    }

    /// A command for each quick action on the selection and on the note (docs/08). The context is read when the
    /// palette opens, so only what can run now is listed.
    var quickActionCommands: [PaletteCommand] {
        guard let agent else { return [] }
        agent.refreshContext()
        return QuickAction.allCases.flatMap { action in
            QuickActionTarget.allCases.filter { action.worksOnSelection || $0 == .note }.map { target in
                PaletteCommand(
                    id: "quick.\(action.rawValue).\(target == .selection ? "selection" : "note")",
                    title: QuickActionText.title(action, target), isEnabled: agent.canRunQuickAction(on: target)
                ) {
                    runQuickAction(action, target)
                }
            }
        }
    }

    /// What the window adds to the context menu of the editor, made when the menu opens (so it follows the selection
    /// and the note): "Delete Completed and Cancelled Tasks…" (docs/07, #1097) and the submenu "AI".
    func editorContextMenu() -> EditorContextMenu? {
        var noteItems: [EditorMenuItem] = []
        if let path = session.openNotePath, let count = session.completedTaskCount(inNote: path) {
            noteItems.append(
                EditorMenuItem(
                    title: String(localized: "Delete Completed and Cancelled Tasks…"), isEnabled: count > 0
                ) {
                    trashing.requestCompletedTasks(path, in: session)
                })
        }
        guard let agent else {
            return noteItems.isEmpty ? nil : EditorContextMenu(title: "", items: [], noteItems: noteItems)
        }
        agent.refreshContext()
        let items = QuickActionTarget.allCases.flatMap { target in
            QuickAction.allCases.filter { $0.worksOnSelection || target == .note }.map { action in
                EditorMenuItem(
                    title: QuickActionText.title(action, target), isEnabled: agent.canRunQuickAction(on: target)
                ) {
                    runQuickAction(action, target)
                }
            }
        }
        return EditorContextMenu(title: String(localized: "AI Actions"), items: items, noteItems: noteItems)
    }

    /// With an agent set up the panel opens on it, with the last agent and conversation (nothing is sent, the agent
    /// starts with the first message); with none the tab of the panel stays as the person left it (docs/08).
    func openOnLastUsed(_ panel: AgentPanelModel, settings: AgentSettingsModel) async {
        await settings.refreshAllKeys()
        if await panel.restoreLastUsed(), agent === panel { inspectorTab = .agent }
    }

    /// Shows the agent panel, where the proposal appears, and starts the action.
    func runQuickAction(_ action: QuickAction, _ target: QuickActionTarget) {
        guard let agent else { return }
        agentPanelVisible = true
        inspectorTab = .agent
        agent.runQuickAction(action, on: target) { path, name in
            // The suggested title is a rename: the dialog asks, and shows what else changes (links), before it renames.
            guard let model = session.renameModel(for: path) else { return false }
            model.name = name
            refactor = model
            return true
        }
    }
}
