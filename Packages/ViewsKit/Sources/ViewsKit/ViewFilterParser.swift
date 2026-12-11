import Foundation

extension DefinitionReader {
    // MARK: Filters

    /// The words of the conjunctions; between and after them stands whitespace of any kind.
    private static let conjunctions: [[[Unicode.Scalar]]] = [["and"], ["a", "zároveň"]].map {
        $0.map { Array($0.unicodeScalars) }
    }

    static func lower(_ scalar: Unicode.Scalar) -> Unicode.Scalar {
        String(scalar).lowercased().unicodeScalars.first ?? scalar
    }

    /// Conditions joined by `and` (or `a zároveň`), each `property operator value` (docs/18).
    static func parseFilters(_ scalars: [Unicode.Scalar], column: Int) throws -> [ViewFilter] {
        var segments: [(start: Int, end: Int)] = []
        var start = 0
        var index = 0
        var quote: Unicode.Scalar?
        var escaped = false
        while index < scalars.count {
            let scalar = scalars[index]
            if let open = quote {
                if open == "\"", escaped {
                    escaped = false
                } else if open == "\"", scalar == "\\" {
                    escaped = true
                } else if scalar == open {
                    quote = nil
                }
            } else if scalar == "\"" || scalar == "'" {
                // A quote opens only where a name or a value starts, so `Jan's note` is a text.
                if opensQuote(scalars, at: index, from: start) { quote = scalar }
            } else if isWhitespace(scalar), let next = conjunctionEnd(scalars, at: index) {
                segments.append((start, index))
                start = next
                index = next
                continue
            }
            index += 1
        }
        segments.append((start, scalars.count))
        return try segments.map { segment in
            var lowerBound = segment.start
            var upperBound = segment.end
            while lowerBound < upperBound, isWhitespace(scalars[lowerBound]) { lowerBound += 1 }
            while upperBound > lowerBound, isWhitespace(scalars[upperBound - 1]) { upperBound -= 1 }
            guard lowerBound < upperBound else {
                throw Failure(column: column + segment.start, reason: "empty condition")
            }
            return try parseCondition(Array(scalars[lowerBound..<upperBound]), column: column + lowerBound)
        }
    }

    /// Whether a quote at `index` starts a name or a value: at the start of the condition, after an operator or
    /// after `contains`.
    private static func opensQuote(_ scalars: [Unicode.Scalar], at index: Int, from start: Int) -> Bool {
        var previous = index - 1
        while previous >= start, isWhitespace(scalars[previous]) { previous -= 1 }
        guard previous >= start else { return true }
        if ["=", "<", ">"].contains(scalars[previous]) { return true }
        var wordStart = previous
        while wordStart > start, !isWhitespace(scalars[wordStart - 1]) { wordStart -= 1 }
        let word = String(String.UnicodeScalarView(scalars[wordStart...previous])).lowercased()
        return word == "contains" || word == "obsahuje"
    }

    /// For whitespace at `index` that is followed by a conjunction and whitespace: where that whitespace ends.
    private static func conjunctionEnd(_ scalars: [Unicode.Scalar], at index: Int) -> Int? {
        var position = index
        while position < scalars.count, isWhitespace(scalars[position]) { position += 1 }
        words: for words in conjunctions {
            var cursor = position
            for (number, word) in words.enumerated() {
                if number > 0 {
                    guard cursor < scalars.count, isWhitespace(scalars[cursor]) else { continue words }
                    while cursor < scalars.count, isWhitespace(scalars[cursor]) { cursor += 1 }
                }
                guard cursor + word.count <= scalars.count,
                    zip(scalars[cursor..<(cursor + word.count)], word).allSatisfy({ lower($0) == $1 })
                else { continue words }
                cursor += word.count
            }
            guard cursor < scalars.count, isWhitespace(scalars[cursor]) else { continue }
            return cursor
        }
        return nil
    }

