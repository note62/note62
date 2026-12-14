import SharedUI
import SwiftUI

/// The settings of the notes in Spotlight (docs/10): the switch for the whole indexing and the folders left out. The
/// settings are written to the defaults at every change; the app notices it and brings the system index in line at
/// once (`SpotlightService`), without a restart.
struct SpotlightSettingsSheet: View {
    let session: VaultSession
    @State private var settings = SpotlightSettingsStore.load()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.themePalette) private var palette

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Search Notes in Spotlight", isOn: $settings.isEnabled)
                } footer: {
                    Text(
                        "Titles, tags and the first lines of notes can appear in the system search. Protected notes never do."
                    )
                }
                if settings.isEnabled { foldersSection }
            }
            .scrollContentBackground(.hidden)
            .background(palette.background)
            .navigationTitle("Spotlight")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .onChange(of: settings) { SpotlightSettingsStore.save(settings) }
        }
    }

    private var foldersSection: some View {
        Section {
            if settings.excludedFolders.isEmpty {
                Text("No folders are excluded.").foregroundStyle(palette.muted)
            }
            ForEach(settings.excludedFolders, id: \.self) { folder in
                HStack {
                    Label(folder, systemImage: "folder")
                    Spacer()
                    ActionButton(title: "Include Again") { settings.include(folder: folder) }
                }
            }
            NavigationLink("Exclude Folder…") {
                ExcludableFolders(folders: settings.excludableFolders(among: session.allFolders)) {
                    settings.exclude(folder: $0)
                }
            }
        } header: {
            Text("Excluded Folders")
        } footer: {
            Text("Notes in these folders and their subfolders are not in Spotlight. This applies to every vault.")
        }
    }
}

/// The folders of the open vault that can still be excluded; a tap excludes one and goes back.
private struct ExcludableFolders: View {
    let folders: [String]
    let exclude: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.themePalette) private var palette

    var body: some View {
        List {
            if folders.isEmpty {
                Text("No other folders in this vault.").foregroundStyle(palette.muted)
            }
            ForEach(folders, id: \.self) { folder in
                Button {
                    exclude(folder)
                    dismiss()
                } label: {
                    Label(folder, systemImage: "folder")
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(palette.background)
        .navigationTitle("Exclude Folder")
        .navigationBarTitleDisplayMode(.inline)
    }
}
