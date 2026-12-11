import AppKit
import MCPKit
import SharedUI
import SwiftUI

/// Settings › Agent. Holds the MCP server of the app (docs/08); the agent panel adds its own sections here.
struct AgentSettingsPane: View {
    var body: some View {
        Form {
            McpSettingsSection()
        }
        .formStyle(.grouped)
        .padding(.vertical, 4)
    }
}

/// The switch, the address, the configuration for the clients and the token of the MCP server. The logic is in
/// `McpServerModel` and MCPKit; this only shows it.
struct McpSettingsSection: View {
    @Environment(McpServerModel.self) private var mcp
    @State private var client = MCPServerDescription.Client.claudeCode
    @State private var showsToken = McpSettingsSection.startsWithTokenShown
    @State private var copied = false
    @State private var confirmsNewToken = false
    @State private var portText = ""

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
            Toggle("Enable MCP Server", isOn: Binding(get: { mcp.isEnabled }, set: { mcp.setEnabled($0) }))
            if let failure = failureText {
                Label(failure, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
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
            Text("MCP Server")
        } footer: {
            Text(
                """
                Lets agents such as Claude Desktop and Claude Code read your notes through MCP. \
                The server runs only on this Mac (127.0.0.1) and every request needs the token. \
                It only reads: locked notes and folders excluded from agents are never returned.
                """)
        }
        if case .running = mcp.state {
            configurationSection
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
    }

    // MARK: Configuration

    @ViewBuilder private var configurationSection: some View {
        Section {
            Picker("Client", selection: $client) {
                Text("Claude Code").tag(MCPServerDescription.Client.claudeCode)
                Text("Claude Desktop").tag(MCPServerDescription.Client.claudeDesktop)
            }
            .pickerStyle(.segmented)
            Text(verbatim: mcp.clientConfiguration(for: client, revealToken: showsToken) ?? "")
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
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
