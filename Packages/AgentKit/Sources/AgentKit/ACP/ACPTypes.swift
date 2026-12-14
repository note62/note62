import Foundation

// The types of the Agent Client Protocol that the client shows to the application. They are parsed by hand from
// `JSONValue`, so an unknown variant or field of a newer agent never breaks a conversation: it becomes `.other`.
// Protocol version 1 (agentclientprotocol.com/protocol/v1).

public typealias ACPSessionID = String

/// The major version of ACP the client speaks.
public let acpProtocolVersion = 1

public enum ACPStopReason: Sendable, Hashable {
    case endTurn
    case maxTokens
    case maxTurnRequests
    case refusal
    case cancelled
    case other(String)

    init(wire: String) {
        switch wire {
        case "end_turn": self = .endTurn
        case "max_tokens": self = .maxTokens
        case "max_turn_requests": self = .maxTurnRequests
        case "refusal": self = .refusal
        case "cancelled": self = .cancelled
        default: self = .other(wire)
        }
    }
}

public struct ACPAgentInfo: Sendable, Equatable {
    public var name: String
    public var title: String?
    public var version: String?
}

public struct ACPAgentCapabilities: Sendable, Equatable {
    public var loadSession = false
    public var promptImage = false
    public var promptAudio = false
    public var promptEmbeddedContext = false
    public var mcpHTTP = false
    public var mcpSSE = false

    init(_ value: JSONValue?) {
        loadSession = value?["loadSession"]?.boolValue ?? false
        let prompt = value?["promptCapabilities"]
        promptImage = prompt?["image"]?.boolValue ?? false
        promptAudio = prompt?["audio"]?.boolValue ?? false
        promptEmbeddedContext = prompt?["embeddedContext"]?.boolValue ?? false
        let mcp = value?["mcpCapabilities"]
        mcpHTTP = mcp?["http"]?.boolValue ?? false
        mcpSSE = mcp?["sse"]?.boolValue ?? false
    }

    public init() {}
}

/// The result of `initialize`.
public struct ACPInitializeResult: Sendable, Equatable {
    public var protocolVersion: Int
    public var agentInfo: ACPAgentInfo?
    public var capabilities: ACPAgentCapabilities
    /// Ids of the authentication methods the agent offers (the client does not authenticate agents yet).
    public var authMethodIDs: [String]
}

// MARK: - MCP servers (session/new)

/// An MCP server the agent is asked to connect to (docs/08, "MCP server Note62").
public enum ACPMCPServer: Sendable, Equatable {
    case stdio(name: String, command: String, args: [String] = [], env: [String: String] = [:])
    case http(name: String, url: String, headers: [String: String] = [:])
    /// Deprecated by MCP; only for agents that support nothing else.
    case sse(name: String, url: String, headers: [String: String] = [:])

    var json: JSONValue {
        func pairs(_ dictionary: [String: String]) -> JSONValue {
            .array(
                dictionary.sorted { $0.key < $1.key }.map {
                    .object(["name": .string($0.key), "value": .string($0.value)])
                })
        }
        switch self {
        case .stdio(let name, let command, let args, let env):
            return .object(
                [
                    "name": .string(name), "command": .string(command), "args": .array(args.map { .string($0) }),
                    "env": pairs(env),
                ])
        case .http(let name, let url, let headers):
            return .object(
                ["type": "http", "name": .string(name), "url": .string(url), "headers": pairs(headers)])
        case .sse(let name, let url, let headers):
            return .object(
                ["type": "sse", "name": .string(name), "url": .string(url), "headers": pairs(headers)])
        }
    }
}

// MARK: - Prompt

/// A block of the user's message (`session/prompt`). Text and resource links are supported by every agent.
public enum ACPPromptBlock: Sendable, Equatable {
    case text(String)
    /// A file the agent may read through `fs/read_text_file` (an absolute `file://` URI).
    case resourceLink(uri: String, name: String, mimeType: String? = nil)
    /// An image (`ImageContent`): base64 data and the MIME type. Only for an agent that announced
    /// `promptCapabilities.image`.
    case image(data: Data, mimeType: String)

