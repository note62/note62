import SharedUI
import SwiftUI
import ThemeKit
import VaultKit

// Moving notes and folders to the trash of the vault and taking them back (docs/09, "Přesunout do koše na Macu"). The
// session does the work (`VaultSession.moveToTrash`, the same as on the iPhone); this file asks, tells and offers the way
// back.

/// What a row, a menu or a command can ask of the window.
struct ItemActions {
    var trash: (String) -> Void = { _ in }
    var undoTrash: () -> Void = {}
    var rename: (String) -> Void = { _ in }
    /// The rename in place (a double-click on a name): its state, how it starts and how the dialog takes over.
    var inline = InlineRenameModel()
    var beginRename: (String, InlineRenameModel.Place) -> Void = { _, _ in }
    var showRename: (RefactorModel) -> Void = { _ in }
    var saveAsTemplate: (String) -> Void = { _ in }
    var move: (String) -> Void = { _ in }
    var archive: (String) -> Void = { _ in }
    /// The same for a selection of several items (docs/09, "Soubory").
    var trashMany: ([String]) -> Void = { _ in }
    var moveMany: ([String]) -> Void = { _ in }
    /// Asks before it deletes the completed and cancelled tasks of a note (docs/07, #1097).
    var deleteCompletedTasks: (String) -> Void = { _ in }
    /// Tells the user what could not be done (the alert of the window).
    var fail: (String) -> Void = { _ in }
}

extension EnvironmentValues {
    @Entry var itemActions = ItemActions()
}

/// The questions and failures of the trash, shown by `ItemManagement`.
@MainActor
@Observable
final class ItemTrashing {
    /// A folder asks before it goes to the trash: it takes all its notes along.
    struct Folder: Identifiable {
        let path: String
        let name: String
        let notes: Int
        /// The other files in it (images, PDFs, ...).
        let attachments: Int
        var id: String { path }
    }

    var folder: Folder?
    let inlineRename = InlineRenameModel()
    /// The completed and cancelled tasks of a note wait for the confirmation of their deletion (#1097).
    struct CompletedTasks: Identifiable {
        let path: String
        let count: Int
        var id: String { path }
    }

    var completedTasks: CompletedTasks?
    /// A selection that includes a folder asks once before it goes to the trash.
    var selection: BulkTrashPlan?
    /// The dialog of a move of a selection into a folder.
    var bulkMove: BulkMoveModel?
    var failure: String?
    /// The failure is that the password protected notes are locked: the alert offers to unlock them (docs/16).
    var offersUnlock = false
    /// No folder has the role Archive: the window says how to get one.
    var explainsArchive = false

    func fail(_ text: String, unlock: Bool = false) {
        failure = text
        offersUnlock = unlock
    }

    func request(_ path: String, in session: VaultSession) {
        switch session.trashRequest(for: path) {
        case .refused(let error): fail(ItemText.message(error), unlock: error == .lockedNote)
        case .confirmFolder(let name, let notes, let attachments):
            folder = Folder(path: path, name: name, notes: notes, attachments: attachments)
        case .go: move(path, in: session)
        }
    }

    /// Several items: a folder among them asks once, otherwise they go at once; what cannot go is told afterwards.
    func requestMany(_ paths: [String], in session: VaultSession) {
        let plan = session.bulkTrashPlan(for: paths)
        if plan.targets.isEmpty {
            fail(BulkText.notTrashed(plan.refused), unlock: plan.refused.contains(where: \.needsUnlock))
        } else if plan.needsConfirmation {
            selection = plan
        } else {
            moveMany(paths, in: session)
        }
    }

    func moveMany(_ paths: [String], in session: VaultSession) {
        Task {
            let outcome = await session.moveItemsToTrash(paths)
            if !outcome.failures.isEmpty {
                fail(BulkText.notTrashed(outcome.failures), unlock: outcome.failures.contains(where: \.needsUnlock))
            }
        }
    }

    /// The move of the item into the archive, or the explanation why there is none (the window shows it).
    func archive(_ path: String, in session: VaultSession) -> RefactorModel? {
        switch session.archiveOffer(for: path) {
        case .available: return session.archiveModel(for: path)
        case .unavailable(.noFolder): explainsArchive = true
        case .unavailable(let block): failure = block.message
        case .hidden: break
        }
        return nil
    }

    func move(_ path: String, in session: VaultSession) {
        Task {
            do { try await session.moveToTrash(path) } catch {
                let error = (error as? ItemError) ?? .other(error.localizedDescription)
                fail(ItemText.message(error), unlock: error == .lockedNote)
            }
        }
    }

