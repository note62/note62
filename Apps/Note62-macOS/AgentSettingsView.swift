import AgentKit
import SharedUI
import SwiftUI
import ThemeKit
import VaultKit

/// The Agent pane of the settings (docs/09, "Nastavení > Agent"), in sections: the agent of the panel, the basic
/// instructions, the permission level, the connection of an external agent (MCP) and the privacy. The settings are
/// kept on this device; a vault can have settings of its own ("For this vault: Custom"). The API keys live only in
/// the Keychain.
struct AgentSettingsView: View {
    @Environment(AgentSettingsModel.self) private var settings
    @Environment(ActiveSync.self) private var activeSync

    /// The vault whose settings the pane edits: the one opened last (the Settings window is a scene of its own).
    private var vault: Vault? { activeSync.service?.vault }
    private var vaultID: UUID? { vault?.id }
    /// The settings the pane shows: of the vault when it has its own, otherwise the global ones.
    var current: AgentSettings { settings.settings(for: vaultID) }

    var body: some View {
        Form {
            if let vault { scopeSection(vault) }
            AgentListSection(vaultID: vaultID)
            InstructionsSection(vaultID: vaultID)
            PermissionSection(vaultID: vaultID)
            McpSettingsSection()
            PrivacySection(vaultID: vaultID)
        }
        .formStyle(.grouped)
        .padding(.vertical, 4)
        .frame(height: 640)
        .task { await settings.refreshAllKeys() }
    }

    // MARK: Scope

    private func scopeSection(_ vault: Vault) -> some View {
        Section {
            LabeledContent {
                AppSegmentedControl(
                    options: [(false, Text("Default")), (true, Text("Custom"))],
                    selection: Binding(
                        get: { settings.usesOwnSettings(vault.id) },
                        set: { settings.setUsesOwnSettings($0, for: vault.id) })
                )
            } label: {
                Text(verbatim: vault.name)
            }
        } header: {
            Text("Settings for This Vault")
        } footer: {
            Text(
                "The settings are kept on this Mac and are not synchronized. “Custom” gives the vault “\(vault.name)” a copy of its own."
            )
        }
    }
}

// MARK: - Agent of the panel

/// The agents of the panel as rows: the programs that speak ACP (found or not found on this Mac), the direct API
/// of the providers and the model of the device. A radio chooses the one a new conversation starts with, a switch
/// the ones the panel offers.
private struct AgentListSection: View {
    let vaultID: UUID?
    @Environment(AgentSettingsModel.self) private var settings
    @Environment(\.chrome) private var chrome
    @State private var searchPath: String?
    @State private var detecting = true
    @State private var detectionStarted = false
    @State private var customCommand = ""

    private var current: AgentSettings { settings.settings(for: vaultID) }
    /// Changes with the vault and with Default / Custom, so the editors below start over with the settings of the
    /// new scope.
    private var scopeID: String {
        "\(vaultID?.uuidString ?? "-")-\(vaultID.map { settings.usesOwnSettings($0) } ?? false)"
    }

    var body: some View {
        Section {
            if BuildFlavor.isSandboxed {
                Label {
                    Text(
                        """
                        This build runs in the App Sandbox of the Mac App Store and cannot start local agents. Use the \
                        direct API with your key, or the version distributed outside the App Store.
                        """)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(chrome.danger)
                }
                .chromeFont(12)
            }
            ForEach(ACPAgentCommand.presets) { preset in presetRow(preset) }
            ForEach(customAgents) { agent in agentRow(agent, note: nil) }
            customCommandRow
        } header: {
            Text("Agent in the Panel")
        } footer: {
            Text(footer)
        }
        Section {
            ForEach(ProviderChoice.allCases, id: \.self) { choice in apiRow(choice) }
        } header: {
            Text("Direct API")
        }
    }

    private var footer: LocalizedStringKey {
        """
        A new conversation starts with the agent chosen with the radio button; the panel can switch between the \
        agents that are on. An agent program runs on this Mac with your rights, and Note62 shows the changes it makes.
        """
    }