    var json: JSONValue {
        switch self {
        case .text(let text):
            return .object(["type": "text", "text": .string(text)])
        case .resourceLink(let uri, let name, let mimeType):
            var object: [String: JSONValue] = ["type": "resource_link", "uri": .string(uri), "name": .string(name)]
            if let mimeType { object["mimeType"] = .string(mimeType) }
            return .object(object)
        case .image(let data, let mimeType):
            return .object([
                "type": "image", "data": .string(data.base64EncodedString()), "mimeType": .string(mimeType),
            ])
        }
    }
}

// MARK: - Session updates

/// A block of content in a message chunk.
public enum ACPContent: Sendable, Equatable {
    case text(String)
    /// Image, audio, resource or a type from a newer protocol version.
    case other(type: String)

    init(_ value: JSONValue?) {
        let type = value?["type"]?.stringValue ?? "unknown"
        if type == "text", let text = value?["text"]?.stringValue {
            self = .text(text)
        } else {
            self = .other(type: type)
        }
    }
}

public enum ACPToolKind: Sendable, Equatable {
    case read, edit, delete, move, search, execute, think, fetch, switchMode, other
    case unknown(String)

    init(wire: String) {
        switch wire {
        case "read": self = .read
        case "edit": self = .edit
        case "delete": self = .delete
        case "move": self = .move
        case "search": self = .search
        case "execute": self = .execute
        case "think": self = .think
        case "fetch": self = .fetch
        case "switch_mode": self = .switchMode
        case "other": self = .other
        default: self = .unknown(wire)
        }
    }
}

public enum ACPToolStatus: Sendable, Equatable {
    case pending, inProgress, completed, failed
    case unknown(String)

    init(wire: String) {
        switch wire {
        case "pending": self = .pending
        case "in_progress": self = .inProgress
        case "completed": self = .completed
        case "failed": self = .failed
        default: self = .unknown(wire)
        }
    }
}

public enum ACPToolContent: Sendable, Equatable {
    case text(String)
    case diff(path: String, oldText: String?, newText: String)
    case terminal(id: String)
    case other(type: String)

    init(_ value: JSONValue) {
        let type = value["type"]?.stringValue ?? "unknown"
        switch type {
        case "content":
            if case .text(let text) = ACPContent(value["content"]) {
                self = .text(text)
            } else {
                self = .other(type: "content")
            }
        case "diff":
            if let path = value["path"]?.stringValue, let newText = value["newText"]?.stringValue {
                self = .diff(path: path, oldText: value["oldText"]?.stringValue, newText: newText)
            } else {
                self = .other(type: "diff")
            }
        case "terminal":
            self = .terminal(id: value["terminalId"]?.stringValue ?? "")
        default:
            self = .other(type: type)
        }
    }
}

public struct ACPToolLocation: Sendable, Equatable {
    public var path: String
    public var line: Int?
}

/// A tool call of the agent, as reported by `tool_call` (all fields known) and `tool_call_update` (only the changed
/// fields are set; `nil` means "unchanged").
public struct ACPToolCall: Sendable, Equatable {
    public var id: String
    public var title: String?
    public var name: String?
    public var kind: ACPToolKind?
    public var status: ACPToolStatus?
    public var content: [ACPToolContent]?
    public var locations: [ACPToolLocation]?
    /// The arguments the agent called the tool with (`rawInput`); not part of every message.
    public var rawInput: JSONValue?
    /// What the tool returned (`rawOutput`), as the agent sent it; not part of every message.
    public var rawOutput: JSONValue?

    /// A call as the agent wrote it (the object `toolCall` of a request or the body of `tool_call`).
    public init?(json value: JSONValue) { self.init(Optional(value)) }

