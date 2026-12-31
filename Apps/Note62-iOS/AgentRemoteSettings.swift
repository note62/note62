import AgentKit
import SharedUI
import SwiftUI

/// The remote ACP agents of the agent settings on iOS (docs/08, "Vzdálení agenti"): a server that runs an agent over a
/// copy of the vault. The device keeps a connection only, so this works where local agents do not. The token goes to
/// the Keychain and is never shown again.
struct RemoteAgentsSection: View {
    let settings: AgentSettingsModel
    let vaultID: UUID
    @State private var tester: RemoteAgentTester?
    @State private var address = ""
    @State private var problem: ACPRemoteAddressError?

    var body: some View {
        Section {
            ForEach(settings.settings(for: vaultID).remoteAgents) { agent in
                NavigationLink {
                    RemoteAgentEditor(settings: settings, vaultID: vaultID, agentID: agent.id, tester: tester)
                        .flatBack()
                } label: {
                    Label(agent.name, icon: .network)
                }
            }
            HStack {
                TextField("Address", text: $address)
                    .keyboardType(.URL)
                    .textContentType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .onSubmit(add)
                ActionButton(title: "Add", action: add)
                    .disabled(address.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if let problem {
                Text(RemoteAgentText.address(problem)).font(.footnote).foregroundStyle(.stateDanger)
            }
        } header: {
            Text("Remote Agents")
        } footer: {
            Text(
                """
                A remote agent runs on your own server over the copy of the vault there. Note62 connects over an \
                encrypted WebSocket (wss://) with a token that stays in the Keychain of this device. \
                Folders excluded from agents are not sent to it as context.
                """
            )
        }
        .task { if tester == nil { tester = RemoteAgentTester(settings: settings) } }
        // Again once the vault has settings of its own: its tokens have accounts of their own.
        .task(id: settings.remoteScope(for: vaultID)) { await settings.refreshRemoteTokens(for: vaultID) }
    }

    private func add() {
        let text = address
        Task {
            do {
                try await settings.addRemoteAgent(name: "", address: text, for: vaultID)
                address = ""
                problem = nil
            } catch {
                problem = error as? ACPRemoteAddressError ?? .malformed
            }
        }
    }
}

/// One remote agent: name, address, agent on the server, token and the test of the connection.
private struct RemoteAgentEditor: View {
    let settings: AgentSettingsModel
    let vaultID: UUID
    let agentID: String
    let tester: RemoteAgentTester?
    @Environment(\.dismiss) private var dismiss
    @State private var loaded = false
    @State private var name = ""
    @State private var address = ""
    @State private var serverAgent = ""
    @State private var token = ""
    @State private var problem: ACPRemoteAddressError?
    @State private var tokenRefused = false
    @FocusState private var focus: Field?

    private enum Field: Hashable { case name, address, serverAgent, token }

    private var agent: RemoteACPAgentSetting? { settings.remoteAgent(agentID, for: vaultID) }

    var body: some View {
        Form {
            if let agent {
                Section {
                    TextField("Name", text: $name).focused($focus, equals: .name)
                    TextField("Address", text: $address)
                        .keyboardType(.URL)
                        .textContentType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($focus, equals: .address)
                    if let problem {
                        Text(RemoteAgentText.address(problem)).font(.footnote).foregroundStyle(.stateDanger)
                    }
                    TextField("Agent on the server", text: $serverAgent, prompt: Text("Default"))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($focus, equals: .serverAgent)
                }
                Section {
                    tokenRow(agent)
                } header: {
                    Text("Token")
                }
                Section {
                    Toggle(
                        "Show in the agent menu",
                        isOn: Binding(
                            get: { settings.settings(for: vaultID).isAgentEnabled(AgentChoiceKey.remote(agent.id)) },
                            set: { settings.setAgent(AgentChoiceKey.remote(agent.id), enabled: $0, for: vaultID) }))
                }
                Section {
                    HStack {
                        ActionButton(title: "Test Connection") { test(agent) }
                            .disabled(tester?.state(of: agent.id) == .testing || problem != nil)
                        testResult
                    }
                    Button("Remove Agent", role: .destructive) {
                        Task {
                            await settings.removeRemoteAgent(agent.id, for: vaultID)
                            dismiss()
                        }
                    }
                } footer: {
                    Text(RemoteAgentTransportNotice.general)
                }
            }
        }
        .flatForm()
        .navigationTitle(agent?.name ?? "")
        .flatBar()
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { load() }
        // The address and the agent are written when the field is left, not at every key: a half-typed address would
        // otherwise be saved (and a token for the old origin deleted) on the way.
        .onChange(of: focus) { old, _ in
            if let old, old != .token { commit(old) }
        }
        .onSubmit { Task { await commitAll() } }
        .onDisappear { Task { await commitAll() } }
    }

    @ViewBuilder private func tokenRow(_ agent: RemoteACPAgentSetting) -> some View {
        if settings.hasRemoteToken(agent: agent.id, for: vaultID) {
            LabeledContent("Stored in the Keychain") {
                Button("Remove Token", role: .destructive) {
                    Task { await settings.removeRemoteToken(agent: agent.id, for: vaultID) }
                }
            }
        } else {
            HStack {
                SecureField("Token", text: $token)
                    .textContentType(.password)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($focus, equals: .token)
                    .submitLabel(.done)
                    .onSubmit { saveToken(agent) }
                ActionButton(title: "Save") { saveToken(agent) }
                    .disabled(token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        if settings.remoteTokenError != nil {
            Text("The token could not be changed in the Keychain.").font(.footnote).foregroundStyle(.stateDanger)
        }
        if tokenRefused {
            Text("The token contains characters that cannot be sent.").font(.footnote).foregroundStyle(.stateDanger)
        }
    }

    @ViewBuilder private var testResult: some View {
        switch tester?.state(of: agentID) ?? .idle {
        case .idle: EmptyView()
        case .testing: Text("Testing…").font(.footnote).foregroundStyle(.secondary)
        case .finished(let outcome):
            if case .ready = outcome {
                Text(RemoteAgentText.outcome(outcome)).font(.footnote).foregroundStyle(.secondary)
            } else {
                Text(RemoteAgentText.outcome(outcome)).font(.footnote).foregroundStyle(.stateDanger)
            }
        }
    }

    private func saveToken(_ agent: RemoteACPAgentSetting) {
        let value = token
        Task {
            tokenRefused = !(await settings.saveRemoteToken(value, agent: agent.id, for: vaultID))
            if !tokenRefused { token = "" }
        }
    }

    private func test(_ agent: RemoteACPAgentSetting) {
        Task {
            // What is typed is written first, so that the test uses it and nothing else.
            await commitAll()
            if problem == nil { await tester?.test(agent: agent.id, vault: vaultID) }
        }
    }

    private func load() {
        guard !loaded, let agent else { return }
        name = agent.name
        address = agent.address
        serverAgent = agent.agentID ?? ""
        loaded = true
    }

    private func commit(_ field: Field) {
        guard loaded, agent != nil else { return }
        switch field {
        case .name: settings.renameRemoteAgent(agentID, to: name, for: vaultID)
        case .address, .serverAgent: Task { await commitAddress() }
        case .token: break
        }
    }

    private func commitAll() async {
        guard loaded, agent != nil else { return }
        settings.renameRemoteAgent(agentID, to: name, for: vaultID)
        await commitAddress()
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
