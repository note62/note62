import Foundation
import Testing
import VaultKit

@testable import MCPKit

/// The tools as an interface for programs (docs/08, "Interface for programs"). When a test of the shape fails, a
/// client outside this repository reads the old one: a new field or argument is added here, for anything else
/// `MCPServerInfo.interfaceVersion` goes up as well.
@Suite(.timeLimit(.minutes(1)))
struct ToolInterfaceTests {
    @Test func theVersionOfTheInterfaceIsInTheServerInfo() async throws {
        #expect(MCPServerInfo.interfaceVersion == 1)
        let server = stubServer()
        let response = parse(
            await server.handle(
                line: line([
                    "jsonrpc": "2.0", "id": 1, "method": "tools/call",
                    "params": ["name": "stub", "arguments": [:], "_meta": Env.modernMeta],
                ])))
        #expect(
            response?["result"]?["_meta"]?["io.modelcontextprotocol/serverInfo"]
                == ["name": "stub", "version": "1", "interfaceVersion": 1])
    }

    @Test(arguments: Self.shapes)
    func theShapeOfAToolStays(_ shape: Shape) async throws {
        let env = try await OverviewEnv()
        let listing = try env.tool(shape.tool).listing
        #expect(Self.describe(try #require(listing["inputSchema"])) == shape.input)
        #expect(Self.describe(try #require(listing["outputSchema"])) == shape.output)
    }

    struct Shape: Sendable, CustomTestStringConvertible {
        var tool: String
        var input: [String]
        var output: [String]
        var testDescription: String { tool }
    }

    /// Sorted; `*` marks what is always there.
    static let shapes = [
        Shape(
            tool: "search_notes",
            input: ["cursor string", "folder string", "limit integer", "mode fulltext|semantic", "query* string"],
            output: [
                "items* array", "items[].attachment string", "items[].line integer", "items[].link string",
                "items[].modified* string", "items[].path* string", "items[].snippet* string",
                "items[].title* string", "nextCursor string",
            ]),
        Shape(
            tool: "read_note",
            input: [
                "end_line integer", "heading string", "max_characters integer", "path* string",
                "start_character integer", "start_line integer",
            ],
            output: [
                "endLine* integer", "heading string", "lastLineCut boolean", "link string",
                "nextStartCharacter integer", "nextStartLine integer", "path* string", "startCharacter integer",
                "startLine* integer", "text* string", "title* string", "totalLines* integer", "truncated* boolean",
                "version* string",
            ]),
        Shape(
            tool: "list_recent_notes", input: ["limit integer"],
            output: [
                "items* array", "items[].link string", "items[].modified* string", "items[].name* string",
                "items[].path* string", "items[].title* string",
            ]),
        Shape(
            tool: "list_favorites", input: ["cursor string", "limit integer"],
            output: [
                "items* array", "items[].kind* note|file", "items[].link string", "items[].modified string",
                "items[].name* string", "items[].path* string", "items[].title* string", "nextCursor string",
            ]),
        Shape(
            tool: "list_tasks",
            input: [
                "cursor string", "folder string", "include array", "include[] done|cancelled", "limit integer",
                "priority low|medium|high", "tag string", "today string",
                "view today|overdue|upcoming|in-progress|postponed|no-date|tag|done",
            ],
            output: [
                "items* array", "items[].done string", "items[].due string", "items[].group* string",
                "items[].id* string", "items[].line* integer", "items[].link string", "items[].noteTitle string",
                "items[].path* string", "items[].priority low|medium|high",
                "items[].state* open|in-progress|done|cancelled|postponed", "items[].subtasks object",
                "items[].subtasks.done* integer", "items[].subtasks.total* integer", "items[].tags* array",
                "items[].tags[] string", "items[].text* string", "nextCursor string", "today* string",
            ]),
        Shape(
            tool: "count_tasks", input: [],
            output: ["doneToday* integer", "dueToday* integer", "overdue* integer", "today* string"]),
        Shape(
            tool: "list_habits", input: ["cursor string", "limit integer"],
            output: [
                "items* array", "items[].checkedToday* boolean", "items[].goal* string", "items[].hint string",
                "items[].link string", "items[].name* string", "items[].path* string",
                "items[].plannedToday* boolean", "items[].progress object", "items[].progress.done* integer",
                "items[].progress.target* integer",
                "items[].state* done|done-today|open|urgent|missed|unreadable-goal", "nextCursor string",
                "today* string",
            ]),
        Shape(
            tool: "list_journals", input: ["cursor string", "limit integer"],
            output: [
                "items* array", "items[].id* string", "items[].name* string", "items[].path string",
                "items[].state* open|closed|locked", "nextCursor string",
            ]),
    ]

    private static func describe(_ schema: JSONValue, _ prefix: String = "") -> [String] {
        let required = Set(schema["required"]?.arrayValue?.compactMap(\.stringValue) ?? [])
        var lines: [String] = []
        for (name, property) in schema["properties"]?.objectValue ?? [:] {
            lines.append(prefix + name + (required.contains(name) ? "* " : " ") + kind(property))
            if let items = property["items"] {
                if items["type"] == "object" {
                    lines += describe(items, prefix + name + "[].")
                } else {
                    lines.append(prefix + name + "[] " + kind(items))
                }
            }
            lines += describe(property, prefix + name + ".")
        }
        return lines.sorted()
    }

    private static func kind(_ schema: JSONValue) -> String {
        schema["enum"]?.arrayValue?.compactMap(\.stringValue).joined(separator: "|")
            ?? schema["type"]?.stringValue ?? "?"
    }

    // MARK: - What the tools really return

    @Test func theAnswersHaveTheShapeTheyDeclare() async throws {
        let env = try await OverviewEnv(mayAddToJournals: true)
        let calls: [(String, [String: JSONValue])] = [
            ("search_notes", ["query": "needle", "limit": 1]), ("read_note", ["path": "Work/Plan.md"]),
            ("read_note", ["path": "Work/Plan.md", "start_line": 5, "start_character": 2, "max_characters": 2]),
            ("read_note", ["path": "Work/Plan.md", "heading": "Plan"]), ("list_recent_notes", [:]),
            ("list_favorites", ["limit": 1]), ("list_tasks", [:]), ("list_tasks", ["view": "done"]),
            ("count_tasks", [:]), ("list_habits", [:]), ("list_journals", [:]),
        ]
        for (name, arguments) in calls {
            let output = try await env.call(name, arguments).structured
            let schema = try #require(try env.tool(name).outputSchema)
            #expect(Self.problems(output, schema) == [], "\(name)")
            if let items = output["items"] { #expect(items.arrayValue?.isEmpty == false, "\(name)") }
        }
    }

    /// Where `value` is not what `schema` says; a field the schema does not name is a problem too.
    static func problems(_ value: JSONValue, _ schema: JSONValue, _ place: String = "") -> [String] {
        if let allowed = schema["enum"]?.arrayValue, !allowed.contains(value) { return ["\(place): \(value)"] }
        switch (schema["type"], value) {
        case ("string", .string), ("integer", .int), ("boolean", .bool): return []
        case ("array", .array(let items)):
            return items.flatMap { problems($0, schema["items"] ?? [:], place + "[]") }
        case ("object", .object(let object)):
            let properties = schema["properties"]?.objectValue ?? [:]
            let missing = (schema["required"]?.arrayValue ?? []).compactMap(\.stringValue)
                .filter { object[$0] == nil }.map { "\(place).\($0) is missing" }
            return missing
                + object.flatMap { key, value in
                    properties[key].map { problems(value, $0, "\(place).\(key)") } ?? ["\(place).\(key) is unknown"]
                }
        default: return ["\(place): \(value)"]
        }
    }

    @Test func theTextForAgentsDoesNotHaveTheFieldsForPrograms() async throws {
        let env = try await OverviewEnv()
        for (name, arguments) in [
            ("search_notes", ["query": "needle"]), ("read_note", ["path": "Work/Plan.md"]), ("list_tasks", [:]),
            ("list_habits", [:]), ("list_recent_notes", [:]), ("list_favorites", [:]),
        ] as [(String, [String: JSONValue])] {
            let output = try await env.call(name, arguments)
            #expect(output.structured.serializedString().contains("note62://open?"), "\(name)")
            let text = output.text.serializedString()
            #expect(!text.contains("note62://") && !text.contains("noteTitle"), "\(name)")
            #expect(text.contains("Work/Plan.md") || name == "list_habits", "\(name)")
        }
    }
}
