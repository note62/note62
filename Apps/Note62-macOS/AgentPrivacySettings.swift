import AgentKit
import SharedUI
import SwiftUI
import ThemeKit

// MARK: - History

/// How long the saved conversations are kept (docs/08): older ones are deleted when the panel reads the history.
struct HistorySection: View {
    let vaultID: UUID?
    @Environment(AgentSettingsModel.self) private var settings
    @Environment(\.chrome) private var chrome

    private var days: Int { settings.settings(for: vaultID).historyRetentionDays }

    var body: some View {
        Section {
            LabeledContent("Keep conversations") {
                Picker(
                    "Keep conversations",
                    selection: Binding(get: { days }, set: { settings.setHistoryRetention(days: $0, for: vaultID) })
                ) {
                    ForEach(AgentSettings.retentionChoices, id: \.self) { choice in
                        Text(label(choice)).tag(choice)
                    }
                }
                .labelsHidden()
                .fixedSize()
            }
        } header: {
            Text("Conversation History")
        } footer: {
            Text(
                """
                Conversations are saved on this Mac only, outside the vault: they are not synchronized and not part of a \
                copy of the vault. A conversation that held a note you protect with a password later is encrypted and \
                shows as a locked conversation.
                """)
        }
    }

    private func label(_ days: Int) -> String {
        switch days {
        case 0: String(localized: "Forever")
        case 7: String(localized: "7 days")
        case 30: String(localized: "30 days")
        case 90: String(localized: "90 days")
        case 365: String(localized: "1 year")
        default: String(localized: "\(days) days")
        }
    }
}

// MARK: - Privacy

/// What the agent sees and where the data goes, and the folders it never sees.
struct PrivacySection: View {
    let vaultID: UUID?
    @Environment(AgentSettingsModel.self) private var settings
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
                    Label(folder, systemImage: "folder").chromeFont(12.5)
                    Spacer()
                    Button {
                        settings.updateSettings(for: vaultID) { $0.excludedFolders.removeAll { $0 == folder } }
                    } label: {
                        Image(systemName: "minus.circle").foregroundStyle(chrome.faint)
                    }
                    .buttonStyle(.plain)
                    .help("Remove Folder")
                    .accessibilityLabel(Text("Remove the folder “\(folder)”"))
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
        guard let folder = AgentSettingsModel.normalizedFolder(folderField), !folders.contains(folder) else { return }
        settings.updateSettings(for: vaultID) { $0.excludedFolders.append(folder) }
        folderField = ""
    }
}
