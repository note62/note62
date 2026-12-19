import AgentKit
import SharedUI
import SwiftUI
import ThemeKit
import VaultKit

/// The Agent group of the settings (docs/09, "Nastavení > Agent") has four pages: the agents (this view), the rules of
/// the vault (`AGENTS.md`), the MCP server, and the history with the privacy. The settings are kept on this device,
/// separately for each vault. The API keys live only in the Keychain.
///
/// The page of the agents: the agent of the panel, the direct API and the remote agents.
struct AgentSettingsView: View {
    @Environment(AgentSettingsModel.self) private var settings
    /// The PATH of the login shell, where the agent programs are looked for. It is read for the whole pane here, as a
    /// task on a row of the form would wait until the row is scrolled to.
    @State private var searchPath: String?
    @State private var detecting = true

    var body: some View {
        AgentSettingsPage { vault in
            if let vault {
                AgentListSection(vaultID: vault.id, searchPath: searchPath, detecting: detecting)
                RemoteAgentsSection(vaultID: vault.id)
            } else {
                AgentOpenVaultNote()
            }
        }
        .task {
            if !BuildFlavor.isSandboxed { searchPath = await LoginShellPath.read() }
            detecting = false
        }
    }
}

/// The frame of every page of the Agent group: the form, and the loading of the keys and the settings of the vault
/// the pages edit (the one of the window the user was in last; the Settings window is a scene of its own, `ActiveVaultPolicy`).
struct AgentSettingsPage<Content: View>: View {
    @Environment(AgentSettingsModel.self) private var settings
    @Environment(ActiveSync.self) private var activeSync
    private let content: (Vault?) -> Content

    init(@ViewBuilder content: @escaping (Vault?) -> Content) { self.content = content }

    private var vault: Vault? { activeSync.service?.vault }

    var body: some View {
        let vaultID = vault?.id
        SettingsForm { content(vault) }
            .padding(.vertical, 4)
            .frame(maxHeight: .infinity)
            .task { await settings.refreshAllKeys() }
            .task(id: vaultID) {
                // A vault that has no settings of its own yet gets them (a copy of the earlier shared ones, or an empty start).
                if let vaultID { settings.ensureOwnSettings(for: vaultID) }
                await settings.refreshACPSecrets(for: vaultID)
            }
    }
}

/// What a page shows when no vault is open: the settings belong to a vault, so there is nothing to edit.
struct AgentOpenVaultNote: View {
    var body: some View {
        Section { Text("Open a vault to set up its agent.").foregroundStyle(.secondary) }
    }
}

/// The page of the rules:  of the vault.
struct AgentRulesSettingsView: View {
    var body: some View {
        AgentSettingsPage { vault in
            if let vault { AgentVaultRulesSection(vault: vault) } else { AgentOpenVaultNote() }
        }
    }
}

/// The page of the MCP server (it needs no vault: the server is of the app).
struct AgentMcpSettingsView: View {
    var body: some View {
        AgentSettingsPage { vault in
            if vault == nil { AgentOpenVaultNote() }
            McpSettingsSection(vaultID: vault?.id)
        }
    }
}

/// The page of the history of conversations, the output folder and the privacy.
struct AgentHistorySettingsView: View {
    var body: some View {
        AgentSettingsPage { vault in
            if let vault {
                HistorySection(vaultID: vault.id)
                OutputFolderSection(vault: vault)
                PrivacySection(vaultID: vault.id)
            } else {
                AgentOpenVaultNote()
            }
        }
    }
}

// MARK: - Agent of the panel

/// The agents of the panel as rows: the programs that speak ACP (found or not found on this Mac), the direct API
/// of the providers. A radio chooses the one a new conversation starts with, a switch
/// the ones the panel offers.
private struct AgentListSection: View {
    let vaultID: UUID?
    /// The PATH of the login shell and whether it is still being read (`AgentSettingsView`).
    let searchPath: String?
    let detecting: Bool
    @Environment(AgentSettingsModel.self) private var settings
    @Environment(\.chrome) private var chrome
    @State private var customCommand = ""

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
                    AppIconView(.alert).foregroundStyle(chrome.danger)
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
        let key = AgentChoiceKey.api(choice)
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
            if current.defaultAgentID == nil, current.provider == choice {
                ProviderDetails(kind: choice.kind, vaultID: vaultID).id(scopeID)
            }
        }
    }

    @ViewBuilder private func apiStatus(_ choice: ProviderChoice) -> some View {
        let kind = choice.kind
        switch settings.keyState(for: kind) {
        case .stored:
            Label("Key in the Keychain", icon: .checkCircle).foregroundStyle(chrome.accentText)
                .chromeFont(11.5)
        case .unavailable:
            Text("The Keychain is not available").chromeFont(11.5).foregroundStyle(chrome.danger)
        default:
            Text(kind.requiresAPIKey ? "No key" : "Runs on this Mac").chromeFont(11.5)
                .foregroundStyle(chrome.muted)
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
                Text("Not found").chromeFont(11, .semibold).foregroundStyle(chrome.onTint(.danger).dangerText)
                    .padding(.horizontal, 6).padding(.vertical, 1)
                    .tintedSurface(in: Capsule(), .danger)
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
