import AgentKit
import Foundation

/// The model and the effort of an ACP agent (docs/08, "Model a úsilí"). The agent announces them as session
/// configuration options of the category `model` and `thought_level`; the panel offers them when there is more than
/// one value, sends the change with `session/set_config_option` and remembers it per agent and vault, so a new session
/// of the same agent starts with it. An agent that announces nothing has nothing to choose from: the panel shows its name.
extension AgentPanelModel {
    /// The options the agent announced for the session, with their current values.
    public internal(set) var acpOptions: [ACPConfigOption] {
        get { acp.options }
        set { acp.options = newValue }
    }

    /// The option of the model, if the agent announced one.
    public var acpModelOption: ACPConfigOption? {
        acpOptions.first { $0.category == ACPConfigOption.modelCategory }
    }

    /// The option of the effort (the level of thinking), if the agent announced one.
    public var acpEffortOption: ACPConfigOption? {
        acpOptions.first { $0.category == ACPConfigOption.effortCategory }
    }

    /// Whether the user can change the model or the effort of the running ACP agent.
    public var offersACPModelChoice: Bool {
        guard case .acp = backend else { return false }
        return acpModelOption?.isChoosable == true || acpEffortOption?.isChoosable == true
    }

    /// What the line under the composer says for an ACP agent: the model and the effort, or the name of the agent
    /// while it announces none (or has not started yet).
    public var acpModelTitle: String? {
        guard case .acp = backend else { return nil }
        let parts = [acpModelOption, acpEffortOption].compactMap { $0 }.map(\.currentName)
        return parts.isEmpty ? acpAgentName : parts.joined(separator: " · ")
    }

    /// Sets an option of the running agent. The answer of the agent is the list that is shown; when the agent refuses
    /// (or does not know the method), nothing changes and nothing is reported.
    public func selectACPChoice(option: String, value: String) {
        guard case .acp(let agent) = backend, let run = acp.run, !isRunning else { return }
        Task { [weak self] in
            do {
                let updated = try await run.client.setConfigOption(session: run.sessionID, option: option, value: value)
                guard let self, acp.run === run else { return }
                acpOptions = updated
                settings.updateSettings(for: vault.id) { $0.acpChoices[agent, default: [:]][option] = value }
            } catch {
                // Nothing changes and nothing is reported; an option the agent turned out not to support is gone.
                guard let self, acp.run === run else { return }
                acpOptions = await run.client.configOptions(session: run.sessionID)
            }
        }
    }

    /// The options of a session that was just made or loaded. A new session gets the choices remembered for the agent
    /// (what the agent does not list any more is skipped); a loaded one keeps what it had.
    func prepareACPOptions(
        client: ACPClient, session: ACPSessionID, agent: String, isRestored: Bool
    ) async -> [ACPConfigOption] {
        var options = await client.configOptions(session: session)
        guard !isRestored, let stored = effective.acpChoices[agent] else { return options }
        // In the order of the agent: a model can change what the effort offers.
        for id in options.map(\.id) {
            guard let value = stored[id], options.first(where: { $0.id == id })?.currentValue != value,
                let updated = try? await client.setConfigOption(session: session, option: id, value: value)
            else { continue }
            options = updated
        }
        // A model the agent cannot set after all (the older API) is no longer offered.
        return await client.configOptions(session: session)
    }
}
