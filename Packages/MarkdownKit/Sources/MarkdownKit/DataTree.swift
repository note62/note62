import Foundation
import Yams

/// A value of a JSON or YAML file as the preview shows it (docs/04, #832): objects keep the order of their keys,
/// numbers keep the text they were written with.
public indirect enum DataValue: Equatable, Sendable {
    case object([Member])
    case array([DataValue])
    case string(String)
    case number(String)
    case bool(Bool)
    case null

    public struct Member: Equatable, Sendable {
        public var key: String
        public var value: DataValue

        public init(key: String, value: DataValue) {
            self.key = key
            self.value = value
        }
    }
}

/// Why a data file cannot be read: the line (from 1) where the parser stopped and the reason. The host turns the
/// reason into a localized text; ``message`` is the English one (for logs and tests).
public struct DataSyntaxError: Error, Equatable, Sendable {
    public enum Reason: Equatable, Sendable {
        case unexpectedEnd
        case trailingCharacters
        case unexpectedCharacter(String)
        case unknownValue(String)
        case expectedKey
        case expectedColon
        /// A separator or the end of the container was expected: `}` or `]`.
        case expectedCommaOr(String)
        case invalidNumber
        case controlCharacterInString
        case unterminatedString
        case invalidEscape
        case tooDeep
        /// XML: there is no root element (the file is empty).
        case xmlNoRoot
        /// XML: the document ends before the root element is closed, or something follows it.
        case xmlDocumentEnd
        /// XML: a closing tag is not the one of the element that is open.
        case xmlTagMismatch
        /// XML: any other error of syntax.
        case xmlInvalid
        /// What the parser of the YAML library says (English).
        case parser(String)
    }

    public let line: Int
    public let reason: Reason

    public init(line: Int, reason: Reason) {
        self.line = line
        self.reason = reason
    }

    /// The reason in English.
    public var message: String {
        switch reason {
        case .unexpectedEnd: "Unexpected end of the file"
        case .trailingCharacters: "Unexpected character after the end of the value"
        case .unexpectedCharacter(let character): "Unexpected character “\(character)”"
        case .unknownValue(let word): "Unknown value, expected “\(word)”"
        case .expectedKey: "Expected a key in quotes"
        case .expectedColon: "Expected “:” after the key"
        case .expectedCommaOr(let closing): "Expected “,” or “\(closing)”"
        case .invalidNumber: "Invalid number"
        case .controlCharacterInString: "A line break or control character inside a string"
        case .unterminatedString: "Unterminated string"
        case .invalidEscape: "Invalid escape sequence in a string"
        case .tooDeep: "The value is nested too deeply"
        case .xmlNoRoot: "The file has no root element"
        case .xmlDocumentEnd: "The document ends too early or has content after the root element"
        case .xmlTagMismatch: "The closing tag does not match the opening tag"
        case .xmlInvalid: "The XML is not well formed"
        case .parser(let text): text
        }
    }
}

/// Reads JSON and YAML into ``DataValue`` trees. JSON has its own reader (strict, keeps the order of keys and the
/// text of numbers, reports the line of an error); YAML goes through Yams, one value per document.
public enum DataTree {
    /// The depth after which a value is not read any further (a deeper one is shown as `…`).
    static let maxDepth = 200
    /// The values that are read from a YAML file; the rest is shown as .
    static let maxNodes = 200_000

    /// The value of a JSON text.
    public static func parseJSON(_ text: String) throws -> DataValue {
        var reader = JSONReader(Array(text.utf8))
        return try reader.document()
    }

    /// A document of a YAML file: its value and the line (from 0) where it starts.
    public struct Document: Equatable, Sendable {
        public var value: DataValue
        public var line: Int

        public init(value: DataValue, line: Int) {
            self.value = value
            self.line = line
        }
    }

    /// The documents of a YAML text (`---` starts the next one); empty for a text without any.
    public static func parseYAML(_ text: String) throws -> [Document] {
        do {
            var nodes = try compose_all(yaml: text)
            var documents: [Document] = []
            var budget = maxNodes
            while let node = nodes.next() {
                let line = max((node.mark?.line ?? 1) - 1, 0)
                documents.append(Document(value: convert(node, depth: 0, budget: &budget), line: line))
            }
            if let error = nodes.error { throw error }
            return documents
        } catch let error as YamlError {
            throw syntaxError(of: error)
        }
    }