    // MARK: Rows

    /// An ACP agent of the list that is not one of the presets (a command of the person's own).
    private var customAgents: [ACPAgentSetting] {
        let presets = Set(ACPAgentCommand.presets.map(\.id))
        return current.acpAgents.filter { !presets.contains($0.id) }
    }

    @ViewBuilder private func presetRow(_ preset: ACPAgentCommand) -> some View {
        if let agent = current.acpAgents.first(where: { $0.id == preset.id }) {
            agentRow(agent, note: Self.note(for: preset.id))
        } else {
            LabeledContent {
                Button("Add") { settings.addACPAgent(preset: preset, for: vaultID) }
                    .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: preset.name)
                    detectionLine(for: preset.executable)
                }
            }
        }
    }

    private func agentRow(_ agent: ACPAgentSetting, note: LocalizedStringKey?) -> some View {
        Group {
            agentCard(agent, note: note)
            AgentEditor(agentID: agent.id, vaultID: vaultID).id(scopeID)
        }
    }

    private func agentCard(_ agent: ACPAgentSetting, note: LocalizedStringKey?) -> some View {
        let key = AgentChoiceKey.acp(agent.id)
        return LabeledContent {
            HStack(spacing: 12) {
                RadioDot(isOn: current.defaultAgentID == agent.id, agent: agent.name) { choose(acp: agent.id) }
                panelSwitch(key, agent: agent.name)
            }
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: agent.name)
                detectionLine(for: agent.executable)
                if let note { Text(note).chromeFont(11.5).foregroundStyle(chrome.muted) }
                if agent.id == "codex" {
                    Text("Codex may run commands without asking. Use it only in a vault you trust.")
                        .chromeFont(11.5).foregroundStyle(chrome.danger)
                }
            }
        }
    }

    /// The switch that shows the agent in the panel or hides it.
    private func panelSwitch(_ key: String, agent: String) -> some View {
        Toggle(
            "Show \(agent) in the panel",
            isOn: Binding(
                get: { current.isAgentEnabled(key) }, set: { settings.setAgent(key, enabled: $0, for: vaultID) })
        )
        .labelsHidden()
        .toggleStyle(.switch)
        .controlSize(.mini)
    }

    private var customCommandRow: some View {
        LabeledContent("Program and arguments") {
            HStack(spacing: 8) {
                TextField("Program and arguments", text: $customCommand, prompt: Text(verbatim: "my-agent --acp"))
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    .autocorrectionDisabled()
                    .onSubmit(addCustom)
                Button("Add Command", action: addCustom)
                    .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                    .disabled(ACPArguments.parse(customCommand).isEmpty)
                    .help("The program is started without a shell")
            }
        }
        // Once, on the row that is always there (a task on the section would run for every row and after a scroll).
        .task {
            guard !detectionStarted else { return }
            detectionStarted = true
            detecting = true
            if !BuildFlavor.isSandboxed { searchPath = await LoginShellPath.read() }
            detecting = false
            await settings.refreshACPSecrets(for: vaultID)
        }
    }

    private func addCustom() {
        let parts = ACPArguments.parse(customCommand)
        guard let program = parts.first else { return }
        let id = settings.addACPAgent(named: URL(fileURLWithPath: program).lastPathComponent, for: vaultID)
        if var agent = settings.acpAgent(id, for: vaultID) {
            agent.executable = program
            agent.arguments = Array(parts.dropFirst())
            settings.updateACPAgent(agent, for: vaultID)
        }
        customCommand = ""
    }

    private func apiRow(_ choice: ProviderChoice) -> some View {
        let key = choice == .appleOnDevice ? AgentChoiceKey.device : AgentChoiceKey.api(choice)
        return Group {
            LabeledContent {
                HStack(spacing: 12) {
                    RadioDot(
                        isOn: current.defaultAgentID == nil && current.provider == choice,
                        agent: ProviderTitle.text(choice)
                    ) { choose(api: choice) }
                    panelSwitch(key, agent: ProviderTitle.text(choice))
                }
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: ProviderTitle.text(choice))
                    apiStatus(choice)
                }
            }
            if let kind = choice.kind, current.defaultAgentID == nil, current.provider == choice {
                ProviderDetails(kind: kind, vaultID: vaultID).id(scopeID)
            }
        }
    }

    @ViewBuilder private func apiStatus(_ choice: ProviderChoice) -> some View {
        if let kind = choice.kind {
            switch settings.keyState(for: kind) {
            case .stored:
                Label("Key in the Keychain", systemImage: "checkmark.circle.fill").foregroundStyle(chrome.accentText)
                    .chromeFont(11.5)
            case .unavailable:
                Text("The Keychain is not available").chromeFont(11.5).foregroundStyle(chrome.danger)
            default:
                Text(kind.requiresAPIKey ? "No key" : "Runs on this Mac").chromeFont(11.5)
                    .foregroundStyle(chrome.muted)
            }
        } else {
            Text("Runs on this device, no key").chromeFont(11.5).foregroundStyle(chrome.muted)
        }
    }

    // MARK: Detection

    /// "Found" with the path of the program, or "Not found".
    @ViewBuilder private func detectionLine(for executable: String) -> some View {
        if BuildFlavor.isSandboxed {
            Text("Not available in this build").chromeFont(11.5).foregroundStyle(chrome.muted)
        } else if detecting {
            Text("Looking…").chromeFont(11.5).foregroundStyle(chrome.muted)
        } else if let url = resolved(executable) {
            HStack(spacing: 6) {
                Text("Found").chromeFont(11, .semibold).foregroundStyle(chrome.accentText)
                    .padding(.horizontal, 6).padding(.vertical, 1)
                    .background(Capsule().fill(chrome.accentSoft))
                Text(verbatim: url.path).chromeFont(11.5).foregroundStyle(chrome.muted).lineLimit(1)
                    .truncationMode(.middle)
            }
        } else {
            HStack(spacing: 6) {
                Text("Not found").chromeFont(11, .semibold).foregroundStyle(chrome.dangerText)
                    .padding(.horizontal, 6).padding(.vertical, 1)
                    .background(Capsule().fill(chrome.danger.opacity(0.14)))
                Text(verbatim: executable).chromeFont(11.5).foregroundStyle(chrome.muted)
            }
        }
    }

    private func resolved(_ executable: String) -> URL? {
        LoginShellPath.resolve(executable, searchPath: searchPath ?? LoginShellPath.fallbackSearchPath)
    }

    private static func note(for id: String) -> LocalizedStringKey? {
        switch id {
        case "claude-code": "Claude Code through its ACP adapter (claude-code-acp or claude-agent-acp)."
        case "codex": "Codex through its ACP adapter (codex-acp)."
        default: nil
        }
    }

    // MARK: Choosing

    private func choose(acp id: String) {
        settings.updateSettings(for: vaultID) { $0.defaultAgentID = id }
    }

    private func choose(api choice: ProviderChoice) {
        settings.updateSettings(for: vaultID) {
            $0.defaultAgentID = nil
            $0.provider = choice
        }
    }
}

