import Foundation

/// An error in a `tasks` block, with the position of the offending text.
public struct TaskQueryError: Error, Sendable, Hashable, CustomStringConvertible {
    public enum Kind: Sendable, Hashable {
        /// A non-blank line that is not `key: value`.
        case malformedLine
        case unknownKey(String)
        case duplicateKey(String)
        case emptyValue(key: String)
        case invalidValue(key: String)
        case missingView
        /// `view: tag` without a `tag:` key.
        case missingTag
    }

    public let kind: Kind
    /// 1-based line in the block body (the lines between the fences).
    public let line: Int
    /// 1-based column in the line, in unicode scalars.
    public let column: Int

    public var description: String { "\(line):\(column): \(explanation)" }

    /// The English explanation without the position (UI code localizes it from ``kind`` instead).
    public var explanation: String { Self.explanation(of: kind) }

    /// The English explanation of a kind of error.
    public static func explanation(of kind: Kind) -> String {
        let what: String
        switch kind {
        case .malformedLine: what = "expected `key: value`"
        case .unknownKey(let key): what = "unknown key `\(key)`"
        case .duplicateKey(let key): what = "duplicate key `\(key)`"
        case .emptyValue(let key): what = "empty value of `\(key)`"
        case .invalidValue(let key): what = "invalid value of `\(key)`"
        case .missingView: what = "missing key `view`"
        case .missingTag: what = "`view: tag` needs a `tag` key"
        }
        return what
    }
}

extension TaskQuery {
    /// The keys of a block, in the order of docs/07.
    public static let blockKeys = ["view", "folder", "tag", "priority", "include", "limit"]

    /// Parses the body of a `tasks` block (the text between the fences): lines `key: value`, blank lines are
    /// ignored, line endings `\n`, `\r\n` and `\r` are accepted. Keys are `view` (required), `folder`, `tag`,
    /// `priority`, `include` and `limit`, all lowercase, each at most once. It is a fixed set of keys, not a
    /// language: the first error ends the parsing.
    ///
    /// - `view`: `today`, `overdue`, `upcoming`, `in-progress`, `no-date`, `tag`, `done`.
    /// - `folder`: a vault-relative path; leading and trailing `/` are ignored.
    /// - `tag`: a tag name, with or without `#`; required by `view: tag`.
    /// - `priority`: `!`, `!!`, `!!!` (or `low`, `medium`, `high`, or `1`, `2`, `3`); exactly this priority.
    /// - `include`: `done`, `cancelled` or both, separated by commas.
    /// - `limit`: a positive integer.
    public static func parse(block: String) -> Result<TaskQuery, TaskQueryError> {
        parse(lines: splitLines(block).map { String(String.UnicodeScalarView($0.content)) })
    }

    static func parse(lines: [String]) -> Result<TaskQuery, TaskQueryError> {
        var values: [String: String] = [:]
        var viewPosition: (line: Int, column: Int)?
        var query = TaskQuery(view: .today)
        for (offset, raw) in lines.enumerated() {
            let number = offset + 1
            let scalars = Array(raw.unicodeScalars)
            var start = 0
            while start < scalars.count, isSpace(scalars[start]) { start += 1 }
            guard start < scalars.count else { continue }
            guard let colon = scalars.firstIndex(of: ":"), colon > start else {
                return .failure(TaskQueryError(kind: .malformedLine, line: number, column: start + 1))
            }
            let key = trimmed(scalars[start..<colon])
            guard blockKeys.contains(key) else {
                return .failure(TaskQueryError(kind: .unknownKey(key), line: number, column: start + 1))
            }
            guard values[key] == nil else {
                return .failure(TaskQueryError(kind: .duplicateKey(key), line: number, column: start + 1))
            }
            var valueStart = colon + 1
            while valueStart < scalars.count, isSpace(scalars[valueStart]) { valueStart += 1 }
            let value = trimmed(scalars[valueStart...])
            guard !value.isEmpty else {
                return .failure(TaskQueryError(kind: .emptyValue(key: key), line: number, column: colon + 2))
            }
            values[key] = value
            let column = valueStart + 1
            if key == "view" {
                guard let parsed = TaskView(rawValue: value) else {
                    return .failure(TaskQueryError(kind: .invalidValue(key: key), line: number, column: column))
                }
                query.view = parsed
                viewPosition = (number, column)
            } else if !apply(key: key, value: value, to: &query) {
                return .failure(TaskQueryError(kind: .invalidValue(key: key), line: number, column: column))
            }
        }
        guard let position = viewPosition else {
            return .failure(TaskQueryError(kind: .missingView, line: 1, column: 1))
        }
        if query.view == .tag, query.tag == nil {
            return .failure(TaskQueryError(kind: .missingTag, line: position.line, column: position.column))
        }
        return .success(query)
    }

