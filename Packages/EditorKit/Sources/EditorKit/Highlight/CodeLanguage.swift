import Foundation

/// A programming or data language whose fenced code blocks the editor highlights (docs/03). Scanned by
/// `CodeLineScanner`: a light per-line scanner, not a parser; what it does not know stays unstyled.
enum CodeLanguage: Hashable, CaseIterable {
    case javascript
    case python
    case json
    case yaml
    case shell
    case swift
    case sql
    case html
    case css
    case go
    case rust
    case java
    case kotlin
    /// C and C++.
    case clang

    /// The language of the info string of a fence (the first word, case does not matter), with the common
    /// aliases. `nil` for any other language.
    init?(info: String) {
        switch info.lowercased() {
        case "js", "javascript", "ts", "typescript", "jsx", "tsx", "mjs", "cjs": self = .javascript
        case "py", "python", "python3": self = .python
        case "json", "jsonc": self = .json
        case "yaml", "yml": self = .yaml
        case "sh", "bash", "zsh", "shell": self = .shell
        case "swift": self = .swift
        case "sql", "mysql", "postgres", "postgresql", "pgsql", "plsql", "sqlite": self = .sql
        case "html", "htm", "xhtml", "xml", "svg": self = .html
        case "css": self = .css
        case "go", "golang": self = .go
        case "rust", "rs": self = .rust
        case "java": self = .java
        case "kotlin", "kt", "kts": self = .kotlin
        case "c", "h", "cpp", "c++", "cc", "cxx", "hpp", "hh", "hxx": self = .clang
        default: return nil
        }
    }
}

/// What a scan of a line leaves open for the next one.
enum CodeScanState: Hashable {
    case none
    /// Inside `/* … */`.
    case blockComment
    /// Inside `<!-- … -->` of HTML.
    case markupComment
    /// Inside a tag of HTML (`<a` up to `>`), where a quote after `=` opens an attribute value.
    case markupTag
    /// Inside a tag of HTML, right after an `=`: the value of the attribute starts on a later line.
    case markupTagValue
    /// Inside a string that goes on over the line break: a template literal, a Python triple-quoted string, a
    /// shell string, a quoted YAML scalar, or a string whose line ends with a backslash.
    case string(quote: UInt16, triple: Bool)
}

/// The words and the marks each language highlights.
struct CodeRules {
    let keywords: Set<String>
    /// The quotes that open a string.
    let quotes: Set<UInt16>
    /// The quotes whose string may go on over the line break.
    let multilineQuotes: Set<UInt16>
    /// `'''` and `"""` open a string that goes on until the same three quotes.
    let tripleQuotes: Bool
    /// A backslash escapes the next unit (not in single quotes of a shell).
    let noEscapeQuotes: Set<UInt16>
    /// `//` starts a comment up to the end of the line.
    let slashComment: Bool
    /// `/* … */` is a comment.
    let blockComment: Bool
    /// `#` starts a comment (in a shell and YAML only after a space or at the start of a line).
    let hashComment: Bool
    /// The units that are operators.
    let operators: Set<UInt16>
    /// Keywords are matched without regard to case (SQL); they are stored in lowercase.
    var caseInsensitive = false
    /// `--` starts a comment up to the end of the line (SQL).
    var dashComment = false
    /// A `-` is a part of a word (CSS properties, HTML attributes).
    var hyphenIdent = false
    /// The letters and `%` right after a number belong to it (`10px`, `5u32`, `0b101`).
    var numberSuffix = false
    /// A mark right before a word makes it a keyword (`@Override`, `#include`, `@media`).
    var attributeMarks: Set<UInt16> = []

    static func rules(for language: CodeLanguage) -> CodeRules {
        switch language {
        case .javascript: javascript
        case .python: python
        case .json: json
        case .yaml: yaml
        case .shell: shell
        case .swift: swift
        case .sql: sql
        case .html: html
        case .css: css
        case .go: go
        case .rust: rust
        case .java: java
        case .kotlin: kotlin
        case .clang: clang
        }
    }

    static func words(_ text: String) -> Set<String> {
        Set(text.split(whereSeparator: \.isWhitespace).map(String.init))
    }

    static func units(_ text: String) -> Set<UInt16> { Set(text.utf16) }

    static let javascript = CodeRules(
        keywords: words(
            """
            break case catch class const continue debugger default delete do else export extends finally for \
            function if import in instanceof new return super switch this throw try typeof var void while with \
            yield let static async await of from as true false null undefined interface type enum implements \
            namespace declare readonly abstract public private protected keyof infer satisfies
            """),
        quotes: units("\"'`"), multilineQuotes: units("`"), tripleQuotes: false, noEscapeQuotes: [],
        slashComment: true, blockComment: true, hashComment: false, operators: units("=+-*/%<>!&|^~?"))

    static let python = CodeRules(
        keywords: words(
            """
            False None True and as assert async await break class continue def del elif else except finally for \
            from global if import in is lambda nonlocal not or pass raise return try while with yield match case
            """),
        quotes: units("\"'"), multilineQuotes: [], tripleQuotes: true, noEscapeQuotes: [],
        slashComment: false, blockComment: false, hashComment: true, operators: units("=+-*/%<>!&|^~@"))

    static let json = CodeRules(
        keywords: words("true false null"),
        quotes: units("\""), multilineQuotes: [], tripleQuotes: false, noEscapeQuotes: [],
        slashComment: true, blockComment: true, hashComment: false, operators: [])

    static let yaml = CodeRules(
        keywords: words("true false null yes no on off True False Null ~"),
        quotes: units("\"'"), multilineQuotes: units("\"'"), tripleQuotes: false, noEscapeQuotes: units("'"),
        slashComment: false, blockComment: false, hashComment: true, operators: [])

    static let shell = CodeRules(
        keywords: words(
            """
            if then else elif fi for while until do done case esac in function select return exit export local \
            readonly declare unset set source alias cd echo read eval exec shift trap test true false break \
            continue time sudo
            """),
        quotes: units("\"'"), multilineQuotes: units("\"'"), tripleQuotes: false, noEscapeQuotes: units("'"),
        slashComment: false, blockComment: false, hashComment: true, operators: units("=|&;<>!"))
}
