import Foundation

/// The providers of the direct API (docs/08). The settings list them, store the choice as `rawValue` and build the
/// provider with `ProviderCatalog.makeProvider`.
public enum ProviderKind: String, Sendable, Hashable, Codable, CaseIterable {
    case anthropic
    case openAI = "openai"
    case gemini
    case ollama

    public var displayName: String {
        switch self {
        case .anthropic: "Anthropic (Claude)"
        case .openAI: "OpenAI"
        case .gemini: "Google Gemini"
        case .ollama: "Ollama"
        }
    }

    /// True for a provider that runs on this machine. The settings add the (localized) "local" label themselves;
    /// ``displayName`` is only the brand, which is not translated.
    public var isLocal: Bool { self == .ollama }

    public var defaultModel: String {
        switch self {
        case .anthropic: ClaudeConfiguration.defaultModel
        case .openAI: "gpt-4.1"
        case .gemini: "gemini-2.5-flash"
        case .ollama: "llama3.1"
        }
    }

    /// The models the settings offer (the user may also type another ID). For Ollama the list is only a hint: the
    /// models installed on the machine come from `ProviderCatalog.installedOllamaModels`.
    public var knownModels: [String] {
        switch self {
        case .anthropic: ClaudeConfiguration.knownModels
        case .openAI: ["gpt-4.1", "gpt-4.1-mini", "gpt-4o", "gpt-4o-mini"]
        case .gemini: ["gemini-2.5-pro", "gemini-2.5-flash", "gemini-2.5-flash-lite"]
        case .ollama: ["llama3.1", "qwen3", "mistral"]
        }
    }

    public var defaultBaseURL: URL {
        switch self {
        case .anthropic: URL(string: "https://api.anthropic.com")!
        case .openAI: URL(string: "https://api.openai.com")!
        case .gemini: URL(string: "https://generativelanguage.googleapis.com")!
        case .ollama: URL(string: "http://127.0.0.1:11434")!
        }
    }

    /// Account name of the key in the `SecretStore`.
    public var apiKeyAccount: String {
        switch self {
        case .anthropic: "anthropic-api-key"
        case .openAI: "openai-api-key"
        case .gemini: "gemini-api-key"
        case .ollama: "ollama-api-key"
        }
    }

    /// Ollama works without a key.
    public var requiresAPIKey: Bool { self != .ollama }
}

/// What the settings store about the chosen provider.
public struct ProviderSettings: Sendable, Hashable, Codable {
    public var kind: ProviderKind
    /// `nil` (or empty) means the default model of the provider.
    public var model: String?
    /// `nil` means the default endpoint of the provider (a proxy or a remote Ollama can be set; the key goes only
    /// to that endpoint, and it must be HTTPS, or HTTP to loopback).
    public var baseURL: URL?
    /// `nil` leaves the thinking to the provider.
    public var effort: AgentEffort?

    public init(kind: ProviderKind, model: String? = nil, baseURL: URL? = nil, effort: AgentEffort? = nil) {
        self.kind = kind
        self.model = model
        self.baseURL = baseURL
        self.effort = effort
    }
}

public enum ProviderCatalog {
    public static var all: [ProviderKind] { ProviderKind.allCases }

    /// Builds the provider for the settings. The key is read from `secrets` for every request.
    public static func makeProvider(
        _ settings: ProviderSettings, secrets: any SecretStore, transport: any HTTPTransport = URLSessionTransport(),
        retry: RetryPolicy = RetryPolicy(),
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = defaultProviderSleep
    ) -> any AgentProvider {
        let kind = settings.kind
        let model = settings.model.flatMap { $0.isEmpty ? nil : $0 } ?? kind.defaultModel
        let baseURL = settings.baseURL ?? kind.defaultBaseURL
        // A level the model does not support is left out (the request would be rejected).
        let effort = settings.effort.flatMap { kind.efforts(ofModel: model).contains($0) ? $0 : nil }
        switch kind {
        case .anthropic:
            return ClaudeProvider(
                configuration: ClaudeConfiguration(model: model, baseURL: baseURL, retry: retry, effort: effort),
                secrets: secrets,
                transport: transport, sleep: sleep)
        case .gemini:
            return GeminiProvider(
                configuration: GeminiConfiguration(model: model, baseURL: baseURL, retry: retry, effort: effort),
                secrets: secrets,
                transport: transport, sleep: sleep)
        case .openAI:
            return OpenAICompatibleProvider(
                configuration: .openAI(model: model, baseURL: baseURL, retry: retry, effort: effort), secrets: secrets,
                transport: transport, sleep: sleep)
        case .ollama:
            return OpenAICompatibleProvider(
                configuration: .ollama(model: model, baseURL: baseURL, retry: retry), secrets: secrets,
                transport: transport, sleep: sleep)
        }
    }

    /// Whether `url` may be the address of Ollama in the settings: HTTP or HTTPS to a loopback host only, without
    /// credentials, a query or a fragment (Ollama runs on this machine; the check is the one of ``ProviderEndpoint``).
    public static func isValidOllamaEndpoint(_ url: URL) -> Bool {
        guard ProviderEndpoint.isLoopback(url), (try? ProviderEndpoint.validate(url)) != nil else { return false }
        return url.query == nil && url.fragment == nil
    }

    /// The models installed in Ollama (`GET /v1/models`), sorted. Same endpoint rules as the chat: HTTPS, or HTTP to
    /// loopback only; a redirect is not followed. Fails with `AgentError.network` when Ollama does not run.
    public static func installedOllamaModels(
        baseURL: URL = ProviderKind.ollama.defaultBaseURL, transport: any HTTPTransport = URLSessionTransport()
    ) async throws -> [String] {
        try ProviderEndpoint.validate(baseURL)
        let (head, body) = try await transport.send(
            HTTPRequest(
                url: ProviderEndpoint.url(baseURL, path: "v1/models"), method: "GET",
                headers: ["accept": "application/json"], body: Data()))
        var data = Data()
        for try await chunk in body {
            data.append(chunk)
            if data.count > 1024 * 1024 { break }
        }
        guard (200..<300).contains(head.statusCode) else {
            throw ProviderErrors.apiError(status: head.statusCode, headers: head.headers, body: data, redact: nil)
        }
        guard let list = JSONValue.parse(data)?["data"]?.arrayValue else {
            throw AgentError.malformedResponse("The model list is not valid.")
        }
        return list.compactMap { $0["id"]?.stringValue }.sorted()
    }
}
