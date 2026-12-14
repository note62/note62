import AgentKit
import IntelligenceKit
import SharedUI
import SwiftUI
import ThemeKit
import VaultKit

/// The Agent pane of the settings (docs/09, "Nastavení > Agent"), in sections: the agent of the panel, the basic
/// instructions, the permission level, the connection of an external agent (MCP), the history of conversations and the privacy. The settings are
/// kept on this device, separately for each vault. The API keys live only in the Keychain.
struct AgentSettingsView: View {
    @Environment(AgentSettingsModel.self) private var settings
    @Environment(ActiveSync.self) private var activeSync
    /// The PATH of the login shell, where the agent programs are looked for. It is read for the whole pane here, as a
    /// task on a row of the form would wait until the row is scrolled to.
    @State private var searchPath: String?
    @State private var detecting = true

    /// The vault whose settings the pane edits: the one of the window the user was in last (the Settings window is a scene of its own, `ActiveVaultPolicy`).
    private var vault: Vault? { activeSync.service?.vault }
    private var vaultID: UUID? { vault?.id }
    /// The settings the pane shows: of the vault when it has its own, otherwise the global ones.
    var current: AgentSettings { settings.settings(for: vaultID) }

    var body: some View {
        Form {
            if vault != nil {
                AgentListSection(vaultID: vaultID, searchPath: searchPath, detecting: detecting)
                RemoteAgentsSection(vaultID: vaultID)
                InstructionsSection(vaultID: vaultID)
                AccessSection(vaultID: vaultID)
                McpSettingsSection()
                HistorySection(vaultID: vaultID)
                PrivacySection(vaultID: vaultID)
            } else {
                // The settings belong to a vault: without one there is nothing to edit.
                Section { Text("Open a vault to set up its agent.").foregroundStyle(.secondary) }
                McpSettingsSection()
            }
        }
        .formStyle(.grouped)
        .padding(.vertical, 4)
        .frame(maxHeight: .infinity)
        .task { await settings.refreshAllKeys() }
        .task {
            if !BuildFlavor.isSandboxed { searchPath = await LoginShellPath.read() }
            detecting = false
        }
        .task(id: vaultID) {
            // A vault that has no settings of its own yet gets them (a copy of the earlier shared ones, or an empty start).
            if let vaultID { settings.ensureOwnSettings(for: vaultID) }
            await settings.refreshACPSecrets(for: vaultID)
        }
    }
}

// MARK: - Agent of the panel

/// The agents of the panel as rows: the programs that speak ACP (found or not found on this Mac), the direct API
/// of the providers and the model of the device. A radio chooses the one a new conversation starts with, a switch
/// the ones the panel offers.
private struct AgentListSection: View {
    let vaultID: UUID?
    /// The PATH of the login shell and whether it is still being read (`AgentSettingsView`).
    let searchPath: String?
    let detecting: Bool
    @Environment(AgentSettingsModel.self) private var settings
    @Environment(\.chrome) private var chrome
    @State private var customCommand = ""
    /// The state of the model of the system, read when the pane opens (the download may finish meanwhile).
    @State private var onDeviceAvailability: OnDeviceAvailability = .available

    private var current: AgentSettings { settings.settings(for: vaultID) }
    /// Changes with the vault, so the editors below start over with the settings of the new vault.
    private var scopeID: String { vaultID?.uuidString ?? "-" }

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
        .task { onDeviceAvailability = SystemOnDeviceModel.make().availability }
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
                TextField("Program and arguments", text: $customCommand, prompt: Text(verbatim: ""))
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
            if let status = QuickActionText.onDeviceStatus(onDeviceAvailability) {
                Text(verbatim: status).chromeFont(11.5).foregroundStyle(chrome.muted)
            } else {
                Text("Runs on this device, no key").chromeFont(11.5).foregroundStyle(chrome.muted)
            }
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

// MARK: - Instructions

/// The basic instructions of the agent (its system prompt): the text, the count of characters and the limit, Save and
/// "Restore the default". They apply from a new conversation on.
private struct InstructionsSection: View {
    let vaultID: UUID?
    @Environment(AgentSettingsModel.self) private var settings
    @Environment(\.chrome) private var chrome
    @State private var text = ""
    @State private var loaded = false
    /// The saved text that was last loaded or taken over. A text that still equals it is not a draft.
    @State private var baseline = ""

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
                .onAppear { if loaded { followSaved() } else { load() } }
                .onChange(of: vaultID) { load() }
                // What was saved changes (Save, Restore Default, another scope): an untouched text follows it, a
                // draft the person is typing stays.
                .onChange(of: saved) { followSaved() }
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
        baseline = saved
        loaded = true
    }

    /// Takes over a changed saved text unless the person has a draft; also when the editor was not on screen when it
    /// changed (the scope was switched).
    private func followSaved() {
        guard baseline != saved else { return }
        if text.trimmingCharacters(in: .whitespacesAndNewlines) == baseline { text = saved }
        baseline = saved
    }
}

// MARK: - Access

/// The notice about full access (docs/08, "Plný přístup"): in the settings next to the choice and once before the first
/// conversation with a local or a remote agent.
enum AgentAccessNoticeText {
    /// The notice for the panel: the words of the kind of agent the conversation is with.
    static func text(forRemote isRemote: Bool) -> String { isRemote ? remoteText : text }

    static var remoteText: String {
        String(
            localized:
                // swiftlint:disable:next line_length
                "A remote agent runs on your server with the rights of the user the server runs as. It can read, change and delete files and run commands anywhere that user has access, also outside the vault, and the server does not limit it. You are responsible for what it does. After the synchronization Note62 lists the notes it changed in your vault."
        )
    }

    static var text: String {
        String(
            localized:
                // swiftlint:disable:next line_length
                "A local agent (Claude Code, Codex, …) can read, change and delete files and run commands anywhere your user account has access, also outside the vault. You are responsible for what it does. Note62 shows what it changes in your vault with a diff you can undo (not for very large notes)."
        )
    }
}

/// How much an agent may do (a local one, and a remote one through its server); a change applies at once.
private struct AccessSection: View {
    let vaultID: UUID?
    @Environment(AgentSettingsModel.self) private var settings
    @Environment(\.chrome) private var chrome

    private var access: AgentAccess { settings.settings(for: vaultID).permission }

    var body: some View {
        Section {
            AppSegmentedControl(
                options: [(AgentAccess.full, Text("Full Access")), (.ask, Text("Ask"))],
                selection: Binding(get: { access }, set: { settings.setAccess($0, for: vaultID) })
            )
            .accessibilityLabel(Text("Agent Access"))
            Text(description(access)).chromeFont(12).foregroundStyle(chrome.muted)
        } header: {
            Text("Agent Access")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text(AgentAccessNoticeText.text)
                Text(AgentAccessNoticeText.remoteText)
                Text("A change applies at once.")
            }
        }
    }

    private func description(_ access: AgentAccess) -> LocalizedStringKey {
        switch access {
        case .full:
            "The agent works as in a terminal: Note62 allows its requests itself and shows no card."
        case .ask:
            "Every request of the agent shows a card with the choices it offered, and you decide."
        }
    }
}
