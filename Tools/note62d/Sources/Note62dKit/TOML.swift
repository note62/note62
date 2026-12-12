import Foundation

/// A value of the TOML subset `note62d.toml` uses: strings, integers, booleans, arrays and tables. Floats,
/// dates and inline tables are not supported and are reported as errors, so a typo never silently changes the
/// meaning of the file.
public indirect enum TOMLValue: Sendable, Equatable {
    case string(String)
    case integer(Int)
    case bool(Bool)
    case array([TOMLValue])
    case table([String: TOMLValue])

    public var stringValue: String? {
        if case .string(let value) = self { value } else { nil }
    }

    public var intValue: Int? {
        if case .integer(let value) = self { value } else { nil }
    }

    public var boolValue: Bool? {
        if case .bool(let value) = self { value } else { nil }
    }

    public var arrayValue: [TOMLValue]? {
        if case .array(let value) = self { value } else { nil }
    }

    public var tableValue: [String: TOMLValue]? {
        if case .table(let value) = self { value } else { nil }
    }
}

public struct TOMLError: Error, Equatable, CustomStringConvertible {
    public var line: Int
    public var message: String

    public var description: String { "line \(line): \(message)" }
}

/// A small TOML reader (tables, arrays of tables, `key = value`, comments). Written here because the design
/// (docs/11) allows no TOML dependency and the configuration needs very little.
public enum TOML {
    public static func parse(_ text: String) throws -> [String: TOMLValue] {
        var parser = Parser(text: text)
        return try parser.run()
    }

    private struct Parser {
        let lines: [Substring]
        var root: [String: TOMLValue] = [:]
        /// Path of the table the following keys belong to.
        var current: [String] = []
        var number = 0

        init(text: String) {
            // `\r\n` is one Character in Swift; normalize before splitting.
            let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
            lines = normalized.split(separator: "\n", omittingEmptySubsequences: false)
        }

        mutating func run() throws -> [String: TOMLValue] {
            var index = 0
            while index < lines.count {
                number = index + 1
                var line = Self.stripComment(String(lines[index])).trimmingCharacters(in: .whitespaces)
                index += 1
                if line.isEmpty { continue }
                if line.hasPrefix("[[") {
                    guard line.hasSuffix("]]") else { throw fail("unterminated table header") }
                    current = try keyPath(String(line.dropFirst(2).dropLast(2)))
                    try appendTable(at: current)
                    continue
                }
                if line.hasPrefix("[") {
                    guard line.hasSuffix("]") else { throw fail("unterminated table header") }
                    current = try keyPath(String(line.dropFirst().dropLast()))
                    try ensureTable(at: current)
                    continue
                }
                guard let equals = Self.firstUnquoted("=", in: line) else { throw fail("expected key = value") }
                let keys = try keyPath(String(line[..<equals]))
                guard keys.count == 1 else { throw fail("dotted keys are not supported") }
                line = String(line[line.index(after: equals)...]).trimmingCharacters(in: .whitespaces)
                // An array may continue over several lines.
                while Self.isOpenArray(line) {
                    guard index < lines.count else { throw fail("unterminated array") }
                    line += " " + Self.stripComment(String(lines[index])).trimmingCharacters(in: .whitespaces)
                    index += 1
                }
                try set(keys[0], try parseValue(line))
            }
            return root
        }

        func fail(_ message: String) -> TOMLError { TOMLError(line: number, message: message) }

        // MARK: Keys and tables

