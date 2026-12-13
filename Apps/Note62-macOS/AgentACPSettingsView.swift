import AgentKit
import SharedUI
import SwiftUI
import ThemeKit

/// One agent of the list: name, command, arguments, variables and secret variables.
struct AgentEditor: View {
    let agentID: String
    let vaultID: UUID?
    @Environment(AgentSettingsModel.self) private var settings
    @Environment(\.chrome) private var chrome
    @State private var expanded = false
    @State private var name = ""
    @State private var executable = ""
    @State private var arguments = ""
    @State private var environment = ""
    @State private var secretName = ""
    @State private var secretValue = ""
    @State private var loaded = false

    private var current: AgentSettings { settings.settings(for: vaultID) }
    private var agent: ACPAgentSetting? { settings.acpAgent(agentID, for: vaultID) }

    var body: some View {
        if let agent {
            DisclosureGroup(isExpanded: $expanded) {
                fields(agent)
            } label: {
                HStack {
                    Label(agent.name, systemImage: "terminal")
                    Spacer()
                    if current.defaultAgentID == agent.id {
                        Text("Default").foregroundStyle(.secondary).font(.caption)
                    }
                }
            }
            .onChange(of: expanded) { _, isOpen in
                if isOpen && !loaded { load(agent) }
            }
        }
    }

    @ViewBuilder private func fields(_ agent: ACPAgentSetting) -> some View {
        field("Name", text: $name, prompt: Text("Name"))
        field("Command", text: $executable, prompt: Text(verbatim: "claude-agent-acp"))
        field("Arguments", text: $arguments, prompt: Text(verbatim: "--flag value"))
        VStack(alignment: .leading, spacing: 4) {
            Text("Environment variables").font(.callout)
            TextEditor(text: $environment)
                .font(.system(.body, design: .monospaced))
                .scrollContentBackground(.hidden)
                .frame(minHeight: 44, maxHeight: 90)
                .autocorrectionDisabled()
                .onChange(of: environment) { commit() }
            Text("One per line, NAME=value. Not for secrets: use the fields below.")
                .font(.caption).foregroundStyle(.secondary)
        }
        secrets(agent)
        HStack {
            Button("Make Default") { settings.setDefaultAgent(agent.id, for: vaultID) }
                .disabled(current.defaultAgentID == agent.id)
            Spacer()
            Button("Remove Agent", role: .destructive) {
                Task { await settings.removeACPAgent(agent.id, for: vaultID) }
            }
        }
        .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
    }

    /// A row of the form: the label on the left, the field on the right, like the other rows of the pane.
    private func field(_ title: LocalizedStringKey, text: Binding<String>, prompt: Text) -> some View {
        LabeledContent(title) {
            TextField(title, text: text, prompt: prompt)
                .labelsHidden()
                .multilineTextAlignment(.trailing)
                .autocorrectionDisabled()
                .onChange(of: text.wrappedValue) { commit() }
        }
    }

    @ViewBuilder private func secrets(_ agent: ACPAgentSetting) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Secret variables").font(.callout)
            ForEach(agent.secretVariables, id: \.self) { variable in
                HStack {
                    Text(variable).font(.system(.body, design: .monospaced))
                    Spacer()
                    if settings.hasACPSecret(agent: agent.id, variable: variable) {
                        Label("Stored in the Keychain", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green).font(.caption)
                    } else {
                        Text("No value").foregroundStyle(.secondary).font(.caption)
                    }
                    Button {
                        Task { await settings.removeACPSecret(agent: agent.id, variable: variable, for: vaultID) }
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(chrome.faint)
                    .help("Remove Variable")
                    .accessibilityLabel(Text("Remove the variable “\(variable)”"))
                }
            }
            HStack {
                TextField("Variable", text: $secretName, prompt: Text(verbatim: "ANTHROPIC_API_KEY"))
                    .autocorrectionDisabled()
                SecureField("Value", text: $secretValue, prompt: Text("Value"))
                Button("Save") {
                    let variable = secretName
                    let value = secretValue
                    Task {
                        let stored = await settings.saveACPSecret(
                            agent: agent.id, variable: variable, value: value, for: vaultID)
                        if stored {
                            secretName = ""
                            secretValue = ""
                            // The variable left the plain environment: the editor must not keep (and write back) it.
                            if let stored = settings.acpAgent(agent.id, for: vaultID) { loadEnvironment(stored) }
                        }
                    }
                }
                .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                .disabled(
                    !AgentSettingsModel.isValidVariableName(secretName.trimmingCharacters(in: .whitespaces))
                        || secretValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            Text("The values are kept only in the Keychain of this Mac and are passed to this agent when it starts.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func load(_ agent: ACPAgentSetting) {
        name = agent.name
        executable = agent.executable
        arguments = ACPArguments.format(agent.arguments)
        loadEnvironment(agent)
        loaded = true
    }

    private func loadEnvironment(_ agent: ACPAgentSetting) {
        environment = agent.environment.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
            .joined(separator: "\n")
    }

    /// Writes what is typed into the setting (the fields are loaded first, so the first change cannot blank them).
    private func commit() {
        guard loaded, var agent else { return }
        agent.name = name.isEmpty ? agent.name : name
        agent.executable = executable
        agent.arguments = ACPArguments.parse(arguments)
        var variables: [String: String] = [:]
        for line in environment.split(separator: "\n", omittingEmptySubsequences: true) {
            guard let equals = line.firstIndex(of: "=") else { continue }
            let key = line[..<equals].trimmingCharacters(in: .whitespaces)
            variables[key] = String(line[line.index(after: equals)...])
        }
        agent.environment = variables
        settings.updateACPAgent(agent, for: vaultID)
    }
}
