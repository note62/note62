import SharedUI
import SwiftUI
import VaultKit

/// First column: the folders of the vault, the vault menu and the search (which replaces the folders while a
/// query is typed).
struct FolderColumn: View {
    let session: VaultSession
    let model: AppModel
    let search: VaultSearchModel
    /// The phone has the search in a tab of its own; the tablet keeps it here, with the shortcuts to the tasks and
    /// the daily note.
    let isPhone: Bool
    /// Whether the window is narrow: the columns are a stack and the note column may be out of reach.
    let isCompact: Bool
    @Binding var folder: String
    @Binding var section: ContentSection
    @Binding var column: NavigationSplitViewColumn
    /// Counts the requests (⌘K) to put the cursor in the search field.
    var searchRequest = 0
    @FocusState private var searchFocused: Bool
    @Environment(\.chooseFolder) private var chooseFolder
    @Environment(\.scenePhase) private var scenePhase
    @State private var trashBrowser: TrashModel?
    @Environment(WindowSheets.self) private var sheets
    @Environment(\.itemActions) private var actions

    var body: some View {
        @Bindable var search = search
        let list = FolderList(
            session: session, search: search, isPhone: isPhone, folder: $folder, section: $section, column: $column)
        Group {
            if isPhone {
                list
            } else {
                list.searchable(text: $search.query, prompt: Text("Search Vault")).searchFocused($searchFocused)
            }
        }
        .onChange(of: searchRequest) { searchFocused = true }
        // A synchronization or a program may have written the favorites since they were last read.
        .task { await session.refreshFavorites() }
        .onChange(of: scenePhase) {
            if scenePhase == .active { Task { await session.refreshFavorites() } }
        }
        .navigationTitle(session.vault.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarTitleMenu { vaultMenu }
        .toolbar {
            // The note column of a narrow window is reached only through a note: the agent is offered here too.
            // The wide window of the tablet always shows that column, which has the button.
            if isPhone || (isCompact && session.openNote == nil) {
                ToolbarItem(placement: .topBarTrailing) { AgentToolbarButton() }
            }
            ToolbarItem(placement: .topBarTrailing) { SyncToolbarButton(session: session) }
            ToolbarItem(placement: .topBarTrailing) {
                Button("Settings", icon: .settings) { sheets.shown = .settings(start: nil) }
            }
        }
        .sheet(item: $trashBrowser) { model in
            TrashSheet(model: model) { trashBrowser = nil }
        }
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
    @Binding var folder: String
    @Binding var section: ContentSection
    @Binding var column: NavigationSplitViewColumn
    @State private var dailyFailed = false
    @Environment(\.listsBesideNote) private var besideNote
    @Environment(\.itemActions) private var actions
    @Environment(\.themePalette) private var palette

    var body: some View {
        List {
            if !isPhone && search.phase != .idle {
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
        if !isPhone {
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
        Section {
            SelectableRow(
                selected: section == .tags, select: choose(section: .tags), title: Text("Tags"), icon: .tag)
        }
        FavoritesSection(session: session) { column = .detail }
        SavedViewsSection(session: session) { column = .detail }
        Section {
            SelectableRow(
                selected: section == .notes && folder == "", select: choose(""), title: Text("Top Level"),
                icon: .inbox,
                count: session.root.childDocuments.count
            )
            .modifier(FolderDragDrop(vault: session.vault.id, path: ""))
        }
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
                SectionTitle("Folders")
            }
        }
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
