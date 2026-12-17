import Foundation

/// What the empty panel says the agent can do, by what the backend allows.
public enum AgentEmptyIntro: Sendable, Equatable {
    /// Ask about the notes, search them, or have a change drafted.
    case askSearchDraft
    /// Ask about the open note (the model of the device has no tools to look further).
    case askOpenNote
}

/// The note under the suggestions of the empty panel.
public enum AgentEmptyNote: Sendable, Equatable {
    /// The agent of the direct API changes notes at once, without asking; the panel shows each change (docs/08).
    case writesDirectly
    /// A local ACP agent works with full rights: it reads and writes the files of the vault itself (docs/08, "Plná
    /// práva").
    case ownTools
    /// The model only answers.
    case answersOnly
}

/// A suggested first question.
public enum AgentSuggestion: Sendable, Equatable {
    case today
    case summarizeOpenNote
    case overdueTasks
}

extension AgentPanelModel {
    /// What the empty panel promises: only what the current backend can do. The model of the device has no tools, and
    /// the level "Read" lets no change through.
    public var emptyIntro: AgentEmptyIntro {
        if backend == .onDevice { return .askOpenNote }
        return .askSearchDraft
    }

    public var emptyNote: AgentEmptyNote {
        if case .acp = backend { return .ownTools }
        if backend == .onDevice { return .answersOnly }
        return .writesDirectly
    }

    /// Questions that make sense for the backend: the ones about tasks need the tools to search the notes.
    public var emptySuggestions: [AgentSuggestion] {
        backend == .onDevice ? [.summarizeOpenNote] : [.today, .summarizeOpenNote, .overdueTasks]
    }

    /// What the panel needs before it can send: an agent, a key, the index, or nothing.
    public var availability: AgentAvailability {
        if choices.isEmpty { return .noAgent }
        if let acp = acpAvailability { return acp }
        if backend == .onDevice {
            if case .unavailable(let reason) = onDevice.availability { return .onDeviceUnavailable(reason) }
            return indexProvider() == nil ? .needsIndex : .ready
        }
        // A provider without a key is a request for the key only when something else is set up; with nothing set up the
        // panel asks to set an agent up (a key or an external agent), not for the key of a provider nobody chose.
        if !hasConfiguredAgent { return .noAgent }
        if let kind = provider.kind, kind.requiresAPIKey {
            switch settings.keyState(for: kind) {
            case .missing, .unavailable: return .needsAPIKey
            case .unknown, .stored: break
            }
        }
        return indexProvider() == nil ? .needsIndex : .ready
    }

    /// Whether the provider can be used now: its key is stored, and the model of the device is available on this Mac.
    /// Ollama needs no key, so it counts as set up when the person set something up for it (an address, a model, or
    /// made it the default) or already talks to it; nothing is asked of the network.
    public func isConfigured(_ choice: ProviderChoice) -> Bool {
        guard let kind = choice.kind else { return onDevice.availability.isAvailable }
        if kind == .ollama {
            let current = effective
            return provider == .ollama || current.provider == .ollama || current.ollamaURL != nil
                || current.providerModels[ProviderChoice.ollama.rawValue].map { !$0.isEmpty } == true
        }
        return !kind.requiresAPIKey || settings.keyState(for: kind) == .stored
    }
}