    init?(_ value: JSONValue?) {
        guard let id = value?["toolCallId"]?.stringValue else { return nil }
        self.id = id
        title = value?["title"]?.stringValue
        name = value?["name"]?.stringValue
        kind = value?["kind"]?.stringValue.map(ACPToolKind.init(wire:))
        status = value?["status"]?.stringValue.map(ACPToolStatus.init(wire:))
        content = value?["content"]?.arrayValue?.map(ACPToolContent.init)
        locations = value?["locations"]?.arrayValue?.compactMap {
            guard let path = $0["path"]?.stringValue else { return nil }
            return ACPToolLocation(path: path, line: $0["line"]?.intValue)
        }
        rawInput = value?["rawInput"]
        rawOutput = value?["rawOutput"]
    }
}

public struct ACPPlanEntry: Sendable, Equatable {
    public var content: String
    public var priority: String
    public var status: String
}

/// A `session/update` notification.
public enum ACPSessionUpdate: Sendable, Equatable {
    case userMessageChunk(ACPContent)
    case agentMessageChunk(ACPContent)
    case agentThoughtChunk(ACPContent)
    case toolCall(ACPToolCall)
    case toolCallUpdate(ACPToolCall)
    case plan([ACPPlanEntry])
    /// `config_option_update`: the whole list of the session options with their current values.
    case configOptions([ACPConfigOption])
    /// `usage_update`: the fill of the context window, the cost, and the window of a subscription when the agent
    /// sends it in `_meta`.
    case usage(AgentQuotaUpdate)
    /// Slash commands, modes and other updates the client does not use yet.
    case other(kind: String)

    init(_ value: JSONValue?) {
        let kind = value?["sessionUpdate"]?.stringValue ?? "unknown"
        switch kind {
        case "user_message_chunk": self = .userMessageChunk(ACPContent(value?["content"]))
        case "agent_message_chunk": self = .agentMessageChunk(ACPContent(value?["content"]))
        case "agent_thought_chunk": self = .agentThoughtChunk(ACPContent(value?["content"]))
        case "tool_call":
            if let call = ACPToolCall(value) { self = .toolCall(call) } else { self = .other(kind: kind) }
        case "tool_call_update":
            if let call = ACPToolCall(value) { self = .toolCallUpdate(call) } else { self = .other(kind: kind) }
        case "plan":
            let entries = (value?["entries"]?.arrayValue ?? []).map {
                ACPPlanEntry(
                    content: $0["content"]?.stringValue ?? "", priority: $0["priority"]?.stringValue ?? "medium",
                    status: $0["status"]?.stringValue ?? "pending")
            }
            self = .plan(entries)
        case "config_option_update":
            self = .configOptions(ACPConfigOption.list(value?["configOptions"]))
        case "usage_update": self = .usage(AgentQuotaUpdate(usageUpdate: value))
        default: self = .other(kind: kind)
        }
    }
}

// MARK: - Permissions

public enum ACPPermissionOptionKind: Sendable, Equatable {
    case allowOnce, allowAlways, rejectOnce, rejectAlways
    case unknown(String)

    init(wire: String) {
        switch wire {
        case "allow_once": self = .allowOnce
        case "allow_always": self = .allowAlways
        case "reject_once": self = .rejectOnce
        case "reject_always": self = .rejectAlways
        default: self = .unknown(wire)
        }
    }
}

public struct ACPPermissionOption: Sendable, Equatable {
    public var id: String
    public var name: String
    public var kind: ACPPermissionOptionKind

    public init(id: String, name: String, kind: ACPPermissionOptionKind) {
        self.id = id
        self.name = name
        self.kind = kind
    }
}

/// `session/request_permission`: the agent asks before it does something. `toolCall` is Agent-authored text, show
/// it as such.
public struct ACPPermissionRequest: Sendable, Equatable {
    public var sessionID: ACPSessionID
    public var toolCall: ACPToolCall
    public var options: [ACPPermissionOption]