    private static func syntaxError(of error: YamlError) -> DataSyntaxError {
        switch error {
        case .scanner(let context, let problem, let mark, _), .parser(let context, let problem, let mark, _),
            .composer(let context, let problem, let mark, _):
            let detail = context.map { "\($0.description) – \(problem)" } ?? problem
            return DataSyntaxError(line: max(mark.line, 1), reason: .parser(detail))
        case .reader(let problem, _, _, _):
            return DataSyntaxError(line: 1, reason: .parser(problem))
        default:
            return DataSyntaxError(line: 1, reason: .parser(error.description))
        }
    }

    private static func convert(_ node: Node, depth: Int, budget: inout Int) -> DataValue {
        // Aliases are expanded by the composer: a file made of aliases of aliases would grow without a limit.
        budget -= 1
        if depth > maxDepth || budget < 0 { return .string("…") }
        switch node {
        case .scalar(let scalar):
            let name = node.tag.rawValue
            if name == Yams.Tag.Name.null.rawValue { return .null }
            if name == Yams.Tag.Name.bool.rawValue {
                return .bool(["true", "yes", "on", "y"].contains(scalar.string.lowercased()))
            }
            if name == Yams.Tag.Name.int.rawValue || name == Yams.Tag.Name.float.rawValue {
                return .number(scalar.string)
            }
            return .string(scalar.string)
        case .sequence(let sequence):
            return .array(sequence.map { convert($0, depth: depth + 1, budget: &budget) })
        case .mapping(let mapping):
            return .object(
                mapping.map { pair in
                    DataValue.Member(
                        key: keyText(pair.key), value: convert(pair.value, depth: depth + 1, budget: &budget))
                })
        case .alias(let alias):
            return .string("*" + alias.anchor.rawValue)
        }
    }

    private static func keyText(_ node: Node) -> String {
        switch node {
        case .scalar(let scalar): scalar.string
        case .alias(let alias): "*" + alias.anchor.rawValue
        case .sequence: "[…]"
        case .mapping: "{…}"
        }
    }
}

/// A strict JSON reader over UTF-8 bytes.
struct JSONReader {
    private let bytes: [UInt8]
    private var index = 0
    private var line = 1

    init(_ bytes: [UInt8]) { self.bytes = bytes }

    mutating func document() throws -> DataValue {
        skipSpace()
        guard index < bytes.count else { throw fail(.unexpectedEnd) }
        let value = try read(depth: 0)
        skipSpace()
        if index < bytes.count { throw fail(.trailingCharacters) }
        return value
    }

    private func fail(_ reason: DataSyntaxError.Reason) -> DataSyntaxError {
        DataSyntaxError(line: line, reason: reason)
    }

    private mutating func skipSpace() {
        while index < bytes.count {
            switch bytes[index] {
            case 0x0A:
                line += 1
                index += 1
            case 0x20, 0x09, 0x0D: index += 1
            default: return
            }
        }
    }

    private mutating func read(depth: Int) throws -> DataValue {
        guard depth <= DataTree.maxDepth else { throw fail(.tooDeep) }
        guard index < bytes.count else { throw fail(.unexpectedEnd) }
        switch bytes[index] {
        case UInt8(ascii: "{"): return try object(depth: depth)
        case UInt8(ascii: "["): return try array(depth: depth)
        case UInt8(ascii: "\""): return .string(try string())
        case UInt8(ascii: "t"): return try literal("true", .bool(true))
        case UInt8(ascii: "f"): return try literal("false", .bool(false))
        case UInt8(ascii: "n"): return try literal("null", .null)
        case UInt8(ascii: "-"), UInt8(ascii: "0")...UInt8(ascii: "9"): return try number()
        default: throw fail(.unexpectedCharacter(describe(bytes[index])))
        }
    }

    private func describe(_ byte: UInt8) -> String {
        byte < 0x80 ? String(UnicodeScalar(byte)) : "non-ASCII"
    }