/// A round radio button in the colors of the theme.
struct RadioDot: View {
    let isOn: Bool
    /// The name of the agent, for the label of the button.
    let agent: String
    let action: () -> Void
    @Environment(\.chrome) private var chrome

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle().strokeBorder(isOn ? chrome.accent : chrome.faint, lineWidth: 1.5)
                if isOn { Circle().fill(chrome.accent).padding(4) }
            }
            .frame(width: 16, height: 16)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .accessibilityLabel(Text("Start a new conversation with \(agent)"))
        .help("Start a new conversation with \(agent)")
        .frame(width: 18)
    }
}

/// The key, the model and the address of the provider that is chosen.
private struct ProviderDetails: View {
    let kind: ProviderKind
    let vaultID: UUID?
    @Environment(AgentSettingsModel.self) private var settings
    @Environment(\.chrome) private var chrome
    @State private var keyField = ""
    @State private var modelField = ""
    @State private var addressField = ""
    @FocusState private var addressFocused: Bool
    @State private var addressInvalid = false
    @State private var saving = false
    @State private var loaded = false

    var body: some View {
        Group {
            LabeledContent("API Key") {
                HStack(spacing: 8) {
                    SecureField("API Key", text: $keyField, prompt: Text(verbatim: Self.prompt(kind)))
                        .labelsHidden()
                        .multilineTextAlignment(.trailing)
                        .onSubmit(saveKey)
                    Button("Save Key", action: saveKey)
                        .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                        .disabled(keyField.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || saving)
                    if settings.keyState(for: kind) == .stored {
                        Button("Remove Key") { Task { await settings.removeKey(for: kind) } }
                            .buttonStyle(AppButtonStyle(.text, palette: chrome))
                    }
                }
            }
            if case .unavailable(let detail) = settings.keyState(for: kind) {
                Text("The key cannot be stored: \(detail)").chromeFont(11.5).foregroundStyle(chrome.danger)
            }
            // The loading hangs on this one row, which is always there; on the group it would run for every row,
            // also for the ones that appear later (an error line), and wipe what was typed.
            LabeledContent("Model") {
                TextField("Model", text: $modelField, prompt: Text(verbatim: kind.defaultModel))
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    .onSubmit(saveModel)
                    .onChange(of: modelField) { saveModel() }
            }
            .onAppear { if !loaded { load() } }
            .onChange(of: vaultID) { load() }
            if kind == .ollama { addressRow }
        }
    }

