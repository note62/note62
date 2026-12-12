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
    @Environment(\.chrome) private var chrome

    /// The vault whose settings the pane edits: the one opened last (the Settings window is a scene of its own).
    private var vault: Vault? { activeSync.service?.vault }
    private var vaultID: UUID? { vault?.id }
    /// The settings the pane shows: of the vault when it has its own, otherwise the global ones.
    var current: AgentSettings { settings.settings(for: vaultID) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let vault { scopeSection(vault) }
                AgentListSection(vaultID: vaultID)
                InstructionsSection(vaultID: vaultID)
                PermissionSection(vaultID: vaultID)
                Form { McpSettingsSection() }
                    .formStyle(.grouped)
                    .scrollDisabled(true)
                    .frame(minHeight: 260)
                HistorySection(vaultID: vaultID)
                PrivacySection(vaultID: vaultID)
            }
            .padding(16)
        }
        .frame(height: 640)
        .background(chrome.background)
        .task { await settings.refreshAllKeys() }
    }

    // MARK: Scope

    private func scopeSection(_ vault: Vault) -> some View {
        SettingsCard(
            title: "Settings for This Vault",
            footer:
                "The settings are kept on this Mac and are not synchronized. “Custom” gives the vault “\(vault.name)” a copy of its own."
        ) {
            HStack {
                Text(verbatim: vault.name).chromeFont(13, .medium)
                Spacer()
                AppSegmentedControl(
                    options: [(false, Text("Default")), (true, Text("Custom"))],
                    selection: Binding(
                        get: { settings.usesOwnSettings(vault.id) },
                        set: { settings.setUsesOwnSettings($0, for: vault.id) })
                )
            }
        }
    }
}

// MARK: - Card

