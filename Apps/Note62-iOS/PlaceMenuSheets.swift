import SharedUI
import SwiftUI
import VaultKit

// What the menu of the iPhone opens in a sheet (docs/09, "iPhone"): the list of the vaults, the favorites and the
// saved views.

/// "Manage Vaults…": the vaults, and what makes, opens, closes or removes one.
struct ManageVaultsSheet: View {
    let session: VaultSession
    let model: AppModel
    /// Runs `action` once the sheet is gone: it may present a sheet or a picker of its own.
    let afterClose: (@escaping () -> Void) -> Void
    @Environment(\.chooseFolder) private var chooseFolder
    @Environment(\.dismiss) private var dismiss
    @Environment(\.themePalette) private var palette

    var body: some View {
        NavigationStack {
            List {
                Section("Vaults") {
                    ForEach(model.listedRecents) { recent in
                        let row = vaultRow(recent.name, isOpen: recent.id == session.vault.id) {
                            close { Task { await model.open(recent: recent) } }
                        }
                        // A vault of Documents would come back: it is deleted in the Files app.
                        if model.isInContainer(recent) || recent.id == session.vault.id {
                            row
                        } else {
                            row.swipeActions { removeButton(recent) }
                                .contextMenu { removeButton(recent) }
                        }
                    }
                    ForEach(model.unlistedVaults, id: \.self) { folder in
                        vaultRow(folder.lastPathComponent, isOpen: false) {
                            close { Task { await model.open(folder: folder) } }
                        }
                    }
                }
                Section {
                    Button("New Vault…") { close { chooseFolder(create: true) } }
                    Button("Connect a Vault from a Server…") { close { chooseFolder.connectServer() } }
                    Button("Open Folder…") { close { chooseFolder(create: false) } }
                    Button("Close Vault") { close { model.closeVault() } }
                }
            }
            .scrollContentBackground(.hidden)
            .background(palette.background)
            .navigationTitle("Manage Vaults")
            .flatBar()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                FlatToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .onAppear { model.refreshRecents() }
    }

    private func vaultRow(_ name: String, isOpen: Bool, open: @escaping () -> Void) -> some View {
        Button {
            if isOpen { dismiss() } else { open() }
        } label: {
            HStack {
                Text(verbatim: name).lineLimitForTextSize()
                Spacer(minLength: 4)
                if isOpen { AppIconView(.check).accessibilityHidden(true) }
            }
            .contentShape(Rectangle())
        }
        .foregroundStyle(palette.text)
        .accessibilityAddTraits(isOpen ? .isSelected : [])
    }

    private func removeButton(_ recent: RecentVault) -> some View {
        Button("Remove from List", role: .destructive) { model.forget(recent) }
    }

    private func close(then action: @escaping () -> Void) {
        afterClose(action)
        dismiss()
    }
}

/// The favorites of the vault, the same list as the first column of the iPad.
struct FavoritesSheet: View {
    let session: VaultSession
    /// The open note is shown.
    let showNote: () -> Void
    /// A file the editor cannot show: Quick Look does not come up over a sheet.
    let openFile: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.themePalette) private var palette

    var body: some View {
        NavigationStack {
            List {
                FavoritesSection(session: session, openFile: openAndDismiss, showNote: showAndDismiss)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(palette.background)
            .overlay {
                if case .hidden = session.favoritesSectionContent {
                    ContentUnavailableView(
                        "No favorites", icon: .favorite,
                        description: Text("Touch and hold a note to add it to the favorites."))
                }
            }
            .navigationTitle("Favorites")
            .flatBar()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                FlatToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .task { await session.refreshFavorites() }
    }

    private func openAndDismiss(_ path: String) {
        openFile(path)
        dismiss()
    }

    private func showAndDismiss() {
        showNote()
        dismiss()
    }
}

/// The saved views of the vault.
struct SavedViewsSheet: View {
    let session: VaultSession
    let showView: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.themePalette) private var palette

    var body: some View {
        NavigationStack {
            List {
                SavedViewsSection(session: session) {
                    showView()
                    dismiss()
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(palette.background)
            .overlay {
                if session.savedViews.isEmpty {
                    ContentUnavailableView("No views", icon: .views)
                }
            }
            .navigationTitle("Views")
            .flatBar()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                FlatToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }
}
