import AppKit
import SharedUI
import SwiftUI
import VaultKit

// The actions on a note or a folder (docs/09, "Správa poznámek na Macu"). One list feeds the menu "…" of the note
// bar, the context menu of the tree and the File menu, so a new action is one more entry in `NoteActionList`.

/// One action on an item of the vault.
struct NoteAction: Identifiable {
    /// The actions are shown in groups, a divider between them.
    enum Group: Int, CaseIterable { case manage, protection, export, remove }
    /// The menus that offer the action.
    enum Place: Hashable { case noteMenu, contextMenu, tabMenu, fileMenu }

    let id: String
    let group: Group
    let title: LocalizedStringKey
    var role: ButtonRole?
    var shortcut: KeyboardShortcut?
    var places: Set<Place> = [.noteMenu, .contextMenu]
    var isEnabled = true
    /// A row that only tells something (no action): shown first in its group.
    var status: String?
    /// Decides `isEnabled` when the button is drawn in the menu, not when the list is made: for a check that reads
    /// the note (the list of every row of the tree is made with the tree).
    var enabledWhenShown: (@MainActor () -> Bool)?
    let perform: () -> Void
}

/// What the actions need: the session, the things the window does for them (`ItemActions`) and the lock dialog.
@MainActor
struct NoteActionList {
    let session: VaultSession
    let items: ItemActions
    let lockFlow: Binding<LockFlow?>?
    /// The shortcuts (⌘⌫, ⌃⌘A) are only for the File menu (the list of the focused tree): in the editor ⌘⌫ deletes
    /// text, and no other menu may claim a key a second time.
    var withShortcut = false
    /// ⌃⌘A does not collide with text editing, so the list of the open note may have it as well.
    var archiveShortcut = false
    /// Exports the open note to a PDF (asks where to save it): only the menu "…" of the note bar passes it, and it
    /// is nil for a note that may not be exported (a locked one).
    var exportPDF: (@MainActor @Sendable () -> Void)?
    /// The same for a Word document (DOCX), next to the PDF.
    var exportDOCX: (@MainActor @Sendable () -> Void)?

    /// Archive: a move into the folder with the role Archive. Without such a folder the action stays and explains how
    /// to get one; for a locked note, or one that is busy, it is disabled; for what is in the archive already it is
    /// not offered.
    private func archiveAction(for path: String) -> NoteAction? {
        let offer = session.archiveOffer(for: path)
        if offer == .hidden { return nil }
        var enabled = false
        switch offer {
        case .available, .unavailable(.noFolder), .unavailable(.hasRole): enabled = true
        default: break
        }
        return NoteAction(
            id: "archive", group: .manage, title: "Move to Archive",
            shortcut: withShortcut || archiveShortcut ? KeyboardShortcut("a", modifiers: [.command, .control]) : nil,
            places: [.noteMenu, .contextMenu, .tabMenu, .fileMenu], isEnabled: enabled
        ) { items.archive(path) }
    }

    /// Add to or remove from the favorites (docs/09): for notes and files of diagrams. ⇧⌘B belongs only to the
    /// File menu, like the shortcuts of the other actions.
    private func favoriteAction(for path: String) -> NoteAction? {
        guard session.canFavorite(path) else { return nil }
        let isFavorite = session.isFavorite(path)
        return NoteAction(
            id: "favorite", group: .manage, title: isFavorite ? "Remove from Favorites" : "Add to Favorites",
            shortcut: withShortcut || archiveShortcut ? KeyboardShortcut("b", modifiers: [.command, .shift]) : nil,
            places: [.noteMenu, .contextMenu, .tabMenu, .fileMenu], isEnabled: session.canChangeFavorites
        ) { session.toggleFavorite(path) }
    }

