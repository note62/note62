import Foundation

/// Errors of the agent. Messages never contain the API key.
public enum AgentError: Error, Equatable, Sendable, CustomStringConvertible {
    /// No API key is stored (or it is not usable as a header value).
    case missingAPIKey
    /// The API answered with an error status or an `error` event.
    case api(status: Int, type: String, message: String, retryAfter: TimeInterval?)
    /// The connection failed (no usable response).
    case network(String)
    /// The response did not follow the protocol.
    case malformedResponse(String)
    /// The run was cancelled.
    case cancelled
    /// The conversation and the context are larger than `AgentLimits.maxContextCharacters`.
    case contextTooLarge(characters: Int, limit: Int)
    /// The model asked for tools after `AgentLimits.maxToolRounds` rounds.
    case toolRoundLimit(Int)
    /// Another turn of the same session is still running.
    case turnInProgress
    /// The base URL is not HTTPS (and not a loopback address), so the key would travel in the clear.
    case insecureEndpoint
    /// The secret store failed.
    case secretStore(String)
    /// An attachment cannot go to this agent (a limit, a protected file, a type the provider does not take).
    case attachment(AgentAttachmentProblem)

    public var description: String {
        switch self {
        case .attachment(let problem): problem.description
        case .missingAPIKey: "No API key is configured."
        case .api(let status, let type, let message, _): "API error \(status) (\(type)): \(message)"
        case .network(let message): "Network error: \(message)"
        case .malformedResponse(let message): "Unexpected response: \(message)"
        case .cancelled: "Cancelled."
        case .contextTooLarge(let characters, let limit):
            "The context is too large (\(characters) > \(limit) characters)."
        case .toolRoundLimit(let rounds): "The agent used more than \(rounds) rounds of tools."
        case .turnInProgress: "The previous request is still running."
        case .insecureEndpoint: "The endpoint must use HTTPS."
        case .secretStore(let message): "Secret store error: \(message)"
        }
    }

    /// Worth another attempt after a pause: rate limit, overload, server errors and connection failures.
    var isRetryable: Bool {
        switch self {
        case .api(let status, let type, _, _):
            status == 429 || status == 529 || (500...599).contains(status)
                || type == "overloaded_error" || type == "rate_limit_error" || type == "api_error"
        case .network: true
        default: false
        }
    }

    var retryAfter: TimeInterval? {
        if case .api(_, _, _, let retryAfter) = self { return retryAfter }
        return nil
    }
}
