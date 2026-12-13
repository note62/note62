import Foundation

/// What the empty panel says the agent can do, by what the backend and the permission level allow.
public enum AgentEmptyIntro: Sendable, Equatable {
    /// Ask about the notes, search them, or have a change drafted.
    case askSearchDraft
    /// Ask about the notes and search them (the permission level is "Read").
    case askSearch
    /// Ask about the open note (the model of the device has no tools to look further).
    case askOpenNote
}

/// The note under the suggestions of the empty panel.
public enum AgentEmptyNote: Sendable, Equatable {
    /// The agent changes nothing (the permission level is "Read").
    case readOnly
    /// Each change the agent proposes is approved by the person.
    case approval
    /// An ACP agent may also write with its own tools; the person allows it request by request, and Note62 shows what
    /// changed with a diff and a way back (the permission level "Write").
    case ownTools
    /// An ACP agent's own requests to write are refused (the levels "Read" and "Drafts"), and what it changes
    /// regardless is shown with a diff and a way back.
    case ownToolsRefused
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
        return effective.permission.allowsProposals ? .askSearchDraft : .askSearch
    }

    public var emptyNote: AgentEmptyNote {
        if case .acp = backend { return effective.permission == .write ? .ownTools : .ownToolsRefused }
        if backend == .onDevice { return .answersOnly }
        return effective.permission.allowsProposals ? .approval : .readOnly
    }

    /// Questions that make sense for the backend: the ones about tasks need the tools to search the notes.
    public var emptySuggestions: [AgentSuggestion] {
        backend == .onDevice ? [.summarizeOpenNote] : [.today, .summarizeOpenNote, .overdueTasks]
    }

    /// What the panel needs before it can send: an agent, a key, the index, or nothing.
    public var availability: AgentAvailability {
        if choices.isEmpty { return .noAgent }
        if case .acp(let id) = backend {
            if acpAgent(id) == nil { return .acpAgentMissing }
            return isSandboxed ? .acpSandboxed : .ready
        }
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