    /// The actions on a selection of several items (docs/09, "Soubory"): only those that make sense for more than
    /// one (Rename and Open in a tab are for one item). A folder and something inside it count as the folder.
    func actions(forSelection paths: [String]) -> [NoteAction] {
        let targets = TreeSelection.topLevel(paths)
        guard targets.count > 1 else { return targets.first.map(actions(for:)) ?? [] }
        var list: [NoteAction] = []
        if let change = session.favoriteChange(for: targets) {
            let add = change == .add
            list.append(
                NoteAction(
                    id: "favorite", group: .manage, title: add ? "Add to Favorites" : "Remove from Favorites",
                    shortcut: withShortcut ? KeyboardShortcut("b", modifiers: [.command, .shift]) : nil,
                    places: [.contextMenu, .fileMenu], isEnabled: session.canChangeFavorites
                ) { session.setFavorite(targets, add) })
        }
        list.append(
            NoteAction(id: "move", group: .manage, title: "Move…", places: [.contextMenu, .fileMenu]) {
                items.moveMany(targets)
            })
        list.append(
            NoteAction(
                id: "trash", group: .remove, title: "Move to Trash", role: .destructive,
                shortcut: withShortcut ? KeyboardShortcut(.delete, modifiers: .command) : nil,
                places: [.contextMenu, .fileMenu]
            ) { items.trashMany(targets) })
        return list
    }

    /// Copy Link (docs/09): the link with the ID of the note goes to the pasteboard. A note without an ID gets one
    /// first, written into that note only.
    private func copyLink(_ path: String) {
        let (session, fail) = (session, items.fail)
        Task { @MainActor in
            switch await session.linkForCopy(path) {
            case .success(let link):
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(link.urlString, forType: .string)
            case .failure(let failure):
                fail(failure.message)
            }
        }
    }

    /// The password protection of a note: its state and removing it, or protecting it.
    private func protectionActions(forNote path: String, isLocked: Bool) -> [NoteAction] {
        let unlocked = session.locks.state == .unlocked
        var list: [NoteAction] = []
        if isLocked {
            let state = unlocked ? String(localized: "Unlocked for this session") : String(localized: "Locked")
            list.append(
                NoteAction(
                    id: "protectionState", group: .protection, title: "Protected with a password",
                    places: [.noteMenu],
                    status: "\(String(localized: "Protected with a password")) · \(state)"
                ) {})
            list.append(
                NoteAction(
                    id: "unprotect", group: .protection, title: "Remove Password Protection…",
                    isEnabled: unlocked && lockFlow != nil
                ) { lockFlow?.wrappedValue = .unlockForGood(path: path, isFolder: false) })
        } else {
            list.append(
                NoteAction(
                    id: "protect", group: .protection, title: "Protect with Password…", isEnabled: lockFlow != nil
                ) { lockFlow?.wrappedValue = .lock(path: path, isFolder: false) })
        }
        return list
    }

