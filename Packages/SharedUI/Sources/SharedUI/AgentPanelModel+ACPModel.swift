import AgentKit
import Foundation

/// The model and the effort of an ACP agent (docs/08, "Model a úsilí"). The agent announces them as session
/// configuration options of the category `model` and `thought_level`; the panel offers them when there is more than
/// one value, sends the change with `session/set_config_option` and remembers it per agent and vault, so a new session
/// of the same agent starts with it. An agent that announces nothing has nothing to choose from: the panel shows its name.
extension AgentPanelModel {
    /// The options of the agent: those the running session announced, otherwise the last ones remembered for this agent
    /// and vault (another conversation, a restart), with the remembered choice as the current value. Empty until the
    /// agent announced something for the first time.
    public var acpOptions: [ACPConfigOption] {
        // A remote agent's session options are not offered (docs/08): the model of the server agent is its own.
        guard case .acp(let agent) = backend else { return [] }
        if acp.announced { return acp.options }
        let settings = effective
        let chosen = settings.acpChoices[agent] ?? [:]
        return (settings.acpOffers[agent] ?? []).map { option in
            var shown = option
            if let value = chosen[option.id], option.choices.contains(where: { $0.value == value }) {
                shown.currentValue = value
            }
            return shown
        }
    }

    /// A session announced its options: they are shown and replace the remembered ones.
    func announceACPOptions(_ options: [ACPConfigOption]) {
        guard case .acp(let agent) = backend else { return }
        acp.options = options
        acp.announced = true
        // Nothing new to remember: the vault does not need settings of its own for it.
        let offer = options.isEmpty ? nil : options
        guard effective.acpOffers[agent] != offer else { return }
        settings.updateSettings(for: vault.id) { $0.acpOffers[agent] = offer }
    }

    /// The session is gone: the remembered options are shown again.
    func resetACPOptions() {
        acp.options = []
        acp.announced = false
    }

    /// The option of the model, if the agent announced one.
    public var acpModelOption: ACPConfigOption? {
        acpMenuOptions.first { $0.menuRole == .model }
    }

    /// The option of the effort (the level of thinking), if the agent announced one.
    public var acpEffortOption: ACPConfigOption? {
        acpMenuOptions.first { $0.menuRole == .effort }
    }

    /// A further option of the model or of the effort the agent announced (a tier that is part of the model such as the
    /// level of Copilot Fusion), in the order of the agent. Switches, subagents, the mode, the permissions and custom
    /// options are not offered, shown or set (`ACPConfigOption.menuOptions`): the agent keeps its default for them.
    public var acpExtraOptions: [ACPConfigOption] {
        guard case .acp = backend else { return [] }
        let first = [acpModelOption?.id, acpEffortOption?.id]
        return acpMenuOptions.filter { !first.contains($0.id) && $0.isChoosable }
    }

    /// The options of the menu: the model and the effort only.
    var acpMenuOptions: [ACPConfigOption] { ACPConfigOption.menuOptions(acpOptions) }

    /// The options the popover offers: the model, the effort, then the other options.
    public var acpChoiceOptions: [ACPConfigOption] {
        ([acpModelOption, acpEffortOption].compactMap { $0 }.filter(\.isChoosable)) + acpExtraOptions
    }

    /// Whether the user can change the model, the effort or another option of the running ACP agent.
    public var offersACPModelChoice: Bool {
        guard case .acp = backend else { return false }
        return !acpChoiceOptions.isEmpty
    }

    /// What the line under the composer says for an ACP agent: the model, the effort and the other options
    /// ("Copilot Fusion · High"), or the name of the agent while it announces none (or has not started yet).
    public var acpModelTitle: String? {
        guard case .acp = backend else { return nil }
        let parts = ([acpModelOption, acpEffortOption].compactMap { $0 } + acpExtraOptions).map(\.currentName)
        return parts.isEmpty ? acpAgentName : parts.joined(separator: " · ")
    }

    /// Sets an option. With a running session the agent applies it (its answer is the list that is shown; when it
    /// refuses, or does not know the method, nothing changes and nothing is reported). Without one the choice is only
    /// remembered and the next session starts with it. The changes go one after another and a prompt waits for them.
    public func selectACPChoice(option: String, value: String) {
        // Only the model and the effort are set; anything else keeps the default of the agent.
        guard case .acp(let agent) = backend, !isRunning, acpMenuOptions.contains(where: { $0.id == option }) else {
            return
        }
        guard let run = acp.run else {
            guard acpOptions.first(where: { $0.id == option })?.choices.contains(where: { $0.value == value }) == true
            else { return }
            settings.updateSettings(for: vault.id) { $0.acpChoices[agent, default: [:]][option] = value }
            return
        }
        let previous = acp.configTask
        acp.configTask = Task { [weak self] in
            await previous?.value
            do {
                let updated = try await run.client.setConfigOption(session: run.sessionID, option: option, value: value)
                guard let self, acp.run === run else { return }
                announceACPOptions(updated)
                settings.updateSettings(for: vault.id) { $0.acpChoices[agent, default: [:]][option] = value }
            } catch {
                // Nothing changes and nothing is reported; an option the agent turned out not to support is gone.
                guard let self, acp.run === run else { return }
                announceACPOptions(await run.client.configOptions(session: run.sessionID))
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
        // In the order of the agent; a model can add an option (the effort), so the list is read again after each change.
        var done: Set<String> = []
        // Only the model and the effort are set; a stored choice of a hidden option is no longer sent.
        while let id = ACPConfigOption.menuOptions(options).map(\.id).first(where: {
            !done.contains($0) && stored[$0] != nil
        }) {
            done.insert(id)
            guard let value = stored[id], options.first(where: { $0.id == id })?.currentValue != value,
                let updated = try? await client.setConfigOption(session: session, option: id, value: value)
            else { continue }
            options = updated
        }
        // A model the agent cannot set after all (the older API) is no longer offered.
        return await client.configOptions(session: session)
    }
}
