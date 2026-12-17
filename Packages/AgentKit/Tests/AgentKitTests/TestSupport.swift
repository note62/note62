import Foundation
import IndexKit
import Testing
import VaultKit

@testable import AgentKit

struct ToolRun {
    var text: String
    var isError: Bool
    var proposal: EditProposal?
}

/// A vault in a temporary folder with its index and the tools over it.
final class Env: @unchecked Sendable {
    let base: URL
    let root: URL
    let vault: Vault
    let index: VaultIndex
    let proposals: ProposalStore
    let configuration: VaultToolsConfiguration

    /// - Parameter files: path to text, written before the vault is opened and indexed.
    init(files: [String: String] = [:], excluded: [String] = [], ignore: IgnoreRules? = nil) async throws {
        base = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath()
            .appendingPathComponent("agentkit-\(UUID().uuidString)", isDirectory: true)
        root = base.appendingPathComponent("vault", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for (path, text) in files { try Self.write(root, path, text) }
        vault = try Vault.open(at: root, ignore: ignore)
        index = try VaultIndex.open(vault: vault, directory: base.appendingPathComponent("index", isDirectory: true))
        _ = try await VaultIndexer(vault: vault, index: index).sync()
        proposals = ProposalStore(vault: vault, excludedFolders: excluded)
        configuration = VaultToolsConfiguration(
            vault: vault, index: index, proposals: proposals, excludedFolders: excluded)
    }

    deinit { try? FileManager.default.removeItem(at: base) }

    static func write(_ root: URL, _ path: String, _ text: String) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    func write(_ path: String, _ text: String) throws {
        try Self.write(root, path, text)
    }

    func read(_ path: String) throws -> String {
        try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    func exists(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path)
    }

    var tools: [AgentTool] { vaultTools(configuration) }

    func tool(_ name: String) -> AgentTool {
        tools.first { $0.spec.name == name }!
    }

    /// Runs a tool and returns its text, or the error message of a `ToolError`.
    func call(_ name: String, _ input: JSONValue) async -> ToolRun {
        do {
            let output = try await tool(name).run(input)
            return ToolRun(text: output.text, isError: false, proposal: output.proposal)
        } catch let error as ToolError {
            return ToolRun(text: error.message, isError: true, proposal: nil)
        } catch {
            return ToolRun(text: "\(error)", isError: true, proposal: nil)
        }
    }

    /// A proposal that waits for approval, as a person's quick action makes it (the tools of the agent write at once).
    /// `propose_edit` takes `path`, `old_text`, `new_text`, `summary`; `create_note` takes `path`, `content`, `summary`.
    func pendingProposal(_ name: String, _ input: JSONValue) async -> ToolRun {
        let path = input["path"]?.stringValue ?? ""
        let summary = input["summary"]?.stringValue ?? ""
        if name == "create_note" {
            let content = NoteText.normalized(input["content"]?.stringValue ?? "")
            let proposal = await proposals.add(kind: .create, path: path, summary: summary, base: "", proposed: content)
            return ToolRun(text: "", isError: false, proposal: proposal)
        }
        guard let base = try? await proposals.currentText(of: path),
            let old = input["old_text"]?.stringValue, let range = base.range(of: old)
        else { return ToolRun(text: "not found", isError: true, proposal: nil) }
        var proposed = base
        proposed.replaceSubrange(range, with: input["new_text"]?.stringValue ?? "")
        let proposal = await proposals.add(
            kind: .edit, path: path, summary: summary, base: base, proposed: NoteText.normalized(proposed))
        return ToolRun(text: "", isError: false, proposal: proposal)
    }

    func session(provider: any AgentProvider, limits: AgentLimits = AgentLimits()) -> AgentSession {
        AgentSession(
            provider: provider, tools: tools, proposals: proposals, access: configuration.access, limits: limits)
    }
}

// MARK: - Mock HTTP

final class MockTransport: HTTPTransport, @unchecked Sendable {
    enum Step {
        case response(status: Int, headers: [String: String] = [:], chunks: [String])
        /// Sends the chunks and then waits until the request is cancelled.
        case hang(chunks: [String])
        case failure(any Error)
    }

