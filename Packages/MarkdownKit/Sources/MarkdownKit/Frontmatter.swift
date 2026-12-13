import Foundation
import Yams

/// A typed value of the YAML frontmatter.
public indirect enum FrontmatterValue: Sendable, Hashable {
    case null
    case string(String)
    case integer(Int)
    case double(Double)
    case bool(Bool)
    /// A YAML timestamp (`2026-12-10`, `2026-12-10T09:30:00Z`) with the text as it was written.
    case date(Date, source: String)
    case list([FrontmatterValue])
    case map([String: FrontmatterValue])

    /// The text of a scalar (`null`, lists and maps have none); a date gives the text as written.
    public var scalarText: String? {
        switch self {
        case .string(let value): value
        case .integer(let value): String(value)
        case .double(let value): String(value)
        case .bool(let value): value ? "true" : "false"
        case .date(_, let source): source
        case .null, .list, .map: nil
        }
    }

    /// The values of a list, or the value itself as a one-element list; `null` is empty.
    public var elements: [FrontmatterValue] {
        switch self {
        case .list(let values): values
        case .null: []
        default: [self]
        }
    }
}

/// How the YAML parser read a scalar value: the text of the file cannot tell this reliably (tags, anchors, a
/// header on its own line), so an editor that works on lines asks the parser.
public enum FrontmatterScalarStyle: Sendable, Hashable {
    /// Without quotes (it may continue on the next lines).
    case plain
    /// In apostrophes or double quotes (it may continue on the next lines).
    case quoted
    /// A block scalar (`|` or `>`): its indented lines are text, whatever they look like.
    case block
}

/// A key of the top level of the frontmatter with its value, in the order of the file.
public struct FrontmatterEntry: Sendable, Hashable {
    public var key: String
    public var value: FrontmatterValue
    /// The line of the key (0-based, in the note).
    public var line: Int
    /// The style of the value when it is a scalar; nil for a list, a mapping or an alias to one.
    public var scalarStyle: FrontmatterScalarStyle?

    public init(key: String, value: FrontmatterValue, line: Int, scalarStyle: FrontmatterScalarStyle? = nil) {
        self.key = key
        self.value = value
        self.line = line
        self.scalarStyle = scalarStyle
    }
}

/// Why the YAML of a frontmatter is not valid. The position is where the parser stopped.
public struct FrontmatterError: Error, Sendable, Hashable {
    public var message: String
    /// 0-based line in the note.
    public var line: Int
    /// 0-based column in UTF-16 code units, counted from the start of the line.
    public var column: Int
    /// UTF-16 offset in the note.
    public var offset: Int
}

/// The YAML frontmatter at the start of a note (docs/02). Note62 understands only `title`, `tags`, `aliases` and
/// `cssclasses`; all other fields are kept as typed values for the index. When the YAML is not valid `error` is
/// set and `entries` is empty: the note is still usable, only its properties are missing.
public struct Frontmatter: Sendable, Hashable {
    /// From the opening `---` to the end of the closing line (with its terminator).
    public var location: SourceSpan
    /// The YAML between the delimiters; every line, the last one too, ends with `\n` (also for CRLF text).
    public var yaml: String
    /// The line of the first YAML line (the one after the opening `---`).
    public var yamlStartLine: Int
    public var entries: [FrontmatterEntry]
    public var error: FrontmatterError?

    /// The value of a top level key (the last one when it is repeated; a repeated key is an error anyway).
    public subscript(key: String) -> FrontmatterValue? { entries.last { $0.key == key }?.value }

    /// `title`: replaces the name of the note in lists.
    public var title: String? {
        guard let text = self["title"]?.scalarText?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty
        else { return nil }
        return text
    }

    /// `tags`: a list or a string with tags separated by commas or spaces. Without `#`, in NFC, only those that
    /// start with a letter (as inline tags do).
    public var tags: [String] {
        guard let value = self["tags"] else { return [] }
        var result: [String] = []
        for element in value.elements {
            guard let text = element.scalarText else { continue }
            for word in text.split(whereSeparator: { $0 == "," || $0.isWhitespace }) {
                var name = Substring(word)
                if name.hasPrefix("#") { name = name.dropFirst() }
                let normalized = name.precomposedStringWithCanonicalMapping
                if normalized.unicodeScalars.first?.properties.isAlphabetic == true { result.append(normalized) }
            }
        }
        return result
    }

