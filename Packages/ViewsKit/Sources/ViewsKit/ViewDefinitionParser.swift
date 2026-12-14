import Foundation

/// An error in a `view` block, with the position of the offending text.
public struct ViewDefinitionError: Error, Sendable, Hashable, CustomStringConvertible {
    public enum Kind: Sendable, Hashable {
        /// A non-blank line that is not `key: value`.
        case malformedLine
        case unknownKey(String)
        /// A key that is valid, but not for this type of view (`columns` in a kanban).
        case keyNotAllowed(key: String, type: String)
        case duplicateKey(String)
        case emptyValue(key: String)
        case invalidValue(key: String, reason: String)
        case missingKey(String)
    }

    public let kind: Kind
    /// 1-based line in the block body (the lines between the fences).
    public let line: Int
    /// 1-based column in the line, in unicode scalars.
    public let column: Int

    public var description: String { "\(line):\(column): \(Self.explanation(of: kind))" }

    /// What is wrong, in English and without the position (an app that localizes the texts writes its own).
    public static func explanation(of kind: Kind) -> String {
        switch kind {
        case .malformedLine: "expected `key: value`"
        case .unknownKey(let key): "unknown key `\(key)`"
        case .keyNotAllowed(let key, let type): "key `\(key)` is not valid for `type: \(type)`"
        case .duplicateKey(let key): "duplicate key `\(key)`"
        case .emptyValue(let key): "empty value of `\(key)`"
        case .invalidValue(let key, let reason): "invalid value of `\(key)`: \(reason)"
        case .missingKey(let key): "missing key `\(key)`"
        }
    }
}

extension ViewDefinition {
    public static let commonKeys = ["type", "source", "subfolders", "filter", "sort", "limit"]
    public static let tableKeys = ["columns", "group", "totals"]
    public static let kanbanKeys = ["items", "by", "lanes", "wip"]
    public static let calendarKeys = ["daily"]

    /// Parses the body of a `view` block (the text between the fences).
    public static func parse(block: String) -> Result<ViewDefinition, ViewDefinitionError> {
        parse(lines: block.split(omittingEmptySubsequences: false, whereSeparator: { $0.isNewline }).map(String.init))
    }

    /// Parses the lines of a block body. Error lines are 1-based in `lines`.
    public static func parse(lines: [String]) -> Result<ViewDefinition, ViewDefinitionError> {
        var reader = DefinitionReader()
        return reader.read(lines)
    }
}

/// One `key: value` line.
struct DefinitionEntry {
    var key: String
    var value: [Unicode.Scalar]
    var line: Int
    var keyColumn: Int
    /// 1-based column of the first scalar of the value.
    var valueColumn: Int
}

/// A piece of a value (an item of a list) with its 1-based column in the line.
struct ValueItem {
    var text: String
    var column: Int
}

struct Failure: Error {
    var column: Int
    var reason: String
}