    private static func parseCondition(_ scalars: [Unicode.Scalar], column: Int) throws -> ViewFilter {
        let (field, start) = try fieldName(scalars, column: column)
        var position = start
        while position < scalars.count, isWhitespace(scalars[position]) { position += 1 }
        guard position < scalars.count else { throw Failure(column: column + position, reason: "expected an operator") }
        let operatorColumn = column + position
        let rest = Array(scalars[position...])

        func operand(after length: Int) throws -> String {
            let text = String(String.UnicodeScalarView(rest[length...])).trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else {
                throw Failure(column: operatorColumn + length, reason: "missing value after the operator")
            }
            return try unquote(text, column: operatorColumn + length)
        }

        let pair = rest.count >= 2 ? String(String.UnicodeScalarView(rest[0..<2])) : ""
        let condition: FilterCondition
        switch pair {
        case "!=": condition = .notEquals(try operand(after: 2))
        case "<=": condition = .lessOrEqual(try operand(after: 2))
        case ">=": condition = .greaterOrEqual(try operand(after: 2))
        default:
            switch rest[0] {
            case "=": condition = .equals(try operand(after: 1))
            case "<": condition = .less(try operand(after: 1))
            case ">": condition = .greater(try operand(after: 1))
            default: condition = try wordCondition(rest, column: operatorColumn)
            }
        }
        return ViewFilter(field: field, condition: condition)
    }

    /// The property name at the start of a condition, in quotes or up to a space or an operator, and where it ends.
    private static func fieldName(_ scalars: [Unicode.Scalar], column: Int) throws -> (String, Int) {
        let operatorStarts = Set<Unicode.Scalar>(["=", "!", "<", ">"])
        if let quote = scalars.first, quote == "\"" || quote == "'" {
            var end = 1
            while end < scalars.count, scalars[end] != quote {
                if quote == "\"", scalars[end] == "\\" { end += 1 }
                end += 1
            }
            guard end < scalars.count else { throw Failure(column: column, reason: "unterminated quote") }
            let field = try unquote(String(String.UnicodeScalarView(scalars[0...end])), column: column)
            guard !field.isEmpty else { throw Failure(column: column, reason: "expected a property name") }
            return (field, end + 1)
        }
        var position = 0
        while position < scalars.count, !isWhitespace(scalars[position]), !operatorStarts.contains(scalars[position]) {
            position += 1
        }
        guard position > 0 else { throw Failure(column: column, reason: "expected a property name") }
        return (String(String.UnicodeScalarView(scalars[0..<position])), position)
    }

    private static func wordCondition(_ rest: [Unicode.Scalar], column: Int) throws -> FilterCondition {
        let text = String(String.UnicodeScalarView(rest)).precomposedStringWithCanonicalMapping
        let words = text.split(whereSeparator: { $0.isWhitespace }).map { $0.lowercased() }
        switch words {
        case ["is", "not", "empty"], ["not", "empty"], ["není", "prázdné"]: return .isNotEmpty
        case ["is", "empty"], ["empty"], ["je", "prázdné"]: return .isEmpty
        default: break
        }
        if let first = words.first, first == "contains" || first == "obsahuje" {
            let value = text.drop(while: { !$0.isWhitespace }).trimmingCharacters(in: .whitespaces)
            guard !value.isEmpty else {
                throw Failure(column: column + first.count, reason: "missing value after the operator")
            }
            return .contains(try unquote(value, column: column + first.count + 1))
        }
        let relative =
            words.count == 4 && words[0] + " " + words[1] == "in last"
            || words.count == 4 && words[0] + " " + words[1] == "za posledních"
        if relative, ["days", "day", "dní", "dny", "den"].contains(words[3]) {
            // Too many digits for an Int: as many days as can be counted.
            let days = Int(words[2]) ?? Int.max
            guard words[2].unicodeScalars.allSatisfy({ ("0"..."9").contains($0) }), days >= 1 else {
                throw Failure(column: column, reason: "expected a number of days of at least 1")
            }
            return .withinLastDays(days)
        }
        throw Failure(
            column: column,
            reason: "unknown operator (use =, !=, <, <=, >, >=, contains, is empty, not empty, in last N days)")
    }
}
