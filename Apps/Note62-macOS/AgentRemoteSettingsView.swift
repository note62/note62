import AgentKit
import SharedUI
import SwiftUI
import ThemeKit

/// The remote ACP agents of the Agent pane (docs/08, "Vzdálení agenti"): a server that runs an agent over a copy of
/// the vault. Works in the sandboxed build too (it needs the network, not a process). The token is kept only in the
/// Keychain.
struct RemoteAgentsSection: View {
    let vaultID: UUID?
    @Environment(AgentSettingsModel.self) private var settings
    @Environment(\.chrome) private var chrome
    @State private var tester: RemoteAgentTester?
    @State private var address = ""
    @State private var problem: ACPRemoteAddressError?

    private var current: AgentSettings { settings.settings(for: vaultID) }

    var body: some View {
        Section {
            ForEach(current.remoteAgents) { agent in
                RemoteAgentEditor(agentID: agent.id, vaultID: vaultID, tester: tester)
            }
            LabeledContent("Address") {
                TextField("Address", text: $address, prompt: Text(verbatim: "wss://agents.example.com/…"))
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    .autocorrectionDisabled()
                    .onSubmit(add)
                Button("Add", action: add)
                    .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                    .disabled(address.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if let problem {
                Text(RemoteAgentText.address(problem)).chromeFont(11.5).foregroundStyle(chrome.danger)
            }
        } header: {
            Text("Remote Agents")
        } footer: {
            Text(
                """
                A remote agent runs on your own server over the copy of the vault there. Note62 connects over an \
                encrypted WebSocket (wss://) with a token that stays in the Keychain of this Mac. Folders excluded from \
                agents are not sent, but the server cannot know them: set them up on the server too.
                """)
        }
        .task {
            if tester == nil { tester = RemoteAgentTester(settings: settings) }
            await settings.refreshRemoteTokens(for: vaultID)
        }
    }

    private func add() {
        do {
            try settings.addRemoteAgent(name: "", address: address, for: vaultID)
            address = ""
            problem = nil
        } catch {
            problem = error as? ACPRemoteAddressError ?? .malformed
        }
    }
}

/// One remote agent: name, address, agent on the server, token and the test of the connection.
private struct RemoteAgentEditor: View {
    let agentID: String
    let vaultID: UUID?
    let tester: RemoteAgentTester?
    @Environment(AgentSettingsModel.self) private var settings
    @Environment(\.chrome) private var chrome
    @State private var expanded = false
    @State private var loaded = false
    @State private var name = ""
    @State private var address = ""
    @State private var serverAgent = ""
    @State private var token = ""
    @State private var problem: ACPRemoteAddressError?
    @State private var tokenRefused = false

    private var agent: RemoteACPAgentSetting? { settings.remoteAgent(agentID, for: vaultID) }

    var body: some View {
        if let agent {
            DisclosureGroup(isExpanded: $expanded) {
                fields(agent)
            } label: {
                Label(agent.name, systemImage: "network")
            }
            .onChange(of: expanded) { _, isOpen in
                if isOpen && !loaded { load(agent) }
            }
        }
    }

    @ViewBuilder private func fields(_ agent: RemoteACPAgentSetting) -> some View {
        field("Name", text: $name, prompt: Text("Name"))
        field("Address", text: $address, prompt: Text(verbatim: "wss://agents.example.com/…"))
        if let problem {
            Text(RemoteAgentText.address(problem)).chromeFont(11.5).foregroundStyle(chrome.danger)
        }
        field("Agent on the server", text: $serverAgent, prompt: Text("Default"))
        tokenRow(agent)
        HStack {
            Button("Test Connection") { Task { await tester?.test(agent: agent.id, vault: vaultID) } }
                .disabled(tester?.state(of: agent.id) == .testing || problem != nil)
            testResult(agent)
            Spacer()
            Button("Remove Agent", role: .destructive) {
                Task { await settings.removeRemoteAgent(agent.id, for: vaultID) }
            }
        }
        .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
    }

    private func field(_ title: LocalizedStringKey, text: Binding<String>, prompt: Text) -> some View {
        LabeledContent(title) {
            TextField(title, text: text, prompt: prompt)
                .labelsHidden()
                .multilineTextAlignment(.trailing)
                .autocorrectionDisabled()
                .onChange(of: text.wrappedValue) { commit() }
        }
    }

    @ViewBuilder private func tokenRow(_ agent: RemoteACPAgentSetting) -> some View {
        LabeledContent("Token") {
            HStack {
                if settings.hasRemoteToken(agent: agent.id) {
                    Label("Stored in the Keychain", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green).font(.caption)
                    Button("Remove Token") { Task { await settings.removeRemoteToken(agent: agent.id, for: vaultID) } }
                } else {
                    SecureField("Token", text: $token, prompt: Text("Token")).labelsHidden()
                    Button("Save") {
                        let value = token
                        Task {
                            tokenRefused = !(await settings.saveRemoteToken(value, agent: agent.id, for: vaultID))
                            if !tokenRefused { token = "" }
                        }
                    }
                    .disabled(token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
        }
        if tokenRefused {
            Text("The token contains characters that cannot be sent.").chromeFont(11.5).foregroundStyle(chrome.danger)
        }
    }

    @ViewBuilder private func testResult(_ agent: RemoteACPAgentSetting) -> some View {
        switch tester?.state(of: agent.id) ?? .idle {
        case .idle: EmptyView()
        case .testing: Text("Testing…").chromeFont(11.5).foregroundStyle(chrome.muted)
        case .finished(let outcome):
            if case .ready = outcome {
                Text(RemoteAgentText.outcome(outcome)).chromeFont(11.5).foregroundStyle(.green)
            } else {
                Text(RemoteAgentText.outcome(outcome)).chromeFont(11.5).foregroundStyle(chrome.danger)
            }
        }
    }

    private func load(_ agent: RemoteACPAgentSetting) {
        name = agent.name
        address = agent.address
        serverAgent = agent.agentID ?? ""
        loaded = true
    }

    /// Writes what is typed into the setting once it is valid; an invalid address is shown and not stored.
    private func commit() {
        guard loaded, agent != nil else { return }
        do {
            try settings.updateRemoteAgent(agentID, name: name, address: address, agentID: serverAgent, for: vaultID)
            problem = nil
        } catch {
            problem = error as? ACPRemoteAddressError ?? .malformed
        }
    }
}
