import SharedUI
import SwiftUI
import VaultKit

/// First column: the folders of the vault. In a narrow window of the iPad also the vault menu and the search (which
/// replaces the folders while a query is typed); the phone has those in its menu and its bar, the wide window of the
/// iPad in its rail and at the foot of the column.
struct FolderColumn: View {
    let session: VaultSession
    let model: AppModel
    let search: VaultSearchModel
    /// The phone has the search in a tab of its own; the tablet keeps it here, with the shortcuts to the tasks and
    /// the daily note.
    let isPhone: Bool
    /// Whether the window is narrow: the columns are a stack and the note column may be out of reach.
    let isCompact: Bool
    /// The column of Notes beside the rail of the iPad: what the rail has is not repeated here.
    var isBesideRail = false
    @Binding var folder: String
    @Binding var section: ContentSection
    @Binding var column: NavigationSplitViewColumn
    /// Counts the requests (⌘K) to put the cursor in the search field.
    var searchRequest = 0
    @FocusState private var searchFocused: Bool
    @Environment(\.chooseFolder) private var chooseFolder
    @Environment(\.scenePhase) private var scenePhase
    @State private var trashBrowser: TrashModel?
    /// The first screen of the phone: a new folder and the history of a note.
    @State private var askingFolderName = false
    @State private var historyPath: String?
    @Environment(\.openOwner) private var owner
    @Environment(WindowSheets.self) private var sheets
    @Environment(\.itemActions) private var actions

