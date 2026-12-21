import AgentKit
import Foundation

/// Moves settings that still hold the old Gemini CLI preset to the Antigravity preset (`agy acp`).
///
/// It runs while the settings are decoded, so it applies the same way to the global settings and to the settings a
/// vault has of its own. It is idempotent: once the record is replaced, there is nothing left to replace.
enum LegacyGeminiPreset {
    static let oldID = "gemini"
    static let newID = "antigravity"

    /// The preset as it shipped before Antigravity, so only an unchanged record is converted.
    static let oldPreset = ACPAgentSetting(
        id: oldID, name: "Gemini CLI", executable: "gemini", arguments: ["--experimental-acp"])

    static func isUnchanged(_ agent: ACPAgentSetting) -> Bool { agent == oldPreset }

    /// Replaces the unchanged old preset by the new one and follows it in the default agent and in the panel
    /// switches. A hand-edited `gemini` record is left alone.
    static func migrate(_ settings: inout AgentSettings) {
        guard let position = settings.acpAgents.firstIndex(where: isUnchanged) else { return }
        if settings.acpAgents.contains(where: { $0.id == newID }) {
            // The person already has an Antigravity agent: only drop the old record.
            settings.acpAgents.remove(at: position)
        } else if let preset = ACPAgentCommand.presets.first(where: { $0.id == newID }) {
            settings.acpAgents[position] = ACPAgentSetting(preset: preset)
        } else {
            return
        }
        if settings.legacyDefaultAgentID == oldID { settings.legacyDefaultAgentID = newID }
        let oldKey = AgentChoiceKey.acp(oldID)
        let newKey = AgentChoiceKey.acp(newID)
        if settings.disabledAgents.contains(oldKey) {
            settings.disabledAgents.removeAll { $0 == oldKey }
            if !settings.disabledAgents.contains(newKey) { settings.disabledAgents.append(newKey) }
        }
    }
}

/// Renames the presets saved under the names they shipped with before (Claude Code, Codex, Gemini, GitHub
/// Copilot CLI) to the names people know the agents by. A name the person changed is left alone. Idempotent.
enum LegacyPresetNames {
    static let oldNames: [String: Set<String>] = [
        "claude-code": ["Claude Code"],
        "codex": ["Codex"],
        "antigravity": ["Gemini"],
        "copilot": ["GitHub Copilot CLI"],
    ]

    static func migrate(_ settings: inout AgentSettings) {
        for index in settings.acpAgents.indices {
            let agent = settings.acpAgents[index]
            // A copy of a preset made in another scope has the ID of the preset with a number (`antigravity-2`).
            guard let presetID = LocalAgentRows.presetID(of: agent.id),
                oldNames[presetID]?.contains(agent.name) == true,
                let preset = ACPAgentCommand.presets.first(where: { $0.id == presetID })
            else { continue }
            settings.acpAgents[index].name = preset.name
        }
    }
}

/// Removes the extra copies of a known agent from a list (#1039): before Settings had one row per known agent, "Add"
/// could be pressed twice and made `claude-code-2` next to `claude-code`. The copy the row of the agent shows
/// (`LocalAgentRows.knownAgentPosition`) stays with its settings; custom agents stay. What pointed at a removed copy
/// (the stored default agent, the switches of the panel, the remembered choices and offers) is dropped or moves to the
/// kept one. Idempotent.
enum LegacyPresetCopies {
    static func migrate(_ settings: inout AgentSettings) {
        var removed: [String: String] = [:]
        for preset in ACPAgentCommand.presets {
            guard let kept = LocalAgentRows.knownAgentPosition(of: preset, in: settings.acpAgents) else { continue }
            let keptID = settings.acpAgents[kept].id
            for agent in settings.acpAgents
            where agent.id != keptID && LocalAgentRows.presetID(of: agent.id) == preset.id {
                removed[agent.id] = keptID
            }
        }
        guard !removed.isEmpty else { return }
        settings.acpAgents.removeAll { removed[$0.id] != nil }
        if let id = settings.legacyDefaultAgentID, let kept = removed[id] { settings.legacyDefaultAgentID = kept }
        let keys = Set(removed.keys.map(AgentChoiceKey.acp))
        settings.disabledAgents.removeAll { keys.contains($0) }
        for id in removed.keys {
            settings.acpChoices[id] = nil
            settings.acpOffers[id] = nil
        }
    }
}

/// Makes the switch of Ollama explicit (#1040). Settings of an older version had every provider of the direct API on
/// until switched off, and the panel offered Ollama only once it was set up. Since "Agents via API" every switched-on
/// agent is offered, so an Ollama that was only on by that default, and never set up (no address, no model, not the
/// default provider), is switched off. One that was set up stays on, and so do the other providers (the panel offers
/// them only with a key). The settings are read that way (`AgentSettings.isAgentEnabled`) and the switch is written
/// explicitly the first time a switch of the panel changes (`migrate`, from `setAgent`), so a stored older value
/// reads the same before and after. Idempotent: once resolved, the switch is what the person chose.
enum LegacyImplicitOllama {
    /// Whether Ollama counts as on only by the old default: never switched off, never set up, not resolved yet.
    static func isImplicitlyOn(_ settings: AgentSettings) -> Bool {
        !settings.implicitOllamaResolved && !settings.disabledAgents.contains(AgentChoiceKey.api(.ollama))
            && !isSetUp(settings)
    }

    /// Something was set up for Ollama: its address, its model, or it is the default provider.
    static func isSetUp(_ settings: AgentSettings) -> Bool {
        settings.provider == .ollama || settings.ollamaURL != nil
            || settings.providerModels[ProviderChoice.ollama.rawValue].map { !$0.isEmpty } == true
    }

    static func migrate(_ settings: inout AgentSettings) {
        guard !settings.implicitOllamaResolved else { return }
        if isImplicitlyOn(settings) { settings.disabledAgents.append(AgentChoiceKey.api(.ollama)) }
        settings.implicitOllamaResolved = true
    }
}
