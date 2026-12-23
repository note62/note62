import AgentKit
import Foundation

/// The model and the effort of the direct API, chosen in the panel (docs/08, "Model a úsilí"). The choice is kept in
/// the settings that apply to the vault, takes effect with the next message, and the conversation stays.
extension AgentPanelModel {
    /// Whether the panel offers a model and an effort: only the direct API of a provider has them (an ACP agent
    /// chooses its own).
    public var offersModelChoice: Bool { hasConfiguredAgent && backend == .api && isAgentRunning }

    /// The model and the effort on a platform without a start step (the sheet of iPhone and iPad is ready to type at
    /// once): offered as soon as the provider of the conversation is set up, before the first message too.
    public func offersModelChoice(_ policy: AgentPlatformPolicy) -> Bool {
        backend == .api && offeredProviders(policy).contains(provider)
    }

    /// The models of the provider that is selected.
    public var modelOptions: [ModelOption] {
        provider.kind.modelOptions(including: selectedModel)
    }

    /// The ID of the model the next message uses.
    public var selectedModel: String {
        let kind = provider.kind
        if kind == .anthropic { return effective.model }
        let stored = effective.providerModels[provider.rawValue]
        return stored.flatMap { $0.isEmpty ? nil : $0 } ?? kind.defaultModel
    }

    /// The effort levels of the selected model (empty when it has no such setting).
    public var effortLevels: [AgentEffort] {
        provider.kind.efforts(ofModel: selectedModel)
    }

    /// The effort the next message uses (the one that is shown is the one that is sent): the stored level or the
    /// default one of the provider, moved to the nearest level the model has.
    public var selectedEffort: AgentEffort? {
        let stored = effective.providerEfforts[provider.rawValue].flatMap(AgentEffort.init(rawValue:))
        return provider.kind.resolvedEffort(stored: stored, model: selectedModel)
    }

    /// Chooses the model. The effort follows the levels of the new model.
    public func selectModel(_ id: String) {
        guard !id.isEmpty else { return }
        let key = provider.rawValue
        let anthropic = provider == .anthropic
        settings.updateSettings(for: vault.id) {
            if anthropic { $0.model = id } else { $0.providerModels[key] = id }
        }
        if let effort = selectedEffort { storeEffort(effort) } else { clearEffort() }
        selectionBox.value = settings.selection(for: provider, vault: vault.id)
    }

    /// Chooses the effort; a level the model does not have falls to the nearest one.
    public func selectEffort(_ effort: AgentEffort) {
        guard let level = effort.nearest(in: effortLevels) else { return }
        storeEffort(level)
        selectionBox.value = settings.selection(for: provider, vault: vault.id)
    }

    private func storeEffort(_ effort: AgentEffort) {
        let key = provider.rawValue
        settings.updateSettings(for: vault.id) { $0.providerEfforts[key] = effort.rawValue }
    }

    private func clearEffort() {
        let key = provider.rawValue
        settings.updateSettings(for: vault.id) { $0.providerEfforts[key] = nil }
    }
}
