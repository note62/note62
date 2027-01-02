import SharedUI
import SwiftUI
import VaultKit

/// The tree of the vault as on the Mac (docs/09): folders expand in place with their notes below them. It is the first
/// screen of Notes on the iPhone and its column on the iPad; what is done with a note or a new one is up to the screen around it.
struct NotesTree: View {
    let session: VaultSession
    /// New Note in a folder, from its menu.
    let newNote: (String) -> Void
    /// New Folder in a folder, from its menu.
    let newFolder: (String) -> Void
    /// Shows what was opened (in a narrow window the columns are a stack).
    let showNote: () -> Void
    let showHistory: (String) -> Void
    @Environment(\.itemActions) private var actions
    @Environment(\.themePalette) private var palette
    @Environment(\.isPlaceShown) private var isShown
    @Environment(NotesDialogsModel.self) private var dialogs
    @Environment(AppearanceModel.self) private var appearance
    /// The tree is the screen itself (the phone layout), on the page; the column of the iPad is on the frame.
    var onPage = false
    /// The note the list was last scrolled to while it was on screen.
    @State private var scrolledTo: String?
    @State private var drops = TreeDropModel(opensFolders: false)

    /// What decides the scrolling to the marked row.
    private struct Marked: Equatable {
        let path: String?
        let isShown: Bool
    }

    var body: some View {
        ScrollViewReader { proxy in
            List {
                ForEach(session.rows) { row in
                    if row.item.isFolder {
                        folderRow(row)
                        if row.isExpanded && !session.readableInProtected(row.id).isEmpty {
                            ReadableFilesStrip(session: session, path: row.id, palette: palette)
                                .treeDropRowMark(drops, path: row.id, isBelowRow: true, inset: 6)
                                .listRowInsets(EdgeInsets())
                                .listRowSeparator(.hidden)
                        }
                    } else {
                        NoteRow(
                            session: session, note: row.item, showNote: showNote, showHistory: showHistory,
                            depth: row.depth
                        )
                        // A drop on a file goes to its folder, as on the Mac.
                        .modifier(TreeRowDrop(session: session, model: drops, place: .row(row.id)))
                    }
                }
                if session.rows.isEmpty && !session.isLoading {
                    Text("There are no notes in this vault yet. Tap New Note to make the first one.")
                        .font(.footnote)
                        .foregroundStyle(palette.muted)
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                }
                // The space below the tree is the vault itself, as on the Mac: what is dropped there goes to its root.
                if !session.rows.isEmpty {
                    Color.clear
                        .frame(height: 44)
                        .modifier(TreeRowDrop(session: session, model: drops, place: .space))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                        .accessibilityHidden(true)
                }
            }
            .listStyle(.plain)
            // The list would keep its rows 44 pt high; the rows of the tree set their own height.
            .environment(\.defaultMinListRowHeight, 0)
            .listRowSpacing(0)
            .scrollContentBackground(.hidden)
            .treeDropFrame(drops, session: session)
            .background { DragHold(drops: drops) }
            .background(palette.underGradient(onPage ? palette.background : palette.chrome))
            // The marked row comes into view when a link, a search or an intent opened it; a visible one stays.
            .onChange(of: Marked(path: session.openNotePath, isShown: isShown), initial: true) {
                guard isShown, let path = session.openNotePath, path != scrolledTo else { return }
                scrolledTo = path
                // After the folders above it have been expanded.
                Task { proxy.scrollTo(path) }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { VaultStatusLabel(session: session) }
        .overlay {
            if session.isLoading { ProgressView("Reading vault…") }
        }
    }

    private var folderStyle: TreeFolderStyle { session.folderStyle(appearance.settings) }

    private func folderRow(_ row: TreeRow) -> some View {
        let toggle = { session.toggle(row.id) }
        let count = row.item.documentCount
        let icon = session.noteIcon(of: row.item)
        return SelectableRow(
            selected: false, select: toggle, title: Text(verbatim: row.item.treeTitle), icon: icon,
            count: count, depth: row.depth, disclosure: row.isExpandable ? (row.isExpanded, toggle) : nil,
            marks: FolderMarks(session: session, path: row.id),
            bold: folderStyle.isBold(isFolder: true), dimmed: folderStyle.isDimmed(row.id), isTree: true
        )
        // One element for VoiceOver: the name, the number and whether it is open.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: row.item.treeTitle))
        .accessibilityValue(value(of: row, count: count))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default, toggle)
        .rowContextMenu(title: row.item.treeTitle, icon: icon) {
            Button("New Note", icon: .newNote) { newNote(row.id) }
            Button("New Folder…", icon: .newFolder) { newFolder(row.id) }
            TemplateMenu(templates: session.templates) {
                dialogs.newItem = session.newItemModel(fromTemplate: $0.path, inPickedFolder: row.id)
            }
            Divider()
            FolderMenuItems(session: session, path: row.id, actions: actions)
        }
        .modifier(TreeRowDrop(session: session, model: drops, place: .row(row.id), folderIcon: icon))
    }

    private func value(of row: TreeRow, count: Int) -> Text {
        var parts: [String] = []
        if row.isExpandable {
            parts.append(row.isExpanded ? String(localized: "Expanded") : String(localized: "Collapsed"))
        }
        if count > 0 { parts.append(count.formatted()) }
        if session.isInLockedFolder(row.id) { parts.append(String(localized: "Locked folder")) }
        if session.hasLocalTasks(row.id) { parts.append(String(localized: "Tasks only in notes")) }
        return Text(verbatim: parts.joined(separator: ", "))
    }
}

/// Leaves the finger to a drag over the tree. A view of its own, because the tree is not to be drawn again by a drag.
private struct DragHold: View {
    let drops: TreeDropModel
    @Environment(PhonePagesModel.self) private var pages: PhonePagesModel?