    /// Writes what was typed. It is written as it is typed (and not when the view goes away), so a text loaded from
    /// one scope is never written to another.
    private func saveModel() {
        let typed = modelField.trimmingCharacters(in: .whitespacesAndNewlines)
        guard typed != settings.model(for: kind, vault: vaultID) else { return }
        settings.setModel(typed, for: kind, vault: vaultID)
    }

    /// The address of Ollama: only a loopback address is accepted (Ollama runs on this Mac).
    private var addressRow: some View {
        Group {
            LabeledContent("Address") {
                TextField(
                    "Address", text: $addressField,
                    prompt: Text(verbatim: ProviderKind.ollama.defaultBaseURL.absoluteString)
                )
                .labelsHidden()
                .multilineTextAlignment(.trailing)
                .autocorrectionDisabled()
                .focused($addressFocused)
                .onSubmit(saveAddress)
                // Leaving the field (another field, another provider, closing Settings) saves it as Return does.
                .onChange(of: addressFocused) { if !addressFocused { saveAddress() } }
                .onDisappear(perform: saveAddress)
                .onChange(of: addressField) { addressInvalid = false }
            }
            if addressInvalid {
                Text("Only an address on this Mac is accepted (localhost or 127.0.0.1).")
                    .chromeFont(11.5).foregroundStyle(chrome.danger)
            }
        }
    }

    private func load() {
        modelField = settings.model(for: kind, vault: vaultID)
        let url = settings.ollamaURL(vault: vaultID)
        addressField = url == ProviderKind.ollama.defaultBaseURL ? "" : url.absoluteString
        addressInvalid = false
        loaded = true
    }

    private func saveAddress() {
        addressInvalid = !settings.setOllamaURL(addressField, vault: vaultID)
    }

    private func saveKey() {
        let key = keyField
        guard !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        saving = true
        Task {
            if await settings.saveKey(key, for: kind) { keyField = "" }
            saving = false
        }
    }

    private static func prompt(_ kind: ProviderKind) -> String {
        switch kind {
        case .anthropic: "sk-ant-…"
        case .openAI: "sk-…"
        case .gemini: "AIza…"
        case .ollama: ""
        }
    }
}