struct DefinitionReader {
    mutating func read(_ lines: [String]) -> Result<ViewDefinition, ViewDefinitionError> {
        var entries: [DefinitionEntry] = []
        for (index, text) in lines.enumerated() {
            let scalars = Array(text.unicodeScalars)
            guard let first = scalars.firstIndex(where: { !isBlank($0) }), scalars[first] != "#" else { continue }
            guard let colon = scalars.firstIndex(of: ":"), colon > first else {
                return fail(.malformedLine, line: index + 1, column: first + 1)
            }
            let key = String(String.UnicodeScalarView(scalars[first..<colon]))
                .trimmingCharacters(in: .whitespaces)
            guard !key.isEmpty, key.unicodeScalars.allSatisfy({ isKeyScalar($0) }) else {
                return fail(.malformedLine, line: index + 1, column: first + 1)
            }
            var start = colon + 1
            while start < scalars.count, isBlank(scalars[start]) { start += 1 }
            var end = scalars.count
            while end > start, isBlank(scalars[end - 1]) { end -= 1 }
            entries.append(
                DefinitionEntry(
                    key: key, value: Array(scalars[start..<end]), line: index + 1, keyColumn: first + 1,
                    valueColumn: start + 1))
        }

        let known =
            ViewDefinition.commonKeys + ViewDefinition.tableKeys + ViewDefinition.kanbanKeys
            + ViewDefinition.calendarKeys
        var seen = Set<String>()
        for entry in entries {
            guard known.contains(entry.key) else {
                return fail(.unknownKey(entry.key), line: entry.line, column: entry.keyColumn)
            }
            if entry.key != "filter", !seen.insert(entry.key).inserted {
                return fail(.duplicateKey(entry.key), line: entry.line, column: entry.keyColumn)
            }
            if entry.value.isEmpty {
                return fail(.emptyValue(key: entry.key), line: entry.line, column: entry.keyColumn)
            }
        }
        guard let typeEntry = entries.first(where: { $0.key == "type" }) else {
            return fail(.missingKey("type"), line: 1, column: 1)
        }
        let typeName = String(String.UnicodeScalarView(typeEntry.value)).lowercased()
        guard ["table", "kanban", "calendar"].contains(typeName) else {
            return fail(
                .invalidValue(key: "type", reason: "expected table, kanban or calendar"), line: typeEntry.line,
                column: typeEntry.valueColumn)
        }
        let typeKeys =
            typeName == "table"
            ? ViewDefinition.tableKeys : typeName == "kanban" ? ViewDefinition.kanbanKeys : ViewDefinition.calendarKeys
        // A calendar shows days, not a list: it has nothing to sort or to limit.
        let common =
            typeName == "calendar"
            ? ViewDefinition.commonKeys.filter { $0 != "sort" && $0 != "limit" } : ViewDefinition.commonKeys
        let allowed = common + typeKeys
        for entry in entries where !allowed.contains(entry.key) {
            return fail(.keyNotAllowed(key: entry.key, type: typeName), line: entry.line, column: entry.keyColumn)
        }

        do {
            return .success(try build(typeName, entries))
        } catch let error as PositionedFailure {
            return .failure(error.error)
        } catch {
            return fail(.malformedLine, line: 1, column: 1)
        }
    }

    private struct PositionedFailure: Error {
        var error: ViewDefinitionError
    }

    private func fail(_ kind: ViewDefinitionError.Kind, line: Int, column: Int) -> Result<
        ViewDefinition, ViewDefinitionError
    > {
        .failure(ViewDefinitionError(kind: kind, line: line, column: column))
    }

    /// Runs `body`, turning a failure inside the value of `entry` into an error with a position.
    private func value<T>(_ entry: DefinitionEntry, _ body: () throws -> T) throws -> T {
        do {
            return try body()
        } catch let failure as Failure {
            throw PositionedFailure(
                error: ViewDefinitionError(
                    kind: .invalidValue(key: entry.key, reason: failure.reason), line: entry.line,
                    column: failure.column))
        }
    }

    private func build(_ typeName: String, _ entries: [DefinitionEntry]) throws -> ViewDefinition {
        func single(_ key: String) -> DefinitionEntry? { entries.first { $0.key == key } }
        var source = ViewSource()
        if let entry = single("source") {
            source = try value(entry) { try Self.parseSource(Self.items(entry)) }
        }
        if let entry = single("subfolders") {
            source.includesSubfolders = try value(entry) {
                guard let flag = Self.parseBool(String(String.UnicodeScalarView(entry.value))) else {
                    throw Failure(column: entry.valueColumn, reason: "expected yes or no")
                }
                return flag
            }
        }
        var filters: [ViewFilter] = []
        for entry in entries where entry.key == "filter" {
            filters += try value(entry) { try Self.parseFilters(entry.value, column: entry.valueColumn) }
        }
        var sort: [ViewSort] = []
        if let entry = single("sort") {
            sort = try value(entry) { try Self.items(entry, unquoting: false).map { try Self.parseSort($0) } }
        }
        var limit: Int?
        if let entry = single("limit") {
            limit = try value(entry) { try Self.positiveInteger(entry) }
        }

        let layout: ViewLayout
        switch typeName {
        case "table": layout = .table(try buildTable(entries))
        case "kanban": layout = .kanban(try buildKanban(entries))
        default:
            var calendar = CalendarLayout()
            if let entry = single("daily") {
                calendar.dailyFolder = try value(entry) {
                    try Self.folderPath(String(String.UnicodeScalarView(entry.value)), entry)
                }
            }
            layout = .calendar(calendar)
        }
        return ViewDefinition(source: source, filters: filters, sort: sort, limit: limit, layout: layout)
    }

