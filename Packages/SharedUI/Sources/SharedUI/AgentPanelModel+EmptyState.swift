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
    /// Each change the agent proposes is approved by the person (the direct API).
    case approval
    /// An ACP agent works with full access: it may change files anywhere without asking, and Note62 shows what it
    /// changed in the vault with a diff and a way back.
    case fullAccess
    /// An ACP agent asks for every request of its own tools; the person answers each, and Note62 shows what changed
    /// with a diff and a way back (the access "Ask").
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
    /// What the empty panel promises: only what the current backend can do. The model of the device has no tools.
    public var emptyIntro: AgentEmptyIntro {
        backend == .onDevice ? .askOpenNote : .askSearchDraft
    }

    public var emptyNote: AgentEmptyNote {
        // A remote agent is on the terms of its server: the person answers its requests whatever the access is.
        if case .acp = backend { return effective.permission == .full ? .fullAccess : .ownTools }
        if backend.usesACP { return .ownTools }
        return backend == .onDevice ? .answersOnly : .approval
    }

    /// The person confirmed the notice about full access ("Rozumím"); it is remembered on this device.
    public func acknowledgeAccessNotice() {
        settings.acknowledgeAccessNotice()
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
