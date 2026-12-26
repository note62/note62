import SharedUI
import SwiftUI

/// The settings of the notes in Spotlight (docs/10): the switch for the whole indexing and the folders left out. Every
/// change is applied to what the defaults hold right now and written at once, and the sheet follows the defaults, so
/// a second window (iPad) does not overwrite the first; the app notices the change and brings the system index in
/// line (`SpotlightService`), without a restart.
struct SpotlightSettingsPage: View {
    let session: VaultSession
    @State private var settings = SpotlightSettingsStore.load()
    @Environment(\.themePalette) private var palette
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        Form {
            Section {
                Toggle("Search Notes in Spotlight", isOn: enabled)
            } footer: {
                Text(
                    "Titles, tags and the first lines of notes can appear in the system search. Protected notes never do."
                )
            }
            if settings.isEnabled { foldersSection }
        }
        .settingsPage("Spotlight")
        .onReceive(DefaultsChanges.shared.publisher) { _ in
            settings = SpotlightSettingsStore.load()
        }
    }

    private var enabled: Binding<Bool> {
        Binding(
            get: { settings.isEnabled },
            set: { value in settings = SpotlightSettingsStore.update { $0.isEnabled = value } })
    }

    private var foldersSection: some View {
        Section {
            if settings.excludedFolders.isEmpty {
                Text("No folders are excluded.").foregroundStyle(palette.muted)
            }
            ForEach(settings.excludedFolders, id: \.self) { folder in
                // Under the name at the accessibility sizes, where both do not fit in one row (docs/09).
                let row =
                    textSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
                row {
                    Label(folder, icon: .folder)
                    if !textSize.isAccessibilitySize { Spacer() }
                    ActionButton(title: "Include Again") {
                        settings = SpotlightSettingsStore.update { $0.include(folder: folder) }
                    }
                }
            }
            NavigationLink("Exclude Folder…") {
                ExcludableFolders(folders: settings.excludableFolders(among: session.allFolders)) { folder in
                    settings = SpotlightSettingsStore.update { $0.exclude(folder: folder) }
                }
                .flatBack()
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
                    Label(folder, icon: .folder)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(palette.background)
        .navigationTitle("Exclude Folder")
        .flatBar()
        .navigationBarTitleDisplayMode(.inline)
    }
}
