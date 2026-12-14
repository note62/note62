import Foundation
import MCPKit

/// The messages between the client and the agent (docs/08, the protocol): the server passes them on and looks at only
/// what it has to. What the client sends to the agent is parsed and written again as one line (a message of the
/// client may hold newlines between its tokens, and stdio framing is one message per line); `cwd` of a new session is
/// always the folder of the working copy and the client cannot start MCP servers (a command on the server) through the
/// agent. What the agent says is passed on as it is, except that a response to `session/prompt` is noticed: that is the
/// end of a turn.
final class ACPRelay: @unchecked Sendable {
    enum Outcome: Equatable {
        case forward(String)
        /// Not a message the server passes on; the text is the reason for the close (no content of the message).
        case reject(String)
    }

    private let lock = NSLock()
    private let workspace: String
    private var prompts: Set<String> = []

    /// The methods that carry a working directory and what the agent may be told about other folders and servers.
    private static let sessionMethods: Set<String> = ["session/new", "session/load", "session/resume", "session/fork"]
    /// Parsing a response is worth it only for a small message; the response to a prompt is a few hundred bytes.
    static let largestResponse = 256 * 1024

    init(workspace: String) {
        self.workspace = workspace
    }

    /// A message of the client for the agent.
    func toAgent(_ text: String) -> Outcome {
        guard let value = JSONValue.parse(Data(text.utf8)), var message = value.objectValue else {
            return .reject("a message must be a JSON object")
        }
        // The first message was `configure`; a second one is not for the agent, and neither is any other event.
        if message["event"] != nil { return .reject("unexpected event") }
        if let method = message["method"]?.stringValue {
            if Self.sessionMethods.contains(method) {
                var params = message["params"]?.objectValue ?? [:]
                params["cwd"] = .string(workspace)
                params["mcpServers"] = .array([])
                params["additionalDirectories"] = nil
                message["params"] = .object(params)
            }
            if method == "session/prompt", let key = Self.key(message["id"]) {
                lock.withLock { _ = prompts.insert(key) }
            }
        }
        return .forward(JSONValue.object(message).serializedString())
    }

    /// True when the line of the agent is the response that ends a turn (to a `session/prompt` of the client).
    func endsTurn(_ line: Data) -> Bool {
        guard line.count <= Self.largestResponse, lock.withLock({ !prompts.isEmpty }),
            let message = JSONValue.parse(line)?.objectValue, message["method"] == nil,
            let key = Self.key(message["id"])
        else { return false }
        return lock.withLock { prompts.remove(key) != nil }
    }

    /// The answer to a `session/request_permission` of the agent that the server gives itself under full access: the
    /// option that allows (`allow_always` first, else `allow_once`), as the client does for a local agent (docs/08,
    /// "Zápis mimo Note62"). Nil for every other message and for a request that offers no allowing option (or is too
    /// large to look at): that one goes to the client, whose person decides; it is never answered against what the
    /// agent offered.
    func allowance(for line: Data) -> String? {
        // Only a quick look before parsing: the part of the name without `/`, which a serializer may write as `\/`.
        let method = Data("request_permission".utf8)
        guard line.count <= Self.largestRequest, line.range(of: method) != nil,
            let message = JSONValue.parse(line)?.objectValue, message["method"]?.stringValue == Self.permissionMethod,
            let id = message["id"], Self.key(id) != nil,
            let options = message["params"]?["options"]?.arrayValue
        else { return nil }
        func option(_ kind: String) -> String? {
            options.first { $0["kind"]?.stringValue == kind }?["optionId"]?.stringValue
        }
        guard let chosen = option("allow_always") ?? option("allow_once") else { return nil }
        let answer: JSONValue = .object([
            "jsonrpc": "2.0", "id": id,
            "result": .object(["outcome": .object(["outcome": "selected", "optionId": .string(chosen)])]),
        ])
        return answer.serializedString()
    }

    private static let permissionMethod = "session/request_permission"
    /// A request is worth parsing up to this size (a tool call that carries a diff can be long); a larger one goes to the
    /// person.
    static let largestRequest = 1_048_576

    private static func key(_ id: JSONValue?) -> String? {
        switch id {
        case .int(let number)?: "i\(number)"
        case .string(let text)?: "s\(text)"
        default: nil
        }
    }
}
