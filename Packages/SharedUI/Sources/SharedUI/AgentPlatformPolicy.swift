import Foundation

/// Which agents a platform can offer (docs/08, docs/09). The panel model is the same on the Mac and on iOS; what
/// differs is what the device may run: iOS starts no processes (no local ACP agents) and the sheet offers the
/// providers of the direct API that need a key, not Ollama.
public struct AgentPlatformPolicy: Sendable, Equatable {
    /// Agents that run as a process on this device (ACP agents of the settings).
    public var allowsLocalAgents: Bool

    /// Ollama, which the settings only accept on this computer (loopback): a phone has no server of its own.
    public var allowsLoopbackProvider: Bool

    public init(allowsLocalAgents: Bool, allowsLoopbackProvider: Bool) {
        self.allowsLocalAgents = allowsLocalAgents
        self.allowsLoopbackProvider = allowsLoopbackProvider
    }

    /// The Mac: everything the build can do (the sandbox is handled by the model itself).
    public static let unrestricted = AgentPlatformPolicy(allowsLocalAgents: true, allowsLoopbackProvider: true)

    /// iPhone and iPad: the providers of the direct API.
    public static let iOS = AgentPlatformPolicy(allowsLocalAgents: false, allowsLoopbackProvider: false)

    public func offers(_ backend: AgentBackend) -> Bool {
        switch backend {
        case .api: true
        case .acp: allowsLocalAgents
        // A remote agent runs on a server; the device only keeps a connection to it, so no process is started.
        case .remote: true
        }
    }

    public func offers(_ choice: ProviderChoice) -> Bool {
        switch choice {
        case .ollama: allowsLoopbackProvider
        case .anthropic, .openAI, .gemini: true
        }
    }
}

extension AgentPanelModel {
    /// The providers the platform offers and that are set up: a key is stored.
    public func offeredProviders(_ policy: AgentPlatformPolicy) -> [ProviderChoice] {
        providerChoices.filter { policy.offers($0) }
    }

    /// The choices the provider menu of the sheet lists: the offered providers, and only when at least one of them is
    /// not the one the conversation talks to now (otherwise there is nothing to choose). This holds while a
    /// conversation runs too: when the key of the active provider was removed, the one that is left stays selectable.
    /// The panel never switches a running conversation by itself (`conform(to:)` only moves an empty one), because the
    /// text said so far would go to another recipient; choosing in this menu (`selectProvider`) is the person's decision.
    public func providerMenuChoices(_ policy: AgentPlatformPolicy) -> [ProviderChoice] {
        let offered = offeredProviders(policy)
        return offered.contains { !isSelected($0) } ? offered : []
    }

    /// The remote ACP agents the platform offers: the ones that are on in the settings (docs/08, "Vzdálení agenti").
    public func offeredRemoteAgents(_ policy: AgentPlatformPolicy) -> [AgentBackend] {
        remoteChoices.filter { policy.offers($0) }
    }

    /// Whether the person has set up any agent the platform offers (a provider or a remote agent); the empty state
    /// sends them to the settings when not.
    public func hasConfiguredAgent(_ policy: AgentPlatformPolicy) -> Bool {
        !offeredProviders(policy).isEmpty || !offeredRemoteAgents(policy).isEmpty
    }

    /// Moves the panel to an agent the platform offers: the direct API when its agent is not one (the settings may
    /// name a local agent), and, while no conversation is open, a provider that is set up when the current one is
    /// not (a fresh device with only an OpenAI key). The provider of the settings is preferred. A remote agent that is
    /// set up is left alone (it has no API key to be judged by), and so is a conversation that is running: it moves
    /// only when the person chooses another agent.
    public func conform(to policy: AgentPlatformPolicy) {
        guard policy != .unrestricted else { return }
        let offered = offeredProviders(policy)
        let preferred = effective.provider
        var keepsRemote = false
        if case .remote = backend { keepsRemote = !isMissingAgent(backend) }
        if !policy.offers(backend) || (entries.isEmpty && isMissingAgent(backend)) {
            selectProvider(offered.contains(preferred) ? preferred : offered.first ?? fallbackProvider(policy))
        } else if entries.isEmpty, !keepsRemote, !offered.isEmpty, !offered.contains(provider) {
            selectProvider(offered.contains(preferred) ? preferred : offered[0])
        }
        // The sheet has no menu to start an agent from: what it shows (a provider or an agent that can be used) is the
        // choice, so with several agents set up the person is not asked to pick one first (#1038).
        if policy.offers(backend), isUsable(backend, provider: provider) { agentPicked = true }
    }

    private func fallbackProvider(_ policy: AgentPlatformPolicy) -> ProviderChoice {
        let preferred = effective.provider
        return policy.offers(preferred) ? preferred : .anthropic
    }
}
