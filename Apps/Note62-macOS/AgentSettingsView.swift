import AgentKit
import SharedUI
import SwiftUI

/// The Agent pane of the settings (docs/09): the API key (in the Keychain only), the model, the ACP agents and the
/// folders the agent never sees.
struct AgentSettingsView: View {
    @Environment(AgentSettingsModel.self) private var settings
    @State private var keyField = ""
    @State private var folderField = ""
    @State private var modelField = ""
    @State private var saving = false

    var body: some View {
        Form {
            keySection
            modelSection
            AgentACPSettingsSections()
            foldersSection
            McpSettingsSection()
        }
        .formStyle(.grouped)
        .padding(.vertical, 4)
        .frame(height: 600)
        .task {
            await settings.refreshKey()
            modelField = settings.settings.model
        }
    }

    // MARK: Key

    private var keySection: some View {
        Section {
            LabeledContent("Status") {
                switch settings.keyState {
                case .unknown:
                    Text("Checking…").foregroundStyle(.secondary)
                case .missing:
                    Text("No key stored").foregroundStyle(.secondary)
                case .stored:
                    Label("Stored in the Keychain", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                case .unavailable(let detail):
                    Text("The Keychain is not available: \(detail)").foregroundStyle(.red)
                }
            }
            HStack {
                SecureField("API Key", text: $keyField, prompt: Text("sk-ant-…"))
                    .onSubmit(saveKey)
                Button("Save Key", action: saveKey)
                    .disabled(keyField.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || saving)
            }
            if settings.keyState == .stored {
                Button("Remove Key", role: .destructive) {
                    Task { await settings.removeKey() }
                }
            }
        } header: {
            Text("Anthropic API")
        } footer: {
            Text(
                """
                The key is kept only in the Keychain of this Mac. It is never written to a file or a log, \
                and it is sent only to the Anthropic API.
                """)
        }
    }

    private func saveKey() {
        let key = keyField
        guard !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        saving = true
        Task {
            if await settings.saveKey(key) { keyField = "" }
            saving = false
        }
    }

    // MARK: Model

    private var modelSection: some View {
        Section {
            HStack {
                TextField("Model", text: $modelField, prompt: Text(ClaudeConfiguration.defaultModel))
                    .onSubmit { settings.setModel(modelField) }
                Menu {
                    ForEach(AgentSettingsModel.knownModels, id: \.self) { id in
                        Button(AgentSettingsModel.displayName(ofModel: id)) {
                            modelField = id
                            settings.setModel(id)
                        }
                    }
                } label: {
                    Text("Choose")
                }
                .fixedSize()
            }
            .onDisappear { if !modelField.isEmpty { settings.setModel(modelField) } }
        } header: {
            Text("Model")
        } footer: {
            Text("The newest Sonnet is the default. Another model ID can be typed. It applies to the next message.")
        }
    }

    // MARK: Excluded folders

    private var foldersSection: some View {
        Section {
            if settings.settings.excludedFolders.isEmpty {
                Text("No folders are excluded.").foregroundStyle(.secondary)
            }
            ForEach(settings.settings.excludedFolders, id: \.self) { folder in
                HStack {
                    Label(folder, systemImage: "folder")
                    Spacer()
                    Button {
                        settings.removeExcludedFolder(folder)
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.borderless)
                    .help("Remove Folder")
                    .accessibilityLabel(Text("Remove the folder “\(folder)”"))
                }
            }
            HStack {
                TextField("Folder", text: $folderField, prompt: Text("Personal"))
                    .onSubmit(addFolder)
                Button("Add Folder", action: addFolder)
                    .disabled(folderField.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        } header: {
            Text("Excluded Folders")
        } footer: {
            Text(
                """
                Folders of the vault, as a path (Personal or Work/Clients). The agent does not read, search or see \
                the notes in them, in any vault. Changing the list starts a new conversation. Locked notes are \
                never sent.
                """)
        }
    }

    private func addFolder() {
        if settings.addExcludedFolder(folderField) { folderField = "" }
    }
}
