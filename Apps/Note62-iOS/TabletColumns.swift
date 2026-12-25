import SharedUI
import SwiftUI
import ThemeKit
import VaultKit

// The columns of the iPad beside the rail (docs/09, "iPad"): the column of the place chosen there and the note. Until
// the column of Notes is a tree, it is the list of folders with the list of notes pushed over it.

extension EnvironmentValues {
    /// The bar of the note has the path of its folder on the left (beside the rail).
    @Entry var noteBarShowsPath = false
}

extension NotesSplitView {
    var railSplit: some View {
        NavigationSplitView(columnVisibility: $visibility, preferredCompactColumn: $column) {
            placeColumn.navigationSplitViewColumnWidth(min: 260, ideal: 300, max: 400)
        } detail: {
            noteColumn.environment(\.noteBarShowsPath, true)
        }
    }

    @ViewBuilder private var placeColumn: some View {
        switch section {
        case .notes:
            VStack(spacing: 0) {
                notesStack
                TabletNotesFooter(session: session, model: model)
            }
        case .tasks, .tags:
            NavigationStack { contentColumn }
        case .search:
            NavigationStack {
                TabletSearchColumn(
                    session: session, search: search, column: $column, wantsFocus: wantsSearchFocus)
            }
        case .favorites:
            NavigationStack { TabletFavoritesColumn(session: session, column: $column) }
        case .views:
            NavigationStack { TabletViewsColumn(session: session, column: $column) }
        }
    }

    private var notesStack: some View {
        // A tap on a folder asks for its list, also the folder whose list was left last.
        let shownColumn = Binding(
            get: { column },
            set: {
                column = $0
                if $0 == .content { showsList.wrappedValue = true }
            })
        let path = Binding(
            get: { showsList.wrappedValue ? [TabletNotesList()] : [] },
            set: { showsList.wrappedValue = !$0.isEmpty })
        return NavigationStack(path: path) {
            FolderColumn(
                session: session, model: model, search: search, isCompact: false,
                isBesideRail: true, folder: $folder, section: $section, column: shownColumn
            )
            .navigationDestination(for: TabletNotesList.self) { _ in contentColumn }
        }
    }
}

/// The list of notes pushed over the folders.
private struct TabletNotesList: Hashable {}

/// Trash and the vaults, at the foot of the column of Notes.
struct TabletNotesFooter: View {
    let session: VaultSession
    let model: AppModel
    @State private var trashBrowser: TrashModel?
    @State private var managingVaults = false
    /// What the sheet of the vaults asked for, done once it is gone.
    @State private var afterSheet: (() -> Void)?
    @Environment(\.themePalette) private var palette
    @Environment(\.itemActions) private var actions

