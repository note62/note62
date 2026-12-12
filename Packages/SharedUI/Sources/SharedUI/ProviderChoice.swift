import AgentKit
import Foundation

/// The AI providers the user can choose between (docs/08): the four of the direct API and the model of the
/// device. The settings store the choice as `rawValue`.
public enum ProviderChoice: String, Sendable, Hashable, Codable, CaseIterable {
    case anthropic
    case openAI = "openai"
    case gemini
    case ollama
    /// The model of Apple Intelligence on this device (no key, no network). The provider itself comes with the quick
    /// actions (`IntelligenceKit`); a build without it reports the choice as unavailable.
    case appleOnDevice = "apple"

    public init(_ kind: ProviderKind) {
        switch kind {
        case .anthropic: self = .anthropic
        case .openAI: self = .openAI
        case .gemini: self = .gemini
        case .ollama: self = .ollama
        }
    }

    /// The provider of the direct API, `nil` for the model of the device.
    public var kind: ProviderKind? {
        switch self {
        case .anthropic: .anthropic
        case .openAI: .openAI
        case .gemini: .gemini
        case .ollama: .ollama
        case .appleOnDevice: nil
        }
    }

    /// The brand. The views word the rest (the "local" label, "on device") in the language of the app.
    public var displayName: String { kind?.displayName ?? "Apple" }

    /// Runs on this machine: Ollama and the model of the device.
    public var isLocal: Bool { kind?.isLocal ?? true }

    /// A key is needed (Ollama works without one, the device has none).
    public var requiresAPIKey: Bool { kind?.requiresAPIKey ?? false }

    /// Whether the provider has a key at all (Ollama may have an optional one).
    public var hasAPIKey: Bool { kind != nil }
}

/// A provider of the choice with the model and the address the settings give it. `kind` is `nil` for the device.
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

    /// The settings of AgentKit, `nil` for the device.
    public var providerSettings: ProviderSettings? {
        choice.kind.map { ProviderSettings(kind: $0, model: model, baseURL: baseURL, effort: effort) }
    }

    /// Builds the provider of the direct API. The model of the device comes from another package, so it is `nil`
    /// here: the app that has it builds the provider itself.
    public func makeRemoteProvider(secrets: any SecretStore) -> (any AgentProvider)? {
        providerSettings.map { ProviderCatalog.makeProvider($0, secrets: secrets) }
    }
}
