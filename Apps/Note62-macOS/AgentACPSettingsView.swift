import AgentKit
import SharedUI
import SwiftUI
import ThemeKit

/// One row of "Agents on this Mac" (docs/09, "Nastavení > Agent"): the disclosure with the name, the status of the
/// program and the toggle of the panel, and under it the settings of the agent (the program and its arguments, the
/// variables and the secret variables; a custom agent also its name and its removal).
struct LocalAgentRowView: View {
    let row: LocalAgentRow
    let vaultID: UUID?
    @Environment(AgentSettingsModel.self) private var settings
    @Environment(\.chrome) private var chrome
    @State private var expanded = false
    @State private var name = ""
    @State private var command = ""
    @State private var environment = ""
    @State private var secretName = ""
    @State private var secretValue = ""
    @State private var loaded = false

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            fields
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: row.title)
                    LocalAgentStatusLine(status: row.status)
                }
                Spacer()
                Toggle(
                    "Show \(row.title) in the panel",
                    isOn: Binding(
                        get: { row.isEnabled }, set: { settings.setLocalAgent(row, enabled: $0, for: vaultID) })
                )
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
                .disabled(!row.canToggle)
            }
        }
        .onChange(of: expanded) { _, isOpen in
            if isOpen && !loaded { load(row.setting) }
        }
    }

    @ViewBuilder private var fields: some View {
        if !row.isKnown { field("Name", text: $name, prompt: Text("Name")) }
        field("Program and arguments", text: $command, prompt: Text(verbatim: commandLine(row.setting)))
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
        secrets
        if !row.isKnown, let stored = row.stored {
            HStack {
                Spacer()
                Button("Remove Agent", role: .destructive) {
                    Task { await settings.removeACPAgent(stored.id, for: vaultID) }
                }
            }
            .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
        }
    }

    /// A labelled, visible text field under its label: a command is long and must be readable as a whole.
    private func field(_ title: LocalizedStringKey, text: Binding<String>, prompt: Text) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.callout)
            TextField(title, text: text, prompt: prompt)
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .font(.system(.body, design: .monospaced))
                .autocorrectionDisabled()
                .onChange(of: text.wrappedValue) { commit() }
        }
    }

    @ViewBuilder private var secrets: some View {
        let agent = row.setting
        VStack(alignment: .leading, spacing: 6) {
            Text("Secret variables").font(.callout)
            ForEach(agent.secretVariables, id: \.self) { variable in
                HStack {
                    Text(variable).font(.system(.body, design: .monospaced))
                    Spacer()
                    if settings.hasACPSecret(agent: agent.id, variable: variable) {
                        Label("Stored in the Keychain", icon: .checkCircle)
                            .foregroundStyle(chrome.accentText).font(.caption)
                    } else {
                        Text("No value").foregroundStyle(.secondary).font(.caption)
                    }
                    AppIconButton(.minusCircle, label: "Remove the variable “\(variable)”") {
                        Task { await settings.removeACPSecret(agent: agent.id, variable: variable, for: vaultID) }
                    }
                }
            }
            HStack {
                TextField("Variable", text: $secretName, prompt: Text("Variable"))
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                SecureField("Value", text: $secretValue, prompt: Text("Value"))
                    .textFieldStyle(.roundedBorder)
                Button("Save", action: saveSecret)
                    .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                    .disabled(
                        !AgentSettingsModel.isValidVariableName(secretName.trimmingCharacters(in: .whitespaces))
                            || secretValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            Text("The values are kept only in the Keychain of this Mac and are passed to this agent when it starts.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func saveSecret() {
        // A known agent that is not in the list yet is stored first (switched off), so the secret has an owner.
        guard let id = settings.storedAgentID(of: row, for: vaultID) else { return }
        let variable = secretName
        let value = secretValue
        Task {
            let stored = await settings.saveACPSecret(agent: id, variable: variable, value: value, for: vaultID)
            if stored {
                secretName = ""
                secretValue = ""
                // The variable left the plain environment: the editor must not keep (and write back) it.
                if let stored = settings.acpAgent(id, for: vaultID) { loadEnvironment(stored) }
            }
        }
    }

    private func commandLine(_ agent: ACPAgentSetting) -> String {
        ACPArguments.format([agent.executable] + agent.arguments)
    }

    private func load(_ agent: ACPAgentSetting) {
        name = agent.name
        command = commandLine(agent)
        loadEnvironment(agent)
        loaded = true
    }

    private func loadEnvironment(_ agent: ACPAgentSetting) {
        environment = agent.environment.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
            .joined(separator: "\n")
    }

    /// Writes what is typed into the setting (the fields are loaded first, so the first change cannot blank them).
    /// Nothing is written while the fields still say what the setting does: opening the row of a known agent that
    /// is not in the list must not add it.
    private func commit() {
        guard loaded else { return }
        let current = row.setting
        var agent = current
        if !row.isKnown, !name.trimmingCharacters(in: .whitespaces).isEmpty { agent.name = name }
        let parts = ACPArguments.parse(command)
        agent.executable = parts.first ?? ""
        agent.arguments = Array(parts.dropFirst())
        var variables: [String: String] = [:]
        for line in environment.split(separator: "\n", omittingEmptySubsequences: true) {
            guard let equals = line.firstIndex(of: "=") else { continue }
            let key = line[..<equals].trimmingCharacters(in: .whitespaces)
            variables[key] = String(line[line.index(after: equals)...])
        }
        agent.environment = variables
        guard agent != current, let id = settings.storedAgentID(of: row, for: vaultID) else { return }
        agent.id = id
        settings.updateACPAgent(agent, for: vaultID)
    }
}

/// "Found" with the path of the program, "Not found" with the program, or why the status is not known.
struct LocalAgentStatusLine: View {
    let status: LocalAgentRow.Status
    @Environment(\.chrome) private var chrome

    var body: some View {
        switch status {
        case .unavailable:
            Text("Not available in this build").chromeFont(11.5).foregroundStyle(chrome.muted)
        case .looking:
            Text("Looking…").chromeFont(11.5).foregroundStyle(chrome.muted)
        case .found(let path):
            HStack(spacing: 6) {
                Text("Found").chromeFont(11, .semibold).foregroundStyle(chrome.accentText)
                    .padding(.horizontal, 6).padding(.vertical, 1)
                    .background(Capsule().fill(chrome.accentSoft))
                Text(verbatim: path).chromeFont(11.5).foregroundStyle(chrome.muted).lineLimit(1)
                    .truncationMode(.middle)
            }
        case .notFound(let program):
            HStack(spacing: 6) {
                Text("Not found").chromeFont(11, .semibold).foregroundStyle(chrome.onTint(.danger).dangerText)
                    .padding(.horizontal, 6).padding(.vertical, 1)
                    .tintedSurface(in: Capsule(), .danger)
                if program.isEmpty {
                    Text("No program is set").chromeFont(11.5).foregroundStyle(chrome.muted)
                } else {
                    Text("“\(program)” is not in the PATH of your login shell").chromeFont(11.5)
                        .foregroundStyle(chrome.muted).lineLimit(1).truncationMode(.middle)
                }
            }
        }
    }
}

/// The sheet of "Add Custom Agent…": a name and the command that starts the agent.
struct CustomAgentSheet: View {
    let vaultID: UUID?
    let onClose: () -> Void
    @Environment(AgentSettingsModel.self) private var settings
    @Environment(\.chrome) private var chrome
    @State private var name = ""
    @State private var command = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Add Custom Agent").font(.headline)
            VStack(alignment: .leading, spacing: 4) {
                Text("Name").font(.callout)
                TextField("Name", text: $name, prompt: Text("My Agent"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Program and arguments").font(.callout)
                TextField("Program and arguments", text: $command, prompt: Text(verbatim: "my-agent --acp"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: .monospaced))
                    .autocorrectionDisabled()
                    .onSubmit(add)
                Text("The program is started without a shell and must speak ACP.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: onClose).keyboardShortcut(.cancelAction)
                    .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                Button("Add", action: add)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(AppButtonStyle(.primary, palette: chrome))
                    .disabled(ACPArguments.parse(command).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 420)
    }

    private func add() {
        guard settings.addCustomAgent(name: name, command: command, for: vaultID) != nil else { return }
        onClose()
    }
}
