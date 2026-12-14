import Foundation

/// A diagram language whose source the editor highlights: in diagram files and in fenced code blocks
/// (docs/03). The tokenizer is a light per-line scanner, not a parser: what it does not know stays unstyled.
public enum DiagramLanguage: Sendable, Hashable, CaseIterable {
    case mermaid
    case plantuml
    case graphviz

    /// The language of the info string of a fence (the first word, case does not matter): `mermaid`,
    /// `plantuml` (`puml`), `dot` (`graphviz`, `gv`). `nil` for any other language.
    public init?(info: String) {
        switch info.lowercased() {
        case "mermaid", "mmd": self = .mermaid
        case "plantuml", "puml": self = .plantuml
        case "dot", "graphviz", "gv": self = .graphviz
        default: return nil
        }
    }
}

/// What a `DiagramToken` is; every language uses the same kinds.
public enum DiagramTokenKind: Sendable, Hashable {
    /// A diagram type, a direction, a statement or a directive (`flowchart`, `participant`, `digraph`,
    /// `@startuml`, `!include`, `%%{init: …}%%`).
    case keyword
    /// An arrow or an edge (`-->`, `->>`, `<|--`, `--`).
    case `operator`
    /// A text in quotes, a label of a node in brackets, the text of a message or of an edge.
    case string
    case number
    case comment
}

/// A range of one line with its kind. Tokens never cross a line; a block comment that goes on has one token
/// per line, and `continues` is set on the ones that end inside the comment (they include the line terminator).
public struct DiagramToken: Sendable, Hashable {
    public var kind: DiagramTokenKind
    /// UTF-16 offsets.
    public var range: Range<Int>
    /// A block comment is still open at the end of this token.
    public var continues = false

    public init(kind: DiagramTokenKind, range: Range<Int>, continues: Bool = false) {
        self.kind = kind
        self.range = range
        self.continues = continues
    }
}
