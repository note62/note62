import AgentKit
import SharedUI
import SwiftUI

/// The Agent pane of the settings (docs/09): the provider of the direct API with its key (in the Keychain only),
/// model and address, the ACP agents and the folders the agent never sees.
struct AgentSettingsView: View {
    @Environment(AgentSettingsModel.self) private var settings
    @State private var keyField = ""
    @State private var folderField = ""
    @State private var modelField = ""
    @State private var ollamaField = ""
    @State private var ollamaInvalid = false
    @State private var saving = false

    var body: some View {
        Form {
            providerSection
            if let kind = settings.settings.provider.kind {
                keySection(kind)
                modelSection(kind)
                if kind == .ollama { ollamaAddressSection }
            }
            AgentACPSettingsSections()
            foldersSection
            McpSettingsSection()
        }
        .formStyle(.grouped)
        .padding(.vertical, 4)
        .frame(height: 600)
        .task {
            await settings.refreshAllKeys()
            syncFields()
        }
        .onChange(of: settings.settings.provider) { old, _ in
            // The model typed for the outgoing provider is saved first: the section keeps its identity while the
            // provider changes, so `onDisappear` does not run.
            if let kind = old.kind, !modelField.isEmpty { settings.setModel(modelField, for: kind) }
            syncFields()
        }
    }

    private func syncFields() {
        keyField = ""
        if let kind = settings.settings.provider.kind {
            modelField = settings.model(for: kind)
            ollamaField = settings.ollamaURL.absoluteString
            ollamaInvalid = false
        }
    }

    // MARK: Provider

    private var providerSection: some View {
        Section {
            Picker(
                "Provider",
                selection: Binding(get: { settings.settings.provider }, set: { settings.setProvider($0) })
            ) {
                ForEach(ProviderChoice.allCases, id: \.self) { choice in
                    Text(ProviderTitle.text(choice)).tag(choice)
                }
            }
        } header: {
            Text("AI Provider")
        } footer: {
            Text(
                """
                The provider a new conversation starts with. The agent panel can switch to another one for a single \
                conversation.
                """)
        }
    }

    // MARK: Key

    @ViewBuilder
    private func keySection(_ kind: ProviderKind) -> some View {
        Section {
            LabeledContent("Status") {
                switch settings.keyState(for: kind) {
                case .unknown:
                    Text("Checking…").foregroundStyle(.secondary)
                case .missing:
                    Text(kind.requiresAPIKey ? "No key stored" : "No key stored (optional)")
                        .foregroundStyle(.secondary)
                case .stored:
                    Label("Stored in the Keychain", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                case .unavailable(let detail):
                    Text("The Keychain is not available: \(detail)").foregroundStyle(.red)
                }
            }
            HStack {
                SecureField("API Key", text: $keyField, prompt: Text(verbatim: Self.keyPrompt(kind)))
                    .onSubmit { saveKey(kind) }
                Button("Save Key") { saveKey(kind) }
                    .disabled(keyField.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || saving)
            }
            if settings.keyState(for: kind) == .stored {
                Button("Remove Key", role: .destructive) {
                    Task { await settings.removeKey(for: kind) }
                }
            }
        } header: {
            Text("\(kind.displayName) API")
        } footer: {
            Text(
                """
                The key is kept only in the Keychain of this Mac. It is never written to a file or a log, \
                and it is sent only to the API of this provider.
                """)
        }
    }

    private static func keyPrompt(_ kind: ProviderKind) -> String {
        switch kind {
        case .anthropic: "sk-ant-…"
        case .openAI: "sk-…"
        case .gemini: "AIza…"
        case .ollama: ""
        }
    }

    private func saveKey(_ kind: ProviderKind) {
        let key = keyField
        guard !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        saving = true
        Task {
            if await settings.saveKey(key, for: kind) { keyField = "" }
            saving = false
        }
    }

    // MARK: Model

    private func modelSection(_ kind: ProviderKind) -> some View {
        Section {
            HStack {
                TextField("Model", text: $modelField, prompt: Text(verbatim: kind.defaultModel))
                    .onSubmit { settings.setModel(modelField, for: kind) }
                Menu {
                    ForEach(kind.knownModels, id: \.self) { id in
                        Button(kind == .anthropic ? AgentSettingsModel.displayName(ofModel: id) : id) {
                            modelField = id
                            settings.setModel(id, for: kind)
                        }
                    }
                } label: {
                    Text("Choose")
                }
                .fixedSize()
            }
            .onDisappear { if !modelField.isEmpty { settings.setModel(modelField, for: kind) } }
        } header: {
            Text("Model")
        } footer: {
            if kind == .anthropic {
                Text("The newest Sonnet is the default. Another model ID can be typed. It applies to the next message.")
            } else {
                Text(
                    """
                    The default model of the provider is used when the field is empty. Another model ID can be \
                    typed. It applies to the next message.
                    """
                )
            }
        }
    }

    // MARK: Ollama

    private var ollamaAddressSection: some View {
        Section {
            TextField(
                "Address", text: $ollamaField,
                prompt: Text(verbatim: ProviderKind.ollama.defaultBaseURL.absoluteString)
            )
            .onSubmit(saveOllamaAddress)
            if ollamaInvalid {
                Text("Only an address on this Mac is accepted (localhost or 127.0.0.1).").foregroundStyle(.red)
            }
        } header: {
            Text("Ollama Address")
        } footer: {
            Text(
                "Ollama runs on this Mac, so only a loopback address is accepted. An empty field brings the default back."
            )
        }
    }

    private func saveOllamaAddress() {
        ollamaInvalid = !settings.setOllamaURL(ollamaField)
        if !ollamaInvalid { ollamaField = settings.ollamaURL.absoluteString }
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

/// The names of the providers as the settings and the panel show them: the brand, and the localized "local" label
/// for what runs on this machine (`ProviderKind.isLocal`).
enum ProviderTitle {
    static func text(_ choice: ProviderChoice) -> String {
        if choice == .appleOnDevice { return String(localized: "Apple (on this device)") }
        if choice.isLocal { return String(localized: "\(choice.displayName) · local") }
        return choice.displayName
    }
}
