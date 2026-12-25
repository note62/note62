import SharedUI
import SwiftUI
import VaultKit

/// First column of the tablet: the folders of the vault. In a narrow window also the vault menu and the search (which
/// replaces the folders while a query is typed); the wide window has those in its rail and at the foot of the column.
/// The phone has the tree instead.
struct FolderColumn: View {
    let session: VaultSession
    let model: AppModel
    let search: VaultSearchModel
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
    @Environment(\.openOwner) private var owner
    @State private var trashBrowser: TrashModel?
    @State private var askingFolderName = false
    @Environment(WindowSheets.self) private var sheets
    @Environment(\.itemActions) private var actions

    var body: some View {
        @Bindable var search = search
        let list = FolderList(
            session: session, search: search, isBesideRail: isBesideRail, folder: $folder, section: $section,
            column: $column)
        Group {
            if isBesideRail {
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
        .navigationTitle(isBesideRail ? String(localized: "Notes") : session.vault.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { if !isBesideRail { ToolbarTitleMenu { vaultMenu } } }
        .sheet(item: $trashBrowser) { model in
            TrashSheet(model: model) { trashBrowser = nil }
        }
    }

    private var settingsButton: some View {
        Button("Settings", icon: .settings) { sheets.shown = .settings(start: nil) }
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
            folder: folder,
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
    let isBesideRail: Bool
    @Binding var folder: String
    @Binding var section: ContentSection
    @Binding var column: NavigationSplitViewColumn
    @Environment(DragWatch.self) private var drag
    @State private var dailyFailed = false
    @Environment(\.listsBesideNote) private var besideNote
    @Environment(\.itemActions) private var actions
    @Environment(\.themePalette) private var palette

    var body: some View {
        List {
            if !isBesideRail && search.phase != .idle {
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
        .safeAreaInset(edge: .bottom, spacing: 0) { VaultStatusLabel(session: session) }
        .overlay {
            if session.isLoading { ProgressView("Reading vault…") }
        }
    }

    @ViewBuilder private var folders: some View {
        if !isBesideRail {
            Section {
                SelectableRow(selected: false, select: openToday, title: Text("Today"), icon: .calendar)
                    .accessibilityHint(Text("Opens today's note"))
                SelectableRow(
                    selected: section == .tasks, select: choose(section: .tasks), title: Text("Tasks"), icon: .tasks)
            }
            // The rail has the tags, the favorites and the views.
            Section {
                SelectableRow(
                    selected: section == .tags, select: choose(section: .tags), title: Text("Tags"), icon: .tag)
            }
            FavoritesSection(session: session) { column = .detail }
            SavedViewsSection(session: session) { column = .detail }
        }
        outsideFoldersRow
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
                    .contextMenu { FolderMenuItems(session: session, path: row.id, actions: actions) }
                    .modifier(FolderDragDrop(vault: session.vault.id, path: row.id))
                }
            } header: {
                // Takes a drop also while the row of the notes outside folders is hidden.
                SectionTitle("Folders")
                    .modifier(FolderDragDrop(vault: session.vault.id, path: ""))
            }
        }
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
}
