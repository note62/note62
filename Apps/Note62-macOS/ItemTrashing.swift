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
    var move: (String) -> Void = { _ in }
    var archive: (String) -> Void = { _ in }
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
    var failure: String?
    /// No folder has the role Archive: the window says how to get one.
    var explainsArchive = false

    func request(_ path: String, in session: VaultSession) {
        switch session.trashRequest(for: path) {
        case .refused(let error): failure = ItemText.message(error)
        case .confirmFolder(let name, let notes, let attachments):
            folder = Folder(path: path, name: name, notes: notes, attachments: attachments)
        case .go: move(path, in: session)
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
                failure = ItemText.message((error as? ItemError) ?? .other(error.localizedDescription))
            }
        }
    }

    /// Takes back the last trashed item (⌘Z in the tree, the bar, the palette).
    func undo(in session: VaultSession) {
        Task {
            do { try await session.restoreLastTrashed() } catch {
                failure = ItemText.message((error as? ItemError) ?? .other(error.localizedDescription))
                session.dismissLastTrashed()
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
    @Environment(\.openSettings) private var openSettings

    var actions: ItemActions {
        ItemActions(
            trash: { model.request($0, in: session) },
            undoTrash: { model.undo(in: session) },
            rename: { path in
                // A locked note has no dialog: the user is told why.
                if let renaming = session.renameModel(for: path) {
                    refactor = renaming
                } else {
                    model.failure = RefactorText.message(.lockedNote)
                }
            },
            move: { path in
                if let moving = session.moveChooser(for: path) {
                    refactor = moving
                } else {
                    model.failure = RefactorText.message(.lockedNote)
                }
            },
            archive: { path in
                if let archiving = model.archive(path, in: session) { refactor = archiving }
            })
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
            .animation(.easeOut(duration: 0.15), value: session.lastTrashed != nil)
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
            .alert(
                "There is no folder for the archive",
                isPresented: Binding(get: { model.explainsArchive }, set: { model.explainsArchive = $0 })
            ) {
                Button("Open Settings") {
                    UserDefaults.standard.set(SettingsTab.vault, forKey: SettingsTab.storageKey)
                    openSettings()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("No folder has the role Archive. Choose one in Settings › Vault.")
            }
            .alert(
                "The change could not be made",
                isPresented: Binding(get: { model.failure != nil }, set: { if !$0 { model.failure = nil } })
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(model.failure ?? "")
            }
    }
}

extension View {
    func itemManagement(
        _ session: VaultSession, model: ItemTrashing, refactor: Binding<RefactorModel?>,
        lockFlow: Binding<LockFlow?>
    ) -> some View {
        modifier(ItemManagement(session: session, model: model, refactor: refactor, lockFlow: lockFlow))
    }
}

/// The bar that follows a move to the trash: what went there, and the way back for a while.
struct TrashUndoBar: View {
    let session: VaultSession
    let undo: () -> Void
    @Environment(\.chrome) private var chrome

    var body: some View {
        if let trashed = session.lastTrashed, session.latestUndo == .trash {
            HStack(spacing: 10) {
                Image(systemName: "trash").foregroundStyle(chrome.muted)
                Text("“\(trashed.name)” moved to the trash").lineLimit(1)
                Spacer(minLength: 8)
                Button("Undo", action: undo)
                    .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                    .help("Put it back (⌘Z in the sidebar)")
                Button {
                    session.dismissLastTrashed()
                } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(chrome.chrome, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(chrome.border))
            .shadow(color: .black.opacity(0.12), radius: 8, y: 2)
            .padding(10)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .task(id: trashed) {
                AccessibilityNotification.Announcement(String(localized: "“\(trashed.name)” moved to the trash")).post()
            }
        }
    }
}