    var body: some View {
        Color.clear
            .onChange(of: drops.mark != nil) { _, drags in
                if drags { pages?.holds.insert(.drag) } else { pages?.holds.remove(.drag) }
            }
            .onDisappear { pages?.holds.remove(.drag) }
    }
}

/// The small marks of a folder in the tree of the Mac: locked, and tasks that stay in its notes.
struct FolderMarks: View {
    let session: VaultSession
    let path: String
    @Environment(\.themePalette) private var palette

    var body: some View {
        if session.isInLockedFolder(path) {
            AppIconView(.lock, size: 12).foregroundStyle(palette.faint)
        }
        if session.hasLocalTasks(path) {
            AppIconView(.tasksOff, size: 12).foregroundStyle(palette.faint)
        }
    }
}

/// The actions of a folder that the list of the iPad and the tree share (long press).
struct FolderMenuItems: View {
    let session: VaultSession
    let path: String
    let actions: ItemActions

    var body: some View {
        Button {
            actions.rename(path)
        } label: {
            Label("Rename…", icon: .edit)
        }
        Button {
            actions.move(path)
        } label: {
            Label("Move…", icon: .folder)
        }
        if actions.showsArchive(path) {
            Button {
                actions.archive(path)
            } label: {
                Label("Move to Archive", icon: .archive)
            }
        }
        Divider()
        ProtectReadableButton(session: session, path: path) { actions.fail($0) }
        Button {
            actions.lock(.lock(path: path, isFolder: true))
        } label: {
            Label("Protect Folder with Password…", icon: .lock)
        }
        Button {
            actions.lock(.unlockForGood(path: path, isFolder: true))
        } label: {
            Label("Remove Folder Password Protection…", icon: .unlock)
        }
        .disabled(session.locks.state != .unlocked)
        Divider()
        Button(role: .destructive) {
            actions.trash(path)
        } label: {
            Label("Move to Trash", icon: .trash)
        }
    }
}

/// What is going on with the vault, below a list of its folders.
struct VaultStatusLabel: View {
    let session: VaultSession
    @Environment(\.themePalette) private var palette

    var body: some View {
        if session.indexState == .building {
            label("Indexing…", icon: .sync)
        } else if session.scanFailure != nil {
            label("The vault folder cannot be read.", icon: .alert)
        }
    }