    private mutating func literal(_ word: String, _ value: DataValue) throws -> DataValue {
        let expected = Array(word.utf8)
        guard bytes.count - index >= expected.count, Array(bytes[index..<index + expected.count]) == expected else {
            throw fail(.unknownValue(word))
        }
        index += expected.count
        return value
    }

    private mutating func object(depth: Int) throws -> DataValue {
        index += 1
        var members: [DataValue.Member] = []
        skipSpace()
        if index < bytes.count, bytes[index] == UInt8(ascii: "}") {
            index += 1
            return .object(members)
        }
        while true {
            skipSpace()
            guard index < bytes.count, bytes[index] == UInt8(ascii: "\"") else { throw fail(.expectedKey) }
            let key = try string()
            skipSpace()
            guard index < bytes.count, bytes[index] == UInt8(ascii: ":") else { throw fail(.expectedColon) }
            index += 1
            skipSpace()
            members.append(DataValue.Member(key: key, value: try read(depth: depth + 1)))
            skipSpace()
            guard index < bytes.count else { throw fail(.unexpectedEnd) }
            if bytes[index] == UInt8(ascii: ",") {
                index += 1
            } else if bytes[index] == UInt8(ascii: "}") {
                index += 1
                return .object(members)
            } else {
                throw fail(.expectedCommaOr("}"))
            }
        }
    }

    private mutating func array(depth: Int) throws -> DataValue {
        index += 1
        var items: [DataValue] = []
        skipSpace()
        if index < bytes.count, bytes[index] == UInt8(ascii: "]") {
            index += 1
            return .array(items)
        }
        while true {
            skipSpace()
            items.append(try read(depth: depth + 1))
            skipSpace()
            guard index < bytes.count else { throw fail(.unexpectedEnd) }
            if bytes[index] == UInt8(ascii: ",") {
                index += 1
            } else if bytes[index] == UInt8(ascii: "]") {
                index += 1
                return .array(items)
            } else {
                throw fail(.expectedCommaOr("]"))
            }
        }
    }

    private mutating func number() throws -> DataValue {
        let start = index
        if bytes[index] == UInt8(ascii: "-") { index += 1 }
        guard index < bytes.count, isDigit(bytes[index]) else { throw fail(.invalidNumber) }
        if bytes[index] == UInt8(ascii: "0") {
            index += 1
        } else {
            while index < bytes.count, isDigit(bytes[index]) { index += 1 }
        }
        if index < bytes.count, bytes[index] == UInt8(ascii: ".") {
            index += 1
            guard index < bytes.count, isDigit(bytes[index]) else { throw fail(.invalidNumber) }
            while index < bytes.count, isDigit(bytes[index]) { index += 1 }
        }
        if index < bytes.count, bytes[index] == UInt8(ascii: "e") || bytes[index] == UInt8(ascii: "E") {
            index += 1
            if index < bytes.count, bytes[index] == UInt8(ascii: "+") || bytes[index] == UInt8(ascii: "-") {
                index += 1
            }
            guard index < bytes.count, isDigit(bytes[index]) else { throw fail(.invalidNumber) }
            while index < bytes.count, isDigit(bytes[index]) { index += 1 }
        }
        return .number(String(bytes: bytes[start..<index], encoding: .utf8) ?? "")
    }

