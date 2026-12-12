import Foundation
import IndexKit
import Testing
import VaultKit

@testable import MCPKit

/// Result of a tool call as the test sees it.
struct ToolResult {
    var isError: Bool
    var text: String
    var data: JSONValue?

    var items: [JSONValue] { data?["items"]?.arrayValue ?? [] }
    var paths: [String] { items.compactMap { $0["path"]?.stringValue } }
}

/// A copy of `Fixtures/SampleVault` in a temporary folder with its index and an MCP server over it.
final class Env: @unchecked Sendable {
    let base: URL
    let root: URL
    let vault: Vault
    let index: VaultIndex
    let server: MCPServer
    var configuration: NoteToolsConfiguration
    private var nextID = 1

    static var sampleVault: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/SampleVault", isDirectory: true)
    }

    /// - Parameter prepare: runs on the copy before the vault is opened and indexed.
    init(
        excluded: [String] = [], ignore: IgnoreRules? = nil, limits: MCPLimits = MCPLimits(),
        embedder: (any TextEmbedder)? = nil, extractor: (any AttachmentTextExtractor)? = nil,
        prepare: (URL) throws -> Void = { _ in }
    ) async throws {
        base = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath()
            .appendingPathComponent("mcpkit-\(UUID().uuidString)", isDirectory: true)
        root = base.appendingPathComponent("vault", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: Self.sampleVault, to: root)
        try prepare(root)
        vault = try Vault.open(at: root, ignore: ignore)
        index = try VaultIndex.open(vault: vault, directory: base.appendingPathComponent("index", isDirectory: true))
        _ = try await VaultIndexer(vault: vault, index: index).sync()
        if embedder != nil || extractor != nil {
            _ = try await IndexEnricher(vault: vault, index: index, embedder: embedder, extractor: extractor).run()
        }
        configuration = NoteToolsConfiguration(vault: vault, index: index, excludedFolders: excluded)
        configuration.embedder = embedder
        server = MCPServer(
            info: MCPServerInfo(name: "test", version: "0"), tools: readOnlyNoteTools(configuration), limits: limits)
    }

    deinit { try? FileManager.default.removeItem(at: base) }

    static let modernMeta: JSONValue = [
        "io.modelcontextprotocol/protocolVersion": "2026-07-28",
        "io.modelcontextprotocol/clientCapabilities": [:],
    ]

    /// Sends a modern (stateless) request and returns the parsed response.
    func request(_ method: String, _ params: [String: JSONValue] = [:]) async -> JSONValue? {
        await send(method, params, meta: Self.modernMeta)
    }

    func send(_ method: String, _ params: [String: JSONValue], meta: JSONValue?) async -> JSONValue? {
        var params = params
        if let meta { params["_meta"] = meta }
        let id = nextID
        nextID += 1
        let line: JSONValue = ["jsonrpc": "2.0", "id": .int(id), "method": .string(method), "params": .object(params)]
        guard let data = await server.handle(line: line.serialized()) else { return nil }
        return JSONValue.parse(data)
    }

    func call(_ tool: String, _ arguments: [String: JSONValue] = [:]) async -> ToolResult {
        let response = await request("tools/call", ["name": .string(tool), "arguments": .object(arguments)])
        let result = response?["result"]
        let text = result?["content"]?.arrayValue?.first?["text"]?.stringValue ?? ""
        return ToolResult(
            isError: result?["isError"]?.boolValue ?? true, text: text, data: result?["structuredContent"])
    }

    func write(_ path: String, _ text: String) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    func sync() async throws {
        _ = try await VaultIndexer(vault: vault, index: index).sync()
    }
}

/// A server with one stub tool for the protocol tests.
func stubServer(
    limits: MCPLimits = MCPLimits(), handler: @escaping MCPTool.Handler = { _ in ToolOutput(["ok": true]) }
) -> MCPServer {
    let tool = MCPTool(
        name: "stub", title: "Stub", description: "A test tool.",
        inputSchema: objectSchema(["n": ["type": "integer"]]), handler: handler)
    return MCPServer(info: MCPServerInfo(name: "stub", version: "1"), tools: [tool], limits: limits)
}

func line(_ object: JSONValue) -> Data { object.serialized() }

func parse(_ data: Data?) -> JSONValue? { data.flatMap { JSONValue.parse($0) } }

/// A tiny embedder for the tests: words of one topic (by prefix) add to the same component, other words to
/// components of their own.
struct TopicEmbedder: TextEmbedder {
    let modelID = "topics.1"
    let dimension = 16
    private static let topics = [["kol", "bicykl", "retez", "brzd", "servis", "oprav"], ["zahrad", "rajc", "zaliv"]]

    func embed(_ text: String) throws -> [Float] {
        var vector = [Float](repeating: 0, count: dimension)
        let folded = text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
        for word in folded.split(whereSeparator: { !$0.isLetter && !$0.isNumber }) {
            if let topic = Self.topics.firstIndex(where: { $0.contains { word.hasPrefix($0) } }) {
                vector[topic] += 1
            } else {
                vector[2 + word.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) % 1_000_003 } % 14] += 0.3
            }
        }
        let length = vector.reduce(0) { $0 + $1 * $1 }.squareRoot()
        guard length > 0 else { throw EmbeddingError("no words") }
        return vector.map { $0 / length }
    }
}

/// Reads the text of attachments from a table instead of Vision: file name to text.
struct TableExtractor: AttachmentTextExtractor {
    var texts: [String: String]

    func extractText(from url: URL, kind: String, control: ExtractionControl) throws -> ExtractedText? {
        texts[url.lastPathComponent].map { ExtractedText(source: "ocr", text: $0) }
    }
}