/// A section of the pane: a title, the content on a solid card and a note under it.
struct SettingsCard<Content: View>: View {
    let title: LocalizedStringKey
    var footer: LocalizedStringKey?
    @ViewBuilder let content: () -> Content
    @Environment(\.chrome) private var chrome

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).chromeFont(12, .semibold).foregroundStyle(chrome.muted).textCase(.uppercase)
            VStack(alignment: .leading, spacing: 10) { content() }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8).fill(chrome.chrome))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(chrome.border))
            if let footer {
                Text(footer).chromeFont(11.5).foregroundStyle(chrome.muted).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// MARK: - Agent of the panel

/// The agents of the panel as cards: the programs that speak ACP (found or not found on this Mac), the direct API
/// of the providers and the model of the device. A radio chooses the one a new conversation starts with, a switch
/// the ones the panel offers.
private struct AgentListSection: View {
    let vaultID: UUID?
    @Environment(AgentSettingsModel.self) private var settings
    @Environment(\.chrome) private var chrome
    @State private var searchPath: String?
    @State private var detecting = true
    @State private var customCommand = ""

    private var current: AgentSettings { settings.settings(for: vaultID) }
    /// Changes with the vault and with Default / Custom, so the editors below start over with the settings of the
    /// new scope.
    private var scopeID: String {
        "\(vaultID?.uuidString ?? "-")-\(vaultID.map { settings.usesOwnSettings($0) } ?? false)"
    }

    var body: some View {
        SettingsCard(title: "Agent in the Panel", footer: footer) {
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
            chrome.hairline.frame(height: 1)
            ForEach(ProviderChoice.allCases, id: \.self) { choice in apiRow(choice) }
        }
        .task {
            detecting = true
            if !BuildFlavor.isSandboxed { searchPath = await LoginShellPath.read() }
            detecting = false
            await settings.refreshACPSecrets(for: vaultID)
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
            HStack(spacing: 10) {
                Image(systemName: "terminal").frame(width: 18).foregroundStyle(chrome.muted)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: preset.name).chromeFont(13, .medium)
                    detectionLine(for: preset.executable)
                }
                Spacer(minLength: 0)
                Button("Add") { settings.addACPAgent(preset: preset, for: vaultID) }
                    .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
            }
        }
    }

    private func agentRow(_ agent: ACPAgentSetting, note: LocalizedStringKey?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            agentCard(agent, note: note)
            AgentEditor(agentID: agent.id, vaultID: vaultID).padding(.leading, 28).id(scopeID)
        }
    }

    private func agentCard(_ agent: ACPAgentSetting, note: LocalizedStringKey?) -> some View {
        let key = AgentChoiceKey.acp(agent.id)
        return HStack(alignment: .top, spacing: 10) {
            RadioDot(isOn: current.defaultAgentID == agent.id) { choose(acp: agent.id) }
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: agent.name).chromeFont(13, .medium)
                detectionLine(for: agent.executable)
                if let note { Text(note).chromeFont(11.5).foregroundStyle(chrome.muted) }
                if agent.id == "codex" {
                    Text("Codex may run commands without asking. Use it only in a vault you trust.")
                        .chromeFont(11.5).foregroundStyle(chrome.danger)
                }
            }
            Spacer(minLength: 0)
            Toggle(
                "Show in the panel",
                isOn: Binding(
                    get: { current.isAgentEnabled(key) }, set: { settings.setAgent(key, enabled: $0, for: vaultID) })
            )
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.mini)
        }
    }

    private var customCommandRow: some View {
        HStack(spacing: 8) {
            Image(systemName: "plus").frame(width: 18).foregroundStyle(chrome.muted)
            TextField("Program and arguments", text: $customCommand, prompt: Text(verbatim: "my-agent --acp"))
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
                .onSubmit(addCustom)
            Button("Add Command", action: addCustom)
                .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                .disabled(ACPArguments.parse(customCommand).isEmpty)
                .help("The program is started without a shell")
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
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 10) {
                RadioDot(isOn: current.defaultAgentID == nil && current.provider == choice) { choose(api: choice) }
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: ProviderTitle.text(choice)).chromeFont(13, .medium)
                    apiStatus(choice)
                }
                Spacer(minLength: 0)
                Toggle(
                    "Show in the panel",
                    isOn: Binding(
                        get: { current.isAgentEnabled(key) },
                        set: { settings.setAgent(key, enabled: $0, for: vaultID) })
                )
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
            }
            if let kind = choice.kind, current.defaultAgentID == nil, current.provider == choice {
                ProviderDetails(kind: kind, vaultID: vaultID).padding(.leading, 28).id(scopeID)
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
    let action: () -> Void
    @Environment(\.chrome) private var chrome

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle().strokeBorder(isOn ? chrome.accent : chrome.faint, lineWidth: 1.5)
                if isOn { Circle().fill(chrome.accent).padding(4) }
            }
            .frame(width: 16, height: 16)
            .padding(.top, 1)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .accessibilityLabel(Text("Start a new conversation with this agent"))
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
    @State private var addressInvalid = false
    @State private var saving = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                SecureField("API Key", text: $keyField, prompt: Text(verbatim: Self.prompt(kind)))
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(saveKey)
                Button("Save Key", action: saveKey)
                    .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                    .disabled(keyField.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || saving)
                if settings.keyState(for: kind) == .stored {
                    Button("Remove Key") { Task { await settings.removeKey(for: kind) } }
                        .buttonStyle(AppButtonStyle(.text, palette: chrome))
                }
            }
            if case .unavailable(let detail) = settings.keyState(for: kind) {
                Text("The key cannot be stored: \(detail)").chromeFont(11.5).foregroundStyle(chrome.danger)
            }
            HStack(spacing: 6) {
                Text("Model").chromeFont(12).foregroundStyle(chrome.muted)
                TextField("Model", text: $modelField, prompt: Text(verbatim: kind.defaultModel))
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(saveModel)
                    .onChange(of: modelField) { saveModel() }
            }
            if kind == .ollama { addressRow }
        }
        .onAppear(perform: load)
        .onChange(of: vaultID) { load() }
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
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text("Address").chromeFont(12).foregroundStyle(chrome.muted)
                TextField(
                    "Address", text: $addressField,
                    prompt: Text(verbatim: ProviderKind.ollama.defaultBaseURL.absoluteString)
                )
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
                .onSubmit(saveAddress)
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
        SettingsCard(
            title: "Basic Instructions",
            footer: "What the agent is told about Note62 and how to answer. They apply from a new conversation on."
        ) {
            TextEditor(text: $text)
                .font(chrome.font(12.5))
                .scrollContentBackground(.hidden)
                .padding(6)
                .frame(height: 150)
                .background(RoundedRectangle(cornerRadius: 6).fill(chrome.background))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(chrome.border))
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
        }
        .onAppear { load() }
        .onChange(of: vaultID) { load() }
        // What was saved changes (Save, Restore Default, another scope): an untouched text follows it, a draft the
        // person is typing stays.
        .onChange(of: saved) { old, new in
            if text.trimmingCharacters(in: .whitespacesAndNewlines) == old { text = new }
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
        SettingsCard(title: "Permission Level", footer: "A change applies at once.") {
            AppSegmentedControl(
                options: [
                    (AgentPermissionLevel.read, Text("Read")), (.drafts, Text("Drafts")), (.write, Text("Write")),
                ],
                selection: Binding(get: { level }, set: { settings.setPermission($0, for: vaultID) })
            )
            Text(description(level)).chromeFont(12).foregroundStyle(chrome.muted)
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

// MARK: - History

/// How long the saved conversations are kept (docs/08): older ones are deleted when the panel reads the history.
private struct HistorySection: View {
    let vaultID: UUID?
    @Environment(AgentSettingsModel.self) private var settings
    @Environment(\.chrome) private var chrome

    private var days: Int { settings.settings(for: vaultID).historyRetentionDays }

    var body: some View {
        SettingsCard(
            title: "Conversation History",
            footer:
                """
                Conversations are saved on this Mac only, outside the vault: they are not synchronized and not part of a \
                copy of the vault. A conversation that held a note you protect with a password later is encrypted and \
                shows as a locked conversation.
                """
        ) {
            HStack {
                Text("Keep conversations").chromeFont(12.5).foregroundStyle(chrome.text)
                Spacer()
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
private struct PrivacySection: View {
    let vaultID: UUID?
    @Environment(AgentSettingsModel.self) private var settings
    @Environment(\.chrome) private var chrome
    @State private var folderField = ""

    private var folders: [String] { settings.settings(for: vaultID).excludedFolders }

    var body: some View {
        SettingsCard(
            title: "Privacy",
            footer:
                """
                The agent sees the notes it reads with its tools, and the note and the selection you attach in the \
                panel. With the direct API they go to the provider you chose; an agent program and its provider \
                get what the agent reads. Locked notes and the folders below are never sent.

                Note62 cannot influence two things: an agent program may keep its own record of its sessions outside \
                Note62, and a provider of the direct API may keep what it receives, by its own rules. Deleting a \
                conversation here deletes only the copy of Note62.
                """
        ) {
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
            HStack(spacing: 6) {
                TextField("Folder", text: $folderField, prompt: Text("Personal"))
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(addFolder)
                Button("Add Folder", action: addFolder)
                    .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                    .disabled(folderField.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }

    private func addFolder() {
        guard let folder = AgentSettingsModel.normalizedFolder(folderField), !folders.contains(folder) else { return }
        settings.updateSettings(for: vaultID) { $0.excludedFolders.append(folder) }
        folderField = ""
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