    var body: some View {
        VStack(spacing: 0) {
            ThinDivider(palette: palette)
            Button {
                trashBrowser = session.makeTrashModel()
            } label: {
                row(Text("Trash"), icon: .trash)
            }
            .buttonStyle(.plain)
            Menu {
                vaultMenu
            } label: {
                row(Text(verbatim: session.vault.name), icon: .vault, trailing: .chevronsUpDown)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Vault"))
            .accessibilityValue(Text(verbatim: session.vault.name))
        }
        .foregroundStyle(palette.text)
        .background(palette.chrome)
        .sheet(item: $trashBrowser) { model in
            TrashSheet(model: model) { trashBrowser = nil }
        }
        .sheet(isPresented: $managingVaults, onDismiss: runAfterSheet) {
            ManageVaultsSheet(session: session, model: model) { afterSheet = $0 }
        }
    }

    private func row(_ title: Text, icon: AppIcon, trailing: AppIcon? = nil) -> some View {
        HStack(spacing: 10) {
            AppIconView(icon).foregroundStyle(palette.accentText).iconColumn().accessibilityHidden(true)
            title.lineLimitForTextSize()
            Spacer(minLength: 4)
            if let trailing { AppIconView(trailing).foregroundStyle(palette.muted).accessibilityHidden(true) }
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
    }

    @ViewBuilder private var vaultMenu: some View {
        ForEach(model.listedRecents) { recent in
            vaultButton(recent.name, isOpen: recent.id == session.vault.id) { await model.open(recent: recent) }
        }
        ForEach(model.unlistedVaults, id: \.self) { folder in
            vaultButton(folder.lastPathComponent, isOpen: false) { await model.open(folder: folder) }
        }
        Divider()
        Button("Manage Vaults…") {
            model.refreshRecents()
            managingVaults = true
        }
        // Only in a vault with protected notes.
        switch session.locks.state {
        case .notConfigured: EmptyView()
        case .unlocked: Button("Lock Notes") { session.lockNotes() }
        case .locked: Button("Unlock Notes…") { actions.lock(.unlockAll) }
        }
    }

    private func vaultButton(_ name: String, isOpen: Bool, open: @escaping () async -> Void) -> some View {
        Button {
            if !isOpen { Task { await open() } }
        } label: {
            if isOpen {
                Label(name, icon: .check)
            } else {
                Text(verbatim: name)
            }
        }
    }

    private func runAfterSheet() {
        let action = afterSheet
        afterSheet = nil
        action?()
    }
}

/// Search beside the rail: the results of the index with their snippets.
private struct TabletSearchColumn: View {
    let session: VaultSession
    let search: VaultSearchModel
    @Binding var column: NavigationSplitViewColumn
    /// Set by ⌘K: the cursor goes to the field.
    @Binding var wantsFocus: Bool
    @FocusState private var focused: Bool
    @Environment(\.listsBesideNote) private var besideNote
    @Environment(\.themePalette) private var palette

    var body: some View {
        @Bindable var search = search
        List {
            SearchResultsList(
                search: search,
                open: { result in
                    // A file is shown over the window: no column changes.
                    let isFile = session.opensInViewer(result.path)
                    session.openFromList(result.path, besideList: besideNote) { session.reveal(result.path) }
                    if !isFile { column = .detail }
                })
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(palette.chrome)
        .overlay {
            if search.phase == .idle {
                ContentUnavailableView(
                    "Search the vault", icon: .search,
                    description: Text("Words, `tag:` and `path:` are searched in the index."))
            }
        }
        .navigationTitle("Search")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(
            text: $search.query, placement: .navigationBarDrawer(displayMode: .always), prompt: Text("Search Vault")
        )
        .searchFocused($focused)
        .onChange(of: wantsFocus, initial: true) {
            if wantsFocus {
                focused = true
                wantsFocus = false
            }
        }
    }
}

private struct TabletFavoritesColumn: View {
    let session: VaultSession
    @Binding var column: NavigationSplitViewColumn
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.themePalette) private var palette

    var body: some View {
        List {
            FavoritesSection(session: session) { column = .detail }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(palette.chrome)
        .overlay {
            if case .hidden = session.favoritesSectionContent {
                ContentUnavailableView(
                    "No favorites", icon: .favorite,
                    description: Text("Touch and hold a note to add it to the favorites."))
            }
        }
        .navigationTitle("Favorites")
        .navigationBarTitleDisplayMode(.inline)
        // A synchronization or a program may have written the favorites since they were last read.
        .task { await session.refreshFavorites() }
        .onChange(of: scenePhase) {
            if scenePhase == .active { Task { await session.refreshFavorites() } }
        }
    }
}

private struct TabletViewsColumn: View {
    let session: VaultSession
    @Binding var column: NavigationSplitViewColumn
    @Environment(\.themePalette) private var palette

    var body: some View {
        List {
            SavedViewsSection(session: session) { column = .detail }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(palette.chrome)
        .overlay {
            if session.savedViews.isEmpty { ContentUnavailableView("No views", icon: .views) }
        }
        .navigationTitle("Views")
        .navigationBarTitleDisplayMode(.inline)
    }
}