    /// Asks to delete the completed and cancelled tasks of the note, with their number; nothing when it has none.
    func requestCompletedTasks(_ path: String, in session: VaultSession) {
        guard let count = session.completedTaskCount(inNote: path), count > 0 else { return }
        completedTasks = CompletedTasks(path: path, count: count)
    }

    func deleteCompletedTasks(_ path: String, in session: VaultSession) {
        Task {
            do { try await session.deleteCompletedTasks(inNote: path) } catch {
                fail(ItemText.message(.other(error.localizedDescription)))
            }
        }
    }

    /// Takes back the last trashed item (⌘Z in the tree, the bar, the palette).
    func undo(in session: VaultSession) {
        Task {
            let before = session.lastTrashed
            do { try await session.restoreLastTrashed() } catch {
                failure = ItemText.message((error as? ItemError) ?? .other(error.localizedDescription))
                session.giveUpFailedUndo(of: before)
            }
        }
    }
}

/// Gives the window the actions on notes and folders, the dialogs of the trash and the bar that offers the way back.
struct ItemManagement: ViewModifier {
    let session: VaultSession
    let model: ItemTrashing
    @Binding var refactor: RefactorModel?
    let lockFlow: Binding<LockFlow?>
    @Binding var newItem: NewItemModel?
    @Environment(\.openSettings) private var openSettings

    var actions: ItemActions {
        ItemActions(
            trash: { model.request($0, in: session) },
            undoTrash: { model.undo(in: session) },
            rename: { path in
                // A locked note (or a folder that holds one) needs the unlocked notes: the user is offered that.
                if session.needsUnlock(toChange: path) {
                    model.fail(RefactorText.message(.lockedNote), unlock: true)
                } else if let renaming = session.renameModel(for: path) {
                    refactor = renaming
                }
            },
            inline: model.inlineRename,
            beginRename: { path, place in
                if model.inlineRename.begin(path, at: place, in: session) == .needsUnlock {
                    model.fail(RefactorText.message(.lockedNote), unlock: true)
                }
            },
            showRename: { refactor = $0 },
            saveAsTemplate: { newItem = session.saveAsTemplateModel(for: $0) },
            move: { path in
                if session.needsUnlock(toChange: path) {
                    model.fail(RefactorText.message(.lockedNote), unlock: true)
                } else if let moving = session.moveChooser(for: path) {
                    refactor = moving
                }
            },
            archive: { path in
                if let archiving = model.archive(path, in: session) { refactor = archiving }
            },
            trashMany: { model.requestMany($0, in: session) },
            moveMany: { model.bulkMove = session.bulkMoveModel(for: $0) },
            deleteCompletedTasks: { model.requestCompletedTasks($0, in: session) },
            fail: { model.failure = $0 })
    }

