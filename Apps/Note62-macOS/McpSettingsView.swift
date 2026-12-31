import AppKit
import MCPKit
import SharedUI
import SwiftUI
import ThemeKit

/// The switch, the address, the configuration for the clients and the token of the MCP server. The logic is in
/// `McpServerModel` and MCPKit; this only shows it.
struct McpSettingsSection: View {
    /// The vault whose agent settings the switch for writing belongs to; `nil` for the settings of the device.
    let vaultID: UUID?
    @Environment(\.chrome) private var chrome
    @Environment(McpServerModel.self) private var mcp
    @Environment(AgentSettingsModel.self) private var agentSettings
    @State private var client = MCPServerDescription.Client.claudeCode
    @State private var showsToken = McpSettingsSection.startsWithTokenShown
    @State private var copied = false
    @State private var confirmsNewToken = false
    @State private var portText = ""
    /// A change that reaches the agent was made on this page (#872); the note shows while a conversation runs.
    @State private var changedForAgent = false

    /// Debug builds with `-N62McpToken <placeholder>` (see `McpServerSetup`) show the configuration with that text.
    private static var startsWithTokenShown: Bool {
        #if DEBUG
        UserDefaults.standard.string(forKey: "N62McpToken") != nil
        #else
        false
        #endif
    }

    var body: some View {
        Section {
            // The switch opens the server to the programs outside the app only: the agent in the app gets the tools
            // either way and its running conversation keeps them, so the note about a new conversation is not shown
            // for it (#909).
            Toggle(
                "Enable MCP Server for External Agents",
                isOn: Binding(get: { mcp.isEnabled }, set: { mcp.setEnabled($0) }))
            if changedForAgent, mcp.agentSessions > 0 {
                Label("The change applies in a new conversation with the agent.", icon: .info)
                    .font(.callout)
                    .foregroundStyle(chrome.muted)
            }
            if let failure = failureText {
                Label(failure, icon: .alert)
                    .foregroundStyle(.stateWarning)
                    .font(.callout)
            }
            if mcp.isEnabled {
                portRow
            }
            if case .running(let port) = mcp.state {
                LabeledContent("Address") {
                    Text(verbatim: "127.0.0.1:\(port)").monospaced().textSelection(.enabled)
                }
                LabeledContent("Served Vault") {
                    if let name = mcp.servedVaultName {
                        Text(name)
                    } else {
                        Text("No vault with an index is open.").foregroundStyle(.secondary)
                    }
                }
            }
        } header: {
            Text("MCP Server for External Agents")
        } footer: {
            Text(
                """
                For Claude Code, Claude Desktop and other programs on this Mac. The agent in Note62 always gets \
                the Note62 tools and does not need this. The server runs only on this Mac (127.0.0.1) and every \
                request needs the token.
                """)
        }
        Section {
            Toggle(
                "Agent may write through MCP",
                isOn: Binding(
                    get: { agentSettings.settings(for: vaultID).allowsMCPWrites },
                    set: { agentSettings.setMCPWrites($0, for: vaultID) }))
        } header: {
            Text("Note62 Tools")
        } footer: {
            Text(
                """
                Applies to the agent in Note62 and to external agents. On, agents can also create, change, move \
                and delete notes (deleted items go to the trash, every change keeps the earlier text in the version \
                history); off, they only read. Locked notes and folders excluded from agents are never returned or \
                changed.
                """)
        }
        if case .running = mcp.state {
            configurationSection
            McpClientsSection()
        }
    }

    // MARK: Port

    private var portRow: some View {
        LabeledContent("Port") {
            TextField("Port", text: $portText)
                .labelsHidden()
                .multilineTextAlignment(.trailing)
                .frame(width: 80)
                .monospacedDigit()
                .onSubmit(applyPort)
        }
        .onAppear { portText = String(mcp.port) }
        .onChange(of: mcp.port) { portText = String(mcp.port) }
    }

    private func applyPort() {
        guard let value = UInt16(portText.trimmingCharacters(in: .whitespaces)), mcp.setPort(value) else {
            portText = String(mcp.port)
            NSSound.beep()
            return
        }
        changedForAgent = true
    }

    // MARK: Configuration

    @ViewBuilder private var configurationSection: some View {
        Section {
            AppSegmentedControl(
                options: [
                    (MCPServerDescription.Client.claudeCode, Text("Claude Code")),
                    (MCPServerDescription.Client.claudeDesktop, Text("Claude Desktop")),
                ], selection: $client)
            Text(verbatim: mcp.clientConfiguration(for: client, revealToken: showsToken) ?? "")
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .background(chrome.background, in: RoundedRectangle(cornerRadius: 6))
            HStack {
                Button {
                    copy()
                } label: {
                    if copied { Text("Copied") } else { Text("Copy Configuration") }
                }
                Button {
                    showsToken.toggle()
                } label: {
                    if showsToken { Text("Hide Token") } else { Text("Show Token") }
                }
                Spacer()
                Button("New Token…", role: .destructive) { confirmsNewToken = true }
            }
            .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
        } header: {
            Text("Client Configuration")
        } footer: {
            switch client {
            case .claudeCode:
                Text("Paste it into the .mcp.json file of a project or into ~/.claude.json.")
            case .claudeDesktop:
                Text(
                    """
                    Paste it into claude_desktop_config.json (Settings › Developer › Edit Config). \
                    Claude Desktop starts MCP servers as commands, so this needs Node.js (npx) for the mcp-remote bridge.
                    """)
            }
        }
        .confirmationDialog("Generate a new token?", isPresented: $confirmsNewToken) {
            Button("Generate", role: .destructive) {
                mcp.regenerateToken()
                changedForAgent = true
                copied = false
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Clients that use the old token stop working until you update their configuration.")
        }
    }

    private func copy() {
        guard let text = mcp.clientConfiguration(for: client) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copied = true
        Task {
            try? await Task.sleep(for: .seconds(2))
            copied = false
        }
    }

    private var failureText: String? {
        guard case .failed(let failure) = mcp.state else { return nil }
        switch failure {
        case .tokenStore(let reason):
            return String(localized: "The token could not be stored in the Keychain: \(reason)")
        case .cannotListen(let port, let reason):
            return String(localized: "The server cannot listen on port \(Int(port)): \(reason)")
        }
    }
}