    /// Stores the value of a key other than `view`; false when the value is not valid for the key.
    private static func apply(key: String, value: String, to query: inout TaskQuery) -> Bool {
        switch key {
        case "folder":
            let folder = value.split(separator: "/", omittingEmptySubsequences: true).joined(separator: "/")
            query.folder = folder.isEmpty ? nil : folder
            return !folder.isEmpty
        case "tag":
            query.tag = tagName(value)
            return query.tag != nil
        case "priority":
            query.priority = priority(value)
            return query.priority != nil
        case "include":
            guard let states = includedStates(value) else { return false }
            query.include = states
            return true
        default:  // limit
            guard value.unicodeScalars.allSatisfy({ $0.value >= 48 && $0.value <= 57 }), let limit = Int(value),
                limit >= 1
            else { return false }
            query.limit = limit
            return true
        }
    }

    private static func trimmed(_ scalars: ArraySlice<Unicode.Scalar>) -> String {
        var lower = scalars.startIndex
        var upper = scalars.endIndex
        while lower < upper, isSpace(scalars[lower]) { lower += 1 }
        while upper > lower, isSpace(scalars[upper - 1]) { upper -= 1 }
        return String(String.UnicodeScalarView(scalars[lower..<upper]))
    }

    /// A tag name as the task scanner accepts it: starts with a letter, then letters, digits, combining marks and
    /// `- _ /`; written with an optional `#`. Returned in NFC.
    private static func tagName(_ value: String) -> String? {
        let scalars = Array((value.hasPrefix("#") ? String(value.dropFirst()) : value).unicodeScalars)
        guard let first = scalars.first, first.properties.isAlphabetic, scalars.allSatisfy(isTagScalar) else {
            return nil
        }
        return String(String.UnicodeScalarView(scalars)).precomposedStringWithCanonicalMapping
    }

    private static func priority(_ value: String) -> TaskPriority? {
        switch value {
        case "!", "low", "1": .low
        case "!!", "medium", "2": .medium
        case "!!!", "high", "3": .high
        default: nil
        }
    }

    private static func includedStates(_ value: String) -> Set<TaskState>? {
        var result = Set<TaskState>()
        for part in value.split(separator: ",", omittingEmptySubsequences: false) {
            switch part.trimmingCharacters(in: .whitespaces) {
            case "done": result.insert(.done)
            case "cancelled": result.insert(.cancelled)
            default: return nil
            }
        }
        return result
    }
}

/// A fenced code block with the info string `tasks` found in a note.
public struct TaskQueryBlock: Sendable, Hashable {
    /// 0-based line of the opening fence.
    public let startLine: Int
    /// 0-based line of the closing fence; for a block that is never closed (it runs to the end of the note, as
    /// in CommonMark) the last line of the note.
    public let endLine: Int
    /// The parsed query, or the first error. Error lines are relative to the body: line 1 of the error is the
    /// note line `startLine + 1`.
    public let query: Result<TaskQuery, TaskQueryError>

    /// Finds the `tasks` blocks of a note, in order. A fence is a line of at least three backticks or tildes
    /// indented by up to three spaces; the info string must be exactly `tasks`. The closing fence uses the same
    /// character, is at least as long and has nothing after it but spaces (so a longer outer fence or a
    /// different kind of fence can show a `tasks` block as an example: the inner one is not found).
    ///
    /// Not recognized: fences inside blockquotes and list items other than by plain indentation, and fences
    /// inside `%% %%` comments (MarkdownKit will own the full block structure).
    public static func find(in note: String) -> [TaskQueryBlock] {
        let lines = splitLines(note).map(\.content)
        var blocks: [TaskQueryBlock] = []
        var number = 0
        while number < lines.count {
            guard let open = fence(lines[number]) else {
                number += 1
                continue
            }
            var closing: Int?
            var candidate = number + 1
            while candidate < lines.count {
                if closes(lines[candidate], open) {
                    closing = candidate
                    break
                }
                candidate += 1
            }
            let close = closing ?? max(number, lines.count - 1)
            if open.info == "tasks" {
                let body = lines[(number + 1)..<(closing ?? lines.count)].map { String(String.UnicodeScalarView($0)) }
                blocks.append(TaskQueryBlock(startLine: number, endLine: close, query: TaskQuery.parse(lines: body)))
            }
            number = close + 1
        }
        return blocks
    }

    private struct Fence {
        var char: Unicode.Scalar
        var length: Int
        var info: String
    }

    private static func fence(_ s: Scalars) -> Fence? {
        var start = 0
        while start < s.count, s[start] == " " { start += 1 }
        guard start <= 3, start < s.count, s[start] == "`" || s[start] == "~" else { return nil }
        var end = start
        while end < s.count, s[end] == s[start] { end += 1 }
        guard end - start >= 3 else { return nil }
        let info = s[end...]
        // The info string of a backtick fence cannot contain a backtick (then it is inline code).
        if s[start] == "`", info.contains("`") { return nil }
        var lower = info.startIndex
        var upper = info.endIndex
        while lower < upper, isSpace(info[lower]) { lower += 1 }
        while upper > lower, isSpace(info[upper - 1]) { upper -= 1 }
        return Fence(
            char: s[start], length: end - start, info: String(String.UnicodeScalarView(info[lower..<upper])))
    }

    private static func closes(_ s: Scalars, _ open: Fence) -> Bool {
        guard let candidate = fence(s), candidate.char == open.char, candidate.length >= open.length else {
            return false
        }
        return candidate.info.isEmpty
    }
}