    func body(content: Content) -> some View {
        let items = actions
        let openNote = session.openNotePath.map {
            NoteActionList(session: session, items: items, lockFlow: lockFlow, archiveShortcut: true)
                .actions(for: $0)
        }
        content
            .environment(\.itemActions, items)
            .focusedSceneValue(\.openNoteActions, openNote)
            .overlay(alignment: .bottom) { TrashUndoBar(session: session, undo: items.undoTrash) }
            .animation(.easeOut(duration: 0.15), value: session.showsTrashBar)
            .confirmationDialog(
                model.folder.map { Text("Move “\($0.name)” to the trash?") } ?? Text(verbatim: ""),
                isPresented: Binding(get: { model.folder != nil }, set: { if !$0 { model.folder = nil } }),
                titleVisibility: .visible, presenting: model.folder
            ) { folder in
                Button("Move to Trash", role: .destructive) { model.move(folder.path, in: session) }
                Button("Cancel", role: .cancel) {}
            } message: { folder in
                if folder.attachments > 0 {
                    Text(
                        "The folder and its notes (\(folder.notes)) go to the trash of the vault, with other files (\(folder.attachments))."
                    )
                } else {
                    Text("The folder and its notes (\(folder.notes)) go to the trash of the vault.")
                }
            }
            .modifier(CompletedTasksDialog(session: session, model: model))
            .confirmationDialog(
                Text(verbatim: BulkText.trashQuestion(model.selection?.targets.count ?? 0)),
                isPresented: Binding(get: { model.selection != nil }, set: { if !$0 { model.selection = nil } }),
                titleVisibility: .visible, presenting: model.selection
            ) { plan in
                Button("Move to Trash", role: .destructive) { model.moveMany(plan.paths, in: session) }
                Button("Cancel", role: .cancel) {}
            } message: { plan in
                Text(verbatim: BulkText.trashMessage(notes: plan.notes, attachments: plan.attachments))
            }
            .sheet(item: Binding(get: { model.bulkMove }, set: { model.bulkMove = $0 })) { move in
                BulkMoveSheet(model: move, session: session) { failures in
                    model.bulkMove = nil
                    if !failures.isEmpty {
                        model.fail(BulkText.notMoved(failures), unlock: failures.contains(where: \.needsUnlock))
                    }
                }
                .solidPopover()
            }
            .alert(
                "There is no folder for the archive",
                isPresented: Binding(get: { model.explainsArchive }, set: { model.explainsArchive = $0 })
            ) {
                Button("Open Settings") {
                    UserDefaults.standard.set(SettingsSection.folders.rawValue, forKey: SettingsSection.storageKey)
                    openSettings()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("No folder has the role Archive. Choose one in Settings › Folders and Roles.")
            }
            .alert(
                "The change could not be made",
                isPresented: Binding(
                    get: { model.failure != nil },
                    set: {
                        if !$0 {
                            model.failure = nil
                            model.offersUnlock = false
                        }
                    })
            ) {
                if model.offersUnlock {
                    Button("Unlock…") { lockFlow.wrappedValue = .unlockAll }
                    Button("Cancel", role: .cancel) {}
                } else {
                    Button("OK", role: .cancel) {}
                }
            } message: {
                Text(model.failure ?? "")
            }
    }
}

/// Asks before the completed and cancelled tasks of a note are deleted (docs/07).
private struct CompletedTasksDialog: ViewModifier {
    let session: VaultSession
    let model: ItemTrashing

    func body(content: Content) -> some View {
        content.confirmationDialog(
            model.completedTasks.map { Text("Delete \($0.count) completed and cancelled tasks?") }
                ?? Text(verbatim: ""),
            isPresented: Binding(get: { model.completedTasks != nil }, set: { if !$0 { model.completedTasks = nil } }),
            titleVisibility: .visible, presenting: model.completedTasks
        ) { request in
            Button("Delete", role: .destructive) { model.deleteCompletedTasks(request.path, in: session) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text(
                // swiftlint:disable:next line_length
                "Each task goes with its subtasks and nested lines. A task with an unfinished task under it stays, with everything under it."
            )
        }
    }
}

extension View {
    func itemManagement(
        _ session: VaultSession, model: ItemTrashing, refactor: Binding<RefactorModel?>,
        lockFlow: Binding<LockFlow?>, newItem: Binding<NewItemModel?>
    ) -> some View {
        modifier(
            ItemManagement(session: session, model: model, refactor: refactor, lockFlow: lockFlow, newItem: newItem))
    }
}

/// The notice that follows a move to the trash: what went there, and the way back for a while.
struct TrashUndoBar: View {
    let session: VaultSession
    let undo: () -> Void
    @Environment(\.chrome) private var chrome
    @Environment(\.panelActivity) private var activity

    var body: some View {
        if let trashed = session.lastTrashed, session.showsTrashBar {
            HStack(spacing: 10) {
                AppIconView(.trash).foregroundStyle(chrome.muted)
                Text(verbatim: label(trashed)).lineLimit(1).truncationMode(.middle)
                    .holdsUndoBarUnderVoiceOver(session, part: 0)
                    .padding(.trailing, 8)
                Button("Undo", action: undo)
                    .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                    .help("Put it back (⌘Z in the sidebar)")
                    .holdsUndoBarUnderVoiceOver(session, part: 1)
                Button {
                    session.dismissLastTrashed()
                } label: {
                    AppIconView(.close)
                }
                .buttonStyle(.plain)
                .help("Dismiss")
                .accessibilityLabel("Dismiss")
                .holdsUndoBarUnderVoiceOver(session, part: 2)
            }
            .marksTrashNotice(for: activity, margin: 8)
            .undoToast()
            .holdsUndoBarUnderPointer(session)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .task(id: trashed) {
                AccessibilityNotification.Announcement(label(trashed)).post()
            }
        }
    }

    private func label(_ trashed: TrashedItem) -> String {
        trashed.itemCount > 1
            ? BulkText.trashed(trashed.itemCount) : String(localized: "“\(trashed.name)” moved to the trash")
    }
}
