import Foundation

/// Which agents a platform can offer (docs/08, docs/09). The panel model is the same on the Mac and on iOS; what
/// differs is what the device may run: iOS starts no processes (no local ACP agents) and the sheet offers the
/// providers of the direct API that need a key and the model of the device when the person chose it, not Ollama.
public struct AgentPlatformPolicy: Sendable, Equatable {
    /// Agents that run as a process on this device (ACP agents of the settings).
    public var allowsLocalAgents: Bool
    /// The language model of the device (Apple Foundation Models) as a provider of the panel.
    public var allowsOnDeviceModel: Bool

    /// The model of the device counts as set up only when the person chose it as the default agent in the settings (a
    /// new vault has no agent set up, so it never turns itself on).
    public var onDeviceModelIsOptIn: Bool

    /// Ollama, which the settings only accept on this computer (loopback): a phone has no server of its own.
    public var allowsLoopbackProvider: Bool

    public init(
        allowsLocalAgents: Bool, allowsOnDeviceModel: Bool, onDeviceModelIsOptIn: Bool = false,
        allowsLoopbackProvider: Bool
    ) {
        self.allowsLocalAgents = allowsLocalAgents
        self.allowsOnDeviceModel = allowsOnDeviceModel
        self.onDeviceModelIsOptIn = onDeviceModelIsOptIn
        self.allowsLoopbackProvider = allowsLoopbackProvider
    }

    /// The Mac: everything the build can do (the sandbox is handled by the model itself).
    public static let unrestricted = AgentPlatformPolicy(
        allowsLocalAgents: true, allowsOnDeviceModel: true, allowsLoopbackProvider: true)

    /// iPhone and iPad: the providers of the direct API and, on request, the model of the device.
    public static let iOS = AgentPlatformPolicy(
        allowsLocalAgents: false, allowsOnDeviceModel: true, onDeviceModelIsOptIn: true,
        allowsLoopbackProvider: false)

    public func offers(_ backend: AgentBackend) -> Bool {
        switch backend {
        case .api: true
        case .onDevice: allowsOnDeviceModel
        case .acp: allowsLocalAgents
        // A remote agent runs on a server; the device only keeps a connection to it, so no process is started.
        case .remote: true
        }
    }

    public func offers(_ choice: ProviderChoice) -> Bool {
        switch choice {
        case .appleOnDevice: allowsOnDeviceModel
        case .ollama: allowsLoopbackProvider
        case .anthropic, .openAI, .gemini: true
        }
    }
}

extension AgentPanelModel {
    /// The providers the platform offers and that are set up: a key is stored, or the model of the device is
    /// available (and, where it is opt-in, the person chose it as the default).
    public func offeredProviders(_ policy: AgentPlatformPolicy) -> [ProviderChoice] {
        providerChoices.filter { choice in
            guard policy.offers(choice) else { return false }
            return choice != .appleOnDevice || !policy.onDeviceModelIsOptIn || effective.provider == .appleOnDevice
        }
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
        } else if entries.isEmpty, backend == .onDevice, policy.onDeviceModelIsOptIn, preferred != .appleOnDevice {
            // The person stopped using the model of the device: back to the API (which asks for a key when needed).
            selectProvider(fallbackProvider(policy))
        }
    }

    private func fallbackProvider(_ policy: AgentPlatformPolicy) -> ProviderChoice {
        let preferred = effective.provider
        return policy.offers(preferred) && preferred != .appleOnDevice ? preferred : .anthropic
    }
}
