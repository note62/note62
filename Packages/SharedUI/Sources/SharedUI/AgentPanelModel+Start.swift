import Foundation

// The panel before its agent runs (docs/08, "Prázdné stavy panelu", #902). The panel never switches by itself to a
// provider nobody chose: while nothing runs it follows the default agent of the settings, says that the agent is not
// running and offers to start it. The title names an agent, with its dot, only once one runs.

/// What the empty panel shows.
public enum AgentEmptyPanel: Equatable, Sendable {
    /// No agent is set up for this vault: the panel points to the settings.
    case noAgent
    /// An agent is set up but does not run: the panel offers to start it (`startOffer(isFound:)`).
    case notStarted
    /// The agent of the panel is not in the settings or not on this Mac.
    case acpAgentMissing
    /// A local agent in a sandboxed build, which cannot start it (ADR 0004).
    case acpSandboxed
    /// The agent runs, the search index of the vault is not ready yet.
    case needsIndex
    /// The agent runs: the suggestions of a first question.
    case ready
}

/// What the empty panel offers while the agent does not run.
public enum AgentStartOffer: Equatable, Sendable {
    /// One button that starts the default agent of the settings (or the only one).
    case start(AgentStartChoice)
    /// More agents and no default: a menu to choose from.
    case choose([AgentStartChoice])
    /// The agent to start is not set up properly (an ACP agent whose program is not found).
    case missing
}

extension AgentPanelModel {
    /// Whether the agent of the panel runs: the person started it (the start button, "+"), a turn or a session of an
    /// ACP agent is on, or a conversation is on screen. A started agent that cannot be used any more (removed, switched
    /// off, its key deleted) does not run.
    public var isAgentRunning: Bool {
        if isRunning || hasNoteTools != nil || !entries.isEmpty || conversation != nil || viewed != nil { return true }
        return agentStarted && !recipientGone && isUsable(backend, provider: provider)
    }

    /// What the empty panel shows: `availability`, and "not running" for an agent that can be used but was not started.
    public var emptyPanel: AgentEmptyPanel {
        switch availability {
        case .noAgent: .noAgent
        case .notStarted: .notStarted
        case .acpAgentMissing: .acpAgentMissing
        case .acpSandboxed: .acpSandboxed
        case .needsIndex: isAgentRunning ? .needsIndex : .notStarted
        case .ready: isAgentRunning ? .ready : .notStarted
        }
    }

    /// What the start button of the empty panel starts. The agent the person picked here (or that the panel opened with,
    /// the one used last) comes first, then the default of the settings, then the only agent set up. `isFound` says
    /// whether the program of an ACP agent is on this Mac.
    public func startOffer(isFound: (String) -> Bool) -> AgentStartOffer {
        let found = startChoices(isFound: isFound)
        let target =
            (agentPicked ? currentStartChoice : nil)
            ?? defaultStartChoice(among: startChoices(isFound: { _ in true }))
        if let target { return found.contains(target) ? .start(target) : .missing }
        return found.isEmpty ? .missing : .choose(found)
    }

    /// Nothing runs, nobody picked an agent and the settings name no default among more agents: the agent the panel
    /// holds from before (the only one, until a second was added) is no recipient, so nothing is sent until the person
    /// chooses one.
    var awaitsChoiceOfAgent: Bool {
        !agentPicked && !isAgentRunning && defaultStartChoice(among: startChoices(isFound: { _ in true })) == nil
    }

    /// The agent the panel talks to, when it can be used.
    var currentStartChoice: AgentStartChoice? {
        guard !recipientGone, isUsable(backend, provider: provider) else { return nil }
        switch backend {
        case .api: return .provider(provider)
        case .acp(let id): return .acp(id)
        case .remote(let id): return .remote(id)
        }
    }

    /// The default agent of the settings among `choices`: the agent marked as default, else the default provider when it
    /// is set up, else the only one. `nil` for more agents without a default.
    func defaultStartChoice(among choices: [AgentStartChoice]) -> AgentStartChoice? {
        let current = effective
        if let id = current.defaultAgentID {
            if choices.contains(.acp(id)) { return .acp(id) }
            if choices.contains(.remote(id)) { return .remote(id) }
        }
        if choices.contains(.provider(current.provider)) { return .provider(current.provider) }
        return choices.count == 1 ? choices[0] : nil
    }

    /// While nothing runs, the panel follows the default agent of the settings instead of staying with a provider that
    /// cannot be used (the cause of #902: a panel that started with the API without a key stayed with it after an ACP
    /// agent was added). An agent the person picked stays as long as it can be used. Nothing is started.
    func alignIdleAgent() {
        guard !isShutDown, !recipientGone, !isAgentRunning else { return }
        let usable = isUsable(backend, provider: provider)
        guard !agentPicked || !usable else { return }
        // The key of the default provider is not read yet: whether it is set up is not known, so nothing moves.
        let fallback = effective.provider.kind
        if fallback.requiresAPIKey, settings.keyState(for: fallback) == .unknown { return }
        guard let choice = defaultStartChoice(among: startChoices(isFound: { _ in true })) else { return }
        switch choice {
        case .provider(let choice):
            guard backend != .api || provider != choice else { return }
            backend = .api
            provider = choice
            selectionBox.value = settings.selection(for: choice, vault: vault.id)
        case .acp(let id):
            if backend != .acp(id) { backend = .acp(id) }
        case .remote(let id):
            if backend != .remote(id) { backend = .remote(id) }
        }
    }
}