// MARK: - Instructions

/// The basic instructions of the agent (its system prompt): the text, the count of characters and the limit, Save and
/// "Restore the default". They apply from a new conversation on.
private struct InstructionsSection: View {
    let vaultID: UUID?
    @Environment(AgentSettingsModel.self) private var settings
    @Environment(\.chrome) private var chrome
    @State private var text = ""
    @State private var loaded = false

    private var saved: String { AgentInstructions.effective(settings.settings(for: vaultID)) }
    private var isDirty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines) != saved }

    var body: some View {
        Section {
            TextEditor(text: $text)
                .font(chrome.font(12.5))
                .scrollContentBackground(.hidden)
                .frame(height: 150)
                .accessibilityLabel(Text("Basic Instructions"))
                // Loaded once, on this one row (on the section it would run per row and replace what is typed).
                .onAppear { if !loaded { load() } }
                .onChange(of: vaultID) { load() }
                // What was saved changes (Save, Restore Default, another scope): an untouched text follows it, a
                // draft the person is typing stays.
                .onChange(of: saved) { old, new in
                    if text.trimmingCharacters(in: .whitespacesAndNewlines) == old { text = new }
                }
            HStack(spacing: 8) {
                Text("\(text.count) / \(AgentInstructions.characterLimit)")
                    .chromeFont(11.5)
                    .monospacedDigit()
                    .foregroundStyle(text.count > AgentInstructions.characterLimit ? chrome.danger : chrome.muted)
                Spacer()
                Button("Restore Default") {
                    text = AgentInstructions.defaultText
                    settings.setInstructions(nil, for: vaultID)
                }
                .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                .disabled(settings.settings(for: vaultID).instructions == nil)
                Button("Save") { settings.setInstructions(text, for: vaultID) }
                    .buttonStyle(AppButtonStyle(.primary, palette: chrome))
                    .disabled(!isDirty || text.count > AgentInstructions.characterLimit)
            }
        } header: {
            Text("Basic Instructions")
        } footer: {
            Text("What the agent is told about Note62 and how to answer. They apply from a new conversation on.")
        }
    }

    private func load() {
        text = saved
        loaded = true
    }
}

// MARK: - Permission

/// What the tools of Note62 let the agent do; a change applies at once.
private struct PermissionSection: View {
    let vaultID: UUID?
    @Environment(AgentSettingsModel.self) private var settings
    @Environment(\.chrome) private var chrome

    private var level: AgentPermissionLevel { settings.settings(for: vaultID).permission }

    var body: some View {
        Section {
            AppSegmentedControl(
                options: [
                    (AgentPermissionLevel.read, Text("Read")), (.drafts, Text("Drafts")), (.write, Text("Write")),
                ],
                selection: Binding(get: { level }, set: { settings.setPermission($0, for: vaultID) })
            )
            .accessibilityLabel(Text("Permission Level"))
            Text(description(level)).chromeFont(12).foregroundStyle(chrome.muted)
        } header: {
            Text("Permission Level")
        } footer: {
            Text("A change applies at once.")
        }
    }

    private func description(_ level: AgentPermissionLevel) -> LocalizedStringKey {
        switch level {
        case .read: "The agent reads and searches your notes and changes nothing."
        case .drafts: "The agent reads, and it can write drafts of changes that only you apply."
        case .write: "The agent proposes changes to your notes and you confirm each one."
        }
    }
}

// MARK: - Privacy

/// What the agent sees and where the data goes, and the folders it never sees.
private struct PrivacySection: View {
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
                    TextField("Folder", text: $folderField, prompt: Text("Personal"))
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
                """)
        }
    }

    private func addFolder() {
        guard let folder = AgentSettingsModel.normalizedFolder(folderField), !folders.contains(folder) else { return }
        settings.updateSettings(for: vaultID) { $0.excludedFolders.append(folder) }
        folderField = ""
    }
}