    func actions(for path: String) -> [NoteAction] {
        guard let item = session.root.item(at: path), !path.isEmpty else { return [] }
        var list: [NoteAction] = [
            NoteAction(id: "rename", group: .manage, title: "Rename…") { items.rename(path) },
            NoteAction(id: "move", group: .manage, title: "Move…") { items.move(path) },
        ]
        if let archive = archiveAction(for: path) { list.insert(archive, at: 2) }
        if let favorite = favoriteAction(for: path) { list.insert(favorite, at: 0) }
        let unlocked = session.locks.state == .unlocked
        switch item.kind {
        case .note:
            if session.canSaveAsTemplate(path) {
                list.append(
                    NoteAction(id: "saveAsTemplate", group: .manage, title: "Save as Template…") {
                        items.saveAsTemplate(path)
                    })
            }
            list += protectionActions(forNote: path, isLocked: item.isLocked)
        case .folder:
            if session.canChangeLocalTasks(path) {
                let marked = session.hasLocalTasks(path)
                list.append(
                    NoteAction(
                        id: "localTasks", group: .manage,
                        title: marked ? "Show Tasks in Overviews" : "Tasks Only in Notes", places: [.contextMenu]
                    ) { try? session.setLocalTasks(path, enabled: !marked) })
            }
            list.append(
                NoteAction(
                    id: "protect", group: .protection, title: "Protect Folder with Password…",
                    isEnabled: lockFlow != nil
                ) { lockFlow?.wrappedValue = .lock(path: path, isFolder: true) })
            list.append(
                NoteAction(
                    id: "unprotect", group: .protection, title: "Remove Folder Password Protection…",
                    isEnabled: unlocked && lockFlow != nil
                ) { lockFlow?.wrappedValue = .unlockForGood(path: path, isFolder: true) })
        case .attachment:
            break
        }
        if item.kind == .note, !item.isLocked, session.canCopyLink(path) {
            list.append(
                NoteAction(
                    id: "copyLink", group: .export, title: "Copy Link",
                    places: [.noteMenu, .contextMenu, .tabMenu, .fileMenu]
                ) { copyLink(path) })
        }
        if item.kind == .note, path == session.openNotePath, let exportPDF {
            list.append(
                NoteAction(id: "exportPDF", group: .export, title: "Export as PDF…", places: [.noteMenu]) {
                    exportPDF()
                })
        }
        if item.kind == .note, path == session.openNotePath, let exportDOCX {
            list.append(
                NoteAction(id: "exportDOCX", group: .export, title: "Export as Word…", places: [.noteMenu]) {
                    exportDOCX()
                })
        }
        if item.kind == .note, session.offersCompletedTaskCleanup(path) {
            list.append(
                NoteAction(
                    id: "deleteCompletedTasks", group: .remove, title: "Delete Completed and Cancelled Tasks…",
                    places: [.contextMenu],
                    enabledWhenShown: { (session.completedTaskCount(inNote: path) ?? 0) > 0 },
                    perform: { items.deleteCompletedTasks(path) }))
        }
        if item.kind != .attachment {
            list.append(
                NoteAction(
                    id: "trash", group: .remove, title: "Move to Trash", role: .destructive,
                    shortcut: withShortcut ? KeyboardShortcut(.delete, modifiers: .command) : nil,
                    places: [.noteMenu, .contextMenu, .tabMenu, .fileMenu]
                ) { items.trash(path) })
        }
        return list
    }
}

/// The buttons of a list of actions, a divider between the groups. Only the actions of `place` are shown.
struct NoteActionButtons: View {
    let actions: [NoteAction]
    let place: NoteAction.Place

    var body: some View {
        let shown = actions.filter { $0.places.contains(place) }
        ForEach(Array(NoteAction.Group.allCases.enumerated()), id: \.element) { position, group in
            let members = shown.filter { $0.group == group }
            if !members.isEmpty {
                if position > 0, shown.contains(where: { $0.group.rawValue < group.rawValue }) { Divider() }
                ForEach(members) { action in
                    if let status = action.status {
                        Text(verbatim: status)
                    } else if let enabled = action.enabledWhenShown {
                        LazilyEnabledButton(action: action, enabled: enabled)
                    } else {
                        Button(role: action.role, action: action.perform) { Text(action.title) }
                            .optionalShortcut(action.shortcut)
                            .disabled(!action.isEnabled)
                    }
                }
            }
        }
    }
}

/// A button whose state is decided when it is drawn (``NoteAction/enabledWhenShown``).
private struct LazilyEnabledButton: View {
    let action: NoteAction
    let enabled: @MainActor () -> Bool

    var body: some View {
        Button(role: action.role, action: action.perform) { Text(action.title) }
            .optionalShortcut(action.shortcut)
            .disabled(!action.isEnabled || !enabled())
    }
}

extension View {
    /// `keyboardShortcut` with an optional shortcut.
    @ViewBuilder fileprivate func optionalShortcut(_ shortcut: KeyboardShortcut?) -> some View {
        if let shortcut { keyboardShortcut(shortcut) } else { self }
    }
}

extension FocusedValues {
    /// The actions on the item selected in the tree, while the tree has the focus (File menu, ⌘⌫).
    @Entry var treeItemActions: [NoteAction]?
    /// The actions on the open note, for the File menu while the focus is elsewhere (no shortcut).
    @Entry var openNoteActions: [NoteAction]?
}
