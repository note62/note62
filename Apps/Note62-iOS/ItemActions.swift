import SharedUI
import SwiftUI
import VaultKit

/// What a row of a list can do with its note or folder (docs/09, "iPhone"). The rows only ask; `ItemManagement`
/// does it, shows the dialogs and the failures.
struct ItemActions {
    var rename: (String) -> Void = { _ in }
    var move: (String) -> Void = { _ in }
    var trash: (String) -> Void = { _ in }
    /// Moves the item into the folder with the role Archive (or says why it cannot).
    var archive: (String) -> Void = { _ in }
    /// Whether the rows offer Archive: not for what is in the archive already.
    var showsArchive: (String) -> Bool = { _ in false }
    /// Puts the link to the note on the pasteboard (Copy Link).
    var copyLink: (String) -> Void = { _ in }
    /// Opens the dialog of the password protection (protect, remove the protection, unlock all).
    var lock: (LockFlow) -> Void = { _ in }
    /// Asks before it deletes the completed and cancelled tasks of a note (docs/07).
    var deleteCompletedTasks: (String) -> Void = { _ in }
    /// Items dragged onto a folder (`""` is the vault): moved, with the dialog when links change.
    var drop: ([DraggedItem], String) -> Bool = { _, _ in false }
    /// Says that no folder has the role Archive, with the way to choose one.
    var explainArchive: () -> Void = {}
    /// Says why an action of a menu could not be done in full.
    var fail: (String) -> Void = { _ in }
}

extension EnvironmentValues {
    @Entry var itemActions = ItemActions()
}

/// Gives the lists below it the actions on notes and folders: rename and move (with the dialog that shows what links
/// change), the trash with its undo bar, and the pins. The session does the work, the same as on the Mac.
struct ItemManagement: ViewModifier {
    let session: VaultSession
    @State private var refactor: RefactorModel?
    @State private var failure: String?
    /// Archiving found no folder with the role: the message leads to the settings where one is chosen.
    @State private var archiveUnset = false
    @State private var deleting: DeletingFolder?
    @State private var lockFlow: LockFlow?
    /// The rename dialog asked for the unlocking of the notes, which follows once that sheet is gone.
    @State private var unlocksAfterRefactor = false
    @State private var completedTasks: CompletedTasks?

    /// A folder asks before it goes to the trash: it takes all its notes along.
    struct DeletingFolder: Identifiable {
        let path: String
        let name: String
        let notes: Int
        var id: String { path }
    }

    /// The completed and cancelled tasks of a note wait for the confirmation of their deletion.
    struct CompletedTasks: Identifiable {
        let path: String
        let count: Int
        var id: String { path }
    }

    func body(content: Content) -> some View {
        content
            .environment(\.itemActions, actions)
            .sheet(item: $refactor, onDismiss: unlockIfAsked) { model in
                RefactorSheet(
                    session: session, model: model, onUnlock: { unlocksAfterRefactor = true },
                    onClose: { refactor = nil }
                )
                .onDialogPalette()
            }
            .sheet(item: $lockFlow) { flow in
                LockFlowSheet(session: session, flow: flow) { lockFlow = nil }.onDialogPalette()
            }
            .archiveUnsetAlert($archiveUnset)
            .modifier(CompletedTasksDialog(request: $completedTasks, delete: deleteCompletedTasks))
            .overlay(alignment: .bottom) {
                VStack(spacing: 0) {
                    RefactorUndoBar(session: session) { failure = $0 }
                    TrashUndoBar(session: session) { failure = $0 }
                }
            }
            .background(ListUndoResponder(session: session) { failure = $0 })
            .confirmationDialog(
                deleting.map { Text("Move “\($0.name)” to the trash?") } ?? Text(verbatim: ""),
                isPresented: confirmingDelete,
                titleVisibility: .visible, presenting: deleting
            ) { folder in
                Button("Move to Trash", role: .destructive) { trash(folder.path) }
                Button("Cancel", role: .cancel) {}
            } message: { folder in
                Text("The folder and its notes (\(folder.notes)) go to the trash of the vault.")
            }
            .alert(
                "The change could not be made",
                isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(failure ?? "")
            }
    }