        func keyPath(_ text: String) throws -> [String] {
            var keys: [String] = []
            var rest = Substring(text.trimmingCharacters(in: .whitespaces))
            while true {
                rest = rest.drop(while: { $0 == " " })
                guard let first = rest.first else { throw fail("empty key") }
                if first == "\"" || first == "'" {
                    let (value, remainder) = try parseQuoted(rest)
                    keys.append(value)
                    rest = remainder
                } else {
                    let end = rest.firstIndex { $0 == "." || $0 == " " } ?? rest.endIndex
                    let key = String(rest[..<end])
                    guard !key.isEmpty, key.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }) else {
                        throw fail("invalid key '\(key)'")
                    }
                    keys.append(key)
                    rest = rest[end...]
                }
                rest = rest.drop(while: { $0 == " " })
                if rest.isEmpty { return keys }
                guard rest.first == "." else { throw fail("unexpected text after key") }
                rest = rest.dropFirst()
            }
        }

        mutating func ensureTable(at path: [String]) throws {
            let line = number
            root = try Self.update(root, path: path[...], line: line) { existing in
                guard let existing else { return .table([:]) }
                guard case .table = existing else {
                    throw TOMLError(line: line, message: "'\(path.joined(separator: "."))' is not a table")
                }
                return existing
            }
        }

        mutating func appendTable(at path: [String]) throws {
            let line = number
            root = try Self.update(root, path: path[...], line: line) { existing in
                switch existing {
                case nil: return .array([.table([:])])
                case .array(let items)?: return .array(items + [.table([:])])
                default:
                    throw TOMLError(line: line, message: "'\(path.joined(separator: "."))' is not an array of tables")
                }
            }
        }

        mutating func set(_ key: String, _ value: TOMLValue) throws {
            let path = current + [key]
            let line = number
            root = try Self.update(root, path: path[...], line: line) { existing in
                if existing != nil { throw TOMLError(line: line, message: "duplicate key '\(key)'") }
                return value
            }
        }

        /// Applies `change` to the value at `path`. A path goes through the last table of an array of tables.
        static func update(
            _ table: [String: TOMLValue], path: ArraySlice<String>, line: Int,
            _ change: (TOMLValue?) throws -> TOMLValue
        ) throws -> [String: TOMLValue] {
            var result = table
            guard let key = path.first else { return result }
            if path.count == 1 {
                result[key] = try change(table[key])
                return result
            }
            let rest = path.dropFirst()
            switch table[key] {
            case nil:
                result[key] = .table(try update([:], path: rest, line: line, change))
            case .table(let inner)?:
                result[key] = .table(try update(inner, path: rest, line: line, change))
            case .array(var items)?:
                guard case .table(let inner)? = items.last else {
                    throw TOMLError(line: line, message: "'\(key)' is not a table")
                }
                items[items.count - 1] = .table(try update(inner, path: rest, line: line, change))
                result[key] = .array(items)
            default:
                throw TOMLError(line: line, message: "'\(key)' is not a table")
            }
            return result
        }

        // MARK: Values

        func parseValue(_ text: String) throws -> TOMLValue {
            var rest = Substring(text)
            let value = try parseValue(&rest)
            guard rest.trimmingCharacters(in: .whitespaces).isEmpty else { throw fail("unexpected text after value") }
            return value
        }

        func parseValue(_ rest: inout Substring) throws -> TOMLValue {
            rest = rest.drop(while: { $0 == " " })
            guard let first = rest.first else { throw fail("missing value") }
            switch first {
            case "\"", "'":
                let (value, remainder) = try parseQuoted(rest)
                rest = remainder
                return .string(value)
            case "[":
                rest = rest.dropFirst()
                var items: [TOMLValue] = []
                while true {
                    rest = rest.drop(while: { $0 == " " })
                    guard let next = rest.first else { throw fail("unterminated array") }
                    if next == "]" {
                        rest = rest.dropFirst()
                        return .array(items)
                    }
                    items.append(try parseValue(&rest))
                    rest = rest.drop(while: { $0 == " " })
                    if rest.first == "," {
                        rest = rest.dropFirst()
                    } else if rest.first != "]" {
                        throw fail("expected ',' or ']' in array")
                    }
                }
            case "{":
                throw fail("inline tables are not supported")
            default:
                let end = rest.firstIndex { $0 == "," || $0 == "]" || $0 == " " } ?? rest.endIndex
                let word = String(rest[..<end])
                rest = rest[end...]
                if word == "true" { return .bool(true) }
                if word == "false" { return .bool(false) }
                if let number = Int(word.replacingOccurrences(of: "_", with: "")) { return .integer(number) }
                throw fail("unsupported value '\(word)'")
            }
        }

        /// A basic (`"…"`, with escapes) or literal (`'…'`) string at the start of `text`.
        func parseQuoted(_ text: Substring) throws -> (String, Substring) {
            guard let quote = text.first else { throw fail("missing string") }
            var index = text.index(after: text.startIndex)
            var value = ""
            while index < text.endIndex {
                let character = text[index]
                if character == quote { return (value, text[text.index(after: index)...]) }
                if quote == "\"" && character == "\\" {
                    index = text.index(after: index)
                    guard index < text.endIndex else { break }
                    switch text[index] {
                    case "n": value.append("\n")
                    case "t": value.append("\t")
                    case "r": value.append("\r")
                    case "\"": value.append("\"")
                    case "\\": value.append("\\")
                    case "u", "U":
                        let length = text[index] == "u" ? 4 : 8
                        let start = text.index(after: index)
                        guard let end = text.index(start, offsetBy: length, limitedBy: text.endIndex),
                            let code = UInt32(text[start..<end], radix: 16), let scalar = Unicode.Scalar(code)
                        else { throw fail("invalid unicode escape") }
                        value.unicodeScalars.append(scalar)
                        index = text.index(before: end)
                    default: throw fail("unsupported escape '\\\(text[index])'")
                    }
                } else {
                    value.append(character)
                }
                index = text.index(after: index)
            }
            throw fail("unterminated string")
        }

        // MARK: Lexical helpers

        /// The line without a trailing `# comment` (a `#` inside a string is kept).
        static func stripComment(_ line: String) -> String {
            var scanner = QuoteScanner()
            for index in line.indices {
                let character = line[index]
                if !scanner.inString && character == "#" { return String(line[..<index]) }
                scanner.feed(character)
            }
            return line
        }

        static func firstUnquoted(_ target: Character, in line: String) -> String.Index? {
            var scanner = QuoteScanner()
            for index in line.indices {
                let character = line[index]
                if !scanner.inString && character == target { return index }
                scanner.feed(character)
            }
            return nil
        }

        /// True while a `[` of the value has no matching `]` (outside strings).
        static func isOpenArray(_ value: String) -> Bool {
            guard value.hasPrefix("[") else { return false }
            var depth = 0
            var scanner = QuoteScanner()
            for character in value {
                if !scanner.inString {
                    if character == "[" { depth += 1 }
                    if character == "]" { depth -= 1 }
                }
                scanner.feed(character)
            }
            return depth > 0
        }
    }

    /// Tracks whether the scan is inside a string; escapes count in basic strings only.
    private struct QuoteScanner {
        var quote: Character?
        var escaped = false

        var inString: Bool { quote != nil }

        mutating func feed(_ character: Character) {
            if let open = quote {
                if escaped {
                    escaped = false
                } else if character == "\\" && open == "\"" {
                    escaped = true
                } else if character == open {
                    quote = nil
                }
            } else if character == "\"" || character == "'" {
                quote = character
            }
        }
    }
}