    public init(sessionID: ACPSessionID, toolCall: ACPToolCall, options: [ACPPermissionOption]) {
        self.sessionID = sessionID
        self.toolCall = toolCall
        self.options = options
    }
}

public enum ACPPermissionDecision: Sendable, Equatable {
    /// The user chose one of the offered options.
    case selected(optionID: String)
    /// The user closed the question, or the turn was cancelled. The agent must not treat it as approval.
    case cancelled
}

/// The application's answer to permission requests (a card with the options the agent offered).
public protocol ACPPermissionHandler: Sendable {
    /// Waits for the user. The task is cancelled when the turn is cancelled or the agent disconnects; the result of
    /// a cancelled call is ignored.
    func decide(_ request: ACPPermissionRequest) async -> ACPPermissionDecision
}

/// Rejects everything. For tests, and for a client nobody is attending.
public struct ACPDenyingPermissionHandler: ACPPermissionHandler {
    public init() {}
    public func decide(_ request: ACPPermissionRequest) async -> ACPPermissionDecision { .cancelled }
}

// MARK: - Events

/// A change in the vault that did not come through ACP (see `ACPClient.vaultDidChange`).
public struct ACPExternalChange: Sendable, Equatable {
    /// Vault-relative paths of notes or folders that changed.
    public var paths: [String]
    /// The watcher lost events: compare the whole vault.
    public var needsRescan: Bool
}

/// What the application watches (`ACPClient.events`).
public enum ACPEvent: Sendable {
    case update(sessionID: ACPSessionID, ACPSessionUpdate)
    /// Limits an agent reported outside of `usage_update` (a window of a subscription in the `_meta` of another
    /// update or of the notification).
    case quota(sessionID: ACPSessionID, AgentQuotaUpdate)
    /// The agent wants to write a file. `proposal` is pending; approving or rejecting it in the `ProposalStore`
    /// answers the agent's request.
    case proposalCreated(sessionID: ACPSessionID, EditProposal)
    /// The vault changed while a turn was running, and not because of an approved proposal: the agent probably wrote
    /// with its own tools (docs/08, "Riziko").
    case externalChange(ACPExternalChange)
    /// The turn is over: these are the notes the agent changed with its own tools, each with the text before and after
    /// (`ACPClient.revert(path:)` undoes one). Comes before `turnEnded`, and only when there is something to tell.
    case changesSettled([ACPFileChange])
    /// The turn is over, but the vault could not be compared with the state before it: the agent may have changed notes.
    case changesUnknown
    /// The agent left the mode the client had put it in (`current_mode_update`); `restored` says whether the client put
    /// it back.
    case modeLeft(mode: String, restored: Bool)
    /// The agent asked for permission again and again (more often than `ACPClientConfiguration.permissionRequestLimit`
    /// allows), so the turn was cancelled (`session/cancel`).
    case requestsThrottled(sessionID: ACPSessionID)
    /// The agent kept leaving the mode, so the turn was cancelled (`session/cancel`).
    case modeLoopStopped
    /// The agent read this note (vault-relative path) through `fs/read_text_file`: its text is in the conversation.
    case noteRead(sessionID: ACPSessionID, path: String)
    /// `prompt` is about to return: every update of the turn is in the stream before this event.
    case turnEnded(sessionID: ACPSessionID, ACPStopReason)
    /// Something the client ignored or could not parse. For logs, not for the user.
    case diagnostic(String)
    /// The agent is gone. Always the last event.
    case disconnected(ACPError)
}

extension ACPMCPServer {
    /// The MCP servers a session may be given: the transports the agent announced (`session/new`, `session/load`).
    static func validate(_ servers: [ACPMCPServer], against capabilities: ACPAgentCapabilities) throws {
        for server in servers {
            switch server {
            case .stdio: break
            case .http where capabilities.mcpHTTP: break
            case .sse where capabilities.mcpSSE: break
            case .http: throw ACPError.unsupported("MCP over HTTP")
            case .sse: throw ACPError.unsupported("MCP over SSE")
            }
        }
    }
}