    private func label(_ title: LocalizedStringKey, icon: AppIcon) -> some View {
        Label(title, icon: icon)
            .font(.caption)
            .foregroundStyle(palette.muted)
            .padding(8)
    }
}

/// The first screen of Notes on the iPhone and the column of Notes on the iPad: the tree with its bar (the
/// phone, sort order, New Note) and what the rows ask for; on the phone with the strip of icons, which puts another
/// list in the place of the tree. The selection of notes replaces the whole screen, bar and strip included.
struct PhoneNotesTreeScreen: View {
    let session: VaultSession
    @Binding var folder: String
    @Binding var section: ContentSection
    @Binding var column: NavigationSplitViewColumn
    /// The menu of New Note also offers the root of the vault: the phone layout, where the tree has no other way
    /// to it.
    var offersRoot = true
    /// The lists of the strip; without them (the column of the iPad) there is the tree alone.
    var lists: NotesListsState?
    /// The notes of this tag, pushed over the tags.
    var tag: String?
    @Environment(NotesDialogsModel.self) private var dialogs
    @Environment(\.isPlaceShown) private var isPlaceShown
    @Environment(\.isFrontPage) private var isFrontPage
    @Environment(\.openOwner) private var owner
    @Environment(\.scenePhase) private var scenePhase

    private var shown: NotesSection { lists?.strip.selected ?? .files }

    private var hasFavorites: Bool {
        if case .list = session.favoritesSectionContent { true } else { false }
    }

    var body: some View {
        if let lists, let tag {
            NotesOfTagScreen(session: session, name: tag, selected: lists.selected, showNote: showNote)
                .quickCapture(session: session, newNote: newNotePlace(in: session.treeNewNoteFolder), place: .notes)
        } else {
            list
        }
    }

    private var list: some View {
        Group {
            if let lists {
                NotesLists(session: session, state: lists, showNote: showNote) { tree }
            } else {
                tree
            }
        }
        .navigationTitle(lists == nil ? "Notes" : shown.title)
        .navigationBarTitleDisplayMode(.inline)
        .quickCapture(session: session, newNote: newNotePlace(in: session.treeNewNoteFolder), place: .notes)
        // A later modifier puts its item further left: Sort is before New Note, which is the outermost.
        .toolbar {
            if shown == .files {
                FlatToolbarItem(placement: .topBarTrailing) { TreeSortMenu() }
            } else if shown == .tags {
                FlatToolbarItem(placement: .topBarTrailing) { TagSortMenu() }
            } else if shown == .favorites && hasFavorites {
                FlatToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        FavoritesSortPicker()
                    } label: {
                        Label("Sort", icon: .sort)
                    }
                }
            }
        }
        .noteSelecting(session)
        // Outside the selection, which replaces the screen.
        .flatBar()
        // A synchronization or a program may have written the favorites since they were last read.
        .task(id: isPlaceShown && isFrontPage && shown == .favorites) { await session.refreshFavorites() }
        .onChange(of: scenePhase) {
            if scenePhase == .active { Task { await session.refreshFavorites() } }
        }
    }

    private var tree: some View {
        NotesTree(
            session: session, newNote: makeNote, newFolder: askFolderName, showNote: showNote,
            showHistory: { dialogs.historyPath = $0 }, onPage: offersRoot)
    }

    private func newNotePlace(in target: String) -> NewNotePlace {
        var place = NewNotePlace(
            folder: target,
            show: { make in
                let created = await OpenOwner.run(owner) { await make() }
                if let created {
                    folder = VaultPath.parent(of: created)
                    showNote()
                }
                return created != nil
            },
            newFolder: { askFolderName(in: target) })
        if offersRoot {
            place.inRoot = NewNotePlace.InRoot(note: { makeNote(in: "") }, folder: { askFolderName(in: "") })
        }
        return place
    }

    private func makeNote(in target: String) {
        let name = String(localized: "Untitled")
        Task { _ = await newNotePlace(in: target).show { await session.createNote(named: name, in: target) } }
    }

    private func askFolderName(in parent: String) {
        dialogs.askNewFolder(in: parent)
    }

    private func showNote() {
        section = .notes
        column = .detail
    }
}
