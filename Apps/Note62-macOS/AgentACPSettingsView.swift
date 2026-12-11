import AgentKit
import SharedUI
import SwiftUI

/// The ACP part of the Agent settings (docs/09): the default agent and the list of agents with their command,
/// arguments and variables. Values of secret variables go to the Keychain and are never shown again.
struct AgentACPSettingsSections: View {
    @Environment(AgentSettingsModel.self) private var settings

    var body: some View {
        defaultSection
        agentsSection
    }

    // MARK: Default agent

    private var defaultSection: some View {
        Section {
            Picker(
                "Default Agent",
                selection: Binding(
                    get: { settings.settings.defaultAgentID ?? "" },
                    set: { settings.setDefaultAgent($0.isEmpty ? nil : $0) })
            ) {
                Text("Claude · API").tag("")
                ForEach(settings.settings.acpAgents) { agent in
                    Text("\(agent.name) · ACP").tag(agent.id)
                }
            }
        } footer: {
            Text("A new window starts its conversation with this agent. The panel can switch to another one.")
        }
    }

    // MARK: Agents

    private var agentsSection: some View {
        Section {
            if BuildFlavor.isSandboxed {
                Label {
                    Text(
                        """
                        This build runs in the App Sandbox of the Mac App Store and cannot start local agents. The \
                        version distributed outside the App Store can.
                        """
                    )
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
            }
            if settings.settings.acpAgents.isEmpty {
                Text("No agents are set up.").foregroundStyle(.secondary)
            }
            ForEach(settings.settings.acpAgents) { agent in
                AgentEditor(agentID: agent.id)
            }
            Menu("Add Agent") {
                ForEach(ACPAgentCommand.presets) { preset in
                    Button(preset.name) { settings.addACPAgent(preset: preset) }
                }
                Divider()
                Button("Other…") { settings.addACPAgent(named: String(localized: "New agent")) }
            }
            .fixedSize()
        } header: {
            Text("ACP Agents")
        } footer: {
            Text(
                """
                An ACP agent is a program that Note62 starts on this Mac (Claude Code, Codex, Gemini CLI, Copilot \
                CLI). The command is looked up in the PATH of your login shell, so no path is needed. The presets are \
                a starting point: check the command and arguments against the current release of the agent. The agent \
                runs with your rights and can change files with its own tools; Note62 shows such changes in the panel.
                """)
        }
        .task { await settings.refreshACPSecrets() }
    }
}

/// One agent of the list: name, command, arguments, variables and secret variables.
private struct AgentEditor: View {
    let agentID: String
    @Environment(AgentSettingsModel.self) private var settings
    @State private var expanded = false
    @State private var name = ""
    @State private var executable = ""
    @State private var arguments = ""
    @State private var environment = ""
    @State private var secretName = ""
    @State private var secretValue = ""
    @State private var loaded = false

    private var agent: ACPAgentSetting? { settings.acpAgent(agentID) }

    var body: some View {
        if let agent {
            DisclosureGroup(isExpanded: $expanded) {
                fields(agent)
            } label: {
                HStack {
                    Label(agent.name, systemImage: "terminal")
                    Spacer()
                    if settings.settings.defaultAgentID == agent.id {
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
        TextField("Name", text: $name).onChange(of: name) { commit() }
        TextField("Command", text: $executable, prompt: Text("claude-code-acp"))
            .autocorrectionDisabled()
            .onChange(of: executable) { commit() }
        TextField("Arguments", text: $arguments, prompt: Text("--flag value"))
            .autocorrectionDisabled()
            .onChange(of: arguments) { commit() }
        VStack(alignment: .leading, spacing: 4) {
            Text("Environment variables").font(.callout)
            TextEditor(text: $environment)
                .font(.system(.body, design: .monospaced))
                .frame(minHeight: 44, maxHeight: 90)
                .autocorrectionDisabled()
                .onChange(of: environment) { commit() }
            Text("One per line, NAME=value. Not for secrets: use the fields below.")
                .font(.caption).foregroundStyle(.secondary)
        }
        secrets(agent)
        HStack {
            Button("Make Default") { settings.setDefaultAgent(agent.id) }
                .disabled(settings.settings.defaultAgentID == agent.id)
            Spacer()
            Button("Remove Agent", role: .destructive) {
                Task { await settings.removeACPAgent(agent.id) }
            }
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
                        Task { await settings.removeACPSecret(agent: agent.id, variable: variable) }
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.borderless)
                    .help("Remove Variable")
                    .accessibilityLabel(Text("Remove the variable “\(variable)”"))
                }
            }
            HStack {
                TextField("Variable", text: $secretName, prompt: Text("ANTHROPIC_API_KEY"))
                    .autocorrectionDisabled()
                SecureField("Value", text: $secretValue)
                Button("Save") {
                    let variable = secretName
                    let value = secretValue
                    Task {
                        if await settings.saveACPSecret(agent: agent.id, variable: variable, value: value) {
                            secretName = ""
                            secretValue = ""
                        }
                    }
                }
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
        environment = agent.environment.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
            .joined(separator: "\n")
        loaded = true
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
        settings.updateACPAgent(agent)
    }
}
