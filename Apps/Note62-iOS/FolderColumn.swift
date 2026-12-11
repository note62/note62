import SharedUI
import SwiftUI
import VaultKit

/// First column: the folders of the vault, the vault menu and the search (which replaces the folders while a
/// query is typed).
struct FolderColumn: View {
    let session: VaultSession
    let model: AppModel
    let search: VaultSearchModel
    @Binding var folder: String
    @Binding var column: NavigationSplitViewColumn
    @Environment(\.chooseFolder) private var chooseFolder

    var body: some View {
        @Bindable var search = search
        FolderList(session: session, search: search, folder: $folder, column: $column)
            .searchable(text: $search.query, prompt: Text("Search Vault"))
            .navigationTitle(session.vault.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarTitleMenu { vaultMenu }
    }

    /// Switch between the remembered vaults, open a folder, create a vault.
    @ViewBuilder private var vaultMenu: some View {
        ForEach(model.recents) { recent in
            Button {
                Task { await model.open(recent: recent) }
            } label: {
                if recent.id == session.vault.id {
                    Label(recent.name, systemImage: "checkmark")
                } else {
                    Text(recent.name)
                }
            }
        }
        if !model.recents.isEmpty { Divider() }
        Button("Open Folder…") { chooseFolder(create: false) }
        Button("New Vault…") { chooseFolder(create: true) }
        Divider()
        Button("Close Vault") { model.closeVault() }
    }
}

private struct FolderList: View {
    let session: VaultSession
    let search: VaultSearchModel
    @Binding var folder: String
    @Binding var column: NavigationSplitViewColumn
    @Environment(\.themePalette) private var palette

    var body: some View {
        List {
            if search.phase != .idle {
                SearchResults(session: session, search: search, column: $column)
            } else {
                folders
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(palette.chrome)
        .safeAreaInset(edge: .bottom, spacing: 0) { status }
        .overlay {
            if session.isLoading { ProgressView("Reading vault…") }
        }
    }

    @ViewBuilder private var folders: some View {
        Section {
            SelectableRow(
                selected: folder == "", select: choose(""), title: Text("Top Level"), systemImage: "tray.full",
                count: session.root.childNotes.count)
        }
        let rows = session.root.folderRows(
            expanded: session.expanded, showsAttachmentFolders: session.showsAttachmentFolders)
        if !rows.isEmpty {
            Section {
                ForEach(rows) { row in
                    SelectableRow(
                        selected: folder == row.id, select: choose(row.id), title: Text(verbatim: row.item.name),
                        systemImage: "folder", count: row.item.childNotes.count, depth: row.depth,
                        disclosure: row.isExpandable ? (row.isExpanded, { session.toggle(row.id) }) : nil)
                }
            } header: {
                SectionTitle("Folders")
            }
        }
    }

    private func choose(_ path: String) -> () -> Void {
        {
            folder = path
            column = .content
        }
    }

    @ViewBuilder private var status: some View {
        if session.indexState == .building {
            Label("Indexing…", systemImage: "arrow.triangle.2.circlepath")
                .font(.caption)
                .foregroundStyle(palette.muted)
                .padding(8)
        } else if session.scanFailure != nil {
            Label("The vault folder cannot be read.", systemImage: "exclamationmark.triangle")
                .font(.caption)
                .foregroundStyle(palette.muted)
                .padding(8)
        }
    }
}

/// The results of the vault search (full text in the index, with `tag:` and `path:`).
private struct SearchResults: View {
    let session: VaultSession
    let search: VaultSearchModel
    @Binding var column: NavigationSplitViewColumn
    @Environment(\.dismissSearch) private var dismissSearch
    @Environment(\.themePalette) private var palette

    var body: some View {
        switch search.phase {
        case .idle:
            EmptyView()
        case .searching where search.results.isEmpty:
            ProgressView().frame(maxWidth: .infinity)
        case .noResults:
            message("No results")
        case .unavailable:
            message("Search is not available for this vault.")
        case .failed(let text):
            message(verbatim: text)
        case .searching, .results:
            ForEach(search.results) { result in
                Button {
                    session.reveal(result.path)
                    column = .detail
                    dismissSearch()
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(result.title).fontWeight(.semibold).foregroundStyle(palette.text)
                        if !result.snippet.isEmpty {
                            Text(result.attributedSnippet)
                                .font(.footnote)
                                .foregroundStyle(palette.muted)
                                .lineLimit(2)
                        }
                        if !result.folder.isEmpty {
                            Text(result.folder).font(.caption2).foregroundStyle(palette.faint)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .listRowSeparatorTint(palette.border)
                .listRowBackground(Color.clear)
            }
        }
    }

    private func message(_ text: LocalizedStringKey) -> some View {
        row(Text(text))
    }

    /// A message that is not in the string catalog (the text comes from the index).
    private func message(verbatim text: String) -> some View {
        row(Text(verbatim: text))
    }

    private func row(_ text: Text) -> some View {
        text
            .foregroundStyle(palette.muted)
            .frame(maxWidth: .infinity)
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
    }
}