    var body: some View {
        @Bindable var search = search
        let list = FolderList(
            session: session, search: search, isPhone: isPhone, isBesideRail: isBesideRail,
            documents: documents, folder: $folder,
            section: $section, column: $column, showHistory: { historyPath = $0 })
        Group {
            if isPhone {
                phoneScreen(list)
            } else if isBesideRail {
                besideRail(list)
            } else {
                list.searchable(text: $search.query, prompt: Text("Search Vault")).searchFocused($searchFocused)
                    .toolbar {
                        // The note column of a narrow window is reached only through a note: the agent is offered
                        // here too. The wide window of the tablet always shows that column, which has the button.
                        if isCompact && session.openNote == nil {
                            ToolbarItem(placement: .topBarTrailing) { AgentToolbarButton() }
                        }
                        ToolbarItem(placement: .topBarTrailing) { SyncToolbarButton(session: session) }
                        ToolbarItem(placement: .topBarTrailing) { settingsButton }
                    }
            }
        }
        .onChange(of: searchRequest) { searchFocused = true }
        // A synchronization or a program may have written the favorites since they were last read.
        .task { await session.refreshFavorites() }
        .onChange(of: scenePhase) {
            if scenePhase == .active { Task { await session.refreshFavorites() } }
        }
        .navigationTitle(isPhone || isBesideRail ? String(localized: "Notes") : session.vault.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { if !isPhone && !isBesideRail { ToolbarTitleMenu { vaultMenu } } }
        .sheet(item: $trashBrowser) { model in
            TrashSheet(model: model) { trashBrowser = nil }
        }
    }

    /// The documents directly in the vault, which only the first screen of the phone lists.
    private var documents: [TreeItem] {
        guard isPhone else { return [] }
        return session.root.listedDocuments(order: session.sortOrder, pinned: session.pinnedNotes, editedOnly: false)
    }

    private var settingsButton: some View {
        Button("Settings", icon: .settings) { sheets.shown = .settings(start: nil) }
    }

    /// The bar of the first screen of the phone (menu, sort order, New Note) and what its documents and New Note ask
    /// for. The selection of documents replaces the whole screen, bar included.
    private func phoneScreen(_ list: FolderList) -> some View {
        list
            .placeMenuButton()
            .toolbar { ToolbarItem(placement: .topBarTrailing) { TreeSortMenu() } }
            .quickCapture(session: session, newNote: newNotePlace, place: .notes)
            .noteSelecting(session, folder: "", notes: documents, showsMenu: false)
            .noteHistory($historyPath, in: session)
            .newFolderPrompt(in: "", of: session, asking: $askingFolderName)
    }

    /// The header of the column of Notes: the sort order and New Note (the rest in its long press).
    private func besideRail(_ list: FolderList) -> some View {
        list
            .toolbar { ToolbarItem(placement: .topBarTrailing) { TreeSortMenu() } }
            .quickCapture(session: session, newNote: newNotePlace, button: .newNote)
            .newFolderPrompt(in: folder, of: session, asking: $askingFolderName)
    }

    private var newNotePlace: NewNotePlace {
        NewNotePlace(
            folder: isBesideRail ? folder : "",
            show: { make in
                let created = await OpenOwner.run(owner) { await make() }
                if created != nil {
                    section = .notes
                    folder = created.map(VaultPath.parent(of:)) ?? ""
                    column = .detail
                }
                return created != nil
            },
            newFolder: { askingFolderName = true })
    }

    /// Switch between the vaults, create one, open a folder elsewhere.
    @ViewBuilder private var vaultMenu: some View {
        ForEach(model.listedRecents) { recent in
            Button {
                Task { await model.open(recent: recent) }
            } label: {
                if recent.id == session.vault.id {
                    Label(recent.name, icon: .check)
                } else {
                    Text(recent.name)
                }
            }
        }
        ForEach(model.unlistedVaults, id: \.self) { folder in
            Button(folder.lastPathComponent) { Task { await model.open(folder: folder) } }
        }
        if !model.listedRecents.isEmpty || !model.unlistedVaults.isEmpty { Divider() }
        Button("New Vault…") { chooseFolder(create: true) }
        Button("Connect a Vault from a Server…") { chooseFolder.connectServer() }
        Button("Open Folder…") { chooseFolder(create: false) }
        Divider()
        Button("Trash…") { trashBrowser = session.makeTrashModel() }
        protectionItems
        Button("Settings…") { sheets.shown = .settings(start: nil) }
        Button("Close Vault") { model.closeVault() }
    }

    /// Lock or unlock all protected notes at once: only in a vault that has the keys.
    @ViewBuilder private var protectionItems: some View {
        switch session.locks.state {
        case .notConfigured:
            EmptyView()
        case .unlocked:
            Button("Lock Notes") { session.lockNotes() }
        case .locked:
            Button("Unlock Notes…") { actions.lock(.unlockAll) }
        }
    }
}

private struct FolderList: View {
    let session: VaultSession
    let search: VaultSearchModel
    let isPhone: Bool
    let isBesideRail: Bool
    let documents: [TreeItem]
    @Binding var folder: String
    @Binding var section: ContentSection
    @Binding var column: NavigationSplitViewColumn
    let showHistory: (String) -> Void
    @Environment(DragWatch.self) private var drag
    @State private var dailyFailed = false
    @Environment(\.listsBesideNote) private var besideNote
    @Environment(\.itemActions) private var actions
    @Environment(\.themePalette) private var palette

