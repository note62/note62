import AgentKit
import SharedUI
import SwiftUI
import ThemeKit

// MARK: - Privacy

/// What the agent sees and where the data goes, and the folders it never sees.
struct PrivacySection: View {
    let vaultID: UUID?
    @Environment(AgentSettingsModel.self) private var settings
    @Environment(ActiveSync.self) private var activeSync
    @Environment(\.chrome) private var chrome
    @State private var folderField = ""

    private var folders: [String] { settings.settings(for: vaultID).excludedFolders }

    var body: some View {
        Section {
            if folders.isEmpty {
                Text("No folders are excluded.").chromeFont(12).foregroundStyle(chrome.muted)
            }
            ForEach(folders, id: \.self) { folder in
                HStack {
                    Label(folder, icon: activeSync.session?.folderIcon(atPath: folder) ?? .folder).chromeFont(12.5)
                    Spacer()
                    AppIconButton(.minusCircle, label: "Remove the folder “\(folder)”") {
                        settings.removeExcludedFolder(folder, for: vaultID)
                    }
                }
            }
            LabeledContent("Folder") {
                HStack(spacing: 8) {
                    TextField("Folder", text: $folderField, prompt: Text(verbatim: ""))
                        .labelsHidden()
                        .multilineTextAlignment(.trailing)
                        .onSubmit(addFolder)
                    Button("Add Folder", action: addFolder)
                        .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                        .disabled(folderField.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        } header: {
            Text("Privacy")
        } footer: {
            Text(
                """
                The agent sees the notes it reads with its tools, and the note and the selection you attach in the \
                panel. With the direct API they go to the provider you chose; an agent program and its provider \
                get what the agent reads. Locked notes and the folders below are never sent.

                Note62 cannot influence two things: an agent program may keep its own record of its sessions outside \
                Note62, and a provider of the direct API may keep what it receives, by its own rules. Deleting a \
                conversation here deletes only the copy of Note62.
                """)
        }
    }

    private func addFolder() {
        if settings.addExcludedFolder(folderField, for: vaultID) { folderField = "" }
    }
}