    private func buildTable(_ entries: [DefinitionEntry]) throws -> TableLayout {
        var layout = TableLayout()
        if let entry = entries.first(where: { $0.key == "columns" }) {
            layout.columns = try value(entry) {
                var seen = Set<String>()
                return try Self.items(entry, unquoting: false).map { item in
                    let column = try Self.parseColumn(item)
                    guard seen.insert(column.name).inserted else {
                        throw Failure(column: item.column, reason: "duplicate column `\(column.name)`")
                    }
                    return column
                }
            }
        }
        if let entry = entries.first(where: { $0.key == "group" }) {
            layout.group = try value(entry) {
                let items = try Self.items(entry, unquoting: false)
                guard items.count == 1 else { throw Failure(column: entry.valueColumn, reason: "expected one column") }
                return try Self.parseSort(items[0])
            }
        }
        if let entry = entries.first(where: { $0.key == "totals" }) {
            layout.totals = try value(entry) { try Self.items(entry, unquoting: false).map { try Self.parseTotal($0) } }
        }
        return layout
    }

    private func buildKanban(_ entries: [DefinitionEntry]) throws -> KanbanLayout {
        func single(_ key: String) -> DefinitionEntry? { entries.first { $0.key == key } }
        var items = KanbanItems.notes
        if let entry = single("items") {
            items = try value(entry) {
                guard let parsed = KanbanItems(rawValue: String(String.UnicodeScalarView(entry.value)).lowercased())
                else { throw Failure(column: entry.valueColumn, reason: "expected notes or tasks") }
                return parsed
            }
        }
        var lanes: [String] = []
        if let entry = single("lanes") {
            lanes = try value(entry) {
                let parsed = try Self.items(entry).map(\.text)
                // Lanes are matched without regard to case and normalization, so they must differ that way.
                let keys = parsed.map { $0.precomposedStringWithCanonicalMapping.lowercased() }
                guard Set(keys).count == keys.count else {
                    throw Failure(column: entry.valueColumn, reason: "duplicate lane")
                }
                return parsed
            }
        }
        var wip: Int?
        if let entry = single("wip") {
            wip = try value(entry) { try Self.positiveInteger(entry) }
        }
        var grouping = KanbanGrouping.state
        if let entry = single("by") {
            let text = String(String.UnicodeScalarView(entry.value)).trimmingCharacters(in: .whitespaces)
            switch items {
            case .notes:
                grouping = .property(try value(entry) { try Self.unquote(text, column: entry.valueColumn) })
            case .tasks:
                grouping = try value(entry) {
                    switch text.lowercased() {
                    case "state": return .state
                    case "tag": return .tag
                    default: throw Failure(column: entry.valueColumn, reason: "tasks are grouped by state or tag")
                    }
                }
            }
        } else if items == .notes {
            throw PositionedFailure(error: ViewDefinitionError(kind: .missingKey("by"), line: 1, column: 1))
        }
        if grouping == .tag, lanes.isEmpty {
            throw PositionedFailure(error: ViewDefinitionError(kind: .missingKey("lanes"), line: 1, column: 1))
        }
        if grouping == .state {
            for lane in lanes where Self.taskState(lane) == nil {
                let entry = single("lanes")
                throw PositionedFailure(
                    error: ViewDefinitionError(
                        kind: .invalidValue(
                            key: "lanes",
                            reason: "`\(lane)` is not a state (open, in-progress, done, cancelled, postponed)"),
                        line: entry?.line ?? 1, column: entry?.valueColumn ?? 1))
            }
        }
        return KanbanLayout(items: items, by: grouping, lanes: lanes, wip: wip)
    }

    // MARK: Values

    static func taskState(_ name: String) -> TaskStateName? { TaskStateName(rawValue: name.lowercased()) }

    static func isWhitespace(_ scalar: Unicode.Scalar) -> Bool { scalar.properties.isWhitespace }

    static func parseBool(_ text: String) -> Bool? {
        switch text.trimmingCharacters(in: .whitespaces).lowercased() {
        case "yes", "true", "ano": true
        case "no", "false", "ne": false
        default: nil
        }
    }

    static func positiveInteger(_ entry: DefinitionEntry) throws -> Int {
        let text = String(String.UnicodeScalarView(entry.value))
        guard text.unicodeScalars.allSatisfy({ ("0"..."9").contains($0) }), let number = Int(text), number >= 1 else {
            throw Failure(column: entry.valueColumn, reason: "expected a positive whole number")
        }
        return number
    }

