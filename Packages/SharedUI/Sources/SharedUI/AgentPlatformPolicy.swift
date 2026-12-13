import Foundation

/// Which agents a platform can offer (docs/08, docs/09). The panel model is the same on the Mac and on iOS; what
/// differs is what the device may run: iOS starts no processes (no local ACP agents) and the sheet offers the
/// providers of the direct API that need a key, not the model of the device or Ollama.
public struct AgentPlatformPolicy: Sendable, Equatable {
    /// Agents that run as a process on this device (ACP agents of the settings).
    public var allowsLocalAgents: Bool
    /// The language model of the device (Apple Foundation Models) as a provider of the panel.
    public var allowsOnDeviceModel: Bool

    /// Ollama, which the settings only accept on this computer (loopback): a phone has no server of its own.
    public var allowsLoopbackProvider: Bool

    public init(allowsLocalAgents: Bool, allowsOnDeviceModel: Bool, allowsLoopbackProvider: Bool) {
        self.allowsLocalAgents = allowsLocalAgents
        self.allowsOnDeviceModel = allowsOnDeviceModel
        self.allowsLoopbackProvider = allowsLoopbackProvider
    }

    /// The Mac: everything the build can do (the sandbox is handled by the model itself).
    public static let unrestricted = AgentPlatformPolicy(
        allowsLocalAgents: true, allowsOnDeviceModel: true, allowsLoopbackProvider: true)

    /// iPhone and iPad: the providers of the direct API only.
    public static let iOS = AgentPlatformPolicy(
        allowsLocalAgents: false, allowsOnDeviceModel: false, allowsLoopbackProvider: false)

    public func offers(_ backend: AgentBackend) -> Bool {
        switch backend {
        case .api: true
        case .onDevice: allowsOnDeviceModel
        case .acp: allowsLocalAgents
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
    /// The providers of the direct API the platform offers and that are set up (a key is stored, or Ollama is set up).
    public func offeredProviders(_ policy: AgentPlatformPolicy) -> [ProviderChoice] {
        providerChoices.filter { policy.offers($0) }
    }

    /// Whether the person has set up any agent the platform offers; the empty state sends them to the settings when not.
    public func hasConfiguredAgent(_ policy: AgentPlatformPolicy) -> Bool {
        !offeredProviders(policy).isEmpty
    }

    /// Moves the panel to the direct API when its agent is not one the platform offers (the settings may name a
    /// local agent or the model of the device as the default). The provider of the settings is kept when it is allowed.
    public func conform(to policy: AgentPlatformPolicy) {
        guard !policy.offers(backend) else { return }
        let preferred = effective.provider
        selectProvider(policy.offers(preferred) ? preferred : .anthropic)
    }
}
