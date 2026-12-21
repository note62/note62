import AgentKit
import Foundation

/// One row of "Agents on this Mac" (docs/09, "Nastavení > Agent"): a known agent (Claude, ChatGPT, Antigravity,
/// Copilot), always shown once whether it is in the list of the settings or not, or a custom agent of the list.
public struct LocalAgentRow: Equatable, Identifiable, Sendable {
    /// Whether the program of the agent can be started.
    public enum Status: Equatable, Sendable {
        /// The login shell is still being asked for its PATH.
        case looking
        case found(path: String)
        case notFound(program: String)
        /// The build cannot start local agents (the App Sandbox of the Mac App Store).
        case unavailable
    }

    /// The preset of a known agent, `nil` for a custom one.
    public let preset: ACPAgentCommand?
    /// The agent of the settings, `nil` for a known agent that was never added.
    public let stored: ACPAgentSetting?
    public let status: Status
    /// Whether the panel offers the agent.
    public let isEnabled: Bool

    public var id: String { preset.map { "preset:\($0.id)" } ?? "agent:\(stored?.id ?? "")" }
    public var isKnown: Bool { preset != nil }
    /// The name of the row: the known name of a known agent, the name of the settings of a custom one.
    public var title: String { preset?.name ?? stored?.name ?? "" }
    /// The command the row stands for: the stored one, or the preset while the agent is not in the list.
    public var setting: ACPAgentSetting {
        stored ?? preset.map { ACPAgentSetting(preset: $0) } ?? ACPAgentSetting(id: "", name: "", executable: "")
    }

    /// The toggle can always switch an agent off; it switches one on only when its program was found.
    public var canToggle: Bool {
        switch status {
        case .unavailable: false
        case .found: true
        case .looking, .notFound: isEnabled
        }
    }
}

public enum LocalAgentRows {
    /// The rows: the known agents in the order of the presets, then the other agents of the list in their order.
    /// A known agent takes the agent of the list made from its preset, so detection never offers a second copy. Extra
    /// copies are removed when the settings are read (`LegacyPresetCopies`); one that still shows up is a custom row.
    /// - Parameters:
    ///   - resolve: finds the program of a command (`LoginShellPath.resolve` with the PATH of the login shell).
    ///   - detecting: the PATH is still being read.
    ///   - sandboxed: the build cannot start local agents.
    public static func rows(
        settings: AgentSettings, detecting: Bool, sandboxed: Bool, resolve: (String) -> URL?
    ) -> [LocalAgentRow] {
        func row(preset: ACPAgentCommand?, stored: ACPAgentSetting?) -> LocalAgentRow {
            let executable = stored?.executable ?? preset?.executable ?? ""
            let status: LocalAgentRow.Status
            if sandboxed {
                status = .unavailable
            } else if let url = executable.isEmpty ? nil : resolve(executable) {
                status = .found(path: url.path)
            } else {
                status = detecting ? .looking : .notFound(program: executable)
            }
            let enabled = stored.map { settings.isAgentEnabled(AgentChoiceKey.acp($0.id)) } ?? false
            return LocalAgentRow(preset: preset, stored: stored, status: status, isEnabled: enabled)
        }
        var remaining = settings.acpAgents
        var rows: [LocalAgentRow] = []
        for preset in ACPAgentCommand.presets {
            let stored = knownAgentPosition(of: preset, in: remaining).map { remaining.remove(at: $0) }
            rows.append(row(preset: preset, stored: stored))
        }
        return rows + remaining.map { row(preset: nil, stored: $0) }
    }

    /// Where the agent of a known row is in the list: the one with the ID of the preset, otherwise the first copy.
    static func knownAgentPosition(of preset: ACPAgentCommand, in agents: [ACPAgentSetting]) -> Int? {
        agents.firstIndex { $0.id == preset.id } ?? agents.firstIndex { presetID(of: $0.id) == preset.id }
    }

    /// The preset an agent of the list was made from: its ID, or its ID with a number (`claude-code-2`), which an
    /// agent gets when the ID is taken in another scope (`AgentSettingsModel.addACPAgent(preset:for:)`).
    static func presetID(of id: String) -> String? {
        for preset in ACPAgentCommand.presets {
            if id == preset.id { return preset.id }
            let prefix = preset.id + "-"
            if id.hasPrefix(prefix), let number = Int(id.dropFirst(prefix.count)), number > 1 { return preset.id }
        }
        return nil
    }
}

extension AgentSettingsModel {
    /// Switches the agent of a row on or off. A known agent that is not in the list yet is added from its preset.
    /// Switching off keeps the agent and its settings; the panel only stops offering it.
    public func setLocalAgent(_ row: LocalAgentRow, enabled: Bool, for vault: UUID? = nil) {
        guard let id = storedAgentID(of: row, for: vault) else { return }
        setAgent(AgentChoiceKey.acp(id), enabled: enabled, for: vault)
    }

    /// The ID of the agent of the row in the list. A known agent that is not in the list yet is added, switched off
    /// (editing its settings must not put it into the panel).
    public func storedAgentID(of row: LocalAgentRow, for vault: UUID? = nil) -> String? {
        guard let preset = row.preset else {
            return row.stored.flatMap { acpAgent($0.id, for: vault)?.id }
        }
        // The list is looked up again: the row may be older than the last change (a second click).
        let agents = settings(for: vault).acpAgents
        if let position = LocalAgentRows.knownAgentPosition(of: preset, in: agents) { return agents[position].id }
        let id = addACPAgent(preset: preset, for: vault)
        setAgent(AgentChoiceKey.acp(id), enabled: false, for: vault)
        return id
    }

    /// Adds a custom agent from the sheet: a name and a command line (program and arguments). Returns its ID, or
    /// `nil` when the command has no program. The agent is switched on.
    @discardableResult
    public func addCustomAgent(name: String, command: String, for vault: UUID? = nil) -> String? {
        let parts = ACPArguments.parse(command)
        guard let program = parts.first else { return nil }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let id = addACPAgent(
            named: trimmed.isEmpty ? URL(fileURLWithPath: program).lastPathComponent : trimmed, for: vault)
        guard var agent = acpAgent(id, for: vault) else { return nil }
        agent.executable = program
        agent.arguments = Array(parts.dropFirst())
        updateACPAgent(agent, for: vault)
        setAgent(AgentChoiceKey.acp(id), enabled: true, for: vault)
        return id
    }
}