    var body: some View {
        List {
            if !isPhone && !isBesideRail && search.phase != .idle {
                SearchResultsList(
                    search: search,
                    open: { result in
                        // A file is shown over the window: no column changes.
                        let isFile = session.opensInViewer(result.path)
                        session.openFromList(result.path, besideList: besideNote) { session.reveal(result.path) }
                        if !isFile { column = .detail }
                    }, dismissesSearch: true)
            } else {
                folders
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(palette.chrome)
        .alert("No daily note", isPresented: $dailyFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("This vault has no folder for the daily notes.")
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { status }
        .overlay {
            if session.isLoading { ProgressView("Reading vault…") }
        }
    }

    @ViewBuilder private var folders: some View {
        if !isPhone && !isBesideRail {
            Section {
                SelectableRow(
                    selected: false, select: openToday, title: Text("Today"), icon: .calendar
                )
                .accessibilityHint(Text("Opens today's note"))
                SelectableRow(
                    selected: section == .tasks, select: choose(section: .tasks), title: Text("Tasks"),
                    icon: .tasks)
            }
        }
        // The phone has the tags in its bar, the favorites and the views in its menu; the rail has them all.
        if !isPhone && !isBesideRail {
            Section {
                SelectableRow(
                    selected: section == .tags, select: choose(section: .tags), title: Text("Tags"), icon: .tag)
            }
            FavoritesSection(session: session) { column = .detail }
            SavedViewsSection(session: session) { column = .detail }
        }
        if !isPhone { outsideFoldersRow }
        let rows = session.root.folderRows(
            expanded: session.expanded, showsAttachmentFolders: session.showsAttachmentFolders)
        if !rows.isEmpty {
            Section {
                ForEach(rows) { row in
                    SelectableRow(
                        selected: section == .notes && folder == row.id, select: choose(row.id),
                        title: Text(verbatim: row.item.treeTitle),
                        icon: row.item.isAttachmentsFolder ? .attachment : .folder,
                        count: row.item.childDocuments.count, depth: row.depth,
                        disclosure: row.isExpandable ? (row.isExpanded, { session.toggle(row.id) }) : nil
                    )
                    .contextMenu { folderMenu(row.id) }
                    .modifier(FolderDragDrop(vault: session.vault.id, path: row.id))
                }
            } header: {
                // Takes a drop also while the row of the notes outside folders is hidden.
                SectionTitle("Folders")
                    .modifier(FolderDragDrop(vault: session.vault.id, path: ""))
            }
        }
        if isPhone { documentRows(isVaultEmpty: rows.isEmpty && documents.isEmpty) }
    }

    /// The row of the tablet for the notes that lie in no folder.
    @ViewBuilder private var outsideFoldersRow: some View {
        let count = session.root.childDocuments.count
        let selected = section == .notes && folder == ""
        if OutsideFoldersRow.isShown(count: count, isSelected: selected, isDragging: drag.isDragging) {
            Section {
                SelectableRow(
                    selected: selected, select: choose(""), title: Text("Notes Outside Folders"), icon: .inbox,
                    count: count
                )
                .modifier(FolderDragDrop(vault: session.vault.id, path: ""))
            }
        }
    }

    /// The documents directly in the vault, on the first screen of the phone.
    @ViewBuilder private func documentRows(isVaultEmpty: Bool) -> some View {
        if !documents.isEmpty {
            Section {
                ForEach(documents) { note in
                    NoteRow(
                        session: session, note: note, showNote: { showFromFirstScreen("") },
                        showHistory: showHistory)
                }
            }
        } else if isVaultEmpty && !session.isLoading {
            Section {
                Text("There are no notes in this vault yet. Tap New Note to make the first one.")
                    .font(.footnote)
                    .foregroundStyle(palette.muted)
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            }
        }
    }

    /// Shows the note column. On the phone `back` then returns to the list of `back`, for `""` to the first screen.
    private func showFromFirstScreen(_ back: String) {
        if isPhone {
            folder = back
            section = .notes
        }
        column = .detail
    }

    /// The actions of a folder (long press).
    @ViewBuilder private func folderMenu(_ path: String) -> some View {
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

    private func choose(_ path: String) -> () -> Void {
        {
            folder = path
            section = .notes
            column = .content
        }
    }

    private func choose(section target: ContentSection) -> () -> Void {
        {
            section = target
            column = .content
        }
    }

    /// The daily note of today (created when it is missing), the same as on the Mac.
    private func openToday() {
        Task {
            let opening = session.beginListOpening(besideList: besideNote)
            guard let path = await session.openDailyNote() else {
                dailyFailed = true
                return
            }
            session.endListOpening(opening, of: path)
            column = .detail
        }
    }

    @ViewBuilder private var status: some View {
        if session.indexState == .building {
            Label("Indexing…", icon: .sync)
                .font(.caption)
                .foregroundStyle(palette.muted)
                .padding(8)
        } else if session.scanFailure != nil {
            Label("The vault folder cannot be read.", icon: .alert)
                .font(.caption)
                .foregroundStyle(palette.muted)
                .padding(8)
        }
    }
}
