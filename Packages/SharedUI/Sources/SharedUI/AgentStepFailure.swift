import AgentKit
import Foundation

// Why a call of the agent failed, as far as the protocol or the app knows (docs/08): the line says "not found" or
// "declined by the app" and not just "failed". Only the category is kept, never the text of the error: it may name a
// note the agent may not see.

public enum AgentStepFailure: String, Equatable, Sendable, Codable {
    /// Note62 refused it: the path is outside the vault, or the agent may not see it (locked, excluded, ignored).
    case declinedByApp
    /// The file or the folder does not exist.
    case notFound
    /// The tool of the agent reported an error (or did not say why).
    case toolError

    /// The category of a failure from the message of the tool and from what the step touched.
    static func classify(_ message: String?, step: AgentStep) -> AgentStepFailure {
        let text = (message ?? "").lowercased()
        let refusals = [
            "not available to the agent", "outside the vault", "outside of the vault", "turned off in the settings",
            "only markdown notes", "outside the workspace", "outside of the workspace",
        ]
        if step.isProtected || refusals.contains(where: text.contains) { return .declinedByApp }
        let missing = [
            "no such file", "not found", "does not exist", "doesn't exist", "enoent", "cannot find", "could not find",
            "nenalezen",
        ]
        if missing.contains(where: text.contains) { return .notFound }
        return .toolError
    }

    /// What the tool said about the failure: the text of its content and of `rawOutput` (only to be classified).
    static func message(content: [ACPToolContent]?, rawOutput: JSONValue?) -> String? {
        var parts: [String] = []
        for item in content ?? [] {
            if case .text(let text) = item { parts.append(text) }
        }
        if let text = rawOutput?.stringValue {
            parts.append(text)
        } else if let fields = rawOutput?.objectValue {
            for key in ["error", "message", "stderr", "output", "formatted_output"] {
                if let text = fields[key]?.stringValue { parts.append(text) }
            }
        }
        let joined = parts.joined(separator: "\n")
        return joined.isEmpty ? nil : String(joined.prefix(2000))
    }

    /// The most characters of an error text that the panel keeps.
    static let errorTextLimit = 300

    /// What the agent said about the error: the `error`, `message` and `stderr` of `rawOutput`. The text of `content` and
    /// a plain text `rawOutput` only when `includesResult` (the result of the call may be shown at all): for a command,
    /// a search or a listing they are what it printed (an ACP agent puts the whole output of a failed command there),
    /// which may hold lines of notes the agent may not see, and that is never shown.
    /// Lines that are only the fence of a code block (` ```console `, `~~~`) are dropped; the result is one line (not
    /// shortened yet).
    static func errorText(content: [ACPToolContent]?, rawOutput: JSONValue?, includesResult: Bool) -> String? {
        var parts: [String] = []
        if includesResult {
            for item in content ?? [] {
                if case .text(let text) = item { parts.append(text) }
            }
        }
        if let text = rawOutput?.stringValue {
            if includesResult { parts.append(text) }
        } else if let fields = rawOutput?.objectValue {
            for key in ["error", "message", "stderr"] {
                if let text = fields[key]?.stringValue { parts.append(text) }
            }
        }
        let lines = parts.joined(separator: "\n").prefix(2000)
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && $0.range(of: #"^(`{3,}|~{3,})[^\s`]*$"#, options: .regularExpression) == nil }
        let joined = lines.joined(separator: " ")
        return joined.isEmpty ? nil : joined
    }

    /// The exit code a shell tool reported in `rawOutput` (`exit_code`, `exitCode`), when it did.
    static func exitCode(of output: JSONValue?) -> Int? {
        guard let fields = output?.objectValue else { return nil }
        for key in ["exit_code", "exitCode", "exit_status", "status_code"] {
            if let value = fields[key] {
                if let number = value.intValue { return number }
                if let text = value.stringValue, let number = Int(text) { return number }
            }
        }
        for key in ["metadata", "result"] {
            if let code = exitCode(of: fields[key]) { return code }
        }
        return nil
    }
}