    private var actions: ItemActions {
        ItemActions(
            rename: { path in
                // A locked note has no dialog: the user is told why.
                if let model = session.renameModel(for: path) { refactor = model } else { failure = lockedMessage }
            },
            move: { path in
                if let model = session.moveChooser(for: path) { refactor = model } else { failure = lockedMessage }
            },
            trash: { path in
                if let item = session.root.item(at: path), item.isFolder {
                    deleting = DeletingFolder(path: path, name: item.displayName, notes: session.noteCount(in: path))
                } else {
                    trash(path)
                }
            },
            archive: { path in
                switch ArchiveRequest(path: path, in: session) {
                case .move(let model): refactor = model
                case .noFolder: archiveUnset = true
                case .refused(let message): failure = message
                case .nothing: break
                }
            },
            showsArchive: { session.shouldOfferArchive($0) },
            copyLink: { path in Task { failure = await copyNoteLink(path, in: session) } },
            lock: { lockFlow = $0 },
            deleteCompletedTasks: { path in
                // Nothing to ask when the note has none, as on the Mac.
                guard let count = session.completedTaskCount(inNote: path), count > 0 else { return }
                completedTasks = CompletedTasks(path: path, count: count)
            },
            drop: drop,
            explainArchive: { archiveUnset = true },
            fail: { failure = $0 })
    }

    private func drop(_ items: [DraggedItem], into folder: String) -> Bool {
        switch session.dropPlan(items, into: folder) {
        case .nothing: return false
        case .single(let model): refactor = model
        case .several(let paths):
            Task {
                let outcome = await session.moveItems(paths, into: folder)
                if !outcome.failures.isEmpty { failure = BulkText.notMoved(outcome.failures) }
            }
        }
        return true
    }

    private func unlockIfAsked() {
        guard unlocksAfterRefactor else { return }
        unlocksAfterRefactor = false
        lockFlow = .unlockAll
    }

    private var confirmingDelete: Binding<Bool> {
        Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })
    }

    private func trash(_ path: String) {
        Task {
            do { try await session.moveToTrash(path) } catch {
                failure = ItemText.message((error as? ItemError) ?? .other(error.localizedDescription))
            }
        }
    }

    private func deleteCompletedTasks(_ path: String) {
        Task {
            do { try await session.deleteCompletedTasks(inNote: path) } catch {
                failure = ItemText.message(.other(error.localizedDescription))
            }
        }
    }

    private var lockedMessage: String { RefactorText.message(.lockedNote) }
}

/// Asks before the completed and cancelled tasks of a note are deleted (docs/07), in the words of the Mac.
struct CompletedTasksDialog: ViewModifier {
    @Binding var request: ItemManagement.CompletedTasks?
    let delete: (String) -> Void

    func body(content: Content) -> some View {
        content.confirmationDialog(
            request.map { Text("Delete \($0.count) completed and cancelled tasks?") } ?? Text(verbatim: ""),
            isPresented: Binding(get: { request != nil }, set: { if !$0 { request = nil } }),
            titleVisibility: .visible, presenting: request
        ) { pending in
            Button("Delete", role: .destructive) { delete(pending.path) }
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
    func itemManagement(_ session: VaultSession) -> some View {
        modifier(ItemManagement(session: session))
    }
}

/// The bar that follows a delete: what went to the trash, and the way back for a while.
struct TrashUndoBar: View {
    let session: VaultSession
    let fail: (String) -> Void
    @Environment(\.themePalette) private var palette

    var body: some View {
        if let trashed = session.lastTrashed, session.showsTrashBar {
            HStack(spacing: 8) {
                AppIconView(.trash).foregroundStyle(palette.muted)
                Text(verbatim: Self.message(trashed))
                    .foregroundStyle(palette.text)
                    .lineLimitForTextSize()
                    .holdsUndoBarUnderVoiceOver(session, part: 0)
                Spacer(minLength: 8)
                ActionButton(title: "Undo", action: undo)
                    .holdsUndoBarUnderVoiceOver(session, part: 1)
                Button {
                    session.dismissLastTrashed()
                } label: {
                    AppIconView(.close)
                        .foregroundStyle(palette.muted)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(Text("Dismiss"))
                .holdsUndoBarUnderVoiceOver(session, part: 2)
            }
            .padding(.leading, 14)
            .padding(.trailing, 4)
            .background(palette.chrome, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(palette.border))
            .padding(.horizontal, 10)
            .padding(.bottom, 8)
            .holdsUndoBarUnderPointer(session)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .task(id: trashed) {
                AccessibilityNotification.Announcement(Self.message(trashed)).post()
            }
        }
    }

    private static func message(_ trashed: TrashedItem) -> String {
        trashed.itemCount > 1
            ? BulkText.trashed(trashed.itemCount) : String(localized: "“\(trashed.name)” moved to the trash")
    }

    private func undo() {
        Task {
            let before = session.lastTrashed
            do { try await session.restoreLastTrashed() } catch {
                fail(ItemText.message((error as? ItemError) ?? .other(error.localizedDescription)))
                session.giveUpFailedUndo(of: before)
            }
        }
    }
}
