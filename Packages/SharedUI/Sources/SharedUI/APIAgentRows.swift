import AgentKit
import Foundation

/// One row of "Agents via API" (docs/09, "Nastavení > Agent"): Anthropic, OpenAI, Google Gemini or Ollama, in the
/// same layout as the rows of "Agents on this Mac" (the name, the status, the toggle of the panel).
public struct APIAgentRow: Equatable, Identifiable, Sendable {
    /// What the agent needs and whether it has it.
    public enum Status: Equatable, Sendable {
        /// The key or Ollama is still being asked.
        case checking
        case keyMissing
        /// The key is in the Keychain; the model the agent uses.
        case keySaved(model: String)
        /// The Keychain failed.
        case keychainUnavailable
        /// Ollama answers on its address.
        case running
        case notRunning
    }

    public let choice: ProviderChoice
    public let status: Status
    /// Whether the switch of the agent is on in the settings (the panel offers it then).
    public let isSwitchedOn: Bool

    public var id: String { choice.rawValue }

    /// Whether the agent can work now: its key is saved, or Ollama answers.
    public var isUsable: Bool {
        switch status {
        case .keySaved, .running: true
        case .checking, .keyMissing, .keychainUnavailable, .notRunning: false
        }
    }

    /// What the toggle shows: on only when the agent is switched on and usable (while its state is still being asked,
    /// the stored switch), so a switched-on agent without its key shows off with the status saying what is missing.
    public var isEnabled: Bool { isSwitchedOn && (isUsable || status == .checking) }

    /// The toggle is disabled until the agent is usable.
    public var canToggle: Bool { isUsable }
}

/// Whether Ollama answers on its address (`OllamaProbe`).
public enum OllamaReachability: Equatable, Sendable {
    case unknown
    case running
    case notRunning
}

/// Asks whether Ollama answers on an address. The app uses `live`; tests give their own answer, so that no request
/// leaves the test.
public struct OllamaProbe: Sendable {
    public let isRunning: @Sendable (URL) async -> Bool

    public init(isRunning: @escaping @Sendable (URL) async -> Bool) { self.isRunning = isRunning }

    /// Lists the local models (`GET /api/tags`) with a short timeout: nothing is generated, and only a loopback
    /// address is ever stored for Ollama (`ProviderCatalog.isValidOllamaEndpoint`).
    public static let live = OllamaProbe { base in
        var request = URLRequest(url: base.appendingPathComponent("api/tags"))
        request.timeoutInterval = 2
        guard let (_, response) = try? await URLSession.shared.data(for: request) else { return false }
        return (response as? HTTPURLResponse).map { (200..<300).contains($0.statusCode) } ?? false
    }

    /// The answer for a reachability, for a view that asked already.
    public func reachability(of base: URL) async -> OllamaReachability {
        await isRunning(base) ? .running : .notRunning
    }
}

public enum APIAgentRows {
    /// The rows in the fixed order Anthropic, OpenAI, Google Gemini, Ollama.
    /// - Parameters:
    ///   - keyState: the state of the key of a provider (`AgentSettingsModel.keyState(for:)`).
    ///   - ollama: whether Ollama answers (`OllamaProbe`).
    ///   - model: the model a provider uses (`AgentSettingsModel.model(for:vault:)`).
    public static func rows(
        settings: AgentSettings, keyState: (ProviderKind) -> APIKeyState, ollama: OllamaReachability,
        model: (ProviderKind) -> String
    ) -> [APIAgentRow] {
        ProviderChoice.allCases.map { choice in
            let kind = choice.kind
            let status: APIAgentRow.Status
            if !kind.requiresAPIKey {
                switch ollama {
                case .unknown: status = .checking
                case .running: status = .running
                case .notRunning: status = .notRunning
                }
            } else {
                switch keyState(kind) {
                case .unknown: status = .checking
                case .missing: status = .keyMissing
                case .stored: status = .keySaved(model: model(kind))
                case .unavailable: status = .keychainUnavailable
                }
            }
            return APIAgentRow(
                choice: choice, status: status, isSwitchedOn: settings.isAgentEnabled(AgentChoiceKey.api(choice)))
        }
    }
}

extension AgentSettingsModel {
    /// The rows of "Agents via API" for the settings of a vault.
    public func apiAgentRows(for vault: UUID?, ollama: OllamaReachability) -> [APIAgentRow] {
        APIAgentRows.rows(settings: settings(for: vault), keyState: keyState(for:), ollama: ollama) {
            model(for: $0, vault: vault)
        }
    }

    /// Switches the agent of a row on or off. It is switched on only while it is usable; switching off keeps its key
    /// and model, the panel only stops offering it.
    public func setAPIAgent(_ row: APIAgentRow, enabled: Bool, for vault: UUID? = nil) {
        guard !enabled || row.isUsable else { return }
        setAgent(AgentChoiceKey.api(row.choice), enabled: enabled, for: vault)
    }
}