    static func folderPath(_ text: String, _ entry: DefinitionEntry) throws -> String {
        let unquoted = try unquote(text.trimmingCharacters(in: .whitespaces), column: entry.valueColumn)
        let path = unquoted.split(separator: "/", omittingEmptySubsequences: true).joined(separator: "/")
        guard !path.isEmpty else { throw Failure(column: entry.valueColumn, reason: "expected a folder") }
        return path.precomposedStringWithCanonicalMapping
    }

    /// The text of a value without the quotes around it; `\"` and `\\` stand for `"` and `\` in double quotes.
    static func unquote(_ text: String, column: Int) throws -> String {
        let scalars = Array(text.unicodeScalars)
        guard let quote = scalars.first, quote == "\"" || quote == "'" else { return text }
        guard scalars.count >= 2, scalars.last == quote else {
            throw Failure(column: column, reason: "unterminated quote")
        }
        var result = String.UnicodeScalarView()
        var index = 1
        while index < scalars.count - 1 {
            let escapes = quote == "\"" && scalars[index] == "\\" && index + 1 < scalars.count - 1
            if escapes, scalars[index + 1] == "\"" || scalars[index + 1] == "\\" {
                index += 1
            }
            result.append(scalars[index])
            index += 1
        }
        return String(result)
    }

    /// The items of a list value, with or without brackets, split at commas outside quotes.
    static func items(_ entry: DefinitionEntry, unquoting: Bool = true) throws -> [ValueItem] {
        var scalars = entry.value
        var offset = entry.valueColumn
        if scalars.first == "[" {
            guard scalars.last == "]" else { throw Failure(column: entry.valueColumn, reason: "missing `]`") }
            scalars = Array(scalars.dropFirst().dropLast())
            offset += 1
        }
        var pieces: [(start: Int, end: Int)] = []
        var start = 0
        var quote: Unicode.Scalar?
        var escaped = false
        for (index, scalar) in scalars.enumerated() {
            if let open = quote {
                if open == "\"", escaped {
                    escaped = false
                } else if open == "\"", scalar == "\\" {
                    escaped = true
                } else if scalar == open {
                    quote = nil
                }
            } else if scalar == "\"" || scalar == "'" {
                // A quote opens only at the start of an item or after the colon of `folder:"a, b"`, so `Don't` is
                // a text.
                if scalars[start..<index].allSatisfy(isBlank) || scalars[index - 1] == ":" { quote = scalar }
            } else if scalar == "," {
                pieces.append((start, index))
                start = index + 1
            }
        }
        pieces.append((start, scalars.count))
        var result: [ValueItem] = []
        for piece in pieces {
            var lower = piece.start
            var upper = piece.end
            while lower < upper, isBlank(scalars[lower]) { lower += 1 }
            while upper > lower, isBlank(scalars[upper - 1]) { upper -= 1 }
            guard lower < upper else { continue }
            let raw = String(String.UnicodeScalarView(scalars[lower..<upper]))
            result.append(
                ValueItem(text: unquoting ? try unquote(raw, column: offset + lower) : raw, column: offset + lower))
        }
        guard !result.isEmpty else { throw Failure(column: entry.valueColumn, reason: "expected at least one item") }
        return result
    }