    private let lock = NSLock()
    private var steps: [Step]
    private var recorded: [HTTPRequest] = []
    private var terminated = 0

    init(_ steps: [Step]) {
        self.steps = steps
    }

    var requests: [HTTPRequest] { lock.withLock { recorded } }
    /// How many response bodies were closed before they finished (the request was cancelled).
    var cancelledBodies: Int { lock.withLock { terminated } }

    func send(_ request: HTTPRequest) async throws -> (
        head: HTTPResponseHead, body: AsyncThrowingStream<Data, any Error>
    ) {
        let step: Step = try lock.withLock {
            recorded.append(request)
            guard !steps.isEmpty else { throw AgentError.network("No more scripted responses.") }
            return steps.removeFirst()
        }
        switch step {
        case .failure(let error):
            throw error
        case .response(let status, let headers, let chunks):
            let (stream, continuation) = AsyncThrowingStream<Data, any Error>.makeStream()
            for chunk in chunks { continuation.yield(Data(chunk.utf8)) }
            continuation.finish()
            return (HTTPResponseHead(statusCode: status, headers: headers), stream)
        case .hang(let chunks):
            let (stream, continuation) = AsyncThrowingStream<Data, any Error>.makeStream()
            for chunk in chunks { continuation.yield(Data(chunk.utf8)) }
            continuation.onTermination = { [self] reason in
                if case .cancelled = reason { lock.withLock { terminated += 1 } }
            }
            return (HTTPResponseHead(statusCode: 200), stream)
        }
    }
}

// MARK: - Claude stream builders

enum Stream {
    static func event(_ name: String, _ json: String) -> String {
        "event: \(name)\ndata: \(json)\n\n"
    }