    /// `aliases`: a list, or one alias as a string.
    public var aliases: [String] {
        (self["aliases"]?.elements ?? []).compactMap { $0.scalarText?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    /// `cssclasses`: classes for the preview, a list or a string separated by spaces or commas.
    public var cssClasses: [String] {
        guard let value = self["cssclasses"] else { return [] }
        return value.elements.compactMap(\.scalarText).flatMap {
            $0.split(whereSeparator: { $0 == "," || $0.isWhitespace }).map(String.init)
        }
    }
}

// MARK: Parsing

/// Parses frontmatter YAML with Yams. A frontmatter is data from a file that may come from anywhere, so it is
/// bounded: size, nesting and the number of nodes (aliases can expand a small text into a huge tree).
enum FrontmatterParser {
    static let maxBytes = 512 * 1024
    static let maxDepth = 32
    static let maxNodes = 20_000

    struct Failure: Error {
        var message: String
        /// 1-based line and column (in scalars) in the YAML text.
        var line: Int
        var column: Int
    }

    struct Entry {
        var key: String
        var value: FrontmatterValue
        /// 1-based line of the key in the YAML text.
        var line: Int
        var scalarStyle: FrontmatterScalarStyle?
    }

    /// The entries of the top level mapping, with the 1-based line of each key in the YAML text.
    static func parse(_ yaml: String) throws -> [Entry] {
        guard yaml.utf8.count <= maxBytes else {
            throw Failure(message: "The frontmatter is too large", line: 1, column: 1)
        }
        guard !hasExcessiveNesting(yaml) else {
            throw Failure(message: "The frontmatter is nested too deeply", line: 1, column: 1)
        }
        let root: Node?
        do {
            root = try Yams.compose(yaml: yaml)
        } catch let error as YamlError {
            throw failure(of: error)
        }
        guard let root else { return [] }
        guard case .mapping(let mapping) = root else {
            if case .scalar(let scalar) = root, scalar.string.isEmpty { return [] }
            throw Failure(
                message: "The frontmatter has to be a mapping of keys and values", line: root.mark?.line ?? 1,
                column: root.mark?.column ?? 1)
        }
        var converter = Converter()
        var result: [Entry] = []
        for (keyNode, valueNode) in mapping {
            guard let key = try converter.key(keyNode) else { continue }
            result.append(
                Entry(
                    key: key, value: try converter.convert(valueNode, depth: 1), line: keyNode.mark?.line ?? 1,
                    scalarStyle: scalarStyle(of: valueNode)))
        }
        return result
    }

    private static func scalarStyle(of node: Node) -> FrontmatterScalarStyle? {
        guard case .scalar(let scalar) = node else { return nil }
        switch scalar.style {
        case .literal, .folded: return .block
        case .singleQuoted, .doubleQuoted: return .quoted
        default: return .plain
        }
    }

    /// Flow collections (`[[[[`) nest as deep as the text allows, and the parser recurses on them. This counts
    /// the brackets outside quotes, which is cheap and errs on the side of accepting; the depth of the converted
    /// tree is checked again.
    private static func hasExcessiveNesting(_ yaml: String) -> Bool {
        var depth = 0
        var quote: UInt8?
        var escaped = false
        for byte in yaml.utf8 {
            if let open = quote {
                if open == 0x22, escaped {
                    escaped = false
                } else if open == 0x22, byte == 0x5C {
                    escaped = true
                } else if byte == open || byte == 0x0A {
                    quote = nil
                }
                continue
            }
            switch byte {
            case 0x22, 0x27: quote = byte
            case 0x5B, 0x7B:
                depth += 1
                if depth > 4 * maxDepth { return true }
            case 0x5D, 0x7D: depth = max(depth - 1, 0)
            case 0x0A: depth = 0
            default: break
            }
        }
        return false
    }

    private static func failure(of error: YamlError) -> Failure {
        switch error {
        case .scanner(_, let problem, let mark, _), .parser(_, let problem, let mark, _),
            .composer(_, let problem, let mark, _):
            return Failure(message: problem, line: mark.line, column: mark.column)
        case .duplicatedKeysInMapping(let duplicates, let context):
            return Failure(
                message: "Duplicate keys: " + duplicates.joined(separator: ", "), line: context.mark.line,
                column: context.mark.column)
        case .reader(let problem, _, _, _):
            return Failure(message: problem, line: 1, column: 1)
        default:
            return Failure(message: "The frontmatter is not valid YAML", line: 1, column: 1)
        }
    }

    private struct Converter {
        var nodes = 0
        var anchors: [Anchor: Node] = [:]

        mutating func convert(_ node: Node, depth: Int) throws -> FrontmatterValue {
            nodes += 1
            guard depth <= FrontmatterParser.maxDepth else {
                throw fail("The frontmatter is nested too deeply", node)
            }
            guard nodes <= FrontmatterParser.maxNodes else { throw fail("The frontmatter is too large", node) }
            if let anchor = node.anchor { anchors[anchor] = node }
            switch node {
            case .scalar(let scalar):
                return Self.scalar(node, scalar)
            case .sequence(let sequence):
                return .list(try sequence.map { try convert($0, depth: depth + 1) })
            case .mapping(let mapping):
                var map: [String: FrontmatterValue] = [:]
                for (keyNode, valueNode) in mapping {
                    guard let key = try key(keyNode) else { continue }
                    map[key] = try convert(valueNode, depth: depth + 1)
                }
                return .map(map)
            case .alias(let alias):
                guard let target = anchors[alias.anchor] else { throw fail("Unknown alias *\(alias.anchor)", node) }
                return try convert(target, depth: depth + 1)
            }
        }

        /// A key is the text as written: `off` and `1` stay `off` and `1` (YAML would read a bool and a number).
        /// Keys that are not scalars are skipped.
        mutating func key(_ node: Node) throws -> String? {
            nodes += 1
            guard nodes <= FrontmatterParser.maxNodes else { throw fail("The frontmatter is too large", node) }
            if let anchor = node.anchor { anchors[anchor] = node }
            switch node {
            case .scalar(let scalar): return scalar.string
            case .alias(let alias): return anchors[alias.anchor].flatMap { $0.scalar?.string }
            default: return nil
            }
        }

        private func fail(_ message: String, _ node: Node) -> Failure {
            Failure(message: message, line: node.mark?.line ?? 1, column: node.mark?.column ?? 1)
        }

        private static func scalar(_ node: Node, _ scalar: Node.Scalar) -> FrontmatterValue {
            switch Yams.Tag.Name(rawValue: node.tag.description) {
            case .null: return .null
            case .bool: return node.bool.map { .bool($0) } ?? .string(scalar.string)
            case .int: return node.int.map { .integer($0) } ?? .string(scalar.string)
            case .float: return node.float.map { .double($0) } ?? .string(scalar.string)
            case .timestamp: return node.timestamp.map { .date($0, source: scalar.string) } ?? .string(scalar.string)
            default: return .string(scalar.string)
            }
        }
    }
}