    static func parseSource(_ items: [ValueItem]) throws -> ViewSource {
        var source = ViewSource()
        for item in items {
            guard let colon = item.text.firstIndex(of: ":") else {
                throw Failure(column: item.column, reason: "expected `folder:<path>` or `tag:<tag>`")
            }
            let kind = item.text[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = item.text[item.text.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            switch kind {
            case "folder":
                let path = value.split(separator: "/", omittingEmptySubsequences: true).joined(separator: "/")
                guard !path.isEmpty else { throw Failure(column: item.column, reason: "empty folder") }
                guard source.folder == nil else { throw Failure(column: item.column, reason: "only one folder") }
                source.folder = path.precomposedStringWithCanonicalMapping
            case "tag":
                let tag = (value.hasPrefix("#") ? String(value.dropFirst()) : value)
                    .precomposedStringWithCanonicalMapping
                guard !tag.isEmpty else { throw Failure(column: item.column, reason: "empty tag") }
                if !source.tags.contains(tag) { source.tags.append(tag) }
            default:
                throw Failure(column: item.column, reason: "expected `folder:<path>` or `tag:<tag>`")
            }
        }
        return source
    }

    /// A name at the start of `text`, in quotes or up to the first whitespace, and the rest of the text.
    static func leadingName(_ text: String, column: Int) throws -> (name: String, rest: String) {
        let scalars = Array(text.unicodeScalars)
        guard let quote = scalars.first, quote == "\"" || quote == "'" else {
            let end = scalars.firstIndex(where: { $0.properties.isWhitespace }) ?? scalars.count
            return (
                String(String.UnicodeScalarView(scalars[..<end])),
                String(String.UnicodeScalarView(scalars[end...]))
            )
        }
        var end = 1
        while end < scalars.count, scalars[end] != quote {
            if quote == "\"", scalars[end] == "\\" { end += 1 }
            end += 1
        }
        guard end < scalars.count else { throw Failure(column: column, reason: "unterminated quote") }
        let quoted = String(String.UnicodeScalarView(scalars[0...end]))
        return (try unquote(quoted, column: column), String(String.UnicodeScalarView(scalars[(end + 1)...])))
    }

    static func parseSort(_ item: ValueItem) throws -> ViewSort {
        let (name, rest) = try leadingName(item.text, column: item.column)
        let words = rest.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard !name.isEmpty, words.count <= 1 else {
            throw Failure(column: item.column, reason: "expected `column [asc|desc]`")
        }
        var direction = SortDirection.ascending
        if let word = words.first {
            guard let parsed = SortDirection(rawValue: word.lowercased()) else {
                throw Failure(column: item.column, reason: "expected asc or desc")
            }
            direction = parsed
        }
        return ViewSort(column: name, direction: direction)
    }

    /// `name`, `name:type`, with the name in quotes if it has a comma or a colon (`"due date":date`).
    static func parseColumn(_ item: ValueItem) throws -> ViewColumn {
        var name = item.text
        var typeName: String?
        if let quote = name.unicodeScalars.first, quote == "\"" || quote == "'" {
            let scalars = Array(name.unicodeScalars)
            var end = 1
            while end < scalars.count, scalars[end] != quote {
                if quote == "\"", scalars[end] == "\\" { end += 1 }
                end += 1
            }
            guard end < scalars.count else { throw Failure(column: item.column, reason: "unterminated quote") }
            let quoted = String(String.UnicodeScalarView(scalars[0...end]))
            let rest = String(String.UnicodeScalarView(scalars[(end + 1)...])).trimmingCharacters(in: .whitespaces)
            name = try unquote(quoted, column: item.column)
            if !rest.isEmpty {
                guard rest.hasPrefix(":") else {
                    throw Failure(column: item.column + end + 1, reason: "expected `:type`")
                }
                typeName = String(rest.dropFirst()).trimmingCharacters(in: .whitespaces)
            }
        } else if let colon = name.lastIndex(of: ":") {
            typeName = name[name.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            name = name[..<colon].trimmingCharacters(in: .whitespaces)
        }
        guard !name.isEmpty else { throw Failure(column: item.column, reason: "missing column name") }
        guard let typeName else { return ViewColumn(name: name) }
        guard let type = ViewValueType(rawValue: typeName.lowercased()) else {
            throw Failure(
                column: item.column, reason: "unknown type `\(typeName)` (text, number, date, bool, list, link)")
        }
        return ViewColumn(name: name, type: type)
    }

    static func parseTotal(_ item: ValueItem) throws -> ViewTotal {
        let (name, rest) = try leadingName(item.text, column: item.column)
        let words = rest.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard !name.isEmpty, words.count == 1, let operation = TotalOperation(rawValue: words[0].lowercased()) else {
            throw Failure(column: item.column, reason: "expected `column sum|avg|count`")
        }
        return ViewTotal(column: name, operation: operation)
    }
}

/// The names of task states a kanban takes as lanes.
enum TaskStateName: String {
    case open
    case inProgress = "in-progress"
    case done
    case cancelled
    case postponed
}

func isBlank(_ scalar: Unicode.Scalar) -> Bool { scalar == " " || scalar == "\t" }

private func isKeyScalar(_ scalar: Unicode.Scalar) -> Bool {
    scalar.properties.isAlphabetic || ("0"..."9").contains(scalar) || scalar == "-" || scalar == "_"
}