    private func isDigit(_ byte: UInt8) -> Bool { byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9") }

    private mutating func string() throws -> String {
        index += 1
        var output: [UInt8] = []
        while index < bytes.count {
            let byte = bytes[index]
            switch byte {
            case UInt8(ascii: "\""):
                index += 1
                return String(bytes: output, encoding: .utf8) ?? ""
            case 0x00..<0x20:
                throw fail(.controlCharacterInString)
            case UInt8(ascii: "\\"):
                index += 1
                guard index < bytes.count else { throw fail(.unterminatedString) }
                try escape(into: &output)
            default:
                output.append(byte)
                index += 1
            }
        }
        throw fail(.unterminatedString)
    }

    private mutating func escape(into output: inout [UInt8]) throws {
        let code = bytes[index]
        index += 1
        switch code {
        case UInt8(ascii: "\""), UInt8(ascii: "\\"), UInt8(ascii: "/"): output.append(code)
        case UInt8(ascii: "b"): output.append(0x08)
        case UInt8(ascii: "f"): output.append(0x0C)
        case UInt8(ascii: "n"): output.append(0x0A)
        case UInt8(ascii: "r"): output.append(0x0D)
        case UInt8(ascii: "t"): output.append(0x09)
        case UInt8(ascii: "u"):
            var unit = try hex4()
            if (0xD800..<0xDC00).contains(unit) {
                guard index + 1 < bytes.count, bytes[index] == UInt8(ascii: "\\"), bytes[index + 1] == UInt8(ascii: "u")
                else { throw fail(.invalidEscape) }
                index += 2
                let low = try hex4()
                guard (0xDC00..<0xE000).contains(low) else { throw fail(.invalidEscape) }
                unit = 0x10000 + ((unit - 0xD800) << 10) + (low - 0xDC00)
            } else if (0xDC00..<0xE000).contains(unit) {
                throw fail(.invalidEscape)
            }
            guard let scalar = UnicodeScalar(unit) else { throw fail(.invalidEscape) }
            output.append(contentsOf: Array(String(Character(scalar)).utf8))
        default:
            throw fail(.invalidEscape)
        }
    }

    private mutating func hex4() throws -> UInt32 {
        guard index + 4 <= bytes.count else { throw fail(.invalidEscape) }
        var value: UInt32 = 0
        for _ in 0..<4 {
            guard let digit = Character(UnicodeScalar(bytes[index])).hexDigitValue else {
                throw fail(.invalidEscape)
            }
            value = value * 16 + UInt32(digit)
            index += 1
        }
        return value
    }
}

/// Formats JSON text (docs/09, #832): two spaces of indent, the order of keys and the text of every string and number
/// untouched. Only the white space between tokens changes.
public enum JSONFormat {
    /// The formatted text; the text ends with a line break exactly when `text` did.
    /// - Throws: ``DataSyntaxError`` when `text` is not valid JSON (nothing is formatted then).
    public static func format(_ text: String) throws -> String {
        _ = try DataTree.parseJSON(text)
        let bytes = Array(text.utf8)
        var output: [UInt8] = []
        output.reserveCapacity(bytes.count)
        var depth = 0
        var index = 0
        func lineBreak() {
            output.append(0x0A)
            output.append(contentsOf: repeatElement(0x20, count: depth * 2))
        }
        func isSpace(_ byte: UInt8) -> Bool { byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D }
        while index < bytes.count {
            let byte = bytes[index]
            switch byte {
            case 0x20, 0x09, 0x0A, 0x0D:
                index += 1
            case UInt8(ascii: "\""):
                output.append(byte)
                index += 1
                while index < bytes.count {
                    let inner = bytes[index]
                    output.append(inner)
                    index += 1
                    if inner == UInt8(ascii: "\\"), index < bytes.count {
                        output.append(bytes[index])
                        index += 1
                    } else if inner == UInt8(ascii: "\"") {
                        break
                    }
                }
            case UInt8(ascii: "{"), UInt8(ascii: "["):
                output.append(byte)
                var next = index + 1
                while next < bytes.count, isSpace(bytes[next]) { next += 1 }
                let close = byte == UInt8(ascii: "{") ? UInt8(ascii: "}") : UInt8(ascii: "]")
                if next < bytes.count, bytes[next] == close {
                    output.append(close)
                    index = next + 1
                } else {
                    depth += 1
                    lineBreak()
                    index += 1
                }
            case UInt8(ascii: "}"), UInt8(ascii: "]"):
                depth -= 1
                lineBreak()
                output.append(byte)
                index += 1
            case UInt8(ascii: ","):
                output.append(byte)
                lineBreak()
                index += 1
            case UInt8(ascii: ":"):
                output.append(contentsOf: [byte, 0x20])
                index += 1
            default:
                output.append(byte)
                index += 1
            }
        }
        if bytes.last == 0x0A { output.append(0x0A) }
        return String(bytes: output, encoding: .utf8) ?? text
    }
}
