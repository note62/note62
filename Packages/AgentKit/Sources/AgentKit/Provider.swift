import Foundation

// The provider-neutral model of a conversation. A provider (Claude today, OpenAI, Gemini or Ollama later)
// translates it to its own wire format; the agent loop only knows these types.

public enum MessageRole: String, Sendable, Hashable, Codable {
    case user
    case assistant
}

public enum ContentBlock: Sendable, Hashable {
    case text(String)
    case toolUse(id: String, name: String, input: JSONValue)
    case toolResult(toolUseID: String, content: String, isError: Bool)
    /// An image of the user's message (PNG, JPEG, GIF or WebP). Only a provider that takes them gets it
    /// (`AgentProvider.acceptsBinaryAttachments`).
    case image(mimeType: String, data: Data)
    /// A PDF of the user's message, with the name of the file.
    case document(name: String, mimeType: String, data: Data)

    /// The characters this block adds to the context (an estimate of its size).
    var size: Int {
        switch self {
        case .image: 6_000
        case .document(_, _, let data): max(6_000, data.count / 16)
        case .text(let text): text.count
        case .toolUse(_, let name, let input): name.count + input.text.count
        case .toolResult(_, let content, _): content.count
        }
    }
}

/// A tool call of the model.
public struct ToolCall: Sendable, Hashable {
    public var id: String
    public var name: String
    public var input: JSONValue
}

public struct AgentMessage: Sendable, Hashable {
    public var role: MessageRole
    public var content: [ContentBlock]

    public init(role: MessageRole, content: [ContentBlock]) {
        self.role = role
        self.content = content
    }

    public init(role: MessageRole, text: String) {
        self.init(role: role, content: [.text(text)])
    }

    /// The text blocks joined together.
    public var text: String {
        content.compactMap { if case .text(let text) = $0 { text } else { nil } }.joined()
    }

    public var toolUses: [ToolCall] {
        content.compactMap {
            if case .toolUse(let id, let name, let input) = $0 {
                ToolCall(id: id, name: name, input: input)
            } else {
                nil
            }
        }
    }

    var size: Int { content.reduce(0) { $0 + $1.size } }
}

/// A tool as the model sees it. `inputSchema` is a JSON Schema object.
public struct ToolSpec: Sendable, Hashable {
    public var name: String
    public var description: String
    public var inputSchema: JSONValue

    public init(name: String, description: String, inputSchema: JSONValue) {
        self.name = name
        self.description = description
        self.inputSchema = inputSchema
    }
}

public enum StopReason: Sendable, Hashable {
    case endTurn
    case maxTokens
    case stopSequence
    case toolUse
    /// The server paused a long turn; send the conversation back to continue it.
    case pauseTurn
    case refusal
    case other(String)

    init(wire: String) {
        switch wire {
        case "end_turn": self = .endTurn
        case "max_tokens": self = .maxTokens
        case "stop_sequence": self = .stopSequence
        case "tool_use": self = .toolUse
        case "pause_turn": self = .pauseTurn
        case "refusal": self = .refusal
        default: self = .other(wire)
        }
    }
}

/// Tokens of a request (or, summed up, of a conversation).
public struct TokenUsage: Sendable, Hashable, Codable {
    public var inputTokens = 0
    public var outputTokens = 0
    public var cacheCreationInputTokens = 0
    public var cacheReadInputTokens = 0

    public init(
        inputTokens: Int = 0, outputTokens: Int = 0, cacheCreationInputTokens: Int = 0, cacheReadInputTokens: Int = 0
    ) {
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.cacheCreationInputTokens = cacheCreationInputTokens
        self.cacheReadInputTokens = cacheReadInputTokens
    }

    public var totalTokens: Int {
        inputTokens + outputTokens + cacheCreationInputTokens + cacheReadInputTokens
    }

    public static func += (lhs: inout TokenUsage, rhs: TokenUsage) {
        lhs.inputTokens += rhs.inputTokens
        lhs.outputTokens += rhs.outputTokens
        lhs.cacheCreationInputTokens += rhs.cacheCreationInputTokens
        lhs.cacheReadInputTokens += rhs.cacheReadInputTokens
    }
}

public struct ProviderRequest: Sendable {
    public var system: String
    public var messages: [AgentMessage]
    public var tools: [ToolSpec]
    public var maxOutputTokens: Int

    public init(system: String, messages: [AgentMessage], tools: [ToolSpec], maxOutputTokens: Int) {
        self.system = system
        self.messages = messages
        self.tools = tools
        self.maxOutputTokens = maxOutputTokens
    }
}

/// The whole answer of one request.
public struct ProviderResponse: Sendable, Hashable {
    public var message: AgentMessage
    public var stopReason: StopReason
    public var usage: TokenUsage
    /// The rate limits the API reported with the answer (empty when it does not say).
    public var quota: AgentQuotaUpdate

    public init(
        message: AgentMessage, stopReason: StopReason, usage: TokenUsage,
        quota: AgentQuotaUpdate = AgentQuotaUpdate()
    ) {
        self.message = message
        self.stopReason = stopReason
        self.usage = usage
        self.quota = quota
    }
}

public enum ProviderEvent: Sendable, Hashable {
    case textDelta(String)
    /// The model started a tool call (its arguments follow in `completed`).
    case toolUseStarted(id: String, name: String)
    /// Always the last event of a successful stream.
    case completed(ProviderResponse)
}

/// A model provider. It streams one answer to one request and does not know about tools beyond the specs.
public protocol AgentProvider: Sendable {
    /// Stable identifier of the provider ("anthropic"), for settings and history.
    var id: String { get }

    /// Streams the answer. The stream finishes with `.completed`, or throws. Cancelling the consumer cancels the
    /// request.
    func respond(to request: ProviderRequest) -> AsyncThrowingStream<ProviderEvent, any Error>

    /// Whether the provider takes images and PDF files in a message (`ContentBlock.image` and `.document`). One that
    /// does not gets text files only: a message with other attachments is refused before it is sent.
    var acceptsBinaryAttachments: Bool { get }
}

extension AgentProvider {
    public var acceptsBinaryAttachments: Bool { false }
}
