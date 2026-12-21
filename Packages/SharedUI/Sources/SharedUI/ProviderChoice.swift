import AgentKit
import Foundation

/// The AI providers of the direct API the user can choose between (docs/08). The settings store the choice as
/// `rawValue`.
public enum ProviderChoice: String, Sendable, Hashable, Codable, CaseIterable {
    case anthropic
    case openAI = "openai"
    case gemini
    case ollama

    public init(_ kind: ProviderKind) {
        switch kind {
        case .anthropic: self = .anthropic
        case .openAI: self = .openAI
        case .gemini: self = .gemini
        case .ollama: self = .ollama
        }
    }

    /// The provider of AgentKit.
    public var kind: ProviderKind {
        switch self {
        case .anthropic: .anthropic
        case .openAI: .openAI
        case .gemini: .gemini
        case .ollama: .ollama
        }
    }

    /// The brand. The views word the rest (the "local" label) in the language of the app.
    public var displayName: String { kind.displayName }

    /// The name of the agent in "Agents via API" (docs/09): the brand of the provider.
    public var agentName: String { self == .anthropic ? "Anthropic" : displayName }

    /// The name the panel offers the agent under: "<Name> (API)". Brands and "API" are not translated.
    public var panelTitle: String { "\(agentName) (API)" }

    /// Runs on this machine (Ollama).
    public var isLocal: Bool { kind.isLocal }

    /// A key is needed (Ollama works without one).
    public var requiresAPIKey: Bool { kind.requiresAPIKey }
}

/// A provider of the choice with the model and the address the settings give it.
public struct ProviderSelection: Sendable, Hashable {
    public var choice: ProviderChoice
    public var model: String?
    public var baseURL: URL?
    /// How much the model thinks; `nil` leaves it to the provider.
    public var effort: AgentEffort?

    public init(choice: ProviderChoice, model: String? = nil, baseURL: URL? = nil, effort: AgentEffort? = nil) {
        self.choice = choice
        self.model = model
        self.baseURL = baseURL
        self.effort = effort
    }

    /// The settings of AgentKit.
    public var providerSettings: ProviderSettings {
        ProviderSettings(kind: choice.kind, model: model, baseURL: baseURL, effort: effort)
    }

    /// Builds the provider of the direct API.
    public func makeRemoteProvider(secrets: any SecretStore) -> any AgentProvider {
        ProviderCatalog.makeProvider(providerSettings, secrets: secrets)
    }
}