    static func start(input: Int = 10, cacheRead: Int = 0) -> String {
        event(
            "message_start",
            #"{"type":"message_start","message":{"id":"msg_1","type":"message","role":"assistant","content":[],"#
                + #""model":"m","stop_reason":null,"usage":{"input_tokens":\#(input),"output_tokens":1,"#
                + #""cache_read_input_tokens":\#(cacheRead)}}}"#)
    }

    static func end(stop: String, output: Int) -> String {
        event(
            "message_delta",
            #"{"type":"message_delta","delta":{"stop_reason":"\#(stop)","stop_sequence":null},"#
                + #""usage":{"output_tokens":\#(output)}}"#)
            + event("message_stop", #"{"type":"message_stop"}"#)
    }

    /// A complete message with text blocks (one delta per piece).
    static func text(_ pieces: [String], stop: String = "end_turn", input: Int = 10, output: Int = 5) -> [String] {
        var parts = [start(input: input), event("ping", #"{"type":"ping"}"#)]
        parts.append(
            event(
                "content_block_start",
                #"{"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}"#))
        for piece in pieces {
            let escaped = JSONValue.string(piece).text
            parts.append(
                event(
                    "content_block_delta",
                    #"{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":\#(escaped)}}"#))
        }
        parts.append(event("content_block_stop", #"{"type":"content_block_stop","index":0}"#))
        parts.append(end(stop: stop, output: output))
        return parts
    }

    /// A message with optional text and one tool call whose arguments arrive in pieces.
    static func toolUse(
        id: String, name: String, json: [String], text: String? = nil, input: Int = 20, output: Int = 8
    ) -> [String] {
        var parts = [start(input: input)]
        var index = 0
        if let text {
            parts.append(
                event(
                    "content_block_start",
                    #"{"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}"#))
            parts.append(
                event(
                    "content_block_delta",
                    #"{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":\#(JSONValue.string(text).text)}}"#
                ))
            parts.append(event("content_block_stop", #"{"type":"content_block_stop","index":0}"#))
            index = 1
        }
        parts.append(
            event(
                "content_block_start",
                #"{"type":"content_block_start","index":\#(index),"content_block":{"type":"tool_use","id":"\#(id)","#
                    + #""name":"\#(name)","input":{}}}"#))
        for piece in json {
            parts.append(
                event(
                    "content_block_delta",
                    #"{"type":"content_block_delta","index":\#(index),"delta":{"type":"input_json_delta","#
                        + #""partial_json":\#(JSONValue.string(piece).text)}}"#))
        }
        parts.append(event("content_block_stop", #"{"type":"content_block_stop","index":\#(index)}"#))
        parts.append(end(stop: "tool_use", output: output))
        return parts
    }

    static func errorBody(_ type: String, _ message: String) -> String {
        #"{"type":"error","error":{"type":"\#(type)","message":"\#(message)"}}"#
    }
}

func collect(_ stream: AsyncThrowingStream<ProviderEvent, any Error>) async throws -> [ProviderEvent] {
    var events: [ProviderEvent] = []
    for try await event in stream { events.append(event) }
    return events
}

func collect(_ stream: AsyncThrowingStream<AgentEvent, any Error>) async throws -> [AgentEvent] {
    var events: [AgentEvent] = []
    for try await event in stream { events.append(event) }
    return events
}

/// Records the pauses the retry logic asked for, without waiting.
final class Sleeps: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [TimeInterval] = []
    var all: [TimeInterval] { lock.withLock { values } }
    func record(_ seconds: TimeInterval) { lock.withLock { values.append(seconds) } }
}

let testKey = "sk-ant-test-0123456789"

func claude(
    _ transport: MockTransport, sleeps: Sleeps = Sleeps(), retry: RetryPolicy = RetryPolicy(),
    key: String? = testKey, model: String = "claude-test-model"
) -> ClaudeProvider {
    ClaudeProvider(
        configuration: ClaudeConfiguration(model: model, retry: retry),
        secrets: InMemorySecretStore(key.map { ["anthropic-api-key": $0] } ?? [:]), transport: transport,
        sleep: { sleeps.record($0) })
}

/// A provider that plays back prepared responses (for the tests of the loop that do not need HTTP).
final class ScriptedProvider: AgentProvider, @unchecked Sendable {
    let id = "scripted"
    let acceptsBinaryAttachments: Bool
    private let lock = NSLock()
    private var responses: [ProviderResponse]
    private var recorded: [ProviderRequest] = []

    init(_ responses: [ProviderResponse], acceptsBinaryAttachments: Bool = false) {
        self.acceptsBinaryAttachments = acceptsBinaryAttachments
        self.responses = responses
    }

    var requests: [ProviderRequest] { lock.withLock { recorded } }

    func respond(to request: ProviderRequest) -> AsyncThrowingStream<ProviderEvent, any Error> {
        let response: ProviderResponse? = lock.withLock {
            recorded.append(request)
            return responses.isEmpty ? nil : responses.removeFirst()
        }
        return AsyncThrowingStream { continuation in
            guard let response else {
                continuation.finish(throwing: AgentError.network("No more responses."))
                return
            }
            if !response.message.text.isEmpty { continuation.yield(.textDelta(response.message.text)) }
            continuation.yield(.completed(response))
            continuation.finish()
        }
    }

    static func reply(_ text: String, usage: TokenUsage = .init(inputTokens: 10, outputTokens: 5)) -> ProviderResponse {
        ProviderResponse(message: AgentMessage(role: .assistant, text: text), stopReason: .endTurn, usage: usage)
    }

    static func call(_ name: String, _ input: JSONValue, id: String = "toolu_1") -> ProviderResponse {
        ProviderResponse(
            message: AgentMessage(role: .assistant, content: [.toolUse(id: id, name: name, input: input)]),
            stopReason: .toolUse, usage: TokenUsage(inputTokens: 10, outputTokens: 5))
    }
}
