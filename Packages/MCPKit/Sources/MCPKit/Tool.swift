import Foundation

/// A failure of a tool the caller can act on (bad argument, note not found, locked note). It becomes a tool
/// result with `isError: true` so the model can correct itself; protocol problems are ``RPCError``s instead.
public struct ToolError: Error, Sendable, Hashable {
    public var message: String

    public init(_ message: String) {
        self.message = message
    }
}

/// The arguments of a `tools/call`, with typed access that reports mistakes as ``ToolError``.
public struct ToolArguments: Sendable {
    public let values: [String: JSONValue]

    public init(_ values: [String: JSONValue] = [:]) {
        self.values = values
    }

    /// Rejects arguments the schema does not declare (the schemas have `additionalProperties: false`).
    func requireOnly(_ allowed: Set<String>) throws {
        let extra = Set(values.keys).subtracting(allowed).sorted()
        if !extra.isEmpty { throw ToolError("Unknown argument: \(extra.joined(separator: ", "))") }
    }

    public func string(_ key: String) throws -> String? {
        guard let value = values[key], value != .null else { return nil }
        guard let text = value.stringValue else { throw ToolError("Argument '\(key)' must be a string.") }
        return text
    }

    public func requiredString(_ key: String) throws -> String {
        guard let text = try string(key) else { throw ToolError("Argument '\(key)' is required.") }
        return text
    }

    public func int(_ key: String, in range: ClosedRange<Int>? = nil) throws -> Int? {
        guard let value = values[key], value != .null else { return nil }
        guard let number = value.intValue else { throw ToolError("Argument '\(key)' must be an integer.") }
        if let range, !range.contains(number) {
            throw ToolError("Argument '\(key)' must be between \(range.lowerBound) and \(range.upperBound).")
        }
        return number
    }

    public func bool(_ key: String) throws -> Bool? {
        guard let value = values[key], value != .null else { return nil }
        guard let flag = value.boolValue else { throw ToolError("Argument '\(key)' must be a boolean.") }
        return flag
    }

    public func stringArray(_ key: String) throws -> [String]? {
        guard let value = values[key], value != .null else { return nil }
        guard let items = value.arrayValue, items.allSatisfy({ $0.stringValue != nil }) else {
            throw ToolError("Argument '\(key)' must be an array of strings.")
        }
        return items.compactMap(\.stringValue)
    }
}

/// What a tool returns: a JSON document. It is sent both as `structuredContent` and as serialized text, so
/// clients that only read `content` see it too.
public struct ToolOutput: Sendable {
    public var structured: JSONValue

    public init(_ structured: JSONValue) {
        self.structured = structured
    }
}

/// A tool the server offers.
public struct MCPTool: Sendable {
    public typealias Handler = @Sendable (ToolArguments) async throws -> ToolOutput

    public var name: String
    public var title: String
    public var description: String
    /// JSON Schema (2020-12) of the arguments.
    public var inputSchema: JSONValue
    /// True for tools that change nothing (all of the tools of this package).
    public var readOnly: Bool
    public var handler: Handler

    public init(
        name: String, title: String, description: String, inputSchema: JSONValue, readOnly: Bool = true,
        handler: @escaping Handler
    ) {
        self.name = name
        self.title = title
        self.description = description
        self.inputSchema = inputSchema
        self.readOnly = readOnly
        self.handler = handler
    }

    var listing: JSONValue {
        .object([
            "name": .string(name),
            "title": .string(title),
            "description": .string(description),
            "inputSchema": inputSchema,
            "annotations": .object([
                "readOnlyHint": .bool(readOnly),
                "destructiveHint": .bool(!readOnly),
                "idempotentHint": .bool(readOnly),
                "openWorldHint": .bool(false),
            ]),
        ])
    }
}
