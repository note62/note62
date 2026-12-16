import AgentKit
import Foundation

#if DEBUG
import os
#endif

extension AgentPanelModel {
    /// DEBUG builds only: what an update of a tool call (`tool_call`, `tool_call_update`) carries and what the panel made
    /// of it, to see why the detail of a step shows no command or no reason of an error (#635). Only the shape is
    /// logged (which fields came, their types and lengths, the decisions of the panel), never a value: not the command,
    /// not a path, not a text of the agent. Release builds do not log anything.
    func debugLog(_ call: ACPToolCall, card: AgentToolCard) {
        #if DEBUG
        Logger(subsystem: "app.note62", category: "agent-tool-calls").debug(
            """
            tool call kind=\(Self.label(of: call.kind), privacy: .public) \
            status=\(Self.label(of: call.status), privacy: .public) \
            title=\(Self.shape(of: call.title), privacy: .public) name=\(Self.shape(of: call.name), privacy: .public) \
            locations=\(call.locations?.count ?? -1, privacy: .public) \
            content=\(Self.shape(of: call.content), privacy: .public) \
            rawInput=\(Self.shape(of: call.rawInput), privacy: .public) \
            rawOutput=\(Self.shape(of: call.rawOutput), privacy: .public) | card status=\(card.status.rawValue, privacy: .public) \
            hasCommand=\(AgentStepDescriber.commandString(card.rawInput) != nil, privacy: .public) \
            rawUnsafe=\(card.rawUnsafe, privacy: .public) \
            showsInput=\(card.step?.showsInput ?? false, privacy: .public) \
            protected=\(card.step?.isProtected ?? false, privacy: .public) \
            input=\(card.input != nil, privacy: .public) failure=\(card.failure?.rawValue ?? "-", privacy: .public) \
            errorText=\(card.errorText != nil, privacy: .public) \
            errorWithheld=\(card.errorWithheld, privacy: .public) exitCode=\(card.exitCode != nil, privacy: .public)
            """)
        #endif
    }

    #if DEBUG
    /// A kind or a status the agent sent that the app does not know is only counted.
    private static func label(of kind: ACPToolKind?) -> String {
        guard let kind else { return "-" }
        if case .unknown(let wire) = kind { return "unknown(\(wire.count))" }
        return String(describing: kind)
    }

    private static func label(of status: ACPToolStatus?) -> String {
        guard let status else { return "-" }
        if case .unknown(let wire) = status { return "unknown(\(wire.count))" }
        return String(describing: status)
    }

    private static func shape(of text: String?) -> String { text.map { "string(\($0.count))" } ?? "-" }

    private static func shape(of content: [ACPToolContent]?) -> String {
        guard let content else { return "-" }
        let types = content.map { item -> String in
            switch item {
            case .text(let text): "text(\(text.count))"
            case .diff: "diff"
            case .terminal: "terminal"
            case .other: "other"
            }
        }
        return "[" + types.joined(separator: ",") + "]"
    }

    /// The field names that may be logged as they are: fixed words of the protocol and of the common tools. Any other name
    /// (the agent may name a field after a path or a note) is only counted.
    private static let knownFields: Set<String> = [
        "command", "cmd", "description", "path", "file_path", "filePath", "pattern", "query", "folder", "directory",
        "timeout", "exit_code", "exitCode", "error", "message", "stdout", "stderr", "output", "formatted_output",
        "content", "metadata", "result", "status", "type", "text", "kind", "title",
    ]

    /// The type of a JSON value and the names of the fields of an object (only the known ones, to a depth of 3).
    private static func shape(of value: JSONValue?, depth: Int = 0) -> String {
        switch value {
        case nil: return "-"
        case .null?: return "null"
        case .bool?: return "bool"
        case .int?, .double?: return "number"
        case .string(let text)?: return "string(\(text.count))"
        case .array(let items)?: return "array(\(items.count))"
        case .object(let fields)?:
            guard depth < 3 else { return "object(\(fields.count))" }
            let known = fields.keys.filter { knownFields.contains($0) }.sorted()
            let parts = known.map { "\($0):\(shape(of: fields[$0], depth: depth + 1))" }
            return "{" + (parts + ["others:\(fields.count - known.count)"]).joined(separator: ",") + "}"
        }
    }
    #endif
}
