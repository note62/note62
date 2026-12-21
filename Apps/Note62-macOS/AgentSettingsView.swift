import AgentKit
import SharedUI
import SwiftUI
import ThemeKit
import VaultKit

/// The Agent group of the settings (docs/09, "Nastavení > Agent") has four pages: the agents (this view), the rules of
/// the vault (`AGENTS.md`), the MCP server, and the history with the privacy. The settings are kept on this device,
/// separately for each vault. The API keys live only in the Keychain.
///
/// The page of the agents: the agents on this Mac, the direct API and the remote agents.
struct AgentSettingsView: View {
    @Environment(AgentSettingsModel.self) private var settings
    /// The PATH of the login shell, where the agent programs are looked for. It is read for the whole pane here, as a
    /// task on a row of the form would wait until the row is scrolled to.
    @State private var searchPath: String?
    @State private var detecting = true

    var body: some View {
        AgentSettingsPage { vault in
            if let vault {
                LocalAgentsSection(vaultID: vault.id, searchPath: searchPath, detecting: detecting)
                DirectAPISection(vaultID: vault.id)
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

/// The page of the conversations (how long they are kept, where saved ones go) and the privacy.
struct AgentHistorySettingsView: View {
    var body: some View {
        AgentSettingsPage { vault in
            if let vault {
                ConversationsSection(vault: vault)
                PrivacySection(vaultID: vault.id)
            } else {
                AgentOpenVaultNote()
            }
        }
    }
}

// MARK: - Agents on this Mac

/// The agents on this Mac: one row for each known agent (Claude, ChatGPT, Antigravity, Copilot) and for each custom
/// agent, with its settings under it (`LocalAgentRows`), then "Add Custom Agent…".
private struct LocalAgentsSection: View {
    let vaultID: UUID?
    /// The PATH of the login shell and whether it is still being read (`AgentSettingsView`).
    let searchPath: String?
    let detecting: Bool
    @Environment(AgentSettingsModel.self) private var settings
    @Environment(\.chrome) private var chrome
    @State private var addingCustom = false

    /// Changes with the vault, so the editors below start over with the settings of the new vault.
    private var scopeID: String { vaultID?.uuidString ?? "-" }

    private var rows: [LocalAgentRow] {
        let path = searchPath ?? LoginShellPath.fallbackSearchPath
        return LocalAgentRows.rows(
            settings: settings.settings(for: vaultID), detecting: detecting, sandboxed: BuildFlavor.isSandboxed
        ) { LoginShellPath.resolve($0, searchPath: path) }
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
                    AppIconView(.alert).foregroundStyle(chrome.danger)
                }
                .chromeFont(12)
            }
            ForEach(rows) { row in
                LocalAgentRowView(row: row, vaultID: vaultID).id("\(scopeID)-\(row.id)")
            }
            HStack {
                Button("Add Custom Agent…") { addingCustom = true }
                    .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                Spacer()
            }
        } header: {
            Text("Agents on this Mac")
        } footer: {
            Text("The panel starts with the last used agent; you switch between the agents that are on in the panel.")
        }
        .sheet(isPresented: $addingCustom) {
            CustomAgentSheet(vaultID: vaultID) { addingCustom = false }
        }
    }
}

// MARK: - Direct API

/// The providers of the direct API: a switch shows one in the panel, its key and model are under it.
private struct DirectAPISection: View {
    let vaultID: UUID?
    @Environment(AgentSettingsModel.self) private var settings
    @Environment(\.chrome) private var chrome

    private var current: AgentSettings { settings.settings(for: vaultID) }
    private var scopeID: String { vaultID?.uuidString ?? "-" }

    var body: some View {
        Section {
            ForEach(ProviderChoice.allCases, id: \.self) { choice in apiRow(choice) }
        } header: {
            Text("Direct API")
        }
    }

    private func apiRow(_ choice: ProviderChoice) -> some View {
        let key = AgentChoiceKey.api(choice)
        return Group {
            LabeledContent {
                Toggle(
                    "Show \(ProviderTitle.text(choice)) in the panel",
                    isOn: Binding(
                        get: { current.isAgentEnabled(key) }, set: { settings.setAgent(key, enabled: $0, for: vaultID) }
                    )
                )
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: ProviderTitle.text(choice))
                    apiStatus(choice)
                }
            }
            if current.isAgentEnabled(key) {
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
}
