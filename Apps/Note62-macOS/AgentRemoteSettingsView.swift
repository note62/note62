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
    @Environment(ActiveSync.self) private var activeSync
    @Environment(\.chrome) private var chrome
    @State private var tester: RemoteAgentTester?
    @State private var address = ""
    @State private var problem: ACPRemoteAddressError?

    private var current: AgentSettings { settings.settings(for: vaultID) }

    /// A remote agent runs on the server that the encrypted synchronization of the open vault talks to.
    private var sharesEncryptedSyncServer: Bool {
        guard let account = activeSync.service?.account else { return false }
        return current.remoteAgents.contains {
            RemoteAgentTransportNotice.sharesEncryptedSyncServer(address: $0.address, account: account)
        }
    }

    var body: some View {
        Section {
            ForEach(current.remoteAgents) { agent in
                RemoteAgentEditor(agentID: agent.id, vaultID: vaultID, tester: tester)
                    // Default and Custom hold copies with the same IDs: the editor starts over with the scope.
                    .id("\(settings.remoteScope(for: vaultID))-\(agent.id)")
            }
            LabeledContent("Address") {
                TextField("Address", text: $address, prompt: Text(verbatim: ""))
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
            if sharesEncryptedSyncServer {
                Label {
                    Text(RemoteAgentTransportNotice.encryptedAccount).chromeFont(11.5)
                } icon: {
                    AppIconView(.alert).foregroundStyle(.orange)
                }
            }
            Text(RemoteAgentTransportNotice.general).chromeFont(11.5).foregroundStyle(chrome.muted)
        } header: {
            Text("Remote Agents")
        } footer: {
            Text(
                """
                A remote agent runs on your own server over the copy of the vault there. Note62 connects over an \
                encrypted WebSocket (wss://) with a token that stays in the Keychain of this Mac. \
                Folders excluded from agents are not sent to it as context.
                """)
        }
        .task { if tester == nil { tester = RemoteAgentTester(settings: settings) } }
        // The tokens are read again when the vault or Default / Custom changes: the window may stay open while the
        // active vault changes, and the accounts differ by scope.
        .task(id: settings.remoteScope(for: vaultID)) { await settings.refreshRemoteTokens(for: vaultID) }
    }

    private func add() {
        let text = address
        Task {
            do {
                try await settings.addRemoteAgent(name: "", address: text, for: vaultID)
                address = ""
                problem = nil
            } catch is CancellationError {
                // The settings switched between Default and Custom meanwhile: nothing was added.
            } catch {
                problem = error as? ACPRemoteAddressError ?? .malformed
            }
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
    @FocusState private var focus: Field?

    private enum Field: Hashable { case name, address, serverAgent }

    private var agent: RemoteACPAgentSetting? { settings.remoteAgent(agentID, for: vaultID) }

    var body: some View {
        if let agent {
            DisclosureGroup(isExpanded: $expanded) {
                fields(agent)
            } label: {
                // The same layout as the rows of the agents on this Mac: name and address, and the toggle of the panel.
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: agent.name)
                        Text(verbatim: agent.address).chromeFont(11.5).foregroundStyle(chrome.muted).lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer()
                    Toggle(
                        "Show \(agent.name) in the panel",
                        isOn: Binding(
                            get: { settings.settings(for: vaultID).isAgentEnabled(AgentChoiceKey.remote(agent.id)) },
                            set: { settings.setAgent(AgentChoiceKey.remote(agent.id), enabled: $0, for: vaultID) })
                    )
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                }
            }
            .onChange(of: expanded) { _, isOpen in
                if isOpen && !loaded { load(agent) }
            }
        }
    }

    @ViewBuilder private func fields(_ agent: RemoteACPAgentSetting) -> some View {
        field("Name", text: $name, prompt: Text("Name"), focus: .name)
        field("Address", text: $address, prompt: Text(verbatim: ""), focus: .address)
        if let problem {
            Text(RemoteAgentText.address(problem)).chromeFont(11.5).foregroundStyle(chrome.danger)
        }
        field("Agent on the server", text: $serverAgent, prompt: Text("Default"), focus: .serverAgent)
        tokenRow(agent)
        HStack {
            Button("Test Connection") {
                Task {
                    // What is typed is written first, so that the test uses it and nothing else.
                    await commitAddress()
                    if problem == nil { await tester?.test(agent: agent.id, vault: vaultID) }
                }
            }
            .disabled(tester?.state(of: agent.id) == .testing || problem != nil)
            testResult(agent)
            Spacer()
            Button("Remove Agent", role: .destructive) {
                Task { await settings.removeRemoteAgent(agent.id, for: vaultID) }
            }
        }
        .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
    }

    /// The address and the agent are written when the field is left or submitted, not at every key: a half-typed
    /// address would otherwise be saved (and a token for the old origin deleted) on the way.
    private func field(
        _ title: LocalizedStringKey, text: Binding<String>, prompt: Text, focus field: Field
    ) -> some View {
        LabeledContent(title) {
            TextField(title, text: text, prompt: prompt)
                .labelsHidden()
                .multilineTextAlignment(.trailing)
                .autocorrectionDisabled()
                .focused($focus, equals: field)
                .onSubmit { commit(field) }
                .onChange(of: focus) { old, new in
                    if old == field, new != field { commit(field) }
                }
        }
    }

    @ViewBuilder private func tokenRow(_ agent: RemoteACPAgentSetting) -> some View {
        LabeledContent("Token") {
            HStack {
                if settings.hasRemoteToken(agent: agent.id, for: vaultID) {
                    Label("Stored in the Keychain", icon: .checkCircle)
                        .chromeFont(11.5).foregroundStyle(chrome.accentText)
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
        if settings.remoteTokenError != nil {
            Text("The token could not be changed in the Keychain.").chromeFont(11.5).foregroundStyle(chrome.danger)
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
                Text(RemoteAgentText.outcome(outcome)).chromeFont(11.5).foregroundStyle(chrome.accentText)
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

    /// Writes what is typed once it is valid: the name at once, the address and the agent when their field is left
    /// or submitted. An invalid address is shown and not stored.
    private func commit(_ field: Field) {
        guard loaded, agent != nil else { return }
        switch field {
        case .name:
            settings.renameRemoteAgent(agentID, to: name, for: vaultID)
        case .address, .serverAgent:
            Task { await commitAddress() }
        }
    }

    private func commitAddress() async {
        guard loaded, agent != nil else { return }
        do {
            try await settings.updateRemoteAgent(
                agentID, name: name, address: address, agentID: serverAgent, for: vaultID)
            problem = nil
        } catch {
            problem = error as? ACPRemoteAddressError ?? .malformed
        }
    }
}
