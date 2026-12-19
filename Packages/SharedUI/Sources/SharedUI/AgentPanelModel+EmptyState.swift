import Foundation

/// What the empty panel says the agent can do, by what the backend allows.
public enum AgentEmptyIntro: Sendable, Equatable {
    /// Ask about the notes, search them, or have a change drafted.
    case askSearchDraft
}

/// The note under the suggestions of the empty panel.
public enum AgentEmptyNote: Sendable, Equatable {
    /// The agent of the direct API changes notes at once, without asking; the panel shows each change (docs/08).
    case writesDirectly
}

/// A suggested first question.
public enum AgentSuggestion: Sendable, Equatable {
    case today
    case summarizeOpenNote
    case overdueTasks
}

extension AgentPanelModel {
    /// What the empty panel promises: only what the current backend can do.
    public var emptyIntro: AgentEmptyIntro { .askSearchDraft }

    /// `nil` for an ACP agent, which has its own tools and rights (docs/08, "Plná práva"): the panel adds no note.
    public var emptyNote: AgentEmptyNote? {
        if backend.usesACP { return nil }
        return .writesDirectly
    }

    public var emptySuggestions: [AgentSuggestion] { [.today, .summarizeOpenNote, .overdueTasks] }

    /// What the panel needs before it can send: an agent, an agent it can talk to, the index, or nothing.
    public var availability: AgentAvailability {
        if choices.isEmpty { return .noAgent }
        if let acp = acpAvailability { return acp == .ready && awaitsChoiceOfAgent ? .notStarted : acp }
        // With nothing set up the panel asks to set an agent up; a provider without a key while something else is set up
        // is no agent to talk to, and the panel offers to start one instead of asking for the key (#902).
        if !hasConfiguredAgent { return .noAgent }
        if awaitsChoiceOfAgent { return .notStarted }
        if provider.kind.requiresAPIKey {
            switch settings.keyState(for: provider.kind) {
            case .missing, .unavailable: return .notStarted
            case .unknown, .stored: break
            }
        }
        return indexProvider() == nil ? .needsIndex : .ready
    }

    /// Whether the provider can be used now: its key is stored.
    /// Ollama needs no key, so it counts as set up when the person set something up for it (an address, a model, or
    /// made it the default) or already talks to it; nothing is asked of the network.
    public func isConfigured(_ choice: ProviderChoice) -> Bool {
        let kind = choice.kind
        if kind == .ollama {
            let current = effective
            return provider == .ollama || current.provider == .ollama || current.ollamaURL != nil
                || current.providerModels[ProviderChoice.ollama.rawValue].map { !$0.isEmpty } == true
        }
        return !kind.requiresAPIKey || settings.keyState(for: kind) == .stored
    }
}
